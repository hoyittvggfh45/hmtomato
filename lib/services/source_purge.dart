import 'dart:async';

import 'site_category.dart';
import 'site_recycle_bin.dart';
import 'source_detect.dart';
import 'source_registry.dart';

/// 源检测判死自动卸载（12.95 用户令「源检测 检测死链无法打开无法
/// 播放自动卸载删除」）。
///
/// 口径：
/// - 全链检测：分类能打开、出列表、详情能开、播放地址能取到
///   （真播不验，取流地址为准），走 [SourceDetectService.detect]
///   深检 + 验播放；
/// - 多轮复核：单轮失效不删，连续 [rounds] 轮全失效才判死；
///   任一轮可用/部分可用即活；
/// - 盾挡/验证类失败（403、Cloudflare、验证码…）判「无法判定」
///   不删——站还活着，只是挡检测；
/// - 整批多数站都是连接类失败时按断网论，整批不删（防断网
///   一键清库）；
/// - 内置站（内置实现/站点库行/种子行）只报告不自动删，坏站
///   走现行失效角标口径；导入/自定义站判死自动卸载进回收站
///   （2026-12-12 用户令：可恢复，清空回收站才真删），
///   出清单报告（删了哪些、原因），中途可停、已删如实列。
enum PurgeVerdict { alive, dead, unknown }

/// 单站多轮结果归类（纯函数，单测覆盖）。
PurgeVerdict purgeVerdictOf(List<DetectOutcome> rounds) {
  if (rounds.isEmpty) return PurgeVerdict.unknown;
  for (final outcome in rounds) {
    if (outcome.state == DetectState.ok || outcome.state == DetectState.part) {
      return PurgeVerdict.alive;
    }
  }
  // 盾挡/验证：任一轮命中就不判死。
  for (final outcome in rounds) {
    if (_looksShielded(outcome)) return PurgeVerdict.unknown;
  }
  if (rounds.every((o) => o.state == DetectState.dead)) {
    return PurgeVerdict.dead;
  }
  return PurgeVerdict.unknown;
}

bool _looksShielded(DetectOutcome outcome) {
  final text = [
    outcome.detail,
    for (final step in outcome.steps) step.detail,
  ].join(' ').toLowerCase();
  return text.contains('403') ||
      text.contains('cloudflare') ||
      text.contains('captcha') ||
      text.contains('验证码') ||
      text.contains('人机') ||
      text.contains('盾') ||
      text.contains('challenge') ||
      text.contains('just a moment');
}

/// 连接类失败（断网/抖动特征）：整批占比过高时不删。
bool purgeLooksNetworkFailure(DetectOutcome outcome) {
  final text = [
    outcome.detail,
    for (final step in outcome.steps) step.detail,
  ].join(' ').toLowerCase();
  return text.contains('socket') ||
      text.contains('connection') ||
      text.contains('timed out') ||
      text.contains('timeout') ||
      text.contains('超时') ||
      text.contains('network') ||
      text.contains('连接') ||
      text.contains('remote end closed') ||
      text.contains('handshake') ||
      text.contains('dns') ||
      text.contains('failed host lookup');
}

/// 内置站判定：只报告不自动删。
bool purgeIsBuiltin(SourceEntry entry) {
  return entry.kind == SourceKind.builtinDrama ||
      entry.extra['builtin'] == true ||
      entry.extra['sqlManaged'] == true ||
      entry.extra['seedId'] != null;
}

class PurgeSiteReport {
  const PurgeSiteReport({
    required this.entry,
    required this.verdict,
    required this.rounds,
    required this.deleted,
    required this.reason,
  });

  final SourceEntry entry;
  final PurgeVerdict verdict;
  final int rounds;
  final bool deleted;
  final String reason;
}

class PurgeReport {
  const PurgeReport({
    required this.sites,
    required this.cancelled,
    required this.networkAbort,
  });

  final List<PurgeSiteReport> sites;
  final bool cancelled;

  /// 整批连接失败占比过高、按断网论整批不删。
  final bool networkAbort;

  List<PurgeSiteReport> get deleted => sites.where((s) => s.deleted).toList();

  String get summaryText {
    final lines = <String>[
      if (networkAbort) '多数站点连接失败，疑似断网，本轮不删除任何站点',
      if (cancelled) '检测已中途停止，以下为已完成部分',
      '共检测 ${sites.length} 个站，自动卸载进回收站 ${deleted.length} 个（站点列表回收站可恢复）',
      for (final site in deleted) '已移入回收站：${site.entry.name}（${site.reason}）',
      for (final site in sites)
        if (!site.deleted && site.verdict == PurgeVerdict.dead)
          '判死未删（内置站只报告）：${site.entry.name}（${site.reason}）',
    ];
    return lines.join('\n');
  }
}

/// 判死清理跑批：限并发、带进度、可取消。
class SourcePurgeService {
  SourcePurgeService._();

  /// 判死所需连续失效轮数。
  static const int rounds = 3;

  /// 并发上限（源码类站要起运行时，压着跑）。
  static const int concurrency = 4;

  /// 整批连接失败占比超过此值按断网论、不删。
  static const double networkAbortRatio = 0.6;

  static Future<PurgeReport> run(
    List<SourceEntry> targets, {
    void Function(int done, int total, String name)? onProgress,
    bool Function()? isCancelled,
    Future<DetectOutcome> Function(SourceEntry entry)? detectOne,
    Future<int> Function(List<String> ids)? deleteBatch,
  }) async {
    final detect =
        detectOne ??
        (entry) => SourceDetectService.detect(
          entry,
          deep: true,
          withRisk: false,
          verifyPlay: true,
        );
    final outcomes = <String, List<DetectOutcome>>{};
    var done = 0;
    var cursor = 0;

    Future<void> checkOne(SourceEntry entry) async {
      final roundsOfSite = <DetectOutcome>[];
      outcomes[entry.id] = roundsOfSite;
      for (var round = 0; round < rounds; round++) {
        if (isCancelled?.call() ?? false) return;
        DetectOutcome outcome;
        try {
          outcome = await detect(entry).timeout(
            const Duration(seconds: 120),
            onTimeout: () => DetectOutcome(
              siteId: entry.id,
              name: entry.name,
              kindLabel: entry.kind.label,
              state: DetectState.none,
              passed: 0,
              total: 0,
              detail: '检测超时',
              ms: 0,
              steps: const [],
            ),
          );
        } catch (error) {
          outcome = DetectOutcome(
            siteId: entry.id,
            name: entry.name,
            kindLabel: entry.kind.label,
            state: DetectState.none,
            passed: 0,
            total: 0,
            detail: '检测异常：$error',
            ms: 0,
            steps: const [],
          );
        }
        roundsOfSite.add(outcome);
        // 任一轮活/盾挡就不用再复核。
        if (purgeVerdictOf(roundsOfSite) != PurgeVerdict.dead &&
            outcome.state != DetectState.dead) {
          break;
        }
        if (_looksShielded(outcome)) break;
      }
      done++;
      onProgress?.call(done, targets.length, entry.name);
    }

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) return;
        final index = cursor++;
        if (index >= targets.length) return;
        await checkOne(targets[index]);
      }
    }

    final lanes = targets.length < concurrency ? targets.length : concurrency;
    if (lanes > 0) {
      await Future.wait([for (var i = 0; i < lanes; i++) worker()]);
    }
    final cancelled = isCancelled?.call() ?? false;

    // 断网保护：已检站里连接类失败占比过高，整批不删。
    final checked = outcomes.values.where((r) => r.isNotEmpty).toList();
    final networkFails = checked
        .where((r) => r.every(purgeLooksNetworkFailure))
        .length;
    final networkAbort =
        checked.length >= 5 &&
        networkFails / checked.length > networkAbortRatio;

    final reports = <PurgeSiteReport>[];
    final toDelete = <String>[];
    for (final entry in targets) {
      final roundsOfSite = outcomes[entry.id] ?? const <DetectOutcome>[];
      if (roundsOfSite.isEmpty) continue;
      final verdict = purgeVerdictOf(roundsOfSite);
      final lastDetail = roundsOfSite.last.detail;
      final builtin = purgeIsBuiltin(entry);
      final willDelete =
          verdict == PurgeVerdict.dead && !builtin && !networkAbort;
      if (willDelete) toDelete.add(entry.id);
      reports.add(
        PurgeSiteReport(
          entry: entry,
          verdict: verdict,
          rounds: roundsOfSite.length,
          deleted: willDelete,
          reason: verdict == PurgeVerdict.dead
              ? '${roundsOfSite.length} 轮全链失败：$lastDetail'
              : lastDetail,
        ),
      );
    }
    if (toDelete.isNotEmpty) {
      if (deleteBatch != null) {
        await deleteBatch(toDelete);
      } else {
        // 默认进回收站软删（可恢复），清空回收站才真删。
        final now = DateTime.now().millisecondsSinceEpoch;
        await SiteRecycleBin.instance.addAll([
          for (final entry in targets)
            if (toDelete.contains(entry.id))
              SiteRecycleEntry(
                id: entry.id,
                name: entry.name,
                zone: 'import',
                group: siteGridAutoAdult(name: entry.name, groupIsAdult: false)
                    ? 'adultFilmOther'
                    : 'video',
                origin: '源检测自动删除',
                deletedAtMs: now,
              ),
        ]);
      }
    }
    return PurgeReport(
      sites: reports,
      cancelled: cancelled,
      networkAbort: networkAbort,
    );
  }
}
