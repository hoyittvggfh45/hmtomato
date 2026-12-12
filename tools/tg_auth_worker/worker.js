// TG 群/频道鉴权 Worker（2026-12-12 用户令「新增鉴权」）。
//
// 叠加层：原鉴权链（仓库 feed.txt → CF hmauth → 24h 缓存）一行不动；
// 本 Worker 只管「内置源解锁」：绑定 TG 号 ↔ 设备、查在群/频道、
// 在群才下发内置源解密密钥，退群拿不到。
//
// 机器人 Token 只放 Worker secret（BOT_TOKEN），绝不进仓、绝不进包。
// 内置源密钥只放 Worker secret（SOURCE_KEY，base64 的 32 字节）。
// 凭证签名私钥只放 Worker secret（SIGNING_KEY_JWK，ECDSA P-256 JWK），
// 公钥进 App（lib/auth/tg_group_auth.dart 的 kTgAuthPublicKeyJwk）。
//
// 接口：
//   POST /bind/start  {device_id}            → {code, expires_in}
//   POST /bind/poll   {device_id, code}      → {bound, tg_id?}
//   POST /check       {device_id}            → {in_group, credential?, source_key?, expires_at?}
//   POST /bot         Telegram webhook（X-Telegram-Bot-Api-Secret-Token 头校验）
//                     用户私聊机器人发绑定码 → 绑定 tg_id ↔ device_id
//
// 存储：KV 命名空间 TG_AUTH。
//   code:<CODE>   → {device_id, exp}        一次性、10 分钟
//   device:<id>   → {tg_id, bound_at}       设备绑定（一设备一号）
//   tg:<tg_id>    → {device_id, bound_at}   一号一设备（防共享：新绑顶旧绑）

const CODE_TTL_SECONDS = 600;
const CREDENTIAL_TTL_SECONDS = 24 * 3600;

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

function randomCode() {
  // 8 位大写字母+数字，去掉易混字符；绑定码一次性、10 分钟过期。
  const alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  const buf = new Uint8Array(8);
  crypto.getRandomValues(buf);
  return [...buf].map((b) => alphabet[b % alphabet.length]).join('');
}

function validDeviceId(id) {
  return typeof id === 'string' && /^[A-Za-z0-9_-]{16,128}$/.test(id);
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

export async function handleRequest(request, env, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? (() => Math.floor(Date.now() / 1000));
  const url = new URL(request.url);
  if (request.method !== 'POST') return json({ error: 'method' }, 405);

  let body = {};
  try {
    body = await request.json();
  } catch (_) {
    return json({ error: 'bad_json' }, 400);
  }

  if (url.pathname === '/bind/start') {
    if (!validDeviceId(body.device_id)) return json({ error: 'device_id' }, 400);
    const code = randomCode();
    await env.TG_AUTH.put(
      `code:${code}`,
      JSON.stringify({ device_id: body.device_id, exp: now() + CODE_TTL_SECONDS }),
      { expirationTtl: CODE_TTL_SECONDS },
    );
    return json({ code, expires_in: CODE_TTL_SECONDS });
  }

  if (url.pathname === '/bind/poll') {
    if (!validDeviceId(body.device_id)) return json({ error: 'device_id' }, 400);
    const raw = await env.TG_AUTH.get(`device:${body.device_id}`);
    if (!raw) return json({ bound: false });
    const rec = JSON.parse(raw);
    return json({ bound: true, tg_id: rec.tg_id });
  }

  if (url.pathname === '/check') {
    if (!validDeviceId(body.device_id)) return json({ error: 'device_id' }, 400);
    const raw = await env.TG_AUTH.get(`device:${body.device_id}`);
    if (!raw) return json({ in_group: false, reason: 'unbound' });
    const { tg_id } = JSON.parse(raw);
    const res = await tgApi(
      env,
      'getChatMember',
      { chat_id: env.CHAT_ID, user_id: tg_id },
      fetchImpl,
    );
    if (!res.ok) {
      // 查不到（机器人不在频道/用户不存在等）：不发密钥，如实回原因类。
      return json({ in_group: false, reason: 'lookup_failed' });
    }
    if (!isInChat(res.result)) {
      return json({ in_group: false, reason: 'not_member', tg_id });
    }
    const exp = now() + CREDENTIAL_TTL_SECONDS;
    const credential = await signCredential(env, {
      tg_id,
      device_id: body.device_id,
      exp,
    });
    return json({
      in_group: true,
      tg_id,
      credential,
      source_key: env.SOURCE_KEY,
      expires_at: exp,
    });
  }

  if (url.pathname === '/bot') {
    // webhook 密钥头：setWebhook 时设 secret_token，防伪造更新。
    if (request.headers.get('x-telegram-bot-api-secret-token') !== env.WEBHOOK_SECRET) {
      return json({ error: 'forbidden' }, 403);
    }
    const msg = body.message;
    const text = typeof msg?.text === 'string' ? msg.text.trim().toUpperCase() : '';
    const tgId = msg?.from?.id;
    const chatId = msg?.chat?.id;
    if (!tgId || !chatId || msg.chat.type !== 'private') return json({ ok: true });
    const codeMatch = text.match(/(?:^|\s)([A-Z2-9]{8})(?:\s|$)/);
    const reply = (t) =>
      tgApi(env, 'sendMessage', { chat_id: chatId, text: t }, fetchImpl);
    if (!codeMatch) {
      await reply('把软件里生成的 8 位绑定码发给我即可绑定。');
      return json({ ok: true });
    }
    const code = codeMatch[1];
    const raw = await env.TG_AUTH.get(`code:${code}`);
    if (!raw) {
      await reply('绑定码无效或已过期，回软件重新生成。');
      return json({ ok: true });
    }
    const rec = JSON.parse(raw);
    if (rec.exp < now()) {
      await env.TG_AUTH.delete(`code:${code}`);
      await reply('绑定码已过期，回软件重新生成。');
      return json({ ok: true });
    }
    // 一次性：先删码再绑，防重放。
    await env.TG_AUTH.delete(`code:${code}`);
    // 一号一设备防共享：该号旧绑定的设备记录清掉，新绑顶旧绑。
    const oldRaw = await env.TG_AUTH.get(`tg:${tgId}`);
    if (oldRaw) {
      const old = JSON.parse(oldRaw);
      if (old.device_id !== rec.device_id) {
        await env.TG_AUTH.delete(`device:${old.device_id}`);
      }
    }
    const boundAt = now();
    await env.TG_AUTH.put(
      `device:${rec.device_id}`,
      JSON.stringify({ tg_id: tgId, bound_at: boundAt }),
    );
    await env.TG_AUTH.put(
      `tg:${tgId}`,
      JSON.stringify({ device_id: rec.device_id, bound_at: boundAt }),
    );
    await reply('绑定成功，回软件点「已发送，检查绑定」即可解锁内置源。');
    return json({ ok: true });
  }

  return json({ error: 'not_found' }, 404);
}

export default {
  fetch(request, env) {
    return handleRequest(request, env);
  },
};
