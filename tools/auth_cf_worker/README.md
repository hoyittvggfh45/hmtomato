# 鉴权 CF 线路

App 拉取顺序：GitHub 仓库 `auth/feed.txt` → CF 线路
`https://hmauth.ystv.top/feed.txt` → 24h 缓存。CF 只救仓库拉不到的
用户；拉闸以仓库/CF 为准，解析/验签与其它源完全一致。

## 形态

Cloudflare Worker `hongmeng-auth`（自定义域 `hmauth.ystv.top`，域名已在
同一 CF 账号）。Worker 优先回源 GitHub 镜像（60 秒边缘缓存），回源
失败回落 `worker.js` 内嵌文本。

## 同步纪律

发鉴权帖/拉闸时两处同步：仓内 `auth/feed.txt`、
`worker.js` 内嵌文本（改后重新部署）。回源正常时内嵌文本只是兜底。

## 部署

```bash
CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... ./deploy.sh
```

未部署前 App 拉 CF 线路会失败并走缓存，行为不比现在差；部署后
`curl https://hmauth.ystv.top/feed.txt` 应返回鉴权帖原文。
