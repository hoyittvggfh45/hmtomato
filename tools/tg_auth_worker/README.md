# TG 频道鉴权 Worker

唯一鉴权（2026-12-12 用户连令定版）：原签名鉴权链（仓库
`auth/feed.txt` 验签 → CF `hmauth.ystv.top` → 24h 缓存）已整项
移除。用户私聊机器人 @minsaav_bot 要一次性注册 ID（在皇帝频道
-1004456248152 内才发），回软件填 ID 绑定；未验证软件 2 分钟
退出，退频道锁死。

已部署：`https://tgauth.ystv.top`，机器人已是频道管理员，
`getChatMember` 真验通。**CF 账户 Workers 免费额度满时接口回
429/1027**，额度重置或升级付费后恢复，代码照常部署。

## 机器人面板（按钮面板 + Mini App 并存）

- **按钮面板**：`/start` 欢迎语 + 内联按钮（要注册 ID / 查绑定
  状态 / 打开鸿蒙视界面板 / 使用说明 / 进频道），callback_query
  走 webhook。私聊任意消息也直接发注册 ID（查在频道后）。
- **Mini App 面板**：Worker 托管 `GET /panel`（鸿蒙视界面板），
  三页签——我的绑定（TG ID/频道关注/在群状态/鉴权状态/注册 ID/
  绑定说明）、站点大厅（分区清单/接口状态/线路测速）、软件下载
  （最新版动态读 GitHub Release，版本号与 SHA-256 同显）。
  `initData` 在 Worker 侧 HMAC 验签防伪，BOT_TOKEN 只在 secret。
- **软件下载动态口径**：Worker 调 GitHub API 读
  `hoyittvggfh45/wanyuan-tongguan` 最新 Release（KV 缓存 10 分钟
  防限流），不写死版本。以后每版照常发 Release（APK + .sha256），
  面板自动变最新，用户在面板找下载；发布流程不用改面板。

## 部署侧要执行（主批）

改版部署后补两条 Bot API 设置（Token 只在部署侧，不进仓）：

```bash
# 1. 命令菜单 setMyCommands
curl "https://api.telegram.org/bot<TOKEN>/setMyCommands" \
  -H 'content-type: application/json' \
  -d '{"commands":[
    {"command":"start","description":"主菜单·要注册ID"},
    {"command":"panel","description":"打开面板"},
    {"command":"mydev","description":"我的设备"},
    {"command":"status","description":"鉴权状态"},
    {"command":"download","description":"软件下载"},
    {"command":"help","description":"使用帮助"}]}'

# 2. 菜单按钮打开 Mini App 面板 setChatMenuButton
curl "https://api.telegram.org/bot<TOKEN>/setChatMenuButton" \
  -H 'content-type: application/json' \
  -d '{"menu_button":{"type":"web_app","text":"鸿蒙视界面板",
       "web_app":{"url":"https://tgauth.ystv.top/panel"}}}'

# webhook 若未设（已设则跳过）：secret_token 与 WEBHOOK_SECRET 一致
curl "https://api.telegram.org/bot<TOKEN>/setWebhook" \
  -d url=https://tgauth.ystv.top/bot \
  -d secret_token=<WEBHOOK_SECRET>
```

部署：`cd tools/tg_auth_worker && wrangler deploy`（KV id 已填
wrangler.toml；secrets 已在部署侧，改版不用重设）。

## 接口

| 接口 | 说明 |
|---|---|
| `POST /bind/claim` `{device_id, reg_id}` | 校验注册 ID → 绑 device↔tg → 回凭证+密钥 |
| `POST /check` `{device_id}` | 查在频道续期凭证+密钥 |
| `POST /bot` | Telegram webhook（消息 + callback_query） |
| `GET /panel` | Mini App 面板页 |
| `POST /api/panel` `{initData}` | 面板数据（验签后） |
| `POST /api/reg` `{initData}` | 面板内要注册 ID |
| `GET /api/ping` | 线路测速探针 |

旧 `/bind/start` 发码 + `/bind/poll` 轮询已下线。

## 安全口径

- 注册 ID 10 位、一次性、10 分钟过期、每人同时只留一个；
  不在频道不发 ID，claim 时不在频道不消费 ID。
- 一号一设备：新绑顶旧绑，防账号共享。
- 凭证 ECDSA P-256 签名、24h 过期、绑 device_id、带密钥指纹
  `key_fp` 与下发密钥对账；无有效凭证软件 2 分钟退出，断网不宽限。
- initData HMAC 验签 + auth_date 24h 新鲜度；webhook secret 头校验。
- Token/密钥/私钥只在 Worker secret，不进仓不进包；公钥进 App
  （`lib/auth/tg_auth_config.dart`，同时参与核心三路派生）。

## 内置源真加密（.bin）本批未切

当前随包内置源仍是明文资产，壳侧是装载门 + 2 分钟退出硬门。
接口 429 期间切 .bin 会让额度恢复前全员锁死（连已绑定用户也
拿不到密钥解清单），故本批不切；额度恢复、真机验通 claim 全链
后再切：用 `encrypt_builtin.mjs` 把内置源清单加密成 `.bin` 随包，
明文资产下线，壳侧 `TgGroupAuth.decryptBuiltinBlob` 已备齐。
