import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

/// TG 群/频道鉴权（2026-12-12 用户令「新增鉴权」）——叠加层。
///
/// 原鉴权链（仓库 feed.txt → CF hmauth → 24h 缓存，[AuthGate]）一行
/// 不动；本层只管内置源解锁：绑定 TG 号 ↔ 设备，启动时经 CF Worker
/// （tools/tg_auth_worker/，机器人 Token 只在 Worker secret 里）查
/// getChatMember，在群/频道才下发内置源解密密钥+签名凭证，退群锁死。
///
/// 生效条件：[kTgAuthServerUrl] 与 [kTgAuthPublicKeyJwk] 都填好
/// （Worker 部署后填入重新构建）。未填 = 休眠，不锁任何人——机器人/
/// Worker 还没建好时先把壳侧备齐，不能把现用户锁在门外。
const String kTgAuthServerUrl = '';
const String kTgAuthPublicKeyJwk = '';

/// 绑定引导里给用户看的机器人用户名（建好机器人后填，如 '@xxx_bot'）。
const String kTgAuthBotUsername = '';

/// 断网宽限：与原鉴权链 24h 缓存对齐。凭证本身 24h 过期，断网时
/// 凭未过期凭证+已下发密钥继续用；过期且联网查不到 → 锁内置源
/// （其余功能照常）。服务器明确回「不在群」立即锁，不吃宽限。
const Duration kTgAuthGrace = Duration(hours: 24);

enum TgAuthState {
  /// 未配置服务器（休眠，不锁）。
  dormant,

  /// 已解锁（在群，或断网宽限内）。
  unlocked,

  /// 未绑定 TG 号，内置源锁定。
  unbound,

  /// 已绑定但不在群/频道（或凭证过期且查不到），内置源锁定。
  locked,
}

class TgGroupAuth {
  TgGroupAuth._();
  static final TgGroupAuth instance = TgGroupAuth._();

  final ValueNotifier<TgAuthState> state = ValueNotifier(
    kTgAuthServerUrl.isEmpty ? TgAuthState.dormant : TgAuthState.unbound,
  );

  bool get configured =>
      kTgAuthServerUrl.isNotEmpty && kTgAuthPublicKeyJwk.isNotEmpty;

  /// 内置源是否锁定（休眠/解锁都不锁）。
  bool get builtinLocked =>
      state.value == TgAuthState.unbound || state.value == TgAuthState.locked;

  String? _tgId;
  String? get tgId => _tgId;
  Uint8List? _sourceKey;

  /// 服务器下发的内置源解密密钥（在群才有；断网宽限内读缓存）。
  Uint8List? get sourceKey => _sourceKey;

  static const _kDeviceId = 'tg_auth_device_id_v1';
  static const _kCredential = 'tg_auth_credential_v1';
  static const _kSourceKey = 'tg_auth_source_key_v1';
  static const _kTgId = 'tg_auth_tg_id_v1';

  Future<String> deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_kDeviceId);
    if (id == null || id.length < 16) {
      final rnd = Random.secure();
      id = List.generate(
        32,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[rnd.nextInt(36)],
      ).join();
      await prefs.setString(_kDeviceId, id);
    }
    return id;
  }

  Future<Map<String, dynamic>?> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final res = await http
          .post(
            Uri.parse('$kTgAuthServerUrl$path'),
            headers: const {'content-type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// 生成一次性绑定码（10 分钟有效）。
  Future<String?> startBind() async {
    if (!configured) return null;
    final res = await _post('/bind/start', {'device_id': await deviceId()});
    final code = res?['code'];
    return code is String && code.isNotEmpty ? code : null;
  }

  /// 轮询绑定结果；绑上后立刻查在群解锁。
  Future<bool> pollBind() async {
    if (!configured) return false;
    final res = await _post('/bind/poll', {'device_id': await deviceId()});
    if (res?['bound'] != true) return false;
    await checkNow();
    return state.value == TgAuthState.unlocked;
  }

  /// 启动时定状态：先读缓存凭证（验签+未过期 → 宽限解锁），再联网
  /// 复查；服务器明确说不在群立即锁，联网失败吃宽限。
  Future<TgAuthState> ensureStartupState() async {
    if (!configured) {
      state.value = TgAuthState.dormant;
      return state.value;
    }
    final prefs = await SharedPreferences.getInstance();
    _tgId = prefs.getString(_kTgId);
    final cachedOk = await _loadCachedCredential(prefs);
    if (cachedOk) state.value = TgAuthState.unlocked;
    await checkNow(networkFailureKeepsGrace: cachedOk);
    return state.value;
  }

  Future<bool> _loadCachedCredential(SharedPreferences prefs) async {
    final cred = prefs.getString(_kCredential);
    final keyB64 = prefs.getString(_kSourceKey);
    if (cred == null || keyB64 == null) return false;
    final payload = verifyCredential(cred, kTgAuthPublicKeyJwk);
    if (payload == null) return false;
    final exp = (payload['exp'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch ~/ 1000 > exp) return false;
    if (payload['device_id'] != await deviceId()) return false;
    try {
      _sourceKey = base64Decode(keyB64);
    } catch (_) {
      return false;
    }
    return _sourceKey!.length == 32;
  }

  /// 联网查在群。成功下发密钥+凭证落缓存；明确不在群/未绑定锁；
  /// 联网失败时 [networkFailureKeepsGrace] 为真保持宽限解锁。
  Future<TgAuthState> checkNow({bool networkFailureKeepsGrace = false}) async {
    if (!configured) return state.value;
    final res = await _post('/check', {'device_id': await deviceId()});
    if (res == null) {
      if (!networkFailureKeepsGrace &&
          state.value != TgAuthState.unlocked) {
        state.value = _tgId == null ? TgAuthState.unbound : TgAuthState.locked;
      }
      return state.value;
    }
    if (res['in_group'] == true) {
      final cred = res['credential'];
      final keyB64 = res['source_key'];
      // 凭证必须验签通过才认，防中间人伪造下发。
      final payload =
          cred is String ? verifyCredential(cred, kTgAuthPublicKeyJwk) : null;
      if (payload == null || keyB64 is! String) {
        state.value = TgAuthState.locked;
        return state.value;
      }
      _tgId = '${res['tg_id'] ?? payload['tg_id'] ?? ''}';
      _sourceKey = base64Decode(keyB64);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCredential, cred);
      await prefs.setString(_kSourceKey, keyB64);
      if (_tgId!.isNotEmpty) await prefs.setString(_kTgId, _tgId!);
      state.value = TgAuthState.unlocked;
    } else {
      _sourceKey = null;
      state.value =
          res['reason'] == 'unbound' ? TgAuthState.unbound : TgAuthState.locked;
    }
    return state.value;
  }

  /// 解绑本机（清缓存凭证与密钥；服务器侧绑定下次新绑顶掉）。
  Future<void> unbindLocal() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kCredential);
    await prefs.remove(_kSourceKey);
    await prefs.remove(_kTgId);
    _tgId = null;
    _sourceKey = null;
    state.value = configured ? TgAuthState.unbound : TgAuthState.dormant;
  }

  /// 验 Worker 签发的凭证（ECDSA P-256，`bodyB64url.sigB64url`，
  /// 签名是 raw r||s）。公钥 JWK 随包，私钥只在 Worker secret。
  @visibleForTesting
  static Map<String, dynamic>? verifyCredential(
    String credential,
    String publicKeyJwk,
  ) {
    try {
      final parts = credential.split('.');
      if (parts.length != 2) return null;
      final jwk = jsonDecode(publicKeyJwk) as Map<String, dynamic>;
      final x = _b64urlDecode(jwk['x'] as String);
      final y = _b64urlDecode(jwk['y'] as String);
      final params = pc.ECDomainParameters('prime256v1');
      final q = params.curve.createPoint(
        BigInt.parse(_hex(x), radix: 16),
        BigInt.parse(_hex(y), radix: 16),
      );
      final sig = _b64urlDecode(parts[1]);
      if (sig.length != 64) return null;
      final r = BigInt.parse(_hex(sig.sublist(0, 32)), radix: 16);
      final s = BigInt.parse(_hex(sig.sublist(32)), radix: 16);
      final verifier = pc.ECDSASigner(pc.SHA256Digest())
        ..init(false, pc.PublicKeyParameter(pc.ECPublicKey(q, params)));
      final ok = verifier.verifySignature(
        Uint8List.fromList(utf8.encode(parts[0])),
        pc.ECSignature(r, s),
      );
      if (!ok) return null;
      return jsonDecode(utf8.decode(_b64urlDecode(parts[0])))
          as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// 用下发密钥解内置源加密包：AES-256-GCM，格式 nonce(12)+密文+tag(16)。
  /// 打包脚本 tools/tg_auth_worker/encrypt_builtin.mjs 同格式。
  @visibleForTesting
  static Uint8List? decryptBuiltinBlob(Uint8List blob, Uint8List key) {
    if (key.length != 32 || blob.length < 12 + 16) return null;
    try {
      final cipher = pc.GCMBlockCipher(pc.AESEngine())
        ..init(
          false,
          pc.AEADParameters(
            pc.KeyParameter(key),
            128,
            blob.sublist(0, 12),
            Uint8List(0),
          ),
        );
      return cipher.process(blob.sublist(12));
    } catch (_) {
      return null;
    }
  }

  static Uint8List _b64urlDecode(String s) =>
      base64Url.decode(base64Url.normalize(s));

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// 凭证指纹（诊断用，不含密钥本体）。
  String? get credentialFingerprint {
    final key = _sourceKey;
    if (key == null) return null;
    return sha256.convert(key).toString().substring(0, 8);
  }
}
