import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pointycastle/export.dart' as pc;

import '../services/platform_channel.dart';
import '../services/shell_only.dart';
import 'auth_seed.dart';
import 'tg_auth_config.dart';

/// 官方包名。四壳同步时只改这一行。
const String kAuthOfficialPackage = 'com.hongmeng.shijie';

/// 鉴权核心候选文件：按自身签名命中哪把钥各自解密。
/// core.bin = 云端发布钥；core_local.bin = 本地构建钥；
/// core_1285.bin = 12.85 新钥（12.87 起单签新钥）。
const List<String> kAuthCoreAssets = <String>[
  'assets/auth/core.bin',
  'assets/auth/core_1285.bin',
  'assets/auth/core_local.bin',
];

/// 鉴权门判定结果。
enum AuthVerdict {
  /// 放行（进主界面；TG 鉴权未过时由 2 分钟退出计时兜底）。
  allowed,

  /// 闪退：包名不符 / 签名读不到 / 核心解不开——确定是改包，
  /// 直接退出进程。
  tampered,
}

/// 鉴权核心解锁出来的启动配置。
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
  const AuthDecision._({required this.verdict, this.boot, this.channelState});

  final AuthVerdict verdict;
  final AuthBoot? boot;

  /// 诊断用（不显示给用户）：为什么闪退。
  final String? channelState;

  bool get allowed => verdict == AuthVerdict.allowed;

  static AuthDecision pass(AuthBoot boot, {String? state}) => AuthDecision._(
    verdict: AuthVerdict.allowed,
    boot: boot,
    channelState: state,
  );

  static AuthDecision tamper(String reason) =>
      AuthDecision._(verdict: AuthVerdict.tampered, channelState: reason);
}

/// 启动鉴权门（2026-12-12 用户令改版）。
///
/// 原签名鉴权链（仓库 feed.txt 验签 → CF hmauth → 24h 缓存）已整项
/// 移除，只留 TG 频道鉴权（tg_group_auth.dart）。本门只做承重启动链：
/// 包名自检 → 自身签名自检 → 解密鉴权核心拿启动密钥。
///
/// 签名自检不再比对网络帖子，而是靠核心本身：核心密钥三路派生
/// （自身 APK 签名 + TG 鉴权公钥指纹 + 三段种子分片，见 [deriveKeys]），
/// 只有官方三把发布钥各自有一份能解开的核心资产。换钥重签 / 改包名 /
/// 改删 TG 鉴权公钥常量 → 核心解不开 → 闪退。APK 安装签名钥匙不动。
///
/// TG 在不在频道由 TgGroupAuth 管：未验证通过启动 2 分钟退出计时，
/// 内置源装载门 + 运行时多点复查。本门通过只代表「包没被改」，
/// 不代表「人已鉴权」。
class AuthGate {
  AuthGate._();

  static final AuthGate instance = AuthGate._();

  /// 核心解锁后才有值；主界面初始化依赖它（承重，见 [requireBoot]）。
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

  /// 跑一次鉴权门。可注入 [probe] 便于单测（真机走默认实现）。
  Future<AuthDecision> enforce({
    Future<Map<String, dynamic>?> Function()? probe,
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
      return AuthDecision.tamper('probe-unavailable');
    }
    final packageName = '${info['packageName'] ?? ''}';
    final selfSig = '${info['signature'] ?? ''}'.toLowerCase();
    if (packageName != kAuthOfficialPackage) {
      return AuthDecision.tamper('package:$packageName');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(selfSig)) {
      return AuthDecision.tamper('signature-unreadable');
    }

    final boot = await _unlockCore(selfSig);
    if (boot == null) {
      // 自身签名不是官方三把钥之一（重签改包），或 TG 公钥常量 /
      // 种子分片被改删——核心派生断裂，闪退。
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

  Future<Map<String, dynamic>?> _probePackage() async {
    try {
      final map = await const AppMethodChannel(
        'fqapp/auth',
      ).invokeMapMethod<String, dynamic>('packageInfo');
      return map;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 鉴权核心解密（AES-CBC + HMAC-SHA256，密钥三路派生）
  // ---------------------------------------------------------------------------

  /// TG 鉴权公钥指纹：核心派生的一路。改删 tg_auth_config.dart 的
  /// 公钥常量 → 指纹变 → 核心解不开 → App 起不来。
  static String tgPublicKeyFingerprint([String jwk = kTgAuthPublicKeyJwk]) =>
      sha256.convert(utf8.encode(jwk)).toString();

  /// 密钥 = SHA256(自身签名 + TG 公钥指纹 + 三段拼合种子)，再分
  /// enc / mac 两把。
  ///
  /// 三路缺一不可：自身签名来自 APK（换钥重签即变）、TG 公钥指纹
  /// 来自鉴权常量（删改鉴权即变）、种子散落在三个源文件里。
  /// 缺一路 → 解密失败 → 启动不了。生成脚本 tools/gen_auth_core.py
  /// 必须与这里逐字一致。
  @visibleForTesting
  static ({Uint8List enc, Uint8List mac}) deriveKeys(String selfSignature) {
    final material = sha256
        .convert(
          utf8.encode(
            '$selfSignature|${tgPublicKeyFingerprint()}|${authSeed()}',
          ),
        )
        .bytes;
    final enc = sha256.convert([...material, ...utf8.encode('|enc')]).bytes;
    final mac = sha256.convert([...material, ...utf8.encode('|mac')]).bytes;
    return (enc: Uint8List.fromList(enc), mac: Uint8List.fromList(mac));
  }

  Future<AuthBoot?> _unlockCore(String selfSig) async {
    // 按自身签名命中哪把发布钥，去解对应的那份核心文件：
    // core.bin（云端钥）/ core_1285.bin（12.85 新钥）/
    // core_local.bin（本地钥）。解不开就试下一份，全部解不开
    // 才算改包——本地包和云端包各走各的那份。
    for (final path in kAuthCoreAssets) {
      try {
        final data = await rootBundle.load(path);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        final plain = decryptCore(bytes, selfSig);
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
  static Uint8List? decryptCore(Uint8List blob, String selfSig) {
    if (blob.length < 4 + 16 + 32 + 16) return null;
    if (blob[0] != 0x5a ||
        blob[1] != 0x4b ||
        blob[2] != 0x41 ||
        blob[3] != 0x31) {
      return null;
    }
    final iv = blob.sublist(4, 20);
    final mac = blob.sublist(20, 52);
    final ct = blob.sublist(52);
    if (ct.isEmpty || ct.length % 16 != 0) return null;

    final keys = deriveKeys(selfSig);
    final expected = Hmac(sha256, keys.mac).convert([...iv, ...ct]).bytes;
    if (!_constantTimeEquals(expected, mac)) return null;

    try {
      final cipher = pc.CBCBlockCipher(pc.AESEngine())
        ..init(
          false,
          pc.ParametersWithIV(
            pc.KeyParameter(keys.enc),
            Uint8List.fromList(iv),
          ),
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
