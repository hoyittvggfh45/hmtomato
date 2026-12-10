/// 剪贴板自动离线（2026-12-10 用户令）：应用前台时（115 离线页
/// 打开、网盘页打开、回到前台）检测手机剪贴板，里面有磁力链接
/// 就自动提交 115 离线下载。
///
/// 只做判定与编排，不碰 BuildContext：读剪贴板、开关、登录
/// 判据、指纹存取、提交函数都由调用方注入（生产走
/// [ClipboardAutoOffline.production]，测试注入假件）；页面
/// 拿到结果后只负责按 [ClipboardAutoOfflineResult.message]
/// 弹提示（有文案才弹，无磁力/开关关/重复内容时不打扰）。
///
/// 去重与 TG 机器人轮询共用同一张指纹表
/// （[SubmittedOfflineLinks]，见 auto_offline.dart）：同一
/// infohash 已提交/已离线的不重复提交；另记「上次处理过的
/// 剪贴板内容」指纹（只存提取到的磁力指纹拼串，不存剪贴板
/// 原文），同一剪贴板内容不重复触发。
///
/// 隐私：只读剪贴板纯文本（`Clipboard.kTextPlain`），只提取
/// 磁力链接；剪贴板其他内容不读取、不上传、不记日志；无磁力
/// 时不做任何事。
///
/// 鉴权零触碰：不碰 auth/、不碰签名、不碰密钥文件。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auto_offline.dart';
import 'cloud_115_offline.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_settings.dart';
import 'cloud_providers.dart';
import 'magnet_offline.dart';

/// 剪贴板自动离线的一次检查结局。
enum ClipboardAutoOfflineOutcome {
  /// 至少一条新提交成功（message 汇总已提交/已在离线中/
  /// 失败条数）。
  submitted,

  /// 全部已在离线中：指纹表命中，未重复提交。
  alreadySubmitted,

  /// 全部失败（message 带首条失败原因）。
  failed,

  /// 未登录 115（message 带提示；页面同时把磁力填回输入框，
  /// 供用户登录后手动点「一键全部离线」）。
  notLoggedIn,

  /// 开关关着：不检测不提交（静默，message 为 null）。
  disabled,

  /// 剪贴板有文本但无磁力（静默，不打扰）。
  noMagnets,

  /// 剪贴板空或读不到（静默）。
  noClipboard,

  /// 与上次处理过的剪贴板内容相同（静默，不重复触发）。
  alreadyHandled,

  /// 上一轮检查还在飞（静默；离线页与网盘页叠在一起回前台
  /// 时，两路同时触发靠它 + 节流只跑一轮）。
  busy,
}

/// 剪贴板自动离线一次检查的结果：结局 + 上屏文案（静默结局
/// 为 null，页面只在非 null 时弹提示）+ 本轮提取到的磁力
/// （失败/未登录时页面填回输入框供手动重试）+ 各条数。
class ClipboardAutoOfflineResult {
  const ClipboardAutoOfflineResult(
    this.outcome, {
    this.message,
    this.links = const [],
    this.submittedCount = 0,
    this.alreadyCount = 0,
    this.failedCount = 0,
  });

  final ClipboardAutoOfflineOutcome outcome;

  /// 上屏文案；静默结局（disabled/noMagnets/noClipboard/
  /// alreadyHandled/busy）为 null。
  final String? message;

  final List<String> links;
  final int submittedCount;
  final int alreadyCount;
  final int failedCount;

  /// 要不要弹提示：只有带文案的才弹。
  bool get shouldNotify => message != null;
}

/// 「上次处理过的剪贴板内容」指纹的本机存取：只存提取到的
/// 磁力指纹拼串（`bt:<infohash>` 每行一条），绝不存剪贴板
/// 原文（原文可能含剪贴板其他内容）。
class ClipboardAutoOfflineSeenStore {
  ClipboardAutoOfflineSeenStore._();

  static const prefsKey = 'clipboard_auto_offline_115_last_seen';

  static Future<String?> load() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(prefsKey);
  }

  static Future<void> save(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, value);
  }
}

/// 剪贴板自动离线编排器：开关 → 读剪贴板 → 提磁力 →
/// 内容去重 → 登录 → 指纹去重 → 逐条提交 → 汇总提示。
class ClipboardAutoOffline {
  ClipboardAutoOffline({
    required this.readClipboard,
    required this.isEnabled,
    required this.isLoggedIn,
    required this.wasSubmitted,
    required this.markSubmitted,
    required this.submit,
    required this.loadLastSeen,
    required this.saveLastSeen,
    this.setEnabled,
    this.throttle = const Duration(seconds: 2),
  });

  /// 读剪贴板纯文本（生产走 Clipboard.getData）。
  final Future<String?> Function() readClipboard;

  /// 「剪贴板自动离线」开关（默认开，落盘在
  /// CloudDriveSettings）。
  final Future<bool> Function() isEnabled;

  /// 关开关（生产走 CloudDriveSettings；测试不传时页面开关
  /// 不可点——页面只在 checker 带 setEnabled 时给开关接线）。
  final Future<void> Function(bool value)? setEnabled;

  /// 115 是否已登录（与引擎 pan115LoggedIn 同口径）。
  final Future<bool> Function() isLoggedIn;

  /// 本地指纹表里有没有这条链接（与 TG 轮询共用
  /// SubmittedOfflineLinks）。
  final Future<bool> Function(String fingerprint) wasSubmitted;

  /// 把指纹记进本地表。
  final Future<void> Function(String fingerprint) markSubmitted;

  /// 提交一条磁力到 115 离线下载。
  final Future<Pan115SubmitResult> Function(String url) submit;

  /// 上次处理过的剪贴板内容指纹（读/写）。
  final Future<String?> Function() loadLastSeen;
  final Future<void> Function(String value) saveLastSeen;

  /// 两轮检查的最小间隔：离线页与网盘页叠在一起回前台时
  /// 两路同时触发，只跑一轮；单测传 Duration.zero 关掉。
  final Duration throttle;

  /// 进程级在飞锁 + 节流（两路共用同一份，不靠实例）。
  static bool _checking = false;
  static DateTime? _lastCheckAt;

  /// 生产接线：开关走 CloudDriveSettings、登录与提交走引擎
  /// 115 离线客户端（ssp RSA 通道，与批量磁力同一条）、
  /// 指纹表走 SubmittedOfflineLinks（与 TG 轮询共用）。
  /// [readClipboard]/[submit] 可被页面注入的假件覆盖（离线页
  /// 的 readClipboard/submitMagnet 接缝）。
  static Future<ClipboardAutoOffline> production({
    Future<String?> Function()? readClipboard,
    Future<Pan115SubmitResult> Function(String url)? submit,
  }) async {
    final settings = await CloudDriveSettings.load();
    return ClipboardAutoOffline(
      readClipboard:
          readClipboard ??
          () async {
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            return data?.text;
          },
      isEnabled: () async => settings.clipboardAutoOffline,
      setEnabled: settings.setClipboardAutoOffline,
      isLoggedIn: () async {
        final engine = await CloudDriveFactory.engine();
        return engine.pan115LoggedIn;
      },
      wasSubmitted: SubmittedOfflineLinks.contains,
      markSubmitted: SubmittedOfflineLinks.add,
      submit:
          submit ??
          (String url) async {
            final engine = await CloudDriveFactory.engine();
            final client = engine.pan115OfflineClient();
            if (client == null) {
              throw CloudDriveException('未登录 115 网盘');
            }
            return client.submitOffline(url);
          },
      loadLastSeen: ClipboardAutoOfflineSeenStore.load,
      saveLastSeen: ClipboardAutoOfflineSeenStore.save,
    );
  }

  /// 生产单例（网盘页共用同一份；离线页用注入的接缝各建各的，
  /// 节流/在飞锁是类级静态的，实例分开也不影响去重）。
  static Future<ClipboardAutoOffline>? _production;
  static Future<ClipboardAutoOffline> productionInstance() =>
      _production ??= production();

  /// 跑一轮检查并提交。静默结局（开关关/无磁力/重复内容/
  /// 在飞）不抛错、不弹提示；失败只落在结果里，由页面按
  /// message 弹提示。
  Future<ClipboardAutoOfflineResult> check() async {
    final now = DateTime.now();
    final last = _lastCheckAt;
    if (_checking || (last != null && now.difference(last) < throttle)) {
      return const ClipboardAutoOfflineResult(ClipboardAutoOfflineOutcome.busy);
    }
    _checking = true;
    _lastCheckAt = now;
    try {
      return await _checkOnce();
    } finally {
      _checking = false;
    }
  }

  Future<ClipboardAutoOfflineResult> _checkOnce() async {
    bool enabled;
    try {
      enabled = await isEnabled();
    } catch (_) {
      // 开关读不出来按关处理：宁可不自动交，不许乱交。
      enabled = false;
    }
    if (!enabled) {
      return const ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.disabled,
      );
    }
    String? text;
    try {
      text = await readClipboard();
    } catch (_) {
      text = null;
    }
    if (text == null || text.trim().isEmpty) {
      return const ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.noClipboard,
      );
    }
    // 只提取磁力链接：剪贴板其他内容到此为止，不再往下传。
    final links = extractMagnetLinks(text);
    if (links.isEmpty) {
      return const ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.noMagnets,
      );
    }
    // 同一剪贴板内容不重复触发：比对上次处理过的磁力指纹拼串。
    final seenKey = links.map(offlineLinkFingerprint).toList()..sort();
    final seenValue = seenKey.join('\n');
    String? lastSeen;
    try {
      lastSeen = await loadLastSeen();
    } catch (_) {
      lastSeen = null;
    }
    if (lastSeen != null && lastSeen == seenValue) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.alreadyHandled,
        links: links,
      );
    }
    bool loggedIn;
    try {
      loggedIn = await isLoggedIn();
    } catch (_) {
      loggedIn = false;
    }
    if (!loggedIn) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.notLoggedIn,
        message: '未登录 115 网盘，剪贴板自动离线已跳过',
        links: links,
      );
    }
    var submitted = 0;
    var already = 0;
    var failed = 0;
    String? firstFailure;
    for (final link in links) {
      final fingerprint = offlineLinkFingerprint(link);
      bool wasSubmitted = false;
      try {
        wasSubmitted = await this.wasSubmitted(fingerprint);
      } catch (_) {
        wasSubmitted = false;
      }
      if (wasSubmitted) {
        already++;
        continue;
      }
      try {
        final result = await submit(link);
        if (result.ok) {
          await _mark(fingerprint);
          submitted++;
        } else {
          failed++;
          firstFailure ??= MagnetOfflineSubmitter.genericFailureMessage;
        }
      } catch (e) {
        failed++;
        firstFailure ??= MagnetOfflineSubmitter.failureMessageOf(e);
      }
    }
    // 只要还有失败的，本轮不记「已处理」：下次触发再重试失败
    // 的那几条（已提交的已进指纹表，不会重交）。
    if (failed == 0) {
      try {
        await saveLastSeen(seenValue);
      } catch (_) {
        // 指纹记不上只是下次多查一轮，不算失败。
      }
    }
    final total = links.length;
    if (submitted > 0 && failed == 0 && already == 0) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.submitted,
        message: '剪贴板磁力已提交 $submitted 条到 115 离线下载',
        links: links,
        submittedCount: submitted,
        alreadyCount: already,
        failedCount: failed,
      );
    }
    if (submitted > 0 && failed == 0) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.submitted,
        message: '剪贴板磁力：已提交 $submitted 条，已在离线中 $already 条',
        links: links,
        submittedCount: submitted,
        alreadyCount: already,
        failedCount: failed,
      );
    }
    if (submitted > 0) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.submitted,
        message: '剪贴板磁力：已提交 $submitted 条，失败 $failed 条（$firstFailure）',
        links: links,
        submittedCount: submitted,
        alreadyCount: already,
        failedCount: failed,
      );
    }
    if (already > 0 && failed == 0) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.alreadySubmitted,
        message: '剪贴板磁力已在离线中（$already 条），未重复提交',
        links: links,
        submittedCount: submitted,
        alreadyCount: already,
        failedCount: failed,
      );
    }
    if (already > 0) {
      return ClipboardAutoOfflineResult(
        ClipboardAutoOfflineOutcome.failed,
        message: '剪贴板磁力：已在离线中 $already 条，失败 $failed 条（$firstFailure）',
        links: links,
        submittedCount: submitted,
        alreadyCount: already,
        failedCount: failed,
      );
    }
    return ClipboardAutoOfflineResult(
      ClipboardAutoOfflineOutcome.failed,
      message:
          '剪贴板磁力提交失败：$firstFailure'
          '${total > 1 ? '（共 $total 条）' : ''}',
      links: links,
      submittedCount: submitted,
      alreadyCount: already,
      failedCount: failed,
    );
  }

  Future<void> _mark(String fingerprint) async {
    try {
      await markSubmitted(fingerprint);
    } catch (_) {
      // 记不上指纹只是下次多查一轮，不算失败。
    }
  }
}

/// 页面侧一句话调用：生产接线跑一轮剪贴板自动离线；有可提示
/// 的结果（已提交/已在离线中/失败/未登录）时返回提示文案，
/// 无磁力/开关关/重复内容时返回 null（不打扰）。构造或检查
/// 出错一律回 null，不抛到页面上。
/// [checker] 仅测试注入；生产走缓存的生产单例。
Future<String?> clipboardAutoOfflineCheckMessage({
  ClipboardAutoOffline? checker,
}) async {
  try {
    final c = checker ?? await ClipboardAutoOffline.productionInstance();
    final result = await c.check();
    return result.message;
  } catch (_) {
    return null;
  }
}
