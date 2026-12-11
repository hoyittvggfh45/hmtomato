# TMDB 匹配 Worker（鸿蒙视界免 key 化）

形态照 Yingxia 的服务端 tmdb-match：TMDB key 只存在服务端 secret 里，
App 不带 key、用户不用在设置里填。自研实现，只借行为形态。

## 接口

| 路由 | 说明 |
|---|---|
| `GET /healthz` | 健康检查，只回 key 是否已配置，不回 key 本身 |
| `GET /tmdb/search/multi?query=&language=zh-CN` | 搜索匹配（强制 `include_adult=false`） |
| `GET /tmdb/movie/{id}` / `GET /tmdb/tv/{id}` | 详情评分/阵容（`append_to_response` 只放行 credits,images） |
| `GET /tmdb/tv/{id}/season/{n}` | 季集列表与 stills |
| `GET /tmdb/configuration` | TMDB 配置（连通性测试） |

与 App `lib/tmdb/tmdb_config.dart` 的 Worker 形态 URI 一一对齐；
响应原样透传 TMDB JSON，App 解析层不用改。

## 安全口径

- key 只从 secret `TMDB_API_KEY` 读，代码/仓库里没有任何真实 key；
  未配置返回 503。
- 客户端传来的 `api_key` 参数一律剥掉。
- 只放行上表路由与 GET；每 IP 60 次/分钟内存限流（尽力而为）；
  Cache API 缓存上游 200 响应 24 小时，缓存键不含 key。
- 成人内容不匹配：搜索强制 `include_adult=false`，与壳侧口径一致
  （壳侧成人/番号标题根本不发起查询）。

## 部署（等用户给 key 并确认 Cloudflare 账号后执行，本批未部署）

```bash
cd tools/tmdb_match_worker
npx wrangler login
npx wrangler deploy
npx wrangler secret put TMDB_API_KEY   # 粘贴 TMDB API Key，只进 secret
curl https://hmfq-tmdb-match.<账号子域>.workers.dev/healthz
```

部署后把 Worker 地址填进 App 的 `TmdbConfig.defaultWorkerBase`
（或设置项 `moyi_tmdb_worker_base`）发版，用户即免填 key；
用户自填 key 直连仍作兜底，两者都没有时现降级不变
（TVMaze/Bangumi + 第一帧剧照）。

## 本地测试

```bash
node --test test/worker.test.mjs
```
