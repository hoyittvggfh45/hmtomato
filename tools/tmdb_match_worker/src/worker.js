// 鸿蒙视界 TMDB 匹配 Worker（免 key 化，2026-12-08）
//
// 形态照 Yingxia 的服务端 tmdb-match：TMDB key 只存在服务端 secret 里，
// App 不带 key、用户不用填。本文件为自研实现，只借行为形态不搬代码。
//
// 路由（与 App lib/tmdb/tmdb_config.dart 的 Worker 形态 URI 一一对齐）：
//   GET /healthz
//   GET /tmdb/search/multi?query=<标题>&language=zh-CN&page=1
//   GET /tmdb/movie/{id}?language=zh-CN&append_to_response=credits,images
//   GET /tmdb/tv/{id}?language=zh-CN&append_to_response=credits,images
//   GET /tmdb/tv/{id}/season/{n}?language=zh-CN
//   GET /tmdb/configuration?language=zh-CN
//
// 安全口径：
// - key 只从 env.TMDB_API_KEY（wrangler secret）读，代码里没有任何真实 key；
//   未配置时返回 503，不回显任何配置细节。
// - 客户端传来的 api_key 参数一律剥掉，防借道刷别人的 key。
// - 搜索强制 include_adult=false，与壳侧成人内容不匹配口径一致。
// - append_to_response 只放行 credits/images，其余丢弃，防当通用代理用。
// - 只放行上面列出的路由与 GET，其余 404/405。
// - 每 IP 内存限流（尽力而为，单 isolate 内计数）+ Cache API 缓存上游响应。

const TMDB_API_BASE = 'https://api.themoviedb.org';
const CACHE_TTL_SECONDS = 24 * 60 * 60;
const RATE_LIMIT_PER_MINUTE = 60;
const ALLOWED_APPEND = new Set(['credits', 'images']);

const rateBuckets = new Map();

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'access-control-allow-origin': '*',
      ...extraHeaders,
    },
  });
}

function rateLimited(ip, nowMs) {
  const windowStart = Math.floor(nowMs / 60000);
  const key = `${ip}|${windowStart}`;
  const count = (rateBuckets.get(key) || 0) + 1;
  rateBuckets.set(key, count);
  if (rateBuckets.size > 10000) {
    for (const k of rateBuckets.keys()) {
      if (!k.endsWith(`|${windowStart}`)) rateBuckets.delete(k);
    }
  }
  return count > RATE_LIMIT_PER_MINUTE;
}

/// 路由解析：命中返回上游 TMDB 路径与透传参数白名单，否则 null。
export function matchRoute(pathname) {
  if (pathname === '/tmdb/search/multi') {
    return { upstreamPath: '/3/search/multi', kind: 'search' };
  }
  if (pathname === '/tmdb/configuration') {
    return { upstreamPath: '/3/configuration', kind: 'configuration' };
  }
  let m = pathname.match(/^\/tmdb\/(movie|tv)\/(\d+)$/);
  if (m) {
    return { upstreamPath: `/3/${m[1]}/${m[2]}`, kind: 'detail' };
  }
  m = pathname.match(/^\/tmdb\/tv\/(\d+)\/season\/(\d+)$/);
  if (m) {
    return { upstreamPath: `/3/tv/${m[1]}/season/${m[2]}`, kind: 'season' };
  }
  return null;
}

function buildUpstreamUrl(route, searchParams, apiKey) {
  const url = new URL(TMDB_API_BASE + route.upstreamPath);
  const language = searchParams.get('language') || 'zh-CN';
  url.searchParams.set('language', /^[a-z]{2}(-[A-Z]{2})?$/.test(language) ? language : 'zh-CN');
  if (route.kind === 'search') {
    url.searchParams.set('query', searchParams.get('query') || '');
    url.searchParams.set('page', '1');
    url.searchParams.set('include_adult', 'false');
  }
  if (route.kind === 'detail') {
    const append = (searchParams.get('append_to_response') || '')
      .split(',')
      .map((s) => s.trim())
      .filter((s) => ALLOWED_APPEND.has(s));
    if (append.length > 0) {
      url.searchParams.set('append_to_response', append.join(','));
    }
  }
  url.searchParams.set('api_key', apiKey);
  return url;
}

export async function handleRequest(request, env, deps = {}) {
  const fetchImpl = deps.fetchImpl || fetch;
  const cache = deps.cache !== undefined ? deps.cache : globalThis.caches?.default;
  const nowMs = deps.nowMs !== undefined ? deps.nowMs : Date.now();

  const url = new URL(request.url);
  if (url.pathname === '/healthz') {
    return jsonResponse({ ok: true, keyConfigured: Boolean(env?.TMDB_API_KEY) });
  }
  const route = matchRoute(url.pathname);
  if (!route) return jsonResponse({ error: 'not_found' }, 404);
  if (request.method !== 'GET') {
    return jsonResponse({ error: 'method_not_allowed' }, 405);
  }
  const apiKey = (env?.TMDB_API_KEY || '').trim();
  if (!apiKey) return jsonResponse({ error: 'tmdb_key_not_configured' }, 503);

  const ip = request.headers.get('cf-connecting-ip') || 'unknown';
  if (rateLimited(ip, nowMs)) {
    return jsonResponse({ error: 'rate_limited' }, 429, { 'retry-after': '60' });
  }

  const upstreamUrl = buildUpstreamUrl(route, url.searchParams, apiKey);
  // 缓存键不含 key：同一查询跨 key 轮换仍命中。
  const cacheKeyUrl = new URL(upstreamUrl);
  cacheKeyUrl.searchParams.delete('api_key');
  const cacheKey = new Request(cacheKeyUrl.toString(), { method: 'GET' });

  if (cache) {
    const hit = await cache.match(cacheKey);
    if (hit) return hit;
  }

  let upstream;
  try {
    upstream = await fetchImpl(upstreamUrl.toString(), {
      headers: { accept: 'application/json' },
    });
  } catch (_) {
    return jsonResponse({ error: 'upstream_unreachable' }, 502);
  }
  const body = await upstream.text();
  const response = new Response(body, {
    status: upstream.status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'access-control-allow-origin': '*',
      'cache-control':
        upstream.status === 200 ? `public, max-age=${CACHE_TTL_SECONDS}` : 'no-store',
    },
  });
  if (cache && upstream.status === 200 && deps.ctx?.waitUntil) {
    deps.ctx.waitUntil(cache.put(cacheKey, response.clone()));
  } else if (cache && upstream.status === 200) {
    await cache.put(cacheKey, response.clone());
  }
  return response;
}

export default {
  async fetch(request, env, ctx) {
    return handleRequest(request, env, { ctx });
  },
};
