import '../services/shell_only.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/platform_channel.dart';
import 'auth_seed.dart';

/// 鉴权主源（2026-12-10 改名后）：GitHub 仓内镜像鉴权帖原文（纯文本）。
/// TG 频道那路已移除。拉闸以仓库/CF 为准。
const String kAuthFeedRepoUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/wanyuan-tongguan/main/auth/feed.txt';

/// CF 线路：Cloudflare Worker 托管同一鉴权帖原文（纯文本，与
/// auth/feed.txt 同格式，部署见 tools/auth_cf_worker/）。只在仓库主源
/// 拉不到时才读；拉闸以仓库/CF 为准，任一源拉闸都 fail-closed 拦住。
const String kAuthFeedCfUrl = 'https://hmauth.ystv.top/feed.txt';

/// 官方包名。四壳同步时只改这一行。
const String kAuthOfficialPackage = 'com.hongmeng.shijie';

/// 允许的发布钥数量上限（帖里可以写「签名：」「签名2：」… 多把，
/// 本地构建钥与云端构建钥各自对号，两把都对不上才闪退）。
const int kAuthMaxSignatures = 4;

/// 鉴权核心候选文件：按自身签名命中哪把钥各自解密。
/// core.bin = 云端发布钥；core_local.bin = 本地构建钥。
/// core_1285.bin = 12.85 新钥（包名改回 com.hongmeng.shijie 后单签新钥，
/// 自身签名恒为新钥，解 core_1285.bin；旧核心留作候选，解不开即跳过）。
const List<String> kAuthCoreAssets = <String>[
  'assets/auth/core.bin',
  'assets/auth/core_1285.bin',
  'assets/auth/core_local.bin',
];

/// 鉴权帖第一行的固定标记：帖子必须以它开头。
const String kAuthMark = '🔐';

/// 拉取超时（指南：8 秒；正常网络下鉴权门最多多花 3 秒）。
const Duration kAuthFetchTimeout = Duration(seconds: 8);

/// 拉取尝试次数：仓库/CF 在部分网络下瞬断是常态，单次失败就拦
/// 会误伤正常用户；重试只重复拉同一地址，不改鉴权源与判定。
const int kAuthFetchAttempts = 3;

/// 断网/拉取失败时缓存的宽限期。
const Duration kAuthCacheTtl = Duration(hours: 24);

/// 鉴权帖状态。
enum AuthStatus { ok, revoked }

/// 一条解析好的鉴权帖。
class AuthFeed {
  const AuthFeed({
    required this.status,
    required this.signature,
    required this.raw,
    required this.fetchedAt,
    Set<String>? signatures,
  }) : _signatures = signatures;

  final AuthStatus status;

  /// 发布钥证书 SHA-256（64 位小写 hex）。帖里写多把时取第一把。
  final String signature;

  /// 帖里声明的全部发布钥（含 [signature]）。自身签名命中任意一把即放行。
  final Set<String>? _signatures;

  Set<String> get signatures {
    final set = _signatures;
    if (set == null || set.isEmpty) return <String>{signature};
    return <String>{signature, ...set};
  }

  final String raw;
  final DateTime fetchedAt;

  AuthFeed copyWith({DateTime? fetchedAt}) => AuthFeed(
        status: status,
        signature: signature,
        raw: raw,
        fetchedAt: fetchedAt ?? this.fetchedAt,
        signatures: _signatures,
      );

  /// 从仓库/CF 纯文本鉴权帖解析：内容就是鉴权帖原文，规则是标记开头、
  /// 状态只认正常/拉闸、签名 64 位 hex，任何一项不符合就返回 null——
  /// 不猜、不放宽，调用方按「鉴权异常」拦住。
  static AuthFeed? parseText(String text, {DateTime? now}) {
    if (!text.trimLeft().startsWith(kAuthMark)) return null;
    return _fromText(text.trim(), now: now);
  }

  static AuthFeed? _fromText(String text, {DateTime? now}) {
    final statusMatch = RegExp(r'状态\s*[:：]\s*(正常|拉闸)').firstMatch(text);
    final sigRe = RegExp(r'签名\s*\d?\s*[:：]\s*([0-9a-fA-F]{64})');
    final sigs = sigRe
        .allMatches(text)
        .map((m) => m.group(1)!.toLowerCase())
        .toList(growable: false);
    if (statusMatch == null || sigs.isEmpty) return null;
    return AuthFeed(
      status: statusMatch.group(1) == '拉闸' ? AuthStatus.revoked : AuthStatus.ok,
      signature: sigs.first,
      signatures: sigs.take(kAuthMaxSignatures).toSet(),
      raw: text,
      fetchedAt: now ?? DateTime.now(),
    );
  }

  String toCacheJson() => jsonEncode({
        'status': status == AuthStatus.revoked ? 'revoked' : 'ok',
        'signature': signature,
        // 全部发布钥都要存：只存第一把时，命中第二把钥的包断网走缓存
        // 会被误判签名不符闪退。存的是帖子原文声明，不改验签规则。
        'signatures': signatures.toList(),
        'raw': raw,
        'at': fetchedAt.millisecondsSinceEpoch,
      });

  static AuthFeed? fromCacheJson(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final map = jsonDecode(rawJson) as Map<String, dynamic>;
      final sig = '${map['signature'] ?? ''}';
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sig)) return null;
      final at = DateTime.fromMillisecondsSinceEpoch(
        (map['at'] as num?)?.toInt() ?? 0,
      );
      final sigs = (map['signatures'] as List?)
          ?.map((e) => '$e'.toLowerCase())
          .where((e) => RegExp(r'^[0-9a-f]{64}$').hasMatch(e))
          .take(kAuthMaxSignatures)
          .toSet();
      return AuthFeed(
        status: map['status'] == 'revoked' ? AuthStatus.revoked : AuthStatus.ok,
        signature: sig,
        signatures: (sigs == null || sigs.isEmpty) ? null : sigs,
        raw: '${map['raw'] ?? ''}',
        fetchedAt: at,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 鉴权门判定结果。
enum AuthVerdict {
  /// 放行。
  allowed,

  /// 拦住：显示整页提示，不进主界面（拉闸 / 鉴权源故障 / 断网无缓存）。
  blocked,

  /// 闪退：包名不符 / 签名不符 / 核心解不开——确定是篡改，直接退出进程。
  tampered,
}

/// 鉴权通过后解锁出来的启动配置。
class AuthBoot {
  const AuthBoot({required this.version, required this.seed});

  final int version;
  final String seed;

  static AuthBoot? parse(String json) {
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      final version = (map['v'] as num?)?.toInt() ?? 0;
      final seed = '${map['seed'] ?? ''}';
      if (version < 1 || seed.length < 16) return null;
      return AuthBoot(version: version, seed: seed);
    } catch (_) {
      return null;
    }
  }
}

/// 鉴权门结果。
class AuthDecision {
  const AuthDecision._({
    required this.verdict,
    this.message,
    this.boot,
    this.channelState,
  });

  final AuthVerdict verdict;

  /// 拦住时给用户看的中文整页提示。
  final String? message;
  final AuthBoot? boot;

  /// 诊断用（不显示给用户）：为什么拦。
  final String? channelState;

  bool get allowed => verdict == AuthVerdict.allowed;

  static AuthDecision pass(AuthBoot boot, {String? state}) =>
      AuthDecision._(verdict: AuthVerdict.allowed, boot: boot, channelState: state);

  static AuthDecision block(String message, {String? state}) => AuthDecision._(
        verdict: AuthVerdict.blocked,
        message: message,
        channelState: state,
      );

  static AuthDecision tamper(String reason) =>
      AuthDecision._(verdict: AuthVerdict.tampered, channelState: reason);
}

/// 启动鉴权门。
///
/// 启动第一步跑：包名自检 → 签名自检（与仓库/CF 鉴权帖比对）→ 状态检查 →
/// 解密鉴权核心拿启动密钥。任何一步不过都不进主界面。
///
/// 可注入 [probe] / [fetchRepo] / [fetchCf] / [readCache] 便于单测
/// （真机上走默认实现）。
class AuthGate {
  AuthGate._();

  static final AuthGate instance = AuthGate._();

  /// 鉴权通过后才有值；主界面初始化依赖它（承重，见 [requireBoot]）。
  AuthBoot? _boot;
  AuthBoot? get boot => _boot;

  /// 主界面初始化前必须拿到它。删掉鉴权调用 → 这里直接抛，界面起不来。
  AuthBoot requireBoot() {
    final boot = _boot;
    if (boot == null) {
      throw StateError('auth boot missing');
    }
    return boot;
  }

  /// 跑一次鉴权门。
  Future<AuthDecision> enforce({
    Future<Map<String, dynamic>?> Function()? probe,
    Future<AuthFeed?> Function()? fetchRepo,
    Future<AuthFeed?> Function()? fetchCf,
    Future<AuthFeed?> Function()? readCache,
    Future<void> Function(AuthFeed)? writeCache,
    DateTime Function()? clock,
    bool? android,
  }) async {
    // 空壳版不鉴权（用户 2026-12-09 令）：直接放行，内置版不变。
    if (kShellOnly) {
      final boot = AuthBoot(version: 1, seed: 'shell-only-unlocked');
      _boot = boot;
      return AuthDecision.pass(boot, state: 'shell-only');
    }
    // 桌面/测试构建没有 Android 包签名概念，鉴权门只对 Android 壳生效。
    if (!(android ?? Platform.isAndroid)) {
      final boot = AuthBoot(version: 1, seed: 'desktop-bypass-unlocked');
      _boot = boot;
      return AuthDecision.pass(boot, state: 'non-android');
    }

    final info = await (probe ?? _probePackage)();
    if (info == null) {
      return AuthDecision.block('鉴权异常');
    }
    final packageName = '${info['packageName'] ?? ''}';
    final selfSig = '${info['signature'] ?? ''}'.toLowerCase();
    if (packageName != kAuthOfficialPackage) {
      return AuthDecision.tamper('package:$packageName');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(selfSig)) {
      return AuthDecision.tamper('signature-unreadable');
    }

    final now = (clock ?? DateTime.now)();
    // 拉取顺序：仓库主源（重试）→ CF 线路（重试）→ 24h 缓存。
    // 先拉到的源即唯一权威：仓库拉闸不查 CF（防旧镜像绕过拉闸），
    // 仓库正常不被 CF 内容误拦；CF 只救「仓库完全拉不到」的用户，
    // 且其拉闸同样 fail-closed 拦住。任一源成功都刷新缓存。
    var feed = await (fetchRepo ?? _fetchRepoFeed)();
    feed ??= await (fetchCf ?? _fetchCfFeed)();
    if (feed == null) {
      final cached = await (readCache ?? _readCache)();
      if (cached != null && now.difference(cached.fetchedAt) <= kAuthCacheTtl) {
        feed = cached;
      }
    } else {
      try {
        await (writeCache ?? _writeCache)(feed);
      } catch (_) {
        // 缓存写失败不影响本次放行。
      }
    }
    if (feed == null) {
      return AuthDecision.block('鉴权异常');
    }
    if (!feed.signatures.contains(selfSig)) {
      return AuthDecision.tamper('signature-mismatch');
    }
    if (feed.status == AuthStatus.revoked) {
      return AuthDecision.block('服务已暂停');
    }

    final boot = await _unlockCore(selfSig, selfSig);
    if (boot == null) {
      return AuthDecision.tamper('core-unlock-failed');
    }
    _boot = boot;
    return AuthDecision.pass(boot, state: 'ok');
  }

  /// 立刻退出进程：不显示界面、不弹提示。
  Future<Never> killProcess() async {
    try {
      await const AppMethodChannel('fqapp/auth').invokeMethod('exit');
    } catch (_) {
      // 通道不可用时下面还有兜底。
    }
    await Future<void>.delayed(const Duration(milliseconds: 60));
    exit(0);
  }

  // ---------------------------------------------------------------------------
  // 默认实现（真机）
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>?> _probePackage() async {
    try {
      final map =
          await const AppMethodChannel('fqapp/auth').invokeMapMethod<String, dynamic>(
        'packageInfo',
      );
      return map;
    } catch (_) {
      return null;
    }
  }

  Future<AuthFeed?> _fetchRepoFeed() =>
      _fetchFrom(kAuthFeedRepoUrl, AuthFeed.parseText);

  Future<AuthFeed?> _fetchCfFeed() =>
      _fetchFrom(kAuthFeedCfUrl, AuthFeed.parseText);

  Future<AuthFeed?> _fetchFrom(
    String url,
    AuthFeed? Function(String) parse,
  ) async {
    for (var attempt = 0; attempt < kAuthFetchAttempts; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
      }
      try {
        final res = await http.get(
          Uri.parse(url),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/128.0.0.0 Mobile Safari/537.36',
            'Accept-Language': 'zh-CN,zh;q=0.9',
          },
        ).timeout(kAuthFetchTimeout);
        if (res.statusCode != 200) continue;
        final feed = parse(res.body);
        if (feed != null) return feed;
      } catch (_) {
        // 单次失败（DNS 污染/超时/瞬断）重试；全部失败才走下一源/缓存。
        continue;
      }
    }
    return null;
  }

  static const String _cacheKey = 'auth_feed_cache_v1';

  Future<AuthFeed?> _readCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return AuthFeed.fromCacheJson(prefs.getString(_cacheKey));
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(AuthFeed feed) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cacheKey, feed.toCacheJson());
  }

  // ---------------------------------------------------------------------------
  // 鉴权核心解密（AES-CBC + HMAC-SHA256，密钥三路派生）
  // ---------------------------------------------------------------------------

  /// 密钥 = SHA256(帖子签名 + 自身签名 + 三段拼合种子)，再分 enc / mac 两把。
  ///
  /// 三路缺一不可：帖子值来自网络（拉闸时可变）、自身签名来自 APK（换钥即变）、
  /// 种子散落在三个源文件里。缺一路 → 解密失败 → 启动不了。
  @visibleForTesting
  static ({Uint8List enc, Uint8List mac}) deriveKeys(
    String postSignature,
    String selfSignature,
  ) {
    final material = sha256
        .convert(utf8.encode('$postSignature|$selfSignature|${authSeed()}'))
        .bytes;
    final enc = sha256.convert([...material, ...utf8.encode('|enc')]).bytes;
    final mac = sha256.convert([...material, ...utf8.encode('|mac')]).bytes;
    return (enc: Uint8List.fromList(enc), mac: Uint8List.fromList(mac));
  }

  Future<AuthBoot?> _unlockCore(String postSig, String selfSig) async {
    // 按自身签名命中哪把发布钥，去解对应的那份核心文件：
    // core.bin（云端钥）/ core_local.bin（本地钥）。解不开就试下一份，
    // 全部解不开才算篡改——所以本地包和云端包各走各的那份。
    for (final path in kAuthCoreAssets) {
      try {
        final data = await rootBundle.load(path);
        final bytes =
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        final plain = decryptCore(bytes, postSig, selfSig);
        if (plain == null) continue;
        final boot = AuthBoot.parse(utf8.decode(plain));
        if (boot != null) return boot;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// 解密核心二进制。格式：`ZKA1` + iv(16) + mac(32) + 密文。
  @visibleForTesting
  static Uint8List? decryptCore(
    Uint8List blob,
    String postSig,
    String selfSig,
  ) {
    if (blob.length < 4 + 16 + 32 + 16) return null;
    if (blob[0] != 0x5a || blob[1] != 0x4b || blob[2] != 0x41 || blob[3] != 0x31) {
      return null;
    }
    final iv = blob.sublist(4, 20);
    final mac = blob.sublist(20, 52);
    final ct = blob.sublist(52);
    if (ct.isEmpty || ct.length % 16 != 0) return null;

    final keys = deriveKeys(postSig, selfSig);
    final expected =
        Hmac(sha256, keys.mac).convert([...iv, ...ct]).bytes;
    if (!_constantTimeEquals(expected, mac)) return null;

    try {
      final cipher = pc.CBCBlockCipher(pc.AESEngine())
        ..init(
          false,
          pc.ParametersWithIV(pc.KeyParameter(keys.enc), Uint8List.fromList(iv)),
        );
      final input = Uint8List.fromList(ct);
      final out = Uint8List(input.length);
      for (var offset = 0; offset < input.length; offset += 16) {
        cipher.processBlock(input, offset, out, offset);
      }
      return Uint8List.fromList(_pkcs7Unpad(out));
    } catch (_) {
      return null;
    }
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static List<int> _pkcs7Unpad(Uint8List data) {
    if (data.isEmpty) return const [];
    final pad = data.last;
    if (pad < 1 || pad > 16 || pad > data.length) return const [];
    for (var i = data.length - pad; i < data.length; i++) {
      if (data[i] != pad) return const [];
    }
    return data.sublist(0, data.length - pad);
  }

  /// 测试用：重置已解锁状态。
  @visibleForTesting
  void resetBootForTest() => _boot = null;
}
