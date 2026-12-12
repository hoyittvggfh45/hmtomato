// Worker 逻辑单测：node --test worker.test.mjs（KV/TG/GitHub 全 mock）。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleRequest, isInChat, verifyInitData } from './worker.js';

function makeKv() {
  const map = new Map();
  return {
    map,
    async get(k) { return map.get(k) ?? null; },
    async put(k, v) { map.set(k, v); },
    async delete(k) { map.delete(k); },
  };
}

async function makeEnv() {
  const pair = await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const jwk = await crypto.subtle.exportKey('jwk', pair.privateKey);
  return {
    env: {
      TG_AUTH: makeKv(),
      BOT_TOKEN: 'test-bot-token',
      SOURCE_KEY: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
      SIGNING_KEY_JWK: JSON.stringify(jwk),
      WEBHOOK_SECRET: 'hook-secret',
      CHAT_ID: '-1004456248152',
    },
    publicKey: pair.publicKey,
  };
}

const req = (path, body, headers = {}) => new Request(`https://x${path}`, {
  method: 'POST',
  headers: { 'content-type': 'application/json', ...headers },
  body: JSON.stringify(body),
});
const get = (path) => new Request(`https://x${path}`, { method: 'GET' });
const hook = (body) => req('/bot', body, { 'x-telegram-bot-api-secret-token': 'hook-secret' });

// fetch mock：getChatMember 按 memberStatus 回，sendMessage 记录，
// GitHub release 回固定最新版。
function makeFetch({ memberStatus = 'member', sent = [] } = {}) {
  return async (url, init = {}) => {
    if (url.includes('api.github.com')) {
      return {
        status: 200,
        json: async () => ({
          tag_name: 'v2026.12.96',
          name: '鸿蒙视界 2026.12.96',
          published_at: '2026-12-12T00:00:00Z',
          html_url: 'https://github.com/hoyittvggfh45/wanyuan-tongguan/releases/tag/v2026.12.96',
          assets: [
            {
              name: 'hongmeng-2026.12.96.apk',
              browser_download_url: 'https://example.com/app.apk',
              size: 104857600,
              digest: 'sha256:abc123',
            },
            {
              name: 'hongmeng-2026.12.96.apk.sha256',
              browser_download_url: 'https://example.com/app.apk.sha256',
            },
          ],
        }),
      };
    }
    const payload = JSON.parse(init.body);
    sent.push({ url, payload });
    if (url.endsWith('/getChatMember')) {
      return { json: async () => ({ ok: true, result: { status: memberStatus } }) };
    }
    return { json: async () => ({ ok: true, result: {} }) };
  };
}

async function makeInitData(botToken, user, authDate) {
  const params = new URLSearchParams({
    auth_date: String(authDate),
    query_id: 'AAEtest',
    user: JSON.stringify(user),
  });
  const pairs = [...params.entries()].map(([k, v]) => `${k}=${v}`).sort();
  const hmac = async (key, text) => {
    const k = await crypto.subtle.importKey('raw', key,
      { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
    return new Uint8Array(await crypto.subtle.sign(
      'HMAC', k, new TextEncoder().encode(text)));
  };
  const secret = await hmac(new TextEncoder().encode('WebAppData'), botToken);
  const hash = [...await hmac(secret, pairs.join('\n'))]
    .map((b) => b.toString(16).padStart(2, '0')).join('');
  params.set('hash', hash);
  return params.toString();
}

test('isInChat 群/频道状态口径', () => {
  assert.equal(isInChat({ status: 'member' }), true);
  assert.equal(isInChat({ status: 'administrator' }), true);
  assert.equal(isInChat({ status: 'creator' }), true);
  assert.equal(isInChat({ status: 'restricted', is_member: true }), true);
  assert.equal(isInChat({ status: 'restricted', is_member: false }), false);
  assert.equal(isInChat({ status: 'left' }), false);
  assert.equal(isInChat({ status: 'kicked' }), false);
  assert.equal(isInChat(null), false);
});

test('注册 ID 全链：私聊要 ID→软件 claim 绑定→凭证验签带 key_fp', async () => {
  const { env, publicKey } = await makeEnv();
  const sent = [];
  const deps = { fetch: makeFetch({ sent }), now: () => 1_700_000_000 };
  const device = 'device-1234567890abcdef';

  // 伪造 webhook（无密钥头）被拒。
  const forged = await handleRequest(req('/bot', {
    message: { text: 'hi', from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }), env, deps);
  assert.equal(forged.status, 403);

  // 私聊任意消息 → 查在频道 → 发注册 ID。
  const res = await handleRequest(hook({
    message: { text: '你好', from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }), env, deps);
  assert.equal(res.status, 200);
  const replyText = sent.at(-1).payload.text;
  const regId = replyText.match(/注册 ID：([A-Z2-9]{10})/)[1];
  assert.ok(sent.at(-1).payload.reply_markup.inline_keyboard);

  // 填错 ID 不绑。
  const bad = await (await handleRequest(
    req('/bind/claim', { device_id: device, reg_id: 'ZZZZZZZZZZ' }), env, deps)).json();
  assert.equal(bad.reason, 'invalid_reg');

  // 填对 ID（小写也认）→ 绑定+凭证+密钥。
  const claim = await (await handleRequest(
    req('/bind/claim', { device_id: device, reg_id: regId.toLowerCase() }), env, deps)).json();
  assert.equal(claim.in_group, true);
  assert.equal(claim.source_key, env.SOURCE_KEY);
  const [bodyB64, sigB64] = claim.credential.split('.');
  const payload = JSON.parse(Buffer.from(bodyB64, 'base64url').toString());
  assert.equal(payload.tg_id, 42);
  assert.equal(payload.device_id, device);
  assert.match(payload.key_fp, /^[0-9a-f]{16}$/);
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' }, publicKey,
    Buffer.from(sigB64, 'base64url'),
    new TextEncoder().encode(bodyB64));
  assert.equal(ok, true);

  // 注册 ID 一次性：重放不再绑定新设备。
  const replay = await (await handleRequest(req('/bind/claim',
    { device_id: 'device-9999999999999999', reg_id: regId }), env, deps)).json();
  assert.equal(replay.reason, 'invalid_reg');

  // /check 续期。
  const check = await (await handleRequest(
    req('/check', { device_id: device }), env, deps)).json();
  assert.equal(check.in_group, true);
});

test('不在频道：不发注册 ID，claim 不消费 ID；退频道 check 不发密钥', async () => {
  const { env } = await makeEnv();
  const sent = [];
  const leftDeps = { fetch: makeFetch({ memberStatus: 'left', sent }), now: () => 1_700_000_000 };
  await handleRequest(hook({
    message: { text: '/reg', from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }), env, leftDeps);
  assert.match(sent.at(-1).payload.text, /不在皇帝频道/);
  assert.equal(await env.TG_AUTH.get('regof:42'), null);

  // 已有注册 ID 但 claim 时不在频道：回 not_member 且 ID 不消费。
  await env.TG_AUTH.put('reg:ABCDEFGHJK',
    JSON.stringify({ tg_id: 42, exp: 1_700_000_600 }));
  const claim = await (await handleRequest(req('/bind/claim',
    { device_id: 'device-1234567890abcdef', reg_id: 'ABCDEFGHJK' }), env, leftDeps)).json();
  assert.equal(claim.reason, 'not_member');
  assert.notEqual(await env.TG_AUTH.get('reg:ABCDEFGHJK'), null);

  await env.TG_AUTH.put('device:device-1234567890abcdef',
    JSON.stringify({ tg_id: 42 }));
  const check = await (await handleRequest(req('/check',
    { device_id: 'device-1234567890abcdef' }), env, leftDeps)).json();
  assert.equal(check.in_group, false);
  assert.equal(check.source_key, undefined);

  const unbound = await (await handleRequest(req('/check',
    { device_id: 'device-0000000000000000' }), env, leftDeps)).json();
  assert.equal(unbound.reason, 'unbound');
});

test('按钮面板：/start 欢迎语+按钮，callback 查状态/说明', async () => {
  const { env } = await makeEnv();
  const sent = [];
  const deps = { fetch: makeFetch({ sent }), now: () => 1_700_000_000 };
  await handleRequest(hook({
    message: { text: '/start', from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }), env, deps);
  const kb = sent.at(-1).payload.reply_markup.inline_keyboard.flat();
  assert.ok(kb.some((b) => b.callback_data === 'reg'));
  assert.ok(kb.some((b) => b.web_app?.url.endsWith('/panel')));

  await handleRequest(hook({
    callback_query: {
      id: 'cb1', data: 'status',
      from: { id: 42 }, message: { chat: { id: 42, type: 'private' } },
    },
  }), env, deps);
  assert.ok(sent.some((s) => s.url.endsWith('/answerCallbackQuery')));
  assert.match(sent.at(-1).payload.text, /频道状态：在频道内/);
});

test('一号一设备：新绑顶旧绑', async () => {
  const { env } = await makeEnv();
  const deps = { fetch: makeFetch(), now: () => 1_700_000_000 };
  const claimAs = async (device) => {
    await env.TG_AUTH.put('reg:ABCDEFGHJK',
      JSON.stringify({ tg_id: 42, exp: 1_700_000_600 }));
    await handleRequest(req('/bind/claim',
      { device_id: device, reg_id: 'ABCDEFGHJK' }), env, deps);
  };
  await claimAs('device-aaaaaaaaaaaaaaaa');
  await claimAs('device-bbbbbbbbbbbbbbbb');
  assert.equal(await env.TG_AUTH.get('device:device-aaaaaaaaaaaaaaaa'), null);
  assert.notEqual(await env.TG_AUTH.get('device:device-bbbbbbbbbbbbbbbb'), null);
});

test('旧发码接口下线', async () => {
  const { env } = await makeEnv();
  const deps = { fetch: makeFetch(), now: () => 1_700_000_000 };
  assert.equal((await handleRequest(
    req('/bind/start', { device_id: 'device-1234567890abcdef' }), env, deps)).status, 404);
  assert.equal((await handleRequest(
    req('/bind/poll', { device_id: 'device-1234567890abcdef' }), env, deps)).status, 404);
});

test('Mini App：/panel 页面路由三页签', async () => {
  const { env } = await makeEnv();
  const res = await handleRequest(get('/panel'), env, {});
  assert.equal(res.status, 200);
  assert.match(res.headers.get('content-type'), /text\/html/);
  const html = await res.text();
  for (const tab of ['我的绑定', '站点大厅', '软件下载', '鸿蒙视界面板']) {
    assert.ok(html.includes(tab), tab);
  }
  const ping = await (await handleRequest(get('/api/ping'), env,
    { now: () => 123 })).json();
  assert.deepEqual(ping, { ok: true, ts: 123 });
});

test('initData 验签：真签名过、伪造/过期拒', async () => {
  const now = 1_700_000_000;
  const user = { id: 42, first_name: '测', username: 'tester' };
  const good = await makeInitData('test-bot-token', user, now);
  assert.equal((await verifyInitData(good, 'test-bot-token', now))?.id, 42);
  const forged = await makeInitData('wrong-token', user, now);
  assert.equal(await verifyInitData(forged, 'test-bot-token', now), null);
  const stale = await makeInitData('test-bot-token', user, now - 90000);
  assert.equal(await verifyInitData(stale, 'test-bot-token', now), null);
  assert.equal(await verifyInitData('', 'test-bot-token', now), null);
  assert.equal(await verifyInitData('hash=deadbeef', 'test-bot-token', now), null);
});

test('/api/panel：验签后回绑定/站点/动态最新 Release 并缓存', async () => {
  const { env } = await makeEnv();
  const now = 1_700_000_000;
  let githubCalls = 0;
  const baseFetch = makeFetch();
  const countingFetch = async (url, init) => {
    if (url.includes('api.github.com')) githubCalls++;
    return baseFetch(url, init);
  };
  const deps = { fetch: countingFetch, now: () => now };
  const initData = await makeInitData('test-bot-token',
    { id: 42, first_name: '测' }, now);

  const bad = await handleRequest(req('/api/panel', { initData: 'x' }), env, deps);
  assert.equal(bad.status, 403);

  const data = await (await handleRequest(
    req('/api/panel', { initData }), env, deps)).json();
  assert.equal(data.ok, true);
  assert.equal(data.user.id, 42);
  assert.equal(data.channel.in_channel, true);
  assert.equal(data.bound, false);
  assert.ok(data.sites.length >= 3);
  assert.equal(data.release.tag, 'v2026.12.96');
  assert.equal(data.release.apk.url, 'https://example.com/app.apk');
  assert.equal(data.release.sha256, 'abc123');
  assert.equal(data.release.dynamic, true);

  // 第二次走 KV 缓存，不再打 GitHub（防限流）。
  await handleRequest(req('/api/panel', { initData }), env, deps);
  assert.equal(githubCalls, 1);

  // 面板内要注册 ID。
  const reg = await (await handleRequest(
    req('/api/reg', { initData }), env, deps)).json();
  assert.equal(reg.ok, true);
  assert.match(reg.reg_id, /^[A-Z2-9]{10}$/);
});

test('命令菜单：/mydev /status /download /panel /help', async () => {
  const { env } = await makeEnv();
  const sent = [];
  const deps = { fetch: makeFetch({ sent }), now: () => 1_700_000_000 };
  const cmd = async (text) => {
    await handleRequest(hook({
      message: { text, from: { id: 42 }, chat: { id: 42, type: 'private' } },
    }), env, deps);
    return sent.at(-1).payload;
  };

  assert.match((await cmd('/mydev')).text, /还没绑定/);
  await env.TG_AUTH.put('tg:42', JSON.stringify(
    { device_id: 'device-1234567890abcdef', bound_at: 1_700_000_000 }));
  const mydev = await cmd('/mydev');
  assert.match(mydev.text, /已绑定 1 台/);
  assert.match(mydev.text, /abcdef/);

  assert.match((await cmd('/status')).text, /在频道内/);
  const dl = await cmd('/download');
  assert.match(dl.text, /v2026\.12\.96/);
  assert.match(dl.text, /example\.com\/app\.apk/);
  assert.match(dl.text, /SHA-256：abc123/);
  const panel = await cmd('/panel');
  assert.ok(panel.reply_markup.inline_keyboard.flat()
    .some((b) => b.web_app?.url.endsWith('/panel')));
  assert.match((await cmd('/help')).text, /使用说明/);
});
