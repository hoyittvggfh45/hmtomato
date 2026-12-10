/// 追番关注 + 观影统计（Momomo79 批2 落壳，纯逻辑层，不碰 IO/鉴权）。
///
/// 行为口径取自技能补充 `references/missav-jable-enhance-logic.md` §3/§5，
/// 代码自写，不搬油猴脚本：
///
/// * 关注 8 类对象：女优 / 男优 / 导演 / 题材 / 发行商 / 厂牌 / 系列 / 标签。
///   查新每 6 小时一轮；首查只建基线、不误报未读；未读角标按新增条目计；
///   查新失败（CF 盾/网络）走降级：不更新基线、不计未读、不报错，
///   下一轮到期再查；同一域名两次查新之间至少隔 [domainCooldown]。
/// * 观影统计：心跳只计有效时长（暂停/缓冲/位置不前进/跳变不计，
///   单次间隔超过 [WatchHeartbeat.maxGap] 不计）；完播 = 位置比 ≥92%
///   或剩余 ≤5 秒或有效观看比 ≥95%；删除墓碑 180 天 / 1200 条防复活。
///
/// 与批6收藏大屏的合并点：关注记录落盘时带 `followKind` + `targetKey`
/// 两个字段（见 [FollowTarget.toMap]）；批6女优收藏箱的记录本身就带
/// 这两个字段，[FollowStore.mergeExternalFollows] 按此口径读入，
/// 本文件不依赖批6任何文件（批6分支未合入本基线）。
library;

/// 关注对象种类（Momomo79 追番 8 类）。
enum FollowKind {
  actress('actress', '女优'),
  actor('actor', '男优'),
  director('director', '导演'),
  genre('genre', '题材'),
  distributor('distributor', '发行商'),
  studio('label', '厂牌'),
  series('series', '系列'),
  tag('tag', '标签');

  const FollowKind(this.key, this.label);

  /// 落盘 / 合并口径的 kind 字符串（与批6 `followKind` 同值域）。
  final String key;

  /// 界面显示名。
  final String label;

  static FollowKind? fromKey(String? key) {
    for (final kind in FollowKind.values) {
      if (kind.key == key) return kind;
    }
    return null;
  }
}

/// 关注目标的身份键归一：去全部空白、小写（与批6女优收藏
/// `nameKey` 同口径，换库/换站 id 漂移也不串）。
String normalizeTargetKey(String raw) =>
    raw.trim().replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// 一条关注的稳定键：`kind:归一键`（落盘键与合并键）。
String followKeyFor(FollowKind kind, String rawKey) =>
    '${kind.key}:${normalizeTargetKey(rawKey)}';

/// 查新一轮拿到的条目：只认稳定 id，标题仅作展示。
class FollowCheckItem {
  const FollowCheckItem({required this.id, this.title = ''});

  final String id;
  final String title;
}

/// 查新结果状态：ok 正常比对；degraded 查新失败（CF 盾/网络），
/// 不更新基线、不计未读、不报错，下一轮到期再查；failed 为
/// 明确的站源错误（同样不更新基线，仅与 degraded 区分展示文案）。
enum FollowCheckStatus { ok, degraded, failed }

class FollowCheckOutcome {
  const FollowCheckOutcome({required this.status, this.items = const []});

  final FollowCheckStatus status;
  final List<FollowCheckItem> items;

  static const degraded = FollowCheckOutcome(status: FollowCheckStatus.degraded);
  static const failed = FollowCheckOutcome(status: FollowCheckStatus.failed);
}

/// 一条追番关注（不可变；查新/已读返回新实例，见 [applyCheck]）。
class FollowTarget {
  const FollowTarget({
    required this.kind,
    required this.targetKey,
    required this.displayName,
    this.site = '',
    this.domain = '',
    this.path = '',
    required this.addedAt,
    this.lastCheckedAt,
    this.lastAttemptAt,
    this.baselineIds = const {},
    this.unreadIds = const {},
    this.degraded = false,
  });

  /// 查新间隔：6 小时（Momomo79 口径）。
  static const checkInterval = Duration(hours: 6);

  /// 同一域名两次查新之间的最短冷却。
  static const domainCooldown = Duration(minutes: 30);

  final FollowKind kind;

  /// 归一后的目标键（合并口径字段 `targetKey`）。
  final String targetKey;
  final String displayName;

  /// 来源站名 / 域名 / 列表路径（查新抓取用；为空表示手动关注未绑定站源）。
  final String site;
  final String domain;
  final String path;

  final DateTime addedAt;

  /// 上次成功查新的时间（首查前为 null，首查只建基线不误报）。
  final DateTime? lastCheckedAt;

  /// 上次查新尝试的时间（含降级/失败轮次，不推进 [checkInterval]）。
  final DateTime? lastAttemptAt;

  /// 基线条目 id 集（首查建好后才有；比对只认 id，不认标题/顺序）。
  final Set<String> baselineIds;

  /// 未读新增条目 id 集（角标数 = 其长度）。
  final Set<String> unreadIds;

  /// 上轮查新是否降级（CF 盾/网络不通），界面只作「暂不可用」提示。
  final bool degraded;

  String get key => followKeyFor(kind, targetKey);
  int get unreadCount => unreadIds.length;
  bool get hasBaseline => baselineIds.isNotEmpty || lastCheckedAt != null;

  bool isCheckDue(DateTime now) =>
      lastCheckedAt == null ||
      now.difference(lastCheckedAt!) >= checkInterval;

  FollowTarget copyWith({
    DateTime? lastCheckedAt,
    DateTime? lastAttemptAt,
    Set<String>? baselineIds,
    Set<String>? unreadIds,
    bool? degraded,
    String? displayName,
    String? site,
    String? domain,
    String? path,
  }) => FollowTarget(
    kind: kind,
    targetKey: targetKey,
    displayName: displayName ?? this.displayName,
    site: site ?? this.site,
    domain: domain ?? this.domain,
    path: path ?? this.path,
    addedAt: addedAt,
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    baselineIds: baselineIds ?? this.baselineIds,
    unreadIds: unreadIds ?? this.unreadIds,
    degraded: degraded ?? this.degraded,
  );

  /// 查新结果应用到关注上，返回新实例。
  ///
  /// * degraded/failed：原样返回（仅更新 [lastAttemptAt]、[degraded]），
  ///   基线与未读一律不动，不误报。
  /// * 首查（无基线）：只建基线，未读为 0，不误报。
  /// * 之后：新增 = 本轮 id − 基线 id；未读累加新增，基线更新为本轮全集。
  FollowTarget applyCheck(FollowCheckOutcome outcome, DateTime now) {
    if (outcome.status != FollowCheckStatus.ok) {
      return copyWith(
        lastAttemptAt: now,
        degraded: outcome.status == FollowCheckStatus.degraded,
      );
    }
    final current = outcome.items.map((item) => item.id).toSet();
    if (!hasBaseline) {
      return copyWith(
        lastCheckedAt: now,
        lastAttemptAt: now,
        baselineIds: current,
        unreadIds: const {},
        degraded: false,
      );
    }
    final fresh = current.difference(baselineIds);
    return copyWith(
      lastCheckedAt: now,
      lastAttemptAt: now,
      baselineIds: current,
      unreadIds: {...unreadIds, ...fresh},
      degraded: false,
    );
  }

  /// 标已读：清空未读（基线不动，下轮只报更新的）。
  FollowTarget markRead() => unreadIds.isEmpty
      ? this
      : copyWith(unreadIds: const {});

  /// 落盘形状：`followKind` + `targetKey` 为与批6合并的约定字段。
  Map<String, dynamic> toMap() => {
    'followKind': kind.key,
    'targetKey': targetKey,
    'displayName': displayName,
    'site': site,
    'domain': domain,
    'path': path,
    'addedAt': addedAt.millisecondsSinceEpoch,
    'lastCheckedAt': lastCheckedAt?.millisecondsSinceEpoch,
    'lastAttemptAt': lastAttemptAt?.millisecondsSinceEpoch,
    'baselineIds': baselineIds.toList(),
    'unreadIds': unreadIds.toList(),
    'degraded': degraded,
  };

  static FollowTarget? fromMap(Map<dynamic, dynamic> raw) {
    final kind = FollowKind.fromKey(raw['followKind']?.toString());
    final targetKey = normalizeTargetKey(raw['targetKey']?.toString() ?? '');
    final addedAtMs = (raw['addedAt'] as num?)?.toInt();
    if (kind == null || targetKey.isEmpty || addedAtMs == null) return null;
    DateTime? atMs(num? ms) => ms == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    Set<String> ids(dynamic value) => value is Iterable
        ? {for (final e in value) e.toString()}
        : const <String>{};
    return FollowTarget(
      kind: kind,
      targetKey: targetKey,
      displayName: (raw['displayName']?.toString() ?? '').trim().isEmpty
          ? targetKey
          : raw['displayName'].toString().trim(),
      site: raw['site']?.toString() ?? '',
      domain: raw['domain']?.toString() ?? '',
      path: raw['path']?.toString() ?? '',
      addedAt: DateTime.fromMillisecondsSinceEpoch(addedAtMs),
      lastCheckedAt: atMs(raw['lastCheckedAt'] as num?),
      lastAttemptAt: atMs(raw['lastAttemptAt'] as num?),
      baselineIds: ids(raw['baselineIds']),
      unreadIds: ids(raw['unreadIds']),
      degraded: raw['degraded'] == true,
    );
  }
}

/// 全部关注的未读总数（我的页角标用）。
int totalUnread(Iterable<FollowTarget> targets) =>
    targets.fold(0, (sum, target) => sum + target.unreadCount);

/// 按域名冷却：同一域名两次查新至少隔 [FollowTarget.domainCooldown]。
/// [lastByDomain] 为域名 → 上次查新尝试时间。
bool canCheckDomain(
  String domain,
  Map<String, DateTime> lastByDomain,
  DateTime now,
) {
  if (domain.isEmpty) return true;
  final last = lastByDomain[domain];
  if (last == null) return true;
  return now.difference(last) >= FollowTarget.domainCooldown;
}

// ── 观影统计 ──────────────────────────────────────────────────────────

/// 播放心跳：只计有效观看时长。
///
/// 调用方每轮进度 tick 调一次 [tick]；暂停/缓冲/位置不前进
/// （挂机卡住）/跳变（seek）/单次间隔超 [maxGap] 的 tick 不计入。
/// 与两全屏播放器原有内联累计（暂停/缓冲排除、间隔 ≤6 秒）同口径，
/// 再补「位置不前进不计」与「seek 跳变不计」两条。
class WatchHeartbeat {
  /// 单次 tick 间隔上限：超过视为后台/挂机回来，不补计。
  static const maxGap = Duration(seconds: 6);

  /// seek 判据容差：前进超过 4 倍速 + 本容差视为跳变（倍速播放
  /// 本身仍按墙钟累计，不按位置倍数计）。
  static const positionToleranceSeconds = 2.0;

  DateTime? _lastAt;
  double? _lastPosition;
  double _pending = 0;
  double _totalCredited = 0;

  /// 本轮未落盘的有效秒数（调 [drain] 取走并清零）。
  double get pending => _pending;

  /// 自创建以来累计的有效秒数（不随 [drain] 清零，供完播
  /// 「有效观看比 ≥95%」那条判据用）。
  double get totalCredited => _totalCredited;

  /// 一次进度 tick。返回本次计入的有效秒数（0 表示未计）。
  double tick({
    required DateTime at,
    required double positionSeconds,
    required bool playing,
  }) {
    final lastAt = _lastAt;
    final lastPosition = _lastPosition;
    _lastAt = at;
    _lastPosition = positionSeconds;
    if (!playing || lastAt == null || lastPosition == null) return 0;
    final elapsed = at.difference(lastAt).inMilliseconds / 1000.0;
    if (elapsed <= 0 || elapsed > maxGap.inSeconds) return 0;
    final moved = positionSeconds - lastPosition;
    // 位置没前进（挂机/卡住/暂停后恢复的首 tick）不计；
    // 前进超过 4 倍速 + 容差视为 seek 跳变，不计这段。
    if (moved <= 0 || moved > elapsed * 4 + positionToleranceSeconds) {
      return 0;
    }
    _pending += elapsed;
    _totalCredited += elapsed;
    return elapsed;
  }

  /// 取走本轮有效秒数并清零（落盘用）。
  double drain() {
    final seconds = _pending;
    _pending = 0;
    return seconds;
  }

  void reset() {
    _lastAt = null;
    _lastPosition = null;
    _pending = 0;
    _totalCredited = 0;
  }
}

/// 完播判定（Momomo79 口径 + 记忆播放同口径）：
///
/// * 位置比 ≥92%，或剩余 ≤5 秒，或有效观看比 ≥95%。
/// * 时长未知（≤0）一律不算完播，不编造。
bool isCompleted({
  required double positionSeconds,
  required double durationSeconds,
  double effectiveSeconds = 0,
}) {
  if (durationSeconds <= 0 || positionSeconds < 0) return false;
  final ratio = positionSeconds / durationSeconds;
  if (ratio >= 0.92) return true;
  if (durationSeconds - positionSeconds <= 5) return true;
  if (effectiveSeconds > 0 && effectiveSeconds / durationSeconds >= 0.95) {
    return true;
  }
  return false;
}

/// 删除墓碑：用户删掉的观影条目记墓碑，同步/重导不再把它复活。
///
/// 保留 180 天、上限 1200 条（Momomo79 口径）；超限先淘汰最旧的，
/// 过期条目在 [prune] 与 [contains] 里都不算数。
class WatchTombstones {
  static const retention = Duration(days: 180);
  static const maxEntries = 1200;

  /// 内容 id → 删除时间（毫秒）。
  final Map<String, int> deletedAtMs;

  WatchTombstones([Map<String, int>? deletedAtMs])
    : deletedAtMs = Map<String, int>.from(deletedAtMs ?? {});

  void record(String id, DateTime at) {
    if (id.isEmpty) return;
    deletedAtMs[id] = at.millisecondsSinceEpoch;
    prune(at);
  }

  bool contains(String id, DateTime now) {
    final at = deletedAtMs[id];
    if (at == null) return false;
    if (now.millisecondsSinceEpoch - at > retention.inMilliseconds) {
      return false;
    }
    return true;
  }

  /// 删过期 + 超 1200 条淘汰最旧。返回删掉的条数。
  int prune(DateTime now) {
    final cutoff = now.millisecondsSinceEpoch - retention.inMilliseconds;
    final before = deletedAtMs.length;
    deletedAtMs.removeWhere((_, at) => at <= cutoff);
    if (deletedAtMs.length > maxEntries) {
      final entries = deletedAtMs.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final entry in entries.take(deletedAtMs.length - maxEntries)) {
        deletedAtMs.remove(entry.key);
      }
    }
    return before - deletedAtMs.length;
  }

  Map<String, dynamic> toMap() => {'deletedAtMs': Map<String, int>.from(deletedAtMs)};

  static WatchTombstones fromMap(Map<dynamic, dynamic>? raw) {
    if (raw == null) return WatchTombstones();
    final stored = raw['deletedAtMs'];
    if (stored is! Map) return WatchTombstones();
    return WatchTombstones({
      for (final e in stored.entries)
        e.key.toString(): (e.value as num?)?.toInt() ?? 0,
    });
  }
}

/// 观影聚合（供批6观影大屏的覆盖注入点用：批6 `WatchDashboardInput`
/// 的 `totalSecondsOverride` / `daySecondsOverride` /
/// `completedIdsOverride` 三个字段名即本类的三个键）。
///
/// * 只算视频类（kind 为 film/video/drama，或对不上历史视频条目的不计，
///   与批6口径一致；阅读时长不混入）。
/// * 同一作品多条历史按统计身份去重留最新；墓碑内的 id 不计。
class WatchStatsSummary {
  const WatchStatsSummary({
    required this.totalSeconds,
    required this.completedIds,
    required this.daySeconds,
  });

  /// 视频有效总秒数（日桶求和）。
  final double totalSeconds;

  /// 完播作品统计身份集。
  final Set<String> completedIds;

  /// 视频类日桶（`yyyy-MM-dd` → 秒），与批6 `daySecondsOverride` 同形。
  final Map<String, double> daySeconds;
}

/// 历史快照 + 实测时长日桶 → 观影聚合。
///
/// [daySeconds] 为 `readTimeSnapshot()` 的值（`yyyy-MM-dd` → `{id: 秒}`，
/// 见 LibraryStore）；[kindById] 为统计身份 → kind（缺失时按历史条目
/// kind 判断；两者都没有的条目不计总时长，只参与完播去重）。
WatchStatsSummary summarizeForDashboard({
  required List<Map<String, dynamic>> history,
  required Map<String, Map<String, double>> daySeconds,
  required Map<String, String> kindById,
  WatchTombstones? tombstones,
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  const videoKinds = {'film', 'video', 'drama'};
  final videoDaySeconds = <String, double>{};
  var total = 0.0;
  // 每身份累计有效秒数（供完播「有效观看比 ≥95%」那条判据用；
  // 与总时长同一口径：墓碑内身份不计）。
  final effectiveById = <String, double>{};
  for (final dayEntry in daySeconds.entries) {
    var dayTotal = 0.0;
    for (final idEntry in dayEntry.value.entries) {
      final id = idEntry.key;
      if (tombstones?.contains(id, at) ?? false) continue;
      if (videoKinds.contains(kindById[id])) dayTotal += idEntry.value;
      effectiveById[id] = (effectiveById[id] ?? 0) + idEntry.value;
    }
    if (dayTotal > 0) {
      videoDaySeconds[dayEntry.key] = dayTotal;
      total += dayTotal;
    }
  }
  // 完播：同一作品多条历史按统计身份去重留最新（历史快照已按时间倒序）。
  final seen = <String>{};
  final completed = <String>{};
  for (final entry in history) {
    final id = (entry['contentId'] ?? entry['id'])?.toString() ?? '';
    if (id.isEmpty || !seen.add(id)) continue;
    if (tombstones?.contains(id, at) ?? false) continue;
    final kind = entry['kind']?.toString() ?? kindById[id] ?? '';
    if (!videoKinds.contains(kind)) continue;
    final position = (entry['position'] as num?)?.toDouble() ?? 0;
    final duration = (entry['duration'] as num?)?.toDouble() ?? 0;
    if (isCompleted(
      positionSeconds: position,
      durationSeconds: duration,
      effectiveSeconds: effectiveById[id] ?? 0,
    )) {
      completed.add(id);
    }
  }
  return WatchStatsSummary(
    totalSeconds: total,
    completedIds: completed,
    daySeconds: videoDaySeconds,
  );
}
