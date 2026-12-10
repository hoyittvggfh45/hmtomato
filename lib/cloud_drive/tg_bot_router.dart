/// TG 机器人消息路由（2026-12-10）：机器人收到的每条文本，
/// 在 115 离线提交之外，再按内容自动分流到对应区域：
///
/// - 磁力 → 演员库增量入库（[MagnetImportStore.importText]，
///   提番号→补全→落增量覆盖层，去重由 store 按 btih 哈希做）；
/// - 海阔分享口令 → 海阔规则区（[importHaikuoCandidates]，
///   同名替换，逐条成功/失败进结果；已见过的口令按摘要跳过，
///   不重导）。
///
/// 115 提交仍由 [TgBotMagnetPoller] 做，本文件不重复提交
/// 115，避免双提交。本文件只做判定与编排、不碰 BuildContext：
/// 磁力导入、海阔导入、已见摘要存取都由调用方注入，测试注入
/// 假件；页面只负责摆状态、弹提示。
library;

import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_magnet_import.dart';
import '../hiker/haikuo_clipboard.dart';
import '../hiker/haikuo_store.dart';
import 'magnet_offline.dart';

/// 磁力导入函数（生产传 [MagnetImportStore.instance.importText]）。
typedef TgBotMagnetImporter = Future<MagnetImportOutcome> Function(String text);

/// 海阔候选批量导入函数（生产传 [importHaikuoCandidates] 的
/// 偏应用：store 固定、origin 固定 `'TG机器人'`）。
typedef TgBotHaikuoImporter = Future<HaikuoBatchImportReport> Function(
  List<HaikuoClipboardCandidate> candidates,
);

/// 已见海阔口令摘要存取（按摘要集合去重；读写失败由实现
/// 层吞掉，退回仅内存去重，绝不拖垮路由）。
abstract class TgBotHaikuoSeenStore {
  Future<Set<String>> readDigests();
  Future<void> addDigest(String digest);
}

/// 默认实现：SharedPreferences 存 stringList。
class SharedPrefsTgBotHaikuoSeenStore implements TgBotHaikuoSeenStore {
  static const key = 'tg_bot_haikuo_seen_digests';

  @override
  Future<Set<String>> readDigests() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(key)?.toSet() ?? <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  @override
  Future<void> addDigest(String digest) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = prefs.getStringList(key) ?? <String>[];
      if (current.contains(digest)) return;
      await prefs.setStringList(key, [...current, digest]);
    } catch (_) {}
  }
}

/// 内存版：测试用。
class InMemoryTgBotHaikuoSeenStore implements TgBotHaikuoSeenStore {
  final _digests = <String>{};

  @override
  Future<Set<String>> readDigests() async => Set.of(_digests);

  @override
  Future<void> addDigest(String digest) async {
    _digests.add(digest);
  }
}

/// 路由结果里一条失败（条目 + 中文原因）。
class TgBotRouteFailure {
  const TgBotRouteFailure({required this.item, required this.reason});

  /// 失败条目：磁力链接（过长已截断）或海阔口令标签。
  final String item;

  /// 失败原因（中文）。
  final String reason;
}

/// 一条 TG 文本的路由结果。
class TgBotRouteResult {
  const TgBotRouteResult({
    this.magnetsFound = 0,
    this.magnetsAdded = 0,
    this.magnetsDuplicate = 0,
    this.magnetsEnriched = 0,
    this.magnetFailures = const [],
    this.haikuoFound = 0,
    this.haikuoImportedNames = const [],
    this.haikuoSkipped = 0,
    this.haikuoFailures = const [],
  });

  /// 文本里提到的磁力条数（去重后）。
  final int magnetsFound;

  /// 新入库演员库的磁力条数。
  final int magnetsAdded;

  /// 已在演员库里的磁力条数（未重导）。
  final int magnetsDuplicate;

  /// 其中补全到标题/封面/女优的条数。
  final int magnetsEnriched;

  /// 磁力导入失败（条 + 原因）。
  final List<TgBotRouteFailure> magnetFailures;

  /// 文本里提到的海阔口令条数（去重后）。
  final int haikuoFound;

  /// 成功导入的海阔规则名。
  final List<String> haikuoImportedNames;

  /// 已见过、跳过不重导的海阔口令条数。
  final int haikuoSkipped;

  /// 海阔导入失败（条 + 原因）。
  final List<TgBotRouteFailure> haikuoFailures;

  /// 本条消息有没有可路由内容（磁力或海阔口令任一出现即真；
  /// 只看“有没有内容”，不看导入成没成——重复/失败也是内容，
  /// 汇总里会明说）。
  bool get hasRouted => magnetsFound > 0 || haikuoFound > 0;

  /// 中文汇总：成功先写「已导入演员库 N 条、海阔规则 X 个」，
  /// 再列重复/跳过/失败（逐条带原因）；无内容时回空字符串，
  /// 调用方据此不提示。
  String get summaryText {
    final lines = <String>[];
    final ok = <String>[];
    if (magnetsAdded > 0) ok.add('已导入演员库 $magnetsAdded 条');
    if (haikuoImportedNames.isNotEmpty) {
      ok.add('已导入海阔规则 ${haikuoImportedNames.length} 个');
    }
    if (ok.isNotEmpty) lines.add(ok.join('、'));
    if (haikuoImportedNames.isNotEmpty) {
      lines.add('海阔规则：${haikuoImportedNames.join('、')}');
    }
    if (magnetsEnriched > 0) lines.add('其中 $magnetsEnriched 条已补全信息');
    if (magnetsDuplicate > 0) lines.add('磁力已在演员库 $magnetsDuplicate 条');
    if (haikuoSkipped > 0) lines.add('海阔口令已导入过，跳过 $haikuoSkipped 条');
    if (magnetFailures.isNotEmpty) {
      lines.add(
        '磁力导入失败 ${magnetFailures.length} 条：'
        '${magnetFailures.map((f) => '${f.item}（${f.reason}）').join('；')}',
      );
    }
    if (haikuoFailures.isNotEmpty) {
      lines.add(
        '海阔导入失败 ${haikuoFailures.length} 条：'
        '${haikuoFailures.map((f) => '${f.item}（${f.reason}）').join('；')}',
      );
    }
    if (lines.isEmpty && hasRouted) {
      lines.add('已处理磁力 $magnetsFound 条、海阔口令 $haikuoFound 条');
    }
    return lines.join('\n');
  }
}

/// TG 文本路由器：一条文本跑一遍磁力 + 海阔口令两路分流。
///
/// - 磁力逐条调 [importMagnetToLibrary]：一条抛错记明原因，
///   不挡其余条；去重由 store 本身按哈希做，router 只汇总。
/// - 海阔口令先按摘要去重：已见过的记 skipped；未见过的走
///   [importHaikuo]，成功才把摘要记进已见（失败的不记，下次
///   重发还能再试）。
class TgBotMessageRouter {
  TgBotMessageRouter({
    required this.importMagnetToLibrary,
    required this.importHaikuo,
    TgBotHaikuoSeenStore? seenStore,
  }) : _seenStore = seenStore ?? SharedPrefsTgBotHaikuoSeenStore();

  /// 生产接线：磁力进演员库增量层，海阔进全局规则仓库。
  factory TgBotMessageRouter.production({
    required HaikuoStore haikuoStore,
    TgBotHaikuoSeenStore? seenStore,
  }) => TgBotMessageRouter(
    importMagnetToLibrary: MagnetImportStore.instance.importText,
    importHaikuo: (candidates) =>
        importHaikuoCandidates(haikuoStore, candidates, origin: 'TG机器人'),
    seenStore: seenStore,
  );

  final TgBotMagnetImporter importMagnetToLibrary;
  final TgBotHaikuoImporter importHaikuo;
  final TgBotHaikuoSeenStore _seenStore;

  Future<TgBotRouteResult> routeText(String text) async {
    // a. 磁力 → 演员库增量入库。
    final links = extractMagnetLinks(text);
    var added = 0, duplicate = 0, enriched = 0;
    final magnetFailures = <TgBotRouteFailure>[];
    for (final link in links) {
      try {
        final outcome = await importMagnetToLibrary(link);
        added += outcome.added;
        duplicate += outcome.duplicate;
        enriched += outcome.enriched;
      } catch (e) {
        magnetFailures.add(
          TgBotRouteFailure(item: _shortMagnet(link), reason: _reasonOf(e)),
        );
      }
    }

    // b. 海阔口令 → 规则区（摘要去重，未见过才导）。
    final candidates = HaikuoClipboardScan.extract(text);
    final seen = await _readSeen();
    final fresh = <HaikuoClipboardCandidate>[];
    var skipped = 0;
    for (final candidate in candidates) {
      if (seen.contains(HaikuoClipboardScan.digestOf(candidate.text))) {
        skipped++;
      } else {
        fresh.add(candidate);
      }
    }
    final importedNames = <String>[];
    final haikuoFailures = <TgBotRouteFailure>[];
    if (fresh.isNotEmpty) {
      try {
        final report = await importHaikuo(fresh);
        importedNames.addAll(report.successNames);
        for (final failure in report.failures) {
          haikuoFailures.add(
            TgBotRouteFailure(
              item: failure.label,
              reason: failure.failure ?? '导入失败',
            ),
          );
        }
        // 成功条目的摘要记进已见；失败的不记，下次重发再试。
        for (var i = 0; i < fresh.length; i++) {
          if (report.items[i].ok) {
            await _seenStore.addDigest(
              HaikuoClipboardScan.digestOf(fresh[i].text),
            );
          }
        }
      } catch (e) {
        // 整批导入抛错：逐条记失败，不挡磁力路（磁力已在上面跑完）。
        for (final candidate in fresh) {
          haikuoFailures.add(
            TgBotRouteFailure(item: candidate.label, reason: _reasonOf(e)),
          );
        }
      }
    }

    return TgBotRouteResult(
      magnetsFound: links.length,
      magnetsAdded: added,
      magnetsDuplicate: duplicate,
      magnetsEnriched: enriched,
      magnetFailures: magnetFailures,
      haikuoFound: candidates.length,
      haikuoImportedNames: importedNames,
      haikuoSkipped: skipped,
      haikuoFailures: haikuoFailures,
    );
  }

  Future<Set<String>> _readSeen() async {
    try {
      return await _seenStore.readDigests();
    } catch (_) {
      return <String>{};
    }
  }

  static String _reasonOf(Object e) {
    final message = e is Exception
        ? e.toString().replaceFirst('Exception: ', '')
        : e.toString();
    return message.isEmpty ? '导入失败' : message;
  }

  static String _shortMagnet(String link) {
    const maxLength = 48;
    if (link.length <= maxLength) return link;
    return '${link.substring(0, maxLength)}…';
  }
}
