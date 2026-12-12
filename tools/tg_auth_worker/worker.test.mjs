// Worker 逻辑单测：node --test worker.test.mjs（KV 与 Telegram API 全 mock）。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleRequest, isInChat } from './worker.js';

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
      BOT_TOKEN: 'test-token',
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

test('绑定全链：发码→机器人收码绑定→查在群发密钥+凭证验签', async () => {
  const { env, publicKey } = await makeEnv();
  const device = 'device-1234567890abcdef';
  const sent = [];
  const fetchMock = async (url, init) => {
    const payload = JSON.parse(init.body);
    sent.push({ url, payload });
    if (url.endsWith('/getChatMember')) {
      return { json: async () => ({ ok: true, result: { status: 'member' } }) };
    }
    return { json: async () => ({ ok: true, result: {} }) };
  };
  const deps = { fetch: fetchMock, now: () => 1_700_000_000 };

  const start = await (await handleRequest(req('/bind/start', { device_id: device }), env, deps)).json();
  assert.match(start.code, /^[A-Z2-9]{8}$/);

  const pollBefore = await (await handleRequest(req('/bind/poll', { device_id: device }), env, deps)).json();
  assert.equal(pollBefore.bound, false);

  // 伪造 webhook（无密钥头）被拒。
  const forged = await handleRequest(req('/bot', {
    message: { text: start.code, from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }), env, deps);
  assert.equal(forged.status, 403);

  const hook = await handleRequest(req('/bot', {
    message: { text: start.code, from: { id: 42 }, chat: { id: 42, type: 'private' } },
  }, { 'x-telegram-bot-api-secret-token': 'hook-secret' }), env, deps);
  assert.equal(hook.status, 200);

  const pollAfter = await (await handleRequest(req('/bind/poll', { device_id: device }), env, deps)).json();
  assert.deepEqual(pollAfter, { bound: true, tg_id: 42 });

  // 码一次性：重放同一码不再绑定新设备。
  await handleRequest(req('/bot', {
    message: { text: start.code, from: { id: 99 }, chat: { id: 99, type: 'private' } },
  }, { 'x-telegram-bot-api-secret-token': 'hook-secret' }), env, deps);
  assert.equal(await env.TG_AUTH.get('tg:99'), null);

  const check = await (await handleRequest(req('/check', { device_id: device }), env, deps)).json();
  assert.equal(check.in_group, true);
  assert.equal(check.source_key, env.SOURCE_KEY);
  const [bodyB64, sigB64] = check.credential.split('.');
  const payload = JSON.parse(Buffer.from(bodyB64, 'base64url').toString());
  assert.equal(payload.tg_id, 42);
  assert.equal(payload.device_id, device);
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' }, publicKey,
    Buffer.from(sigB64, 'base64url'),
    new TextEncoder().encode(bodyB64));
  assert.equal(ok, true);
});

test('退群不发密钥；未绑定不发密钥', async () => {
  const { env } = await makeEnv();
  const device = 'device-1234567890abcdef';
  await env.TG_AUTH.put(`device:${device}`, JSON.stringify({ tg_id: 42 }));
  const leftFetch = async () => ({
    json: async () => ({ ok: true, result: { status: 'left' } }),
  });
  const check = await (await handleRequest(
    req('/check', { device_id: device }), env, { fetch: leftFetch })).json();
  assert.equal(check.in_group, false);
  assert.equal(check.source_key, undefined);

  const unbound = await (await handleRequest(
    req('/check', { device_id: 'device-0000000000000000' }), env,
    { fetch: leftFetch })).json();
  assert.equal(unbound.reason, 'unbound');
});

test('一号一设备：新绑顶旧绑', async () => {
  const { env } = await makeEnv();
  const fetchMock = async () => ({ json: async () => ({ ok: true, result: {} }) });
  const deps = { fetch: fetchMock, now: () => 1_700_000_000 };
  const bind = async (device) => {
    const { code } = await (await handleRequest(
      req('/bind/start', { device_id: device }), env, deps)).json();
    await handleRequest(req('/bot', {
      message: { text: code, from: { id: 42 }, chat: { id: 42, type: 'private' } },
    }, { 'x-telegram-bot-api-secret-token': 'hook-secret' }), env, deps);
  };
  await bind('device-aaaaaaaaaaaaaaaa');
  await bind('device-bbbbbbbbbbbbbbbb');
  assert.equal(await env.TG_AUTH.get('device:device-aaaaaaaaaaaaaaaa'), null);
  assert.notEqual(await env.TG_AUTH.get('device:device-bbbbbbbbbbbbbbbb'), null);
});
