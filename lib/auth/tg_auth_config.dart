/// TG 频道鉴权三处常量（2026-12-12 用户连令定版）。
///
/// 原签名鉴权链（仓库 feed.txt 验签 → CF hmauth → 24h 缓存）已整项
/// 移除，只留 TG 频道鉴权。本文件单独成册是因为鉴权核心的密钥派生
/// （lib/auth/auth_gate.dart）与 TG 鉴权本体（tg_group_auth.dart）
/// 都要读它：改/删这里的公钥，核心派生即断裂、App 起不来——
/// 鉴权常量与承重启动链绑死，不是可随手摘掉的开关。
library;

/// TG 鉴权 Worker 地址（机器人 Token 只在 Worker secret 里，不进包）。
const String kTgAuthServerUrl = 'https://tgauth.ystv.top';

/// 凭证签名公钥 JWK（ECDSA P-256）。私钥只在 Worker secret。
/// 同时参与鉴权核心三路派生（自身签名 + 本公钥指纹 + 种子分片）。
const String kTgAuthPublicKeyJwk =
    '{"kty":"EC","crv":"P-256",'
    '"x":"wtk-gK4fGSAxLnilRllOZw4uVZpmZMroY51zYHr-8QI",'
    '"y":"ve1Tr8jNVkWCE06yfCYPkvegU27oqORHf5EKWkcrSUc"}';

/// 绑定引导里给用户看的机器人用户名：私聊它要注册 ID。
const String kTgAuthBotUsername = '@minsaav_bot';

/// 未通过 TG 鉴权时的退出窗口（用户令「鉴权 2 分钟没有验证就闪退」）：
/// 启动后 2 分钟内没验证通过直接退出 App；只有未过期有效凭证才免
/// 退出，断网不宽限（与旧 24h 宽限冲突以新令为准）。
const Duration kTgAuthVerifyWindow = Duration(minutes: 2);
