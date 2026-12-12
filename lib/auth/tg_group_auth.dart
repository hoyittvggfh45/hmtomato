import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/shell_only.dart';
import 'auth_gate.dart';
import 'tg_auth_config.dart';

export 'tg_auth_config.dart';

/// TG 频道鉴权（2026-12-12 用户连令定版）——唯一鉴权。
///
/// 原签名鉴权链（仓库 feed.txt 验签 → CF hmauth → 24h 缓存）已整项
/// 移除。流程：用户私聊机器人 [kTgAuthBotUsername] 要一次性注册 ID
/// （机器人在频道内才发），回软件绑定页填 ID，Worker 校验后绑
/// device ↔ tg 并下发签名凭证 + 内置源密钥。
///
/// 硬门（用户令「鉴权 2 分钟没有验证就闪退」）：未通过验证时启动后
/// [kTgAuthVerifyWindow] 内没验证通过直接退出 App，绑定页倒计时
/// 明示，验证通过取消计时。无有效凭证一律退出——断网不宽限，
/// 只有未过期且验签通过的凭证才免退出（凭证 24h 过期，过期须
/// 联网复查在频道续期）。
///
/// 运行时多点触发（用户令「运行时触发，反编译都不能修改删除鉴权」）：
/// 启动 / 进内置源装载 / 播放 / 定时随机复查都走 [guardRuntime]，
/// 每次重新验凭证签名+过期+设备+密钥指纹，并与承重启动链绑死：
/// 内置源装载要求 [runtimeKey] 非空，它由服务器下发密钥 + 鉴权
/// 核心 boot seed + TG 公钥指纹三路派生；删改鉴权常量核心先解
/// 不开（见 AuthGate.deriveKeys），伪造/删凭证则装载门与倒计时
/// 立即生效。边界见报告：客户端校验挡不住有完整逆向能力的改包者
/// 逐点摘除，真正的硬锁是内置源 .bin 加密（本批未切，理由见报告）。
enum TgAuthState {
  /// 未启用（空壳版 / 非 Android，不锁不退出）。
  dormant,

  /// 已解锁（凭证有效，或刚联网确认在频道）。
  unlocked,

  /// 未绑定 TG 号。
  unbound,

  /// 已绑定但不在频道 / 凭证过期且复查不过。
  locked,
}

class TgGroupAuth {
  TgGroupAuth._();
  static final TgGroupAuth instance = TgGroupAuth._();

  final ValueNotifier<TgAuthState> state = ValueNotifier(TgAuthState.dormant);

  /// 退出倒计时剩余秒数；null = 没在计时（已验证或未启用）。
  final ValueNotifier<int?> remainingSeconds = ValueNotifier(null);

  /// 只对内置版 Android 生效：空壳版不鉴权，桌面/测试无包签名概念。
  bool get enforced =>
      _debugEnforcedOverride ?? (!kShellOnly && Platform.isAndroid);
  bool? _debugEnforcedOverride;

  bool get configured =>
      kTgAuthServerUrl.isNotEmpty && kTgAuthPublicKeyJwk.isNotEmpty;

  /// 内置源是否锁定（休眠/解锁都不锁）。
  bool get builtinLocked =>
      enforced &&
      (state.value == TgAuthState.unbound || state.value == TgAuthState.locked);

  String? _tgId;
  String? get tgId => _tgId;
  Uint8List? _sourceKey;

  /// 服务器下发的内置源解密密钥（在频道才有）。
  Uint8List? get sourceKey => _sourceKey;

  String? _deviceId;
  String? _credentialRaw;

  static const _kDeviceId = 'tg_auth_device_id_v1';
  static const _kCredential = 'tg_auth_credential_v1';
  static const _kSourceKey = 'tg_auth_source_key_v1';
  static const _kTgId = 'tg_auth_tg_id_v1';

  // 倒计时与运行时复查
  void Function()? _onExpire;
  Duration _window = kTgAuthVerifyWindow;
  Timer? _tickTimer;
  DateTime? _deadline;
  Timer? _watchdogTimer;
  DateTime? _nextOnlineRecheck;
  final Random _rnd = Random.secure();

  /// 解锁后回调（主批接内置源重装载）；每次进入 unlocked 触发。
  void Function()? onUnlocked;

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(
    String path,
    Map<String, dynamic> body,
  )?
  debugPostOverride;

  @visibleForTesting
  set debugEnforcedOverride(bool? v) => _debugEnforcedOverride = v;

  /// 单测用测试密钥对签凭证时覆盖公钥；真机恒 null 走随包公钥。
  @visibleForTesting
  String? debugPublicKeyJwkOverride;

  @visibleForTesting
  void resetForTest() {
    _tickTimer?.cancel();
    _watchdogTimer?.cancel();
    _tickTimer = null;
    _watchdogTimer = null;
    _onExpire = null;
    _deadline = null;
    remainingSeconds.value = null;
    state.value = TgAuthState.dormant;
    _tgId = null;
    _sourceKey = null;
    _credentialRaw = null;
    _nextOnlineRecheck = null;
    debugPostOverride = null;
    debugPublicKeyJwkOverride = null;
    _debugEnforcedOverride = null;
    onUnlocked = null;
  }

  void _setState(TgAuthState next) {
    final prev = state.value;
    state.value = next;
    if (next == TgAuthState.unlocked) {
      _cancelCountdown();
      if (prev != TgAuthState.unlocked) onUnlocked?.call();
    } else if (enforced && _onExpire != null) {
      _startCountdown();
    }
  }

  /// 武装 2 分钟退出计时 + 定时随机复查。启动时由 main 调用一次；
  /// 之后每次掉到未验证状态自动重新计时，验证通过自动取消。
  void armExitDeadline({
    required void Function() onExpire,
    Duration window = kTgAuthVerifyWindow,
  }) {
    if (!enforced) return;
    _onExpire = onExpire;
    _window = window;
    if (state.value != TgAuthState.unlocked) _startCountdown();
    _scheduleWatchdog();
  }

  void _startCountdown() {
    if (_tickTimer != null) return; // 已在计时，不重置（防刷续命）
    _deadline = DateTime.now().add(_window);
    remainingSeconds.value = _window.inSeconds;
    _tickTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final left = _deadline!.difference(DateTime.now());
      if (left <= Duration.zero) {
        _cancelCountdown();
        _onExpire?.call();
        return;
      }
      remainingSeconds.value = (left.inMilliseconds / 1000).ceil();
    });
  }

  void _cancelCountdown() {
    _tickTimer?.cancel();
    _tickTimer = null;
    _deadline = null;
    remainingSeconds.value = null;
  }

  /// 定时复查随机点：5~15 分钟随机一轮，防定点摘除/定点伪造。
  void _scheduleWatchdog() {
    _watchdogTimer?.cancel();
    final delay = Duration(minutes: 5 + _rnd.nextInt(11));
    _watchdogTimer = Timer(delay, () {
      unawaited(guardRuntime('periodic'));
      _scheduleWatchdog();
    });
  }

  Future<String> deviceId() async {
    if (_deviceId != null) return _deviceId!;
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
    _deviceId = id;
    return id;
  }

  Future<Map<String, dynamic>?> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final override = debugPostOverride;
    if (override != null) return override(path, body);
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

  /// 填注册 ID 完成绑定：Worker 校验一次性 ID → 绑 device↔tg →
  /// 查在频道 → 回凭证+密钥。返回给用户看的结果文案。
  Future<({bool ok, String message})> claimRegId(String regId) async {
    final id = regId.trim().toUpperCase();
    if (id.isEmpty) return (ok: false, message: '先填注册 ID');
    final res = await _post('/bind/claim', {
      'device_id': await deviceId(),
      'reg_id': id,
    });
    if (res == null) {
      return (ok: false, message: '连不上鉴权服务器，检查网络后重试');
    }
    if (res['in_group'] == true) {
      final ok = await _applyUnlock(res);
      return ok
          ? (ok: true, message: '验证通过，内置源已解锁')
          : (ok: false, message: '凭证校验失败，重新要一个注册 ID 再试');
    }
    return switch (res['reason']) {
      'invalid_reg' => (ok: false, message: '注册 ID 无效，私聊机器人重新要一个'),
      'expired_reg' => (ok: false, message: '注册 ID 已过期，私聊机器人重新要一个'),
      'not_member' => (ok: false, message: '不在频道内，先关注频道再重新要注册 ID'),
      'lookup_failed' => (ok: false, message: '服务器查不到频道状态，稍后重试'),
      _ => (ok: false, message: '验证失败，重新要一个注册 ID 再试'),
    };
  }

  /// 启动时定状态：缓存凭证有效（验签+未过期+设备+密钥指纹）→
  /// 解锁免退出，后台联网复查；无有效凭证 → 未绑定/锁定，倒计时
  /// 已由 main 武装，联网查一次（已绑定设备可直接续期解锁）。
  Future<TgAuthState> ensureStartupState() async {
    if (!enforced) {
      state.value = TgAuthState.dormant;
      return state.value;
    }
    final prefs = await SharedPreferences.getInstance();
    _tgId = prefs.getString(_kTgId);
    final cachedOk = await _loadCachedCredential(prefs);
    if (cachedOk) {
      _setState(TgAuthState.unlocked);
      unawaited(checkNow());
    } else {
      _setState(_tgId == null ? TgAuthState.unbound : TgAuthState.locked);
      await checkNow();
    }
    return state.value;
  }

  Future<bool> _loadCachedCredential(SharedPreferences prefs) async {
    final cred = prefs.getString(_kCredential);
    final keyB64 = prefs.getString(_kSourceKey);
    if (cred == null || keyB64 == null) return false;
    Uint8List key;
    try {
      key = base64Decode(keyB64);
    } catch (_) {
      return false;
    }
    if (key.length != 32) return false;
    final payload = _validateCredential(cred, key, await deviceId());
    if (payload == null) return false;
    _credentialRaw = cred;
    _sourceKey = key;
    _tgId = '${payload['tg_id'] ?? _tgId ?? ''}';
    return true;
  }

  /// 凭证全校验：签名 + 未过期 + 绑本设备 + 密钥指纹对得上。
  /// 任一不过 = 无有效凭证（2 分钟退出门按此判定）。
  Map<String, dynamic>? _validateCredential(
    String credential,
    Uint8List sourceKey,
    String deviceId,
  ) {
    final payload = verifyCredential(
      credential,
      debugPublicKeyJwkOverride ?? kTgAuthPublicKeyJwk,
    );
    if (payload == null) return null;
    final exp = (payload['exp'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch ~/ 1000 > exp) return null;
    if (payload['device_id'] != deviceId) return null;
    if (payload['key_fp'] != keyFingerprint(sourceKey)) return null;
    return payload;
  }

  /// 内置源密钥指纹：Worker 签进凭证，壳侧对账，防单独伪造一侧。
  @visibleForTesting
  static String keyFingerprint(Uint8List sourceKey) =>
      sha256.convert(sourceKey).toString().substring(0, 16);

  /// 联网查在频道。成功下发新凭证+密钥落缓存并解锁（取消倒计时）；
  /// 服务器明确说不在频道/未绑定立即锁并清缓存；联网失败时只有
  /// 缓存凭证仍有效才保持解锁，否则保持未验证（倒计时继续）。
  Future<TgAuthState> checkNow() async {
    if (!enforced) return state.value;
    final res = await _post('/check', {'device_id': await deviceId()});
    if (res == null) {
      if (state.value == TgAuthState.unlocked && !_credentialStillValid()) {
        _setState(_tgId == null ? TgAuthState.unbound : TgAuthState.locked);
      }
      return state.value;
    }
    if (res['in_group'] == true) {
      if (!await _applyUnlock(res)) {
        _setState(TgAuthState.locked);
      }
    } else {
      await _clearCachedUnlock();
      _setState(
        res['reason'] == 'unbound' ? TgAuthState.unbound : TgAuthState.locked,
      );
    }
    return state.value;
  }

  Future<bool> _applyUnlock(Map<String, dynamic> res) async {
    final cred = res['credential'];
    final keyB64 = res['source_key'];
    if (cred is! String || keyB64 is! String) return false;
    Uint8List key;
    try {
      key = base64Decode(keyB64);
    } catch (_) {
      return false;
    }
    if (key.length != 32) return false;
    final payload = _validateCredential(cred, key, await deviceId());
    if (payload == null) return false;
    _tgId = '${res['tg_id'] ?? payload['tg_id'] ?? ''}';
    _sourceKey = key;
    _credentialRaw = cred;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCredential, cred);
    await prefs.setString(_kSourceKey, keyB64);
    if (_tgId!.isNotEmpty) await prefs.setString(_kTgId, _tgId!);
    _nextOnlineRecheck = DateTime.now().add(
      Duration(minutes: 20 + _rnd.nextInt(31)),
    );
    _setState(TgAuthState.unlocked);
    return true;
  }

  Future<void> _clearCachedUnlock() async {
    _sourceKey = null;
    _credentialRaw = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kCredential);
    await prefs.remove(_kSourceKey);
  }

  bool _credentialStillValid() {
    final cred = _credentialRaw;
    final key = _sourceKey;
    final dev = _deviceId;
    if (cred == null || key == null || dev == null) return false;
    return _validateCredential(cred, key, dev) != null;
  }

  /// 运行时触发点（启动/内置源装载/播放/定时随机复查共用）：
  /// 每次重新验凭证全套；有效则按随机节流后台联网复查在频道；
  /// 无效立即锁 + 倒计时（已武装时）+ 联网尝试恢复。
  /// 返回当前是否解锁。休眠（空壳/桌面）恒 true。
  Future<bool> guardRuntime(String point) async {
    if (!enforced) return true;
    if (state.value == TgAuthState.dormant) {
      await ensureStartupState();
    }
    if (_credentialStillValid()) {
      if (state.value != TgAuthState.unlocked) {
        _setState(TgAuthState.unlocked);
      }
      final next = _nextOnlineRecheck;
      if (next == null || DateTime.now().isAfter(next)) {
        _nextOnlineRecheck = DateTime.now().add(
          Duration(minutes: 20 + _rnd.nextInt(31)),
        );
        unawaited(checkNow());
      }
      return true;
    }
    if (state.value == TgAuthState.unlocked) {
      _setState(_tgId == null ? TgAuthState.unbound : TgAuthState.locked);
    } else if (_onExpire != null) {
      _startCountdown();
    }
    unawaited(checkNow());
    return false;
  }

  /// 内置源运行时密钥：服务器下发密钥 + 核心 boot seed + TG 公钥
  /// 指纹三路派生。任一路缺失（没下发密钥 / 核心没解锁 / 鉴权
  /// 常量被改）→ null，内置源装载门拒绝装载。
  Uint8List? runtimeKey() {
    final key = _sourceKey;
    final boot = AuthGate.instance.boot;
    if (key == null || boot == null) return null;
    if (!_credentialStillValid()) return null;
    return Uint8List.fromList(
      sha256.convert([
        ...key,
        ...utf8.encode('|${boot.seed}|${AuthGate.tgPublicKeyFingerprint()}'),
      ]).bytes,
    );
  }

  /// 解绑本机（清缓存凭证与密钥；服务器侧绑定下次新绑顶掉）。
  /// 解绑后回到未验证，2 分钟倒计时重新武装。
  Future<void> unbindLocal() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kTgId);
    _tgId = null;
    await _clearCachedUnlock();
    _setState(enforced ? TgAuthState.unbound : TgAuthState.dormant);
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
  /// 本批未切 .bin（理由见报告），解密路先备齐。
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
