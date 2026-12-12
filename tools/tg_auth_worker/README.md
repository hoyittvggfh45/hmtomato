# TG 群/频道鉴权 Worker

叠加层：原鉴权（仓库 `auth/feed.txt` → CF `hmauth.ystv.top` → 24h 缓存）
不动；本 Worker 只管内置源解锁——绑定 TG 号 ↔ 设备、查在群/频道、
在群才下发内置源解密密钥，退群锁死。

## 用户要做的事（一次性）

1. **建机器人**：私聊 @BotFather → `/newbot`，拿到 Token（只进 Worker
   secret，绝不发进仓/包/聊天记录以外的地方）。
2. **机器人拉进皇帝频道**（-1004456248152）：频道管理员把机器人加为
   管理员（频道里查成员需要管理员权限；群里普通成员即可）。
   `getChatMember` 对频道同样适用，订阅者 status=`member`。
3. **给 CF token 部署**：需要带 Workers Scripts edit + KV edit 权限的
   Cloudflare API token（现无此 token，部署卡在这里）。
4. 部署命令（在有 token 的机器上）：
   ```
   cd tools/tg_auth_worker
   wrangler kv namespace create TG_AUTH   # id 填回 wrangler.toml
   wrangler secret put BOT_TOKEN
   wrangler secret put SOURCE_KEY         # openssl rand -base64 32
   wrangler secret put SIGNING_KEY_JWK    # 见下生成
   wrangler secret put WEBHOOK_SECRET     # 自拟长随机串
   wrangler deploy
   curl "https://api.telegram.org/bot<TOKEN>/setWebhook" \
     -d url=https://hongmeng-tg-auth.<子域>.workers.dev/bot \
     -d secret_token=<WEBHOOK_SECRET>
   ```
   签名密钥对生成（私钥进 secret，公钥 JWK 填 App）：
   ```
   node -e "crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']).then(async p=>{console.log('私钥JWK',JSON.stringify(await crypto.subtle.exportKey('jwk',p.privateKey)));console.log('公钥JWK',JSON.stringify(await crypto.subtle.exportKey('jwk',p.publicKey)))})"
   ```
5. **填 App 三处常量后重新构建**：`lib/auth/tg_group_auth.dart` 的
   `kTgAuthServerUrl`（Worker 地址）、`kTgAuthPublicKeyJwk`（公钥 JWK）、
   `kTgAuthBotUsername`（机器人用户名）。未填时壳侧休眠、不锁任何人。

## 内置源真加密（真锁）

当前随包内置源仍是明文资产，壳侧是装载门（未解锁不装载内置模块）。
要真锁：用 `encrypt_builtin.mjs` 把内置源清单加密成 `.bin` 随包，
明文资产下线，壳侧 `TgGroupAuth.decryptBuiltinBlob` 用服务器下发的
密钥解密——没密钥连清单都读不出来。切换时机须在 Worker 部署、机器人
进频道之后，否则现用户全被锁。

## 安全口径

- 绑定码 8 位、一次性、10 分钟过期；webhook 带 secret 头校验。
- 一号一设备：新绑顶旧绑，防账号共享给多人解锁。
- 凭证 ECDSA P-256 签名、24h 过期、绑 device_id；断网宽限与原
  鉴权链 24h 对齐，服务器明确回不在群立即锁。
- Token/密钥/私钥只在 Worker secret，不进仓不进包。
