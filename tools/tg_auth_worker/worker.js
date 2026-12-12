// TG 频道鉴权 Worker（2026-12-12 用户连令定版）。
//
// 唯一鉴权：原签名鉴权链（仓库 feed.txt → CF hmauth → 24h 缓存）
// 已整项移除。流程：用户私聊机器人要一次性注册 ID（在频道内才发）
// → 回软件填 ID → 本 Worker 校验绑定 device ↔ tg → 下发签名凭证
// + 内置源密钥。未验证软件 2 分钟退出（壳侧），退频道拿不到续期。
//
// 机器人面板：按钮面板（/start 欢迎语+内联按钮）与 Mini App
// 网页面板（GET /panel，鸿蒙视界面板）并存——按钮管要注册 ID/
// 查状态/说明，Mini App 管我的绑定/站点大厅/软件下载三页签，
// 菜单按钮打开面板（setChatMenuButton 部署侧执行，见 README）。
//
// 密钥只放 Worker secret，绝不进仓、绝不进包：
//   BOT_TOKEN / SOURCE_KEY / SIGNING_KEY_JWK / WEBHOOK_SECRET
//
// 接口：
//   POST /bind/claim {device_id, reg_id} → {in_group, credential?, source_key?}
//   POST /check      {device_id}         → {in_group, credential?, source_key?}
//   POST /bot        Telegram webhook（secret 头校验；消息+callback_query）
//   GET  /panel      Mini App 面板页（鸿蒙视界面板）
//   POST /api/panel  {initData}          → 面板数据（initData HMAC 验签）
//   POST /api/reg    {initData}          → 面板内要注册 ID
//   GET  /api/ping                       → 线路测速探针
// 旧 /bind/start 发码 + /bind/poll 轮询已下线（壳侧同步改注册 ID）。
//
// 存储：KV 命名空间 TG_AUTH。
//   reg:<ID>       → {tg_id, exp}       一次性注册 ID、10 分钟
//   regof:<tg_id>  → <ID>               每人同时只留一个有效注册 ID
//   device:<id>    → {tg_id, bound_at}  设备绑定（一设备一号）
//   tg:<tg_id>     → {device_id, bound_at} 一号一设备（新绑顶旧绑）
//   cache:release  → 最新 Release 缓存（10 分钟，防 GitHub 限流）

const REG_TTL_SECONDS = 600;
const CREDENTIAL_TTL_SECONDS = 24 * 3600;
const RELEASE_CACHE_SECONDS = 600;
const INITDATA_MAX_AGE_SECONDS = 24 * 3600;
const DEFAULT_PANEL_URL = 'https://tgauth.ystv.top/panel';
const DEFAULT_RELEASE_REPO = 'hoyittvggfh45/wanyuan-tongguan';

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' },
  });
}

function b64url(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function randomRegId() {
  // 10 位大写字母+数字，去掉易混字符；一次性、10 分钟过期。
  const alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  const buf = new Uint8Array(10);
  crypto.getRandomValues(buf);
  return [...buf].map((b) => alphabet[b % alphabet.length]).join('');
}

function validDeviceId(id) {
  return typeof id === 'string' && /^[A-Za-z0-9_-]{16,128}$/.test(id);
}

function normalizeRegId(id) {
  return typeof id === 'string' ? id.trim().toUpperCase().replace(/[\s-]/g, '') : '';
}

// getChatMember 状态判定：群与频道同口径。
// creator/administrator/member 在；restricted 看 is_member；
// left/kicked 不在。频道订阅者 status=member，同样适用。
export function isInChat(member) {
  if (!member || typeof member.status !== 'string') return false;
  switch (member.status) {
    case 'creator':
    case 'administrator':
    case 'member':
      return true;
    case 'restricted':
      return member.is_member === true;
    default:
      return false;
  }
}

async function tgApi(env, method, payload, fetchImpl) {
  const res = await fetchImpl(
    `https://api.telegram.org/bot${env.BOT_TOKEN}/${method}`,
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
    },
  );
  return res.json();
}

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

async function sourceKeyFingerprint(env) {
  const raw = Uint8Array.from(atob(env.SOURCE_KEY), (c) => c.charCodeAt(0));
  const digest = await crypto.subtle.digest('SHA-256', raw);
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('')
    .slice(0, 16);
}

async function signCredential(env, payload) {
  const key = await crypto.subtle.importKey(
    'jwk',
    JSON.parse(env.SIGNING_KEY_JWK),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );
  const body = b64url(new TextEncoder().encode(JSON.stringify(payload)));
  const sig = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' },
    key,
    new TextEncoder().encode(body),
  );
  return `${body}.${b64url(new Uint8Array(sig))}`;
}

async function checkMember(env, tgId, fetchImpl) {
  const res = await tgApi(
    env,
    'getChatMember',
    { chat_id: env.CHAT_ID, user_id: tgId },
    fetchImpl,
  );
  if (!res.ok) return { ok: false, inGroup: false };
  return { ok: true, inGroup: isInChat(res.result), status: res.result?.status };
}

async function issueUnlock(env, deviceId, tgId, now) {
  const exp = now() + CREDENTIAL_TTL_SECONDS;
  const credential = await signCredential(env, {
    tg_id: tgId,
    device_id: deviceId,
    exp,
    key_fp: await sourceKeyFingerprint(env),
  });
  return {
    in_group: true,
    tg_id: tgId,
    credential,
    source_key: env.SOURCE_KEY,
    expires_at: exp,
  };
}

async function bindDevice(env, deviceId, tgId, now) {
  // 一号一设备防共享：该号旧绑定的设备记录清掉，新绑顶旧绑。
  const oldRaw = await env.TG_AUTH.get(`tg:${tgId}`);
  if (oldRaw) {
    const old = JSON.parse(oldRaw);
    if (old.device_id !== deviceId) {
      await env.TG_AUTH.delete(`device:${old.device_id}`);
    }
  }
  const boundAt = now();
  await env.TG_AUTH.put(
    `device:${deviceId}`,
    JSON.stringify({ tg_id: tgId, bound_at: boundAt }),
  );
  await env.TG_AUTH.put(
    `tg:${tgId}`,
    JSON.stringify({ device_id: deviceId, bound_at: boundAt }),
  );
}

// 发注册 ID：先查在频道，在才发；每人同时只留一个有效 ID（旧的作废）。
async function issueRegId(env, tgId, fetchImpl, now) {
  const member = await checkMember(env, tgId, fetchImpl);
  if (!member.ok) return { error: 'lookup_failed' };
  if (!member.inGroup) return { error: 'not_member' };
  const oldId = await env.TG_AUTH.get(`regof:${tgId}`);
  if (oldId) await env.TG_AUTH.delete(`reg:${oldId}`);
  const regId = randomRegId();
  await env.TG_AUTH.put(
    `reg:${regId}`,
    JSON.stringify({ tg_id: tgId, exp: now() + REG_TTL_SECONDS }),
    { expirationTtl: REG_TTL_SECONDS },
  );
  await env.TG_AUTH.put(`regof:${tgId}`, regId, {
    expirationTtl: REG_TTL_SECONDS,
  });
  return { regId, expiresIn: REG_TTL_SECONDS };
}

// ---------------------------------------------------------------------------
// Mini App initData 验签（Telegram 官方算法，BOT_TOKEN 只在 secret）
// ---------------------------------------------------------------------------

async function hmacSha256(keyBytes, text) {
  const key = await crypto.subtle.importKey(
    'raw',
    keyBytes,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(text));
  return new Uint8Array(sig);
}

function hex(bytes) {
  return [...bytes].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/// 验 initData：secret = HMAC("WebAppData", BOT_TOKEN)，
/// hash = HMAC(secret, 排序后的 k=v\n 串)。通过回 user 对象，
/// 伪造/过期回 null。
export async function verifyInitData(initData, botToken, nowSeconds) {
  if (typeof initData !== 'string' || !initData) return null;
  const params = new URLSearchParams(initData);
  const hash = params.get('hash');
  if (!hash) return null;
  const pairs = [];
  for (const [k, v] of params.entries()) {
    if (k !== 'hash') pairs.push(`${k}=${v}`);
  }
  pairs.sort();
  const secret = await hmacSha256(
    new TextEncoder().encode('WebAppData'),
    botToken,
  );
  const expected = hex(await hmacSha256(secret, pairs.join('\n')));
  if (expected !== hash.toLowerCase()) return null;
  const authDate = Number(params.get('auth_date') ?? 0);
  if (!authDate || nowSeconds - authDate > INITDATA_MAX_AGE_SECONDS) return null;
  try {
    const user = JSON.parse(params.get('user') ?? 'null');
    if (!user || typeof user.id !== 'number') return null;
    return user;
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// 最新 Release（动态读 GitHub，KV 缓存防限流，不写死版本）
// 以后每版发布面板自动最新，用户在面板软件下载页签找下载。
// ---------------------------------------------------------------------------

export async function latestRelease(env, fetchImpl, now) {
  const repo = env.RELEASE_REPO || DEFAULT_RELEASE_REPO;
  const fallback = {
    repo,
    tag: null,
    name: null,
    published_at: null,
    page_url: `https://github.com/${repo}/releases/latest`,
    apk: null,
    sha256: null,
    sha256_url: null,
    dynamic: false,
  };
  const cached = await env.TG_AUTH.get('cache:release');
  if (cached) {
    try {
      const rec = JSON.parse(cached);
      if (now() - rec.at < RELEASE_CACHE_SECONDS) return rec.data;
    } catch (_) {
      // 缓存坏了就现拉。
    }
  }
  try {
    const res = await fetchImpl(
      `https://api.github.com/repos/${repo}/releases/latest`,
      {
        headers: {
          'user-agent': 'hongmeng-tg-auth-worker',
          accept: 'application/vnd.github+json',
        },
      },
    );
    if (res.status !== 200) return fallback;
    const rel = await res.json();
    const assets = Array.isArray(rel.assets) ? rel.assets : [];
    const apk = assets.find((a) => /\.apk$/i.test(a.name ?? ''));
    const shaAsset = assets.find((a) => /\.sha256$/i.test(a.name ?? ''));
    const data = {
      repo,
      tag: rel.tag_name ?? null,
      name: rel.name ?? null,
      published_at: rel.published_at ?? null,
      page_url: rel.html_url ?? fallback.page_url,
      apk: apk
        ? {
            name: apk.name,
            url: apk.browser_download_url,
            size: apk.size ?? null,
          }
        : null,
      // GitHub 资产 digest（sha256:…）与 .sha256 附件二选一同显。
      sha256:
        typeof apk?.digest === 'string' && apk.digest.startsWith('sha256:')
          ? apk.digest.slice('sha256:'.length)
          : null,
      sha256_url: shaAsset?.browser_download_url ?? null,
      dynamic: true,
    };
    await env.TG_AUTH.put(
      'cache:release',
      JSON.stringify({ at: now(), data }),
      { expirationTtl: RELEASE_CACHE_SECONDS * 2 },
    );
    return data;
  } catch (_) {
    return fallback;
  }
}

// 站点大厅口径：env.SITES_JSON 可覆盖（[{name,desc,url?}]），
// 未配时给壳内分区清单（不编造站址），接口状态/线路测速面板实测。
function siteHall(env) {
  if (env.SITES_JSON) {
    try {
      const parsed = JSON.parse(env.SITES_JSON);
      if (Array.isArray(parsed)) return parsed;
    } catch (_) {
      // 配置坏了退回默认清单。
    }
  }
  return [
    { name: '影视区', desc: '内置影视站点，验证通过后在软件内打开' },
    { name: '短剧区', desc: '短剧与成人短剧档' },
    { name: '直播区', desc: '直播源安装后在软件内观看' },
    { name: '演员库', desc: '导入数据库后解锁女优库与影片榜' },
    { name: '插件市场', desc: '站点合集与插件在软件市场内安装' },
  ];
}

// ---------------------------------------------------------------------------
// 机器人按钮面板
// ---------------------------------------------------------------------------

function panelKeyboard(env) {
  const panelUrl = env.PANEL_URL || DEFAULT_PANEL_URL;
  const rows = [
    [
      { text: '要注册 ID', callback_data: 'reg' },
      { text: '查绑定状态', callback_data: 'status' },
    ],
    [{ text: '打开鸿蒙视界面板', web_app: { url: panelUrl } }],
    [{ text: '使用说明', callback_data: 'help' }],
  ];
  if (env.CHANNEL_URL) {
    rows[2].push({ text: '进频道', url: env.CHANNEL_URL });
  } else {
    rows[2].push({ text: '进频道', callback_data: 'channel' });
  }
  return { inline_keyboard: rows };
}

const HELP_TEXT =
  '使用说明：\n' +
  '1. 先关注皇帝频道；\n' +
  '2. 点「要注册 ID」，我会发一串一次性注册 ID（10 分钟有效）；\n' +
  '3. 回软件「TG 频道鉴权」页把注册 ID 填好点验证；\n' +
  '4. 验证通过正常使用；没验证软件 2 分钟后自动退出。\n' +
  '面板里还能看绑定状态、站点大厅和最新版软件下载。';

async function botReply(env, fetchImpl, chatId, text, withPanel = true) {
  const payload = { chat_id: chatId, text };
  if (withPanel) payload.reply_markup = panelKeyboard(env);
  await tgApi(env, 'sendMessage', payload, fetchImpl);
}

async function handleBotAction(env, fetchImpl, now, action, tgId, chatId) {
  if (action === 'reg') {
    const issued = await issueRegId(env, tgId, fetchImpl, now);
    if (issued.error === 'not_member') {
      await botReply(env, fetchImpl, chatId,
        '你还不在皇帝频道里，先关注频道再来要注册 ID。');
    } else if (issued.error) {
      await botReply(env, fetchImpl, chatId,
        '暂时查不到频道状态，稍后再试。');
    } else {
      await botReply(env, fetchImpl, chatId,
        `你的注册 ID：${issued.regId}\n` +
        '10 分钟内有效、只能用一次。回软件「TG 频道鉴权」页填好点验证。');
    }
    return;
  }
  if (action === 'status') {
    const member = await checkMember(env, tgId, fetchImpl);
    const boundRaw = await env.TG_AUTH.get(`tg:${tgId}`);
    const lines = [
      `TG ID：${tgId}`,
      `频道状态：${!member.ok ? '查不到' : member.inGroup ? '在频道内' : '不在频道内'}`,
      `绑定状态：${boundRaw ? '已绑定一台设备' : '还没绑定'}`,
    ];
    await botReply(env, fetchImpl, chatId, lines.join('\n'));
    return;
  }
  if (action === 'help') {
    await botReply(env, fetchImpl, chatId, HELP_TEXT);
    return;
  }
  if (action === 'mydev') {
    const boundRaw = await env.TG_AUTH.get(`tg:${tgId}`);
    if (!boundRaw) {
      await botReply(env, fetchImpl, chatId,
        '我的设备：还没绑定。点「要注册 ID」拿到注册 ID，回软件填好验证即绑定本机。');
    } else {
      const rec = JSON.parse(boundRaw);
      const tail = String(rec.device_id ?? '').slice(-6);
      const when = rec.bound_at
        ? new Date(rec.bound_at * 1000).toISOString().slice(0, 10)
        : '-';
      await botReply(env, fetchImpl, chatId,
        `我的设备：已绑定 1 台（设备尾号 …${tail}，绑定于 ${when}）。\n` +
        '一号一设备：在新手机上重新要注册 ID 验证，旧设备自动解绑。');
    }
    return;
  }
  if (action === 'download') {
    const rel = await latestRelease(env, fetchImpl, now);
    const lines = ['软件下载（最新版，面板里也能找）：'];
    if (rel.tag) lines.push(`版本：${rel.tag}`);
    if (rel.apk) lines.push(`安装包：${rel.apk.url}`);
    if (rel.sha256) lines.push(`SHA-256：${rel.sha256}`);
    lines.push(`发布页：${rel.page_url}`);
    await botReply(env, fetchImpl, chatId, lines.join('\n'));
    return;
  }
  if (action === 'panel') {
    await botReply(env, fetchImpl, chatId,
      '点下面「打开鸿蒙视界面板」进面板：我的绑定 / 站点大厅 / 软件下载。');
    return;
  }
  if (action === 'channel') {
    await botReply(env, fetchImpl, chatId,
      '在 Telegram 里搜索并关注皇帝频道，关注后回来点「要注册 ID」。');
    return;
  }
  // /start 与面板入口：欢迎语 + 按钮面板。
  await botReply(env, fetchImpl, chatId,
    '欢迎使用鸿蒙视界鉴权机器人。\n' +
    '点「要注册 ID」拿到注册 ID，回软件填好验证即可；' +
    '点「打开鸿蒙视界面板」看绑定状态、站点大厅和最新版下载。');
}

export async function handleRequest(request, env, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? (() => Math.floor(Date.now() / 1000));
  const url = new URL(request.url);

  if (request.method === 'GET') {
    if (url.pathname === '/panel') {
      return new Response(PANEL_HTML, {
        headers: { 'content-type': 'text/html; charset=utf-8' },
      });
    }
    if (url.pathname === '/api/ping') return json({ ok: true, ts: now() });
    return json({ ok: true, service: 'hongmeng-tg-auth' });
  }
  if (request.method !== 'POST') return json({ error: 'method' }, 405);

  let body = {};
  try {
    body = await request.json();
  } catch (_) {
    return json({ error: 'bad_json' }, 400);
  }

  if (url.pathname === '/bind/claim') {
    if (!validDeviceId(body.device_id)) return json({ error: 'device_id' }, 400);
    const regId = normalizeRegId(body.reg_id);
    if (!/^[A-Z2-9]{10}$/.test(regId)) {
      return json({ in_group: false, reason: 'invalid_reg' });
    }
    const raw = await env.TG_AUTH.get(`reg:${regId}`);
    if (!raw) return json({ in_group: false, reason: 'invalid_reg' });
    const rec = JSON.parse(raw);
    if (rec.exp < now()) {
      await env.TG_AUTH.delete(`reg:${regId}`);
      return json({ in_group: false, reason: 'expired_reg' });
    }
    const member = await checkMember(env, rec.tg_id, fetchImpl);
    if (!member.ok) return json({ in_group: false, reason: 'lookup_failed' });
    if (!member.inGroup) {
      // 不消费注册 ID：关注频道后同一 ID 还能再填（10 分钟内）。
      return json({ in_group: false, reason: 'not_member', tg_id: rec.tg_id });
    }
    // 一次性：成功才删，防重放。
    await env.TG_AUTH.delete(`reg:${regId}`);
    await env.TG_AUTH.delete(`regof:${rec.tg_id}`);
    await bindDevice(env, body.device_id, rec.tg_id, now);
    return json(await issueUnlock(env, body.device_id, rec.tg_id, now));
  }

  if (url.pathname === '/check') {
    if (!validDeviceId(body.device_id)) return json({ error: 'device_id' }, 400);
    const raw = await env.TG_AUTH.get(`device:${body.device_id}`);
    if (!raw) return json({ in_group: false, reason: 'unbound' });
    const { tg_id } = JSON.parse(raw);
    const member = await checkMember(env, tg_id, fetchImpl);
    if (!member.ok) return json({ in_group: false, reason: 'lookup_failed' });
    if (!member.inGroup) {
      return json({ in_group: false, reason: 'not_member', tg_id });
    }
    return json(await issueUnlock(env, body.device_id, tg_id, now));
  }

  if (url.pathname === '/api/panel' || url.pathname === '/api/reg') {
    const user = await verifyInitData(body.initData, env.BOT_TOKEN, now());
    if (!user) return json({ error: 'bad_init_data' }, 403);
    if (url.pathname === '/api/reg') {
      const issued = await issueRegId(env, user.id, fetchImpl, now);
      if (issued.error) return json({ ok: false, reason: issued.error });
      return json({ ok: true, reg_id: issued.regId, expires_in: issued.expiresIn });
    }
    const member = await checkMember(env, user.id, fetchImpl);
    const boundRaw = await env.TG_AUTH.get(`tg:${user.id}`);
    return json({
      ok: true,
      user: {
        id: user.id,
        first_name: user.first_name ?? '',
        username: user.username ?? '',
      },
      channel: {
        known: member.ok,
        in_channel: member.inGroup,
        status: member.status ?? null,
      },
      bound: boundRaw != null,
      sites: siteHall(env),
      release: await latestRelease(env, fetchImpl, now),
    });
  }

  if (url.pathname === '/bot') {
    // webhook 密钥头：setWebhook 时设 secret_token，防伪造更新。
    if (request.headers.get('x-telegram-bot-api-secret-token') !== env.WEBHOOK_SECRET) {
      return json({ error: 'forbidden' }, 403);
    }
    const callback = body.callback_query;
    if (callback?.from?.id && callback?.message?.chat?.id) {
      await tgApi(env, 'answerCallbackQuery',
        { callback_query_id: callback.id }, fetchImpl);
      await handleBotAction(env, fetchImpl, now,
        String(callback.data ?? 'start'),
        callback.from.id, callback.message.chat.id);
      return json({ ok: true });
    }
    const msg = body.message;
    const tgId = msg?.from?.id;
    const chatId = msg?.chat?.id;
    if (!tgId || !chatId || msg.chat.type !== 'private') return json({ ok: true });
    const text = typeof msg.text === 'string' ? msg.text.trim() : '';
    const command = text.split(/\s+/)[0].toLowerCase().replace(/@\w+$/, '');
    // 命令菜单（setMyCommands 清单见 README）：
    // /start 主菜单·要注册ID /panel 打开面板 /mydev 我的设备
    // /status 鉴权状态 /download 软件下载 /help 使用帮助
    if (command === '/start') {
      await handleBotAction(env, fetchImpl, now, 'start', tgId, chatId);
    } else if (command === '/panel' || text === '面板') {
      await handleBotAction(env, fetchImpl, now, 'panel', tgId, chatId);
    } else if (command === '/mydev' || text.includes('设备')) {
      await handleBotAction(env, fetchImpl, now, 'mydev', tgId, chatId);
    } else if (command === '/download' || text.includes('下载')) {
      await handleBotAction(env, fetchImpl, now, 'download', tgId, chatId);
    } else if (command === '/reg' || text.includes('注册')) {
      await handleBotAction(env, fetchImpl, now, 'reg', tgId, chatId);
    } else if (command === '/status' || text.includes('状态')) {
      await handleBotAction(env, fetchImpl, now, 'status', tgId, chatId);
    } else if (command === '/help' || text.includes('说明') || text.includes('帮助')) {
      await handleBotAction(env, fetchImpl, now, 'help', tgId, chatId);
    } else {
      // 私聊任意消息：查在频道 → 发注册 ID（用户令流程）。
      await handleBotAction(env, fetchImpl, now, 'reg', tgId, chatId);
    }
    return json({ ok: true });
  }

  return json({ error: 'not_found' }, 404);
}

export default {
  fetch(request, env) {
    return handleRequest(request, env);
  },
};

// ---------------------------------------------------------------------------
// Mini App 面板页（鸿蒙视界面板）：我的绑定 / 站点大厅 / 软件下载。
// 版式参考同类机器人面板，名称内容用咱们自己的；积分签到等无关件不搬。
// ---------------------------------------------------------------------------

export const PANEL_HTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>鸿蒙视界面板</title>
<script src="https://telegram.org/js/telegram-web-app.js"></script>
<style>
  :root { color-scheme: light dark; }
  * { box-sizing: border-box; }
  body { margin:0; font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;
    background:var(--tg-theme-bg-color,#fff); color:var(--tg-theme-text-color,#111); }
  header { padding:16px; font-size:20px; font-weight:700; }
  .tabs { display:flex; gap:8px; padding:0 16px 12px; }
  .tabs button { flex:1; padding:10px 0; border:0; border-radius:10px; font-size:15px;
    background:var(--tg-theme-secondary-bg-color,#f0f0f0); color:inherit; }
  .tabs button.on { background:var(--tg-theme-button-color,#2481cc);
    color:var(--tg-theme-button-text-color,#fff); font-weight:700; }
  main { padding:0 16px 32px; }
  .card { background:var(--tg-theme-secondary-bg-color,#f6f6f6); border-radius:14px;
    padding:14px; margin-bottom:12px; }
  .row { display:flex; justify-content:space-between; padding:6px 0; font-size:15px; }
  .row b { font-weight:600; }
  .muted { color:var(--tg-theme-hint-color,#888); font-size:13px; line-height:1.6; }
  .big { font-size:26px; font-weight:800; letter-spacing:3px; text-align:center;
    padding:10px 0; user-select:all; }
  .btn { display:block; width:100%; padding:13px 0; border:0; border-radius:12px;
    font-size:16px; font-weight:700; text-align:center; text-decoration:none;
    background:var(--tg-theme-button-color,#2481cc);
    color:var(--tg-theme-button-text-color,#fff); margin-top:10px; }
  .btn.ghost { background:transparent; color:var(--tg-theme-link-color,#2481cc);
    border:1px solid var(--tg-theme-link-color,#2481cc); }
  .site { padding:10px 0; border-bottom:1px solid rgba(128,128,128,.18); }
  .site:last-child { border-bottom:0; }
  .sha { word-break:break-all; font-size:12px; }
  .hide { display:none; }
</style>
</head>
<body>
<header>鸿蒙视界面板</header>
<nav class="tabs">
  <button id="tab-bind" class="on" onclick="show('bind')">我的绑定</button>
  <button id="tab-sites" onclick="show('sites')">站点大厅</button>
  <button id="tab-dl" onclick="show('dl')">软件下载</button>
</nav>
<main>
  <section id="page-bind">
    <div class="card">
      <div class="row"><span>TG 账号</span><b id="u-name">读取中…</b></div>
      <div class="row"><span>TG ID</span><b id="u-id">-</b></div>
      <div class="row"><span>频道关注</span><b id="u-channel">-</b></div>
      <div class="row"><span>鉴权状态</span><b id="u-bound">-</b></div>
    </div>
    <div class="card">
      <div class="muted">注册 ID（一次性，10 分钟有效）：点下面按钮领取，
        回软件「TG 频道鉴权」页填好点验证。没验证软件 2 分钟后自动退出。</div>
      <div class="big" id="reg-id">尚未领取</div>
      <button class="btn" onclick="claimReg()">要注册 ID</button>
      <button class="btn ghost" onclick="copyReg()">复制注册 ID</button>
    </div>
    <div class="card muted">
      绑定说明：1 先关注皇帝频道；2 在这里或私聊机器人要注册 ID；
      3 回软件填注册 ID 验证。之后启动自动查在频道，退频道锁死。
    </div>
  </section>
  <section id="page-sites" class="hide">
    <div class="card">
      <div class="row"><span>鉴权接口状态</span><b id="api-state">检测中…</b></div>
      <div class="row"><span>线路测速</span><b id="api-ping">-</b></div>
      <button class="btn ghost" onclick="ping()">重新测速</button>
    </div>
    <div class="card" id="site-list"><div class="muted">读取中…</div></div>
  </section>
  <section id="page-dl" class="hide">
    <div class="card">
      <div class="row"><span>最新版本</span><b id="dl-tag">读取中…</b></div>
      <div class="row"><span>发布时间</span><b id="dl-date">-</b></div>
      <div class="row"><span>安装包</span><b id="dl-apk">-</b></div>
      <div class="muted sha" id="dl-sha"></div>
      <a class="btn" id="dl-btn" href="#" target="_blank" rel="noopener">下载最新版</a>
      <a class="btn ghost" id="dl-page" href="#" target="_blank" rel="noopener">打开发布页</a>
      <div class="muted" style="margin-top:10px">
        以后每版发布这里自动变最新版，找下载就来面板，不用翻聊天记录。
      </div>
    </div>
  </section>
</main>
<script>
  var tg = window.Telegram && window.Telegram.WebApp;
  if (tg) { tg.ready(); tg.expand(); }
  var initData = tg ? tg.initData : '';
  var regId = '';
  function show(name) {
    ['bind','sites','dl'].forEach(function (n) {
      document.getElementById('page-' + n).classList.toggle('hide', n !== name);
      document.getElementById('tab-' + n).classList.toggle('on', n === name);
    });
  }
  function post(path, body) {
    return fetch(path, { method:'POST',
      headers:{'content-type':'application/json'},
      body: JSON.stringify(body) }).then(function (r) { return r.json(); });
  }
  function fmtSize(n) {
    if (!n) return '-';
    return (n / 1048576).toFixed(1) + ' MB';
  }
  post('/api/panel', { initData: initData }).then(function (d) {
    if (!d.ok) {
      document.getElementById('u-name').textContent = '请从机器人面板打开';
      return;
    }
    document.getElementById('u-name').textContent =
      (d.user.first_name || '') + (d.user.username ? ' @' + d.user.username : '');
    document.getElementById('u-id').textContent = d.user.id;
    document.getElementById('u-channel').textContent =
      !d.channel.known ? '查不到' : d.channel.in_channel ? '已关注，在频道内' : '未关注频道';
    document.getElementById('u-bound').textContent =
      d.bound ? '已绑定设备' : '还没绑定';
    document.getElementById('api-state').textContent = '正常';
    document.getElementById('site-list').innerHTML = d.sites.map(function (s) {
      return '<div class="site"><b>' + s.name + '</b>' +
        '<div class="muted">' + (s.desc || '') + '</div></div>';
    }).join('');
    var r = d.release;
    document.getElementById('dl-tag').textContent = r.tag || '动态读取失败，看发布页';
    document.getElementById('dl-date').textContent =
      r.published_at ? r.published_at.slice(0, 10) : '-';
    document.getElementById('dl-apk').textContent =
      r.apk ? r.apk.name + '（' + fmtSize(r.apk.size) + '）' : '-';
    document.getElementById('dl-sha').textContent =
      r.sha256 ? 'SHA-256：' + r.sha256 : '';
    document.getElementById('dl-btn').href = r.apk ? r.apk.url : r.page_url;
    document.getElementById('dl-page').href = r.page_url;
    ping();
  }).catch(function () {
    document.getElementById('api-state').textContent = '连不上';
  });
  function claimReg() {
    post('/api/reg', { initData: initData }).then(function (d) {
      if (d.ok) {
        regId = d.reg_id;
        document.getElementById('reg-id').textContent = regId;
      } else {
        document.getElementById('reg-id').textContent =
          d.reason === 'not_member' ? '先关注频道' : '领取失败，稍后再试';
      }
    });
  }
  function copyReg() {
    if (!regId) return;
    if (navigator.clipboard) navigator.clipboard.writeText(regId);
    if (tg && tg.showAlert) tg.showAlert('注册 ID 已复制：' + regId);
  }
  function ping() {
    var t0 = Date.now();
    fetch('/api/ping').then(function () {
      document.getElementById('api-ping').textContent = (Date.now() - t0) + ' ms';
    }).catch(function () {
      document.getElementById('api-ping').textContent = '超时';
    });
  }
</script>
</body>
</html>`;
