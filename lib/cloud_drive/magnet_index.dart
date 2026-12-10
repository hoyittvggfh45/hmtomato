/// 磁力自动索引 + 一键离线（12.80 批，用户 2026-12-10 12:44 令）。
///
/// 统一的 MagnetIndex：自动识别文本/页面里的 `magnet:?xt=urn:btih:`
/// 链接，建索引列表（番号/标题/来源/状态），索引页一键提交 115
/// 离线下载，离线额度上限 1500 条。
///
/// 去重口径（与剪贴板/TG 机器人共用同一套，不另起一套）：
/// - 指纹：[offlineLinkFingerprint]（磁力认 infohash）+ 本地指纹表
///   [SubmittedOfflineLinks]（见 auto_offline.dart），提交前再查
///   115 离线任务（按 infohash）——已在离线中/已离线过的一律跳过，
///   只提交未离线过的。**不依赖网盘侧去重覆盖**（用户 2026-12-10
///   确认：网盘不会去重覆盖）。
/// - 索引内去重：同一番号多条磁力只留一条，优先已离线过的那条，
///   其次清晰度高的那条；无番号的仍按 infohash 去重。
///
/// 额度口径：上限 1500 条，计数优先取 115 侧离线任务总数
/// （[Pan115OfflineClient.listTasksTotal]）；取不到总数时以本地
/// 已提交指纹表计数为准，[MagnetIndexQuota.sourceLabel] 明示口径。
/// 到上限时一键离线停止并提示「离线额度已满（1500/1500），
/// 请先清理/等完成」，不重复提交已在离线中的。
///
/// 后台索引：[MagnetIndexBackgroundCollector] 只在后台跑（调用方
/// unawaited，不挡界面、不抛错）；全局搜索跑完后把结果文本喂给
/// 它，已索引的磁力按本次搜索词匹配后在搜索页列出来。
///
/// 只做判定、编排与存取，不碰 BuildContext、不碰鉴权：登录判据、
/// 提交、任务/配额都由调用方注入（生产走引擎 + 指纹表，测试注
/// 入假件）。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_models.dart' show canonicalAvCodeKey;
import 'auto_offline.dart';
import 'cloud_115_offline.dart';
import 'magnet_offline.dart';

/// 离线额度上限（条，用户令）。
const magnetIndexQuotaLimit = 1500;

/// 索引条目状态。
enum MagnetIndexStatus {
  /// 待离线（未提交、未在离线中）。
  pending,

  /// 本轮/此前已提交成功。
  submitted,

  /// 已在 115 离线中或已离线过（指纹表/任务里有）：跳过，不重交。
  alreadyOffline,

  /// 提交失败（[MagnetIndexEntry.failureMessage] 带中文原因）。
  failed,
}

/// 一条索引：番号/标题/来源/状态 + 磁力本身。
class MagnetIndexEntry {
  const MagnetIndexEntry({
    required this.url,
    required this.infoHash,
    required this.code,
    required this.codeKey,
    required this.title,
    required this.source,
    this.status = MagnetIndexStatus.pending,
    this.failureMessage = '',
  });

  /// 磁力链接原文。
  final String url;

  /// infohash（小写；取不到为空，无番号时去重仍靠它）。
  final String infoHash;

  /// 番号显示形（如 SSIS-123；无番号为空）。
  final String code;

  /// 番号归一键（[canonicalAvCodeKey]；无番号为空）。
  final String codeKey;

  /// 标题（磁力 dn 参数优先，其次调用方给的标题）。
  final String title;

  /// 来源（全局搜索/离线页批量粘贴/详情页磁力行/剪贴板/TG 收件箱…）。
  final String source;

  final MagnetIndexStatus status;

  /// 失败时的中文原因（status 为 failed 时有值）。
  final String failureMessage;

  /// 本条在共享指纹表里的键（与剪贴板/TG 同一算法）。
  String get fingerprint => offlineLinkFingerprint(url);

  MagnetIndexEntry copyWith({
    MagnetIndexStatus? status,
    String? failureMessage,
  }) => MagnetIndexEntry(
    url: url,
    infoHash: infoHash,
    code: code,
    codeKey: codeKey,
    title: title,
    source: source,
    status: status ?? this.status,
    failureMessage: failureMessage ?? this.failureMessage,
  );

  Map<String, dynamic> toJson() => {
    'url': url,
    'infoHash': infoHash,
    'code': code,
    'codeKey': codeKey,
    'title': title,
    'source': source,
    'status': status.name,
    'failureMessage': failureMessage,
  };

  static MagnetIndexEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final url = (value['url'] ?? '').toString();
    if (url.isEmpty) return null;
    MagnetIndexStatus status;
    try {
      status = MagnetIndexStatus.values.byName(
        (value['status'] ?? '').toString(),
      );
    } catch (_) {
      status = MagnetIndexStatus.pending;
    }
    return MagnetIndexEntry(
      url: url,
      infoHash: (value['infoHash'] ?? '').toString(),
      code: (value['code'] ?? '').toString(),
      codeKey: (value['codeKey'] ?? '').toString(),
      title: (value['title'] ?? '').toString(),
      source: (value['source'] ?? '').toString(),
      status: status,
      failureMessage: (value['failureMessage'] ?? '').toString(),
    );
  }
}

/// 清晰度档：只看标题/dn 里的分辨率词（2160/4K > 1080 > 720 >
/// 480/SD > 未注明），索引内同一番号多条时高的胜出。
int magnetClarityRank(String title) {
  final text = title.toUpperCase();
  if (text.contains('2160') || text.contains('4K') || text.contains('UHD')) {
    return 4;
  }
  if (text.contains('1080') || text.contains('FHD')) return 3;
  if (text.contains('720') || text.contains(' HD')) return 2;
  if (text.contains('480') || text.contains('360') || text.contains(' SD')) {
    return 1;
  }
  return 0;
}

/// 明显不是番号的字母前缀（分辨率/编码/发布组词，照
/// cloud_115_offline 的屏蔽表口径）。
const _magnetCodeBlockedPrefixes = {
  'H264',
  'H265',
  'X264',
  'X265',
  'HEVC',
  'AVC',
  'AAC',
  'MP4',
  'MKV',
  'WEB',
  'DL',
  'BD',
  'HD',
  'SD',
  'FHD',
  'UHD',
  'FPS',
  'GB',
  'MB',
  'VOL',
  'PART',
  'CD',
  'XVID',
  'DIVX',
  'BLURAY',
  'DTS',
  'AC3',
  'SDR',
  'HDR',
  'DV',
  'HLG',
  'DDP',
  'EAC3',
  'TRUEHD',
  'ATMOS',
  'DOLBY',
  'REMUX',
  'AV1',
  'VVC',
};

/// 从标题/dn 文本里找番号：FC2-PPV-数字优先，其次
/// 字母 2–6 位 + 数字 2–7 位（SSIS-123 / ABW123 / HMNF-071）。
/// 找不到回 ''；只认含字母又含数字、规范键 ≥3 位的候选，
/// 屏蔽表里的分辨率/编码词不算番号。
String magnetIndexCodeOf(String text) {
  final fc2 = RegExp(
    r'FC2[-_ ]?PPV[-_ ]?(\d{5,7})',
    caseSensitive: false,
  ).firstMatch(text);
  if (fc2 != null) return 'FC2-PPV-${fc2.group(1)!}';
  final pattern = RegExp(r'[A-Za-z]{2,6}[-_ ]?\d{2,7}');
  for (final m in pattern.allMatches(text)) {
    final raw = m.group(0)!;
    final letters = raw.replaceAll(RegExp(r'[^A-Za-z]'), '').toUpperCase();
    if (_magnetCodeBlockedPrefixes.contains(letters)) continue;
    if (_magnetCodeBlockedPrefixes.contains(
      letters.replaceAll(RegExp(r'\d+$'), ''),
    )) {
      continue;
    }
    final key = canonicalAvCodeKey(raw);
    if (key.length < 3) continue;
    if (!RegExp(r'[A-Z]').hasMatch(key)) continue;
    if (!RegExp(r'[0-9]').hasMatch(key)) continue;
    // 展示形：字母大写 + 数字，保留原串的横杠（SSIS-123）。
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    final dashed = raw.contains('-') || raw.contains('_');
    return dashed ? '$letters-$digits' : '$letters$digits';
  }
  return '';
}

/// 磁力 dn 参数（URL 解码后）；没有回 ''。
String magnetDisplayNameOf(String url) {
  final uri = Uri.tryParse(url.trim());
  final dn = uri?.queryParameters['dn'] ?? '';
  return dn.trim();
}

/// 从一段文本识别磁力并建成索引条目：提取走批量粘贴同一套
/// [extractMagnetLinks]（混合文本/多条/尾随标点剥掉/纯哈希转
/// 磁力）；番号从 dn 参数取，取不到用调用方给的 [title]。
List<MagnetIndexEntry> indexMagnetsFromText(
  String text, {
  required String source,
  String title = '',
}) {
  final entries = <MagnetIndexEntry>[];
  for (final link in extractMagnetLinks(text)) {
    final dn = magnetDisplayNameOf(link);
    final displayTitle = dn.isNotEmpty ? dn : title;
    final code = magnetIndexCodeOf(dn.isNotEmpty ? dn : '$title $link');
    entries.add(
      MagnetIndexEntry(
        url: link,
        infoHash: pan115InfoHashOf(link),
        code: code,
        codeKey: code.isEmpty ? '' : canonicalAvCodeKey(code),
        title: displayTitle,
        source: source,
      ),
    );
  }
  return entries;
}

/// 索引内去重（只留一条）：
/// - 有番号：按番号归一键分组，组内优先已离线过的那条（指纹在
///   [submittedFingerprints] 里），其次清晰度高者，再同则先到者；
/// - 无番号：按 infohash 分组，只留先到者（infohash 为空的按整链）。
/// 保持各组首次出现的顺序。
List<MagnetIndexEntry> dedupeMagnetEntries(
  List<MagnetIndexEntry> entries, {
  Set<String> submittedFingerprints = const {},
}) {
  final groups = <String, List<MagnetIndexEntry>>{};
  final order = <String>[];
  for (final entry in entries) {
    final key = entry.codeKey.isNotEmpty
        ? 'code:${entry.codeKey}'
        : 'hash:${entry.infoHash.isNotEmpty ? entry.infoHash : entry.url.toLowerCase()}';
    if (!groups.containsKey(key)) {
      groups[key] = [];
      order.add(key);
    }
    groups[key]!.add(entry);
  }
  final out = <MagnetIndexEntry>[];
  for (final key in order) {
    final group = groups[key]!;
    MagnetIndexEntry best = group.first;
    for (final candidate in group.skip(1)) {
      final bestSubmitted = submittedFingerprints.contains(best.fingerprint);
      final candidateSubmitted = submittedFingerprints.contains(
        candidate.fingerprint,
      );
      if (candidateSubmitted && !bestSubmitted) {
        best = candidate;
        continue;
      }
      if (bestSubmitted == candidateSubmitted) {
        // 有番号组内才比清晰度；无番号组只留先到者。
        if (best.codeKey.isNotEmpty &&
            magnetClarityRank(candidate.title) >
                magnetClarityRank(best.title)) {
          best = candidate;
        }
      }
    }
    out.add(best);
  }
  return out;
}

/// 索引持久化（SharedPreferences JSON 列表，上限 2000 条、超了
/// 丢最旧的；条目本身只含磁力/番号/标题/来源/状态，不含正文）。
class MagnetIndexStore {
  MagnetIndexStore._shared() : _prefs = null;

  static const prefsKey = 'magnet_index_entries_115_v1';
  static const cap = 2000;

  static final MagnetIndexStore shared = MagnetIndexStore._shared();

  final SharedPreferences? _prefs;

  Future<SharedPreferences> _store() async =>
      _prefs ?? SharedPreferences.getInstance();

  /// 读全部索引条目（坏行跳过；读不到回空，不抛）。
  Future<List<MagnetIndexEntry>> load() async {
    try {
      final prefs = await _store();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (MagnetIndexEntry.fromJson(row) != null)
            MagnetIndexEntry.fromJson(row)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<MagnetIndexEntry> entries) async {
    try {
      final prefs = await _store();
      final capped = entries.length > cap
          ? entries.sublist(entries.length - cap)
          : entries;
      await prefs.setString(
        prefsKey,
        jsonEncode([for (final e in capped) e.toJson()]),
      );
    } catch (_) {
      // 索引落不下不挡主流程。
    }
  }

  /// 存入一批条目：先与库内合并、按番号/infohash 去重（已离线
  /// 过的优先保留），再落盘。回新增条数。
  Future<int> addEntries(List<MagnetIndexEntry> entries) async {
    if (entries.isEmpty) return 0;
    try {
      final current = await load();
      final before = current.length;
      final merged = dedupeMagnetEntries([
        ...current,
        ...entries,
      ], submittedFingerprints: await _submittedFingerprints());
      await _save(merged);
      return merged.length - before < 0 ? 0 : merged.length - before;
    } catch (_) {
      return 0;
    }
  }

  /// 从一段文本识别磁力并入库（来源标注调用方：全局搜索/离线页
  /// 批量粘贴/详情页磁力行/剪贴板/TG 收件箱…）。回新增条数。
  Future<int> addFromText(
    String text, {
    required String source,
    String title = '',
  }) async {
    return addEntries(indexMagnetsFromText(text, source: source, title: title));
  }

  /// 更新若干条目的状态（按指纹匹配，找不到的跳过）。
  Future<void> updateStatuses(List<MagnetIndexEntry> updated) async {
    if (updated.isEmpty) return;
    try {
      final current = await load();
      final byFingerprint = {for (final e in updated) e.fingerprint: e};
      var changed = false;
      final next = <MagnetIndexEntry>[];
      for (final entry in current) {
        final replacement = byFingerprint[entry.fingerprint];
        if (replacement != null) {
          next.add(replacement);
          changed = true;
        } else {
          next.add(entry);
        }
      }
      if (changed) await _save(next);
    } catch (_) {}
  }

  /// 按本次搜索词匹配已索引条目：番号键命中优先（查词像番号时
  /// 只比番号键），否则标题含查词；空词回空。
  Future<List<MagnetIndexEntry>> matching(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final entries = await load();
    final codeKey = canonicalAvCodeKey(q);
    final looksLikeCode =
        codeKey.length >= 3 &&
        RegExp(r'[A-Z]').hasMatch(codeKey) &&
        RegExp(r'[0-9]').hasMatch(codeKey);
    if (looksLikeCode) {
      final hits = entries
          .where(
            (e) =>
                e.codeKey.isNotEmpty &&
                (e.codeKey == codeKey || e.codeKey.contains(codeKey)),
          )
          .toList();
      if (hits.isNotEmpty) return hits;
    }
    final lower = q.toLowerCase();
    return entries
        .where(
          (e) =>
              e.title.toLowerCase().contains(lower) ||
              e.code.toLowerCase().contains(lower),
        )
        .toList();
  }

  Future<void> clear() async {
    try {
      final prefs = await _store();
      await prefs.remove(prefsKey);
    } catch (_) {}
  }

  Future<Set<String>> _submittedFingerprints() async {
    try {
      final prefs = await _store();
      return (prefs.getStringList(SubmittedOfflineLinks.prefsKey) ??
              const <String>[])
          .toSet();
    } catch (_) {
      return const {};
    }
  }
}

/// 额度计数口径。
enum MagnetIndexQuotaSource {
  /// 115 侧离线任务总数（任务列表接口返回的总数）。
  tasksTotal,

  /// 115 总数取不到：本地已提交指纹表计数。
  localFingerprints,
}

/// 离线额度：已用/上限/口径。
class MagnetIndexQuota {
  const MagnetIndexQuota({
    required this.used,
    required this.source,
    this.limit = magnetIndexQuotaLimit,
  });

  final int used;
  final MagnetIndexQuotaSource source;
  final int limit;

  int get remaining => (limit - used).clamp(0, limit);
  bool get isFull => used >= limit;

  /// 上屏口径（取不到 115 总数时必须明示是本地计数）。
  String get sourceLabel => switch (source) {
    MagnetIndexQuotaSource.tasksTotal => '口径：115 离线任务总数',
    MagnetIndexQuotaSource.localFingerprints => '口径：本地已提交计数（115 任务总数取不到）',
  };

  String get label => '离线额度：$used/$limit（$sourceLabel）';
}

/// 额度解析：优先 115 侧离线任务总数，取不到（null/≤0）时以
/// 本地已提交指纹表计数为准，并明示口径。
Future<MagnetIndexQuota> resolveMagnetIndexQuota({
  required Future<int?> Function() tasksTotal,
  required Future<int> Function() localSubmittedCount,
}) async {
  int? total;
  try {
    total = await tasksTotal();
  } catch (_) {
    total = null;
  }
  if (total != null && total > 0) {
    return MagnetIndexQuota(
      used: total,
      source: MagnetIndexQuotaSource.tasksTotal,
    );
  }
  var local = 0;
  try {
    local = await localSubmittedCount();
  } catch (_) {
    local = 0;
  }
  return MagnetIndexQuota(
    used: local,
    source: MagnetIndexQuotaSource.localFingerprints,
  );
}

/// 一键离线的逐条结果。
class MagnetIndexSubmitItem {
  const MagnetIndexSubmitItem(this.entry, this.ok, this.message);

  final MagnetIndexEntry entry;
  final bool ok;
  final String message;
}

/// 一键离线汇总。
class MagnetIndexOneClickResult {
  const MagnetIndexOneClickResult({
    required this.submitted,
    required this.alreadyOffline,
    required this.failed,
    required this.stoppedByQuota,
    required this.quota,
    required this.entries,
    this.blockedReason = '',
  });

  /// 本轮新提交成功的条数。
  final int submitted;

  /// 已在离线中/已离线过、跳过未提交的条数。
  final int alreadyOffline;

  /// 提交失败的条目（带中文原因）。
  final List<MagnetIndexSubmitItem> failed;

  /// 是否因额度满而中途停止。
  final bool stoppedByQuota;

  /// 本轮用的额度快照。
  final MagnetIndexQuota quota;

  /// 跑完后的全部条目（带更新后的状态，可直接回写索引库）。
  final List<MagnetIndexEntry> entries;

  /// 被拦下的原因（开关关/未登录时有值，[message] 直接回它）。
  final String blockedReason;

  static const quotaFullMessage = '离线额度已满（1500/1500），请先清理/等完成';

  /// 上屏汇总：成功/已离线/失败 + 额度满提示。
  String get message {
    if (blockedReason.isNotEmpty) return blockedReason;
    final parts = <String>[];
    if (submitted > 0) parts.add('已提交 $submitted 条');
    if (alreadyOffline > 0) parts.add('已在离线中/已离线过 $alreadyOffline 条');
    if (failed.isNotEmpty) parts.add('失败 ${failed.length} 条');
    if (parts.isEmpty && !stoppedByQuota) parts.add('没有可提交的磁力');
    var text = parts.join('，');
    if (stoppedByQuota) {
      text = text.isEmpty ? quotaFullMessage : '$text；$quotaFullMessage';
    }
    return text;
  }
}

/// 一键离线编排器：索引内先按番号去重（只留一条），提交前逐条
/// 查共享指纹表 + 115 离线任务——已在离线中/已离线过跳过，只
/// 提交未离线过的；失败带中文原因、不挡其余；额度满即停。
class MagnetIndexOneClick {
  MagnetIndexOneClick({
    required this.isEnabled,
    required this.isLoggedIn,
    required this.wasSubmitted,
    required this.markSubmitted,
    required this.taskHasInfoHash,
    required this.submit,
    required this.resolveQuota,
  });

  /// 「磁力索引」开关（默认开）。
  final Future<bool> Function() isEnabled;

  /// 115 是否已登入。
  final Future<bool> Function() isLoggedIn;

  /// 本地指纹表里有没有这条（共享指纹表，与剪贴板/TG 同一张）。
  final Future<bool> Function(String fingerprint) wasSubmitted;

  /// 把指纹记进本地表。
  final Future<void> Function(String fingerprint) markSubmitted;

  /// 115 离线任务里有没有这个 infohash。
  final Future<bool> Function(String infoHash) taskHasInfoHash;

  /// 提交一条磁力到 115 离线下载。
  final Future<Pan115SubmitResult> Function(String url) submit;

  /// 解析本轮额度（115 总数优先，取不到走本地计数）。
  final Future<MagnetIndexQuota> Function() resolveQuota;

  static const disabledMessage = '磁力索引已关闭';
  static const notLoggedInMessage = '未登录 115 网盘，请先登录再一键离线';

  Future<MagnetIndexOneClickResult> run(
    List<MagnetIndexEntry> entries, {
    void Function(int done, int total, MagnetIndexSubmitItem item)? onProgress,
  }) async {
    final quota = await resolveQuota();
    bool enabled;
    try {
      enabled = await isEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!enabled) {
      return MagnetIndexOneClickResult(
        submitted: 0,
        alreadyOffline: 0,
        failed: const [],
        stoppedByQuota: false,
        quota: quota,
        entries: entries,
        blockedReason: disabledMessage,
      );
    }
    bool loggedIn;
    try {
      loggedIn = await isLoggedIn();
    } catch (_) {
      loggedIn = false;
    }
    if (!loggedIn) {
      return MagnetIndexOneClickResult(
        submitted: 0,
        alreadyOffline: 0,
        failed: const [],
        stoppedByQuota: false,
        quota: quota,
        entries: entries,
        blockedReason: notLoggedInMessage,
      );
    }
    // 先查每条的已提交态（供去重「优先已离线过的那条」用），再
    // 按番号去重只留一条。
    final submittedSet = <String>{};
    for (final entry in entries) {
      try {
        if (await wasSubmitted(entry.fingerprint)) {
          submittedSet.add(entry.fingerprint);
        }
      } catch (_) {}
    }
    final deduped = dedupeMagnetEntries(
      entries,
      submittedFingerprints: submittedSet,
    );
    var submitted = 0;
    var alreadyOffline = 0;
    var stoppedByQuota = quota.isFull;
    final failed = <MagnetIndexSubmitItem>[];
    final next = <MagnetIndexEntry>[];
    var done = 0;
    for (final entry in deduped) {
      done++;
      // 已离线过的不占额度、不提交。
      var inTasks = false;
      if (entry.infoHash.isNotEmpty) {
        try {
          inTasks = await taskHasInfoHash(entry.infoHash);
        } catch (_) {
          inTasks = false;
        }
      }
      if (submittedSet.contains(entry.fingerprint) || inTasks) {
        alreadyOffline++;
        final item = MagnetIndexSubmitItem(entry, true, '已在离线中/已离线过');
        next.add(entry.copyWith(status: MagnetIndexStatus.alreadyOffline));
        onProgress?.call(done, deduped.length, item);
        continue;
      }
      // 额度满即停：不再提交其余条目。
      if (quota.used + submitted >= magnetIndexQuotaLimit) {
        stoppedByQuota = true;
        next.add(entry);
        onProgress?.call(
          done,
          deduped.length,
          MagnetIndexSubmitItem(entry, false, '额度已满，未提交'),
        );
        continue;
      }
      MagnetIndexSubmitItem item;
      try {
        final result = await submit(entry.url);
        if (result.ok) {
          submitted++;
          try {
            await markSubmitted(entry.fingerprint);
          } catch (_) {}
          item = MagnetIndexSubmitItem(
            entry,
            true,
            MagnetOfflineSubmitter.successMessage,
          );
          next.add(entry.copyWith(status: MagnetIndexStatus.submitted));
        } else {
          item = MagnetIndexSubmitItem(
            entry,
            false,
            MagnetOfflineSubmitter.genericFailureMessage,
          );
          next.add(
            entry.copyWith(
              status: MagnetIndexStatus.failed,
              failureMessage: item.message,
            ),
          );
          failed.add(item);
        }
      } catch (e) {
        final reason = MagnetOfflineSubmitter.failureMessageOf(e);
        item = MagnetIndexSubmitItem(entry, false, reason);
        next.add(
          entry.copyWith(
            status: MagnetIndexStatus.failed,
            failureMessage: reason,
          ),
        );
        failed.add(item);
      }
      onProgress?.call(done, deduped.length, item);
    }
    return MagnetIndexOneClickResult(
      submitted: submitted,
      alreadyOffline: alreadyOffline,
      failed: failed,
      stoppedByQuota: stoppedByQuota,
      quota: quota,
      entries: next,
    );
  }
}

/// 后台索引收集器：只在后台跑（调用方 unawaited，不挡界面）；
/// 开关关/在飞/异常时静默跳过，绝不抛到调用方。
class MagnetIndexBackgroundCollector {
  MagnetIndexBackgroundCollector._();

  static bool _running = false;

  /// 把若干段结果文本里的磁力收进索引库（来源标注调用方）。
  /// 同一时刻只跑一轮，多余的调用直接丢弃（不排队、不重收）。
  static Future<void> collect({
    required List<String> texts,
    required String source,
    required Future<bool> Function() isEnabled,
    MagnetIndexStore? store,
  }) async {
    if (_running) return;
    _running = true;
    try {
      bool enabled;
      try {
        enabled = await isEnabled();
      } catch (_) {
        return;
      }
      if (!enabled) return;
      final target = store ?? MagnetIndexStore.shared;
      for (final text in texts) {
        if (text.isEmpty) continue;
        await target.addFromText(text, source: source);
      }
    } catch (_) {
      // 后台索引失败不打扰、不抛。
    } finally {
      _running = false;
    }
  }
}
