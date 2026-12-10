/// 收藏大屏 / 女优收藏 / 观影大屏的纯逻辑层（Momomo79 14 模块批 6，
/// 只取行为自写）。
///
/// 数据口径（本批只做展示层 + 收藏域）：
/// - 收藏 = 现有 [ShelfStore] 书架记录（手动收藏 + 历史自动入架），
/// 本文件只吃页面映射好的 [FavEntry]，不碰存储；
/// - 女优收藏 = [ActressFavStore] 新收藏域（见 actress_fav_store.dart），
/// 本文件只做排序/搜索；
/// - 观影 = 现有历史（LibraryStore.historySnapshot）+ 实测时长日桶
/// （readTimeSnapshot，PlayerHistory 的 watchedSeconds 累计）+
/// 记忆播放位置（history 的 position/duration/progress）。
///
/// 观影统计数据层（心跳有效时长、
/// 完播判定细化、删除墓碑、容量淘汰）另批实现，本批不重复实现。
/// 合并时统计批只需提供一个 [WatchStatsSource] 实现（或直接喂
/// [WatchDashboardInput] 的等价字段），大屏展示层零改动：
/// - 总时长：现口径 = readTime 日桶里视频类秒数之和；统计批换成
/// 心跳有效时长（排除挂机暂停）后经 [WatchDashboardInput.totalSecondsOverride]
/// / 日桶覆盖注入；
/// - 完播：现口径 = position/duration ≥ 92% 或剩 ≤5 秒（与
/// PlaybackResume.finished 同口径）；统计批的「≥92% 或观看比 ≥95%」
/// 判定结果经 [WatchDashboardInput.completedIdsOverride] 注入；
/// - 常看女优/标签：现口径从历史条目的 author/actress/tags/categories
/// 字段 + 收藏记录的 author/badge/categories 补位聚合（历史写入面
/// 目前多数不带女优/标签，缺口如实标注）；统计批在心跳落盘时带上
/// 女优/标签后，本聚合自动变准，展示层不用改。
library;

import '../models/media_item.dart';
import '../models/reading_stats.dart' show readingDayKey;
import 'follow_stats.dart' show WatchStatsSummary, isCompleted;

// ---------------------------------------------------------------------------
// 收藏大屏：筛选 / 排序 / 搜索
// ---------------------------------------------------------------------------

/// 一条收藏（页面从 ShelfRecord 映射；纯逻辑不依赖存储层）。
class FavEntry {
  const FavEntry({
    required this.item,
    required this.addedAt,
    this.auto = false,
  });

  final MediaItem item;
  final DateTime addedAt;

  /// 历史自动入架（非手动收藏）。
  final bool auto;

  /// 批量管理/去重的稳定键，与 ShelfStore.keyOf 同形。
  String get key => '${item.kind}:${item.seriesId ?? item.id}';
}

/// 收藏筛选档。kind 分组与书架 tab 同口径（影视 film / 短剧
/// video+manju / 小说 book / 漫画 manga / 听书 audio），另加
/// 「手动收藏」一档把自动入架的挡掉。
enum FavFilter {
  all('全部'),
  film('影视'),
  drama('短剧'),
  book('小说'),
  manga('漫画'),
  audio('听书'),
  manual('手动收藏');

  const FavFilter(this.label);
  final String label;

  bool matches(FavEntry entry) => switch (this) {
    FavFilter.all => true,
    FavFilter.film => entry.item.kind == 'film',
    FavFilter.drama => entry.item.kind == 'video' || entry.item.kind == 'manju',
    FavFilter.book => entry.item.kind == 'book',
    FavFilter.manga => entry.item.kind == 'manga',
    FavFilter.audio => entry.item.kind == 'audio',
    FavFilter.manual => !entry.auto,
  };
}

/// 收藏排序档。
enum FavSort {
  recentAdded('最近收藏'),
  oldestAdded('最早收藏'),
  title('标题'),
  author('作者/女优');

  const FavSort(this.label);
  final String label;
}

/// 收藏查询：筛选 + 关键词搜索 + 排序，一步出可见列表。
///
/// 搜索匹配标题 / 作者（女优）/ 角标（来源站）/ 分类标签，
/// 大小写不敏感、去空白；空关键词不过滤。
List<FavEntry> applyFavQuery(
  List<FavEntry> entries, {
  FavFilter filter = FavFilter.all,
  FavSort sort = FavSort.recentAdded,
  String query = '',
}) {
  final q = query.trim().toLowerCase();
  final out = [
    for (final entry in entries)
      if (filter.matches(entry) && (q.isEmpty || _favMatchesQuery(entry, q)))
        entry,
  ];
  out.sort((a, b) => _compareFav(a, b, sort));
  return out;
}

bool _favMatchesQuery(FavEntry entry, String q) {
  final item = entry.item;
  final haystacks = [
    item.title,
    item.author,
    item.badge,
    item.categoryLabel,
    ...item.categories,
  ];
  return haystacks.any((s) => s.toLowerCase().contains(q));
}

int _compareFav(FavEntry a, FavEntry b, FavSort sort) {
  final primary = switch (sort) {
    FavSort.recentAdded => b.addedAt.compareTo(a.addedAt),
    FavSort.oldestAdded => a.addedAt.compareTo(b.addedAt),
    FavSort.title => a.item.title.compareTo(b.item.title),
    FavSort.author => a.item.author.compareTo(b.item.author),
  };
  if (primary != 0) return primary;
  // 同序时按最近收藏、再按标题兜底，保证排序稳定可预期。
  final byAdded = b.addedAt.compareTo(a.addedAt);
  return byAdded != 0 ? byAdded : a.item.title.compareTo(b.item.title);
}

/// 各筛选档的条数（筛选胶囊角标用；搜索不参与计数）。
Map<FavFilter, int> favFilterCounts(List<FavEntry> entries) => {
  for (final filter in FavFilter.values)
    filter: entries.where(filter.matches).length,
};

// ---------------------------------------------------------------------------
// 女优收藏：记录模型 + 排序 / 搜索
// ---------------------------------------------------------------------------

/// 一条女优收藏。
///
/// 追番关注的 8 类对象（女优/男优/导演/
/// 题材/发行商/厂牌/系列/标签）里「女优」类与本记录同物：合并时
/// 关注批把本记录当作 kind='actress' 的关注对象读入即可——
/// [followKind] / [targetKey] 就是为此预留的判别字段，查新基线
/// （首查建基线、未读角标）由关注批在其数据层补，不在本批实现。
class ActressFav {
  const ActressFav({
    required this.name,
    this.avatarUrl = '',
    this.localId = 0,
    this.worksCount = 0,
    this.latestWorkTitle = '',
    this.latestWorkDate = '',
    required this.addedAt,
    required this.updatedAt,
  });

  /// 女优显示名（收藏时的原形）。
  final String name;
  final String avatarUrl;

  /// 女优库本地 id（0 = 库外收藏，点进时按名匹配）；库重建后
  /// id 可能漂移，[nameKey] 才是稳定身份。
  final int localId;

  /// 收藏/刷新时快照的入库作品数（列表页打开时再用库现数刷新）。
  final int worksCount;

  /// 最近一部作品的标题/日期快照（「最近更新」列；空 = 未知不编造）。
  final String latestWorkTitle;
  final String latestWorkDate;

  final DateTime addedAt;
  final DateTime updatedAt;

  /// 稳定身份键：去空白小写（与 actressNameKey 同口径，此处自写
  /// 避免纯逻辑层反向依赖女优库模块）。
  String get nameKey =>
      name.replaceAll(RegExp(r'[\s\u3000\u00A0]+'), '').toLowerCase();

  /// 追番关注合并预留：对象类别。
  String get followKind => 'actress';

  /// 追番关注合并预留：对象稳定键。
  String get targetKey => nameKey;

  ActressFav copyWith({
    String? avatarUrl,
    int? localId,
    int? worksCount,
    String? latestWorkTitle,
    String? latestWorkDate,
    DateTime? updatedAt,
  }) => ActressFav(
    name: name,
    avatarUrl: avatarUrl ?? this.avatarUrl,
    localId: localId ?? this.localId,
    worksCount: worksCount ?? this.worksCount,
    latestWorkTitle: latestWorkTitle ?? this.latestWorkTitle,
    latestWorkDate: latestWorkDate ?? this.latestWorkDate,
    addedAt: addedAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'avatarUrl': avatarUrl,
    'localId': localId,
    'worksCount': worksCount,
    'latestWorkTitle': latestWorkTitle,
    'latestWorkDate': latestWorkDate,
    'addedAt': addedAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    // 追番关注合并预留字段，落盘即带，合并时免迁移。
    'followKind': followKind,
    'targetKey': targetKey,
  };

  static ActressFav? fromJson(Map<dynamic, dynamic> raw) {
    final name = raw['name']?.toString().trim() ?? '';
    if (name.isEmpty) return null;
    DateTime at(Object? v) => v is num && v > 0
        ? DateTime.fromMillisecondsSinceEpoch(v.toInt())
        : DateTime(1970);
    return ActressFav(
      name: name,
      avatarUrl: raw['avatarUrl']?.toString() ?? '',
      localId: (raw['localId'] as num?)?.toInt() ?? 0,
      worksCount: (raw['worksCount'] as num?)?.toInt() ?? 0,
      latestWorkTitle: raw['latestWorkTitle']?.toString() ?? '',
      latestWorkDate: raw['latestWorkDate']?.toString() ?? '',
      addedAt: at(raw['addedAt']),
      updatedAt: at(raw['updatedAt']),
    );
  }
}

/// 女优收藏排序档。
enum ActressFavSort {
  recentAdded('最近收藏'),
  works('作品最多'),
  latestWork('最近更新'),
  name('名字');

  const ActressFavSort(this.label);
  final String label;
}

/// 女优收藏查询：关键词（名字）+ 排序。
List<ActressFav> applyActressFavQuery(
  List<ActressFav> favs, {
  ActressFavSort sort = ActressFavSort.recentAdded,
  String query = '',
}) {
  final q = query.trim().toLowerCase();
  final out = [
    for (final fav in favs)
      if (q.isEmpty || fav.name.toLowerCase().contains(q)) fav,
  ];
  out.sort((a, b) {
    final primary = switch (sort) {
      ActressFavSort.recentAdded => b.addedAt.compareTo(a.addedAt),
      ActressFavSort.works => b.worksCount.compareTo(a.worksCount),
      // 日期串 yyyy-MM-dd 字典序即时间序；空日期沉底。
      ActressFavSort.latestWork => _compareDateDesc(
        a.latestWorkDate,
        b.latestWorkDate,
      ),
      ActressFavSort.name => a.name.compareTo(b.name),
    };
    return primary != 0 ? primary : b.addedAt.compareTo(a.addedAt);
  });
  return out;
}

int _compareDateDesc(String a, String b) {
  if (a.isEmpty && b.isEmpty) return 0;
  if (a.isEmpty) return 1;
  if (b.isEmpty) return -1;
  return b.compareTo(a);
}

// ---------------------------------------------------------------------------
// 观影大屏：聚合
// ---------------------------------------------------------------------------

/// 观影聚合的输入。页面从现有存储取快照喂进来；统计批合并时
/// 换数据源只换这里（见文件头合并点说明）。
class WatchDashboardInput {
  const WatchDashboardInput({
    required this.history,
    required this.readTime,
    this.readTimeKinds = const {},
    this.favorites = const [],
    required this.now,
    this.totalSecondsOverride,
    this.daySecondsOverride,
    this.completedIdsOverride,
  });

  /// LibraryStore.historySnapshot() 形状的条目。
  final List<Map<String, dynamic>> history;

  /// LibraryStore.readTimeSnapshot()：身份 → 日键 → 秒。
  final Map<String, Map<String, double>> readTime;

  /// LibraryStore.readTimeKindSnapshot()：身份 → kind。
  final Map<String, String> readTimeKinds;

  /// 收藏记录（常看女优/标签的补位来源）。
  final List<FavEntry> favorites;

  final DateTime now;

  /// 心跳有效总时长（秒）；非空时替代 readTime 口径。
  final double? totalSecondsOverride;

  /// 心跳有效时长日桶（日键 → 秒）；非空时替代
  /// readTime 日桶做周趋势。
  final Map<String, double>? daySecondsOverride;

  /// 统计批完播判定的历史身份集合；非空时替代
  /// 本批的位置比判定。
  final Set<String>? completedIdsOverride;
}

/// 观影数据源接口（统计批合并点）：大屏只认这个接口，
/// 现实现 [ExistingHistoryWatchStatsSource] 读现有历史/记忆播放，
/// 统计批落地后换实现即可，展示层不动。
abstract interface class WatchStatsSource {
  WatchDashboardInput snapshot(DateTime now);
}

/// 现有数据口径的数据源：历史 + readTime 日桶 + 收藏补位。
/// 构造时注入取数函数，页面传 LibraryStore/ShelfStore 的快照方法，
/// 单测传假数据。
class ExistingHistoryWatchStatsSource implements WatchStatsSource {
  const ExistingHistoryWatchStatsSource({
    required this.historyOf,
    required this.readTimeOf,
    required this.readTimeKindsOf,
    required this.favoritesOf,
  });

  final List<Map<String, dynamic>> Function() historyOf;
  final Map<String, Map<String, double>> Function() readTimeOf;
  final Map<String, String> Function() readTimeKindsOf;
  final List<FavEntry> Function() favoritesOf;

  @override
  WatchDashboardInput snapshot(DateTime now) => WatchDashboardInput(
    history: historyOf(),
    readTime: readTimeOf(),
    readTimeKinds: readTimeKindsOf(),
    favorites: favoritesOf(),
    now: now,
  );
}

/// 一行排行（常看女优 / 常看标签）。
class WatchRankRow {
  const WatchRankRow({
    required this.name,
    required this.count,
    required this.seconds,
  });

  final String name;

  /// 关联的历史条目数。
  final int count;

  /// 关联条目的实测观看秒数（无 readTime 时为 0，只按条数排）。
  final double seconds;
}

/// 一天趋势点。
class WatchDayPoint {
  const WatchDayPoint({required this.day, required this.seconds});

  final DateTime day;
  final double seconds;
}

/// 观影大屏聚合结果。
class WatchDashboard {
  const WatchDashboard({
    required this.totalSeconds,
    required this.watchedTitles,
    required this.completedTitles,
    required this.topActresses,
    required this.topTags,
    required this.last7Days,
    required this.thisWeekSeconds,
    required this.lastWeekSeconds,
    required this.actressDataAvailable,
    required this.tagDataAvailable,
  });

  /// 总观看时长（秒，视频类）。
  final double totalSeconds;

  /// 看过的视频条目数（历史里视频类去重后）。
  final int watchedTitles;

  /// 完播条目数。
  final int completedTitles;

  double get completionRate =>
      watchedTitles == 0 ? 0 : completedTitles / watchedTitles;

  final List<WatchRankRow> topActresses;
  final List<WatchRankRow> topTags;

  /// 最近 7 天（含今天）逐日秒数，旧 → 新。
  final List<WatchDayPoint> last7Days;

  /// 本周（周一至今）/ 上周整周秒数，周趋势对比。
  final double thisWeekSeconds;
  final double lastWeekSeconds;

  /// 历史/收藏里有没有可聚合的女优 / 标签数据（没有时大屏如实
  /// 显示缺口说明，不编造排行）。
  final bool actressDataAvailable;
  final bool tagDataAvailable;

  bool get isEmpty => watchedTitles == 0 && totalSeconds <= 0;
}

const _videoKinds = {'video', 'manju', 'film'};

bool _isVideoHistory(Map<String, dynamic> entry) =>
    _videoKinds.contains(entry['kind']?.toString().trim());

/// 历史条目的统计身份（与 historyStatisticsId 同口径的视频子集：
/// 视频类不加 kind 前缀，contentId 优先）。
String _historyId(Map<String, dynamic> entry) =>
    (entry['contentId'] ?? entry['bookId'] ?? entry['id'])?.toString() ?? '';

/// 完播判定（与 [isCompleted] 同一口径：位置比 ≥92%，或剩 ≤5 秒，
/// 或有效观看比 ≥95%）。duration 未知时退回 progress 字段。
/// [effectiveSeconds] 为该条目的实测有效观看秒数（readTime 日桶
/// 求和，见 [aggregateWatchDashboard] 的 `secondsOf`）。
bool isCompletedHistory(
  Map<String, dynamic> entry, {
  double effectiveSeconds = 0,
}) {
  final position = (entry['position'] as num?)?.toDouble() ?? 0;
  final duration = (entry['duration'] as num?)?.toDouble() ?? 0;
  if (duration > 0 && position > 0) {
    return isCompleted(
      positionSeconds: position,
      durationSeconds: duration,
      effectiveSeconds: effectiveSeconds,
    );
  }
  final progress = (entry['progress'] as num?)?.toDouble() ?? 0;
  return progress >= 0.92;
}

/// 统计聚合结果喂进大屏输入（B-B2）：总时长/日桶/完播集经
/// override 字段注入，历史/收藏等其余输入原样保留。纯函数。
WatchDashboardInput applyWatchStatsSummary(
  WatchDashboardInput input,
  WatchStatsSummary summary,
) => WatchDashboardInput(
  history: input.history,
  readTime: input.readTime,
  readTimeKinds: input.readTimeKinds,
  favorites: input.favorites,
  now: input.now,
  totalSecondsOverride: summary.totalSeconds,
  daySecondsOverride: summary.daySeconds,
  completedIdsOverride: summary.completedIds,
);

/// 观影聚合：纯函数，输入快照 + 时钟。
WatchDashboard aggregateWatchDashboard(
  WatchDashboardInput input, {
  int rankLimit = 8,
}) {
  final videos = [
    for (final entry in input.history)
      if (_isVideoHistory(entry)) entry,
  ];
  // 同一作品多条历史（换线路/旧键）按统计身份去重，留最新一条。
  final byId = <String, Map<String, dynamic>>{};
  for (final entry in videos) {
    final id = _historyId(entry);
    if (id.isEmpty) continue;
    final prev = byId[id];
    final time = (entry['time'] as num?) ?? 0;
    final prevTime = (prev?['time'] as num?) ?? -1;
    if (prev == null || time > prevTime) byId[id] = entry;
  }
  final deduped = byId.values.toList();

  // 每条历史的实测秒数：readTime 按身份对位（视频身份即历史 id，
  // 另兼容 kind:id 作用域键）。三键去重：无 contentId 时 id 与
  // entry['id'] 是同一个键，重复加会把秒数算成两倍（完播的有效
  // 观看比与排行秒数都跟着错）。
  double secondsOf(Map<String, dynamic> entry) {
    final id = _historyId(entry);
    final kind = entry['kind']?.toString() ?? '';
    var sum = 0.0;
    for (final key in {id, '$kind:$id', entry['id']?.toString() ?? ''}) {
      final days = input.readTime[key];
      if (days != null) sum += days.values.fold(0.0, (a, b) => a + b);
    }
    return sum;
  }

  // 总时长 + 日桶：只算视频类。kind 已知非视频的剔除；kind 未知
  // 但能在历史里对上视频条目的计入；两者都对不上的不计（宁缺
  // 不把阅读时长算进观影）。
  final videoIds = byId.keys.toSet();
  final daySeconds = <String, double>{};
  var totalSeconds = 0.0;
  if (input.daySecondsOverride != null) {
    daySeconds.addAll(input.daySecondsOverride!);
    totalSeconds = daySeconds.values.fold(0.0, (a, b) => a + b);
  } else {
    input.readTime.forEach((identity, days) {
      final kind = input.readTimeKinds[identity]?.trim() ?? '';
      final isVideo =
          _videoKinds.contains(kind) ||
          (kind.isEmpty &&
              (videoIds.contains(identity) ||
                  videoIds.any((id) => identity.endsWith(':$id'))));
      if (!isVideo) return;
      days.forEach((day, secs) {
        if (secs <= 0) return;
        daySeconds[day] = (daySeconds[day] ?? 0) + secs;
        totalSeconds += secs;
      });
    });
  }
  if (input.totalSecondsOverride != null) {
    totalSeconds = input.totalSecondsOverride!;
  }

  final completed = input.completedIdsOverride != null
      ? deduped
            .where((e) => input.completedIdsOverride!.contains(_historyId(e)))
            .length
      : deduped
            .where((e) => isCompletedHistory(e, effectiveSeconds: secondsOf(e)))
            .length;

  // 常看女优 / 标签：历史字段优先，收藏记录按 id/标题补位。
  final favByKey = <String, FavEntry>{};
  for (final fav in input.favorites) {
    favByKey[fav.item.id] = fav;
    if (fav.item.seriesId != null) favByKey[fav.item.seriesId!] = fav;
    favByKey['title:${fav.item.title}'] = fav;
  }
  FavEntry? favOf(Map<String, dynamic> entry) =>
      favByKey[_historyId(entry)] ??
      favByKey[entry['id']?.toString() ?? ''] ??
      favByKey['title:${entry['title']?.toString() ?? ''}'];

  List<String> actressesOf(Map<String, dynamic> entry) {
    final names = <String>{};
    for (final field in ['actress', 'actresses', 'author']) {
      names.addAll(_stringList(entry[field]));
    }
    if (names.isEmpty) {
      final author = favOf(entry)?.item.author.trim() ?? '';
      if (author.isNotEmpty) names.add(author);
    }
    return names.toList();
  }

  List<String> tagsOf(Map<String, dynamic> entry) {
    final tags = <String>{};
    for (final field in ['tags', 'categories', 'category', 'badge']) {
      tags.addAll(_stringList(entry[field]));
    }
    if (tags.isEmpty) {
      final fav = favOf(entry);
      if (fav != null) {
        tags.addAll(fav.item.categories);
        final badge = fav.item.badge.trim();
        // badge 多数是来源站名而非题材标签，只在没有分类时兜底，
        // 且「演员库」这种来源标记不算标签。
        if (tags.isEmpty && badge.isNotEmpty && badge != '演员库') {
          tags.add(badge);
        }
      }
    }
    return tags.toList();
  }

  List<WatchRankRow> rank(List<String> Function(Map<String, dynamic>) pick) {
    final counts = <String, int>{};
    final seconds = <String, double>{};
    for (final entry in deduped) {
      final secs = secondsOf(entry);
      for (final name in pick(entry)) {
        counts[name] = (counts[name] ?? 0) + 1;
        seconds[name] = (seconds[name] ?? 0) + secs;
      }
    }
    final rows =
        [
          for (final e in counts.entries)
            WatchRankRow(
              name: e.key,
              count: e.value,
              seconds: seconds[e.key] ?? 0,
            ),
        ]..sort((a, b) {
          final bySeconds = b.seconds.compareTo(a.seconds);
          if (bySeconds != 0) return bySeconds;
          final byCount = b.count.compareTo(a.count);
          return byCount != 0 ? byCount : a.name.compareTo(b.name);
        });
    return rows.take(rankLimit).toList();
  }

  final topActresses = rank(actressesOf);
  final topTags = rank(tagsOf);

  final today = DateTime(input.now.year, input.now.month, input.now.day);
  double secondsOn(DateTime day) => daySeconds[readingDayKey(day)] ?? 0;
  final last7Days = [
    for (var back = 6; back >= 0; back--)
      WatchDayPoint(
        day: DateTime(today.year, today.month, today.day - back),
        seconds: secondsOn(DateTime(today.year, today.month, today.day - back)),
      ),
  ];
  final monday = DateTime(
    today.year,
    today.month,
    today.day - (today.weekday - DateTime.monday),
  );
  var thisWeek = 0.0;
  var lastWeek = 0.0;
  for (var i = 0; i < 7; i++) {
    final day = DateTime(monday.year, monday.month, monday.day + i);
    if (!day.isAfter(today)) thisWeek += secondsOn(day);
    lastWeek += secondsOn(DateTime(day.year, day.month, day.day - 7));
  }

  return WatchDashboard(
    totalSeconds: totalSeconds,
    watchedTitles: deduped.length,
    completedTitles: completed,
    topActresses: topActresses,
    topTags: topTags,
    last7Days: last7Days,
    thisWeekSeconds: thisWeek,
    lastWeekSeconds: lastWeek,
    actressDataAvailable: topActresses.isNotEmpty,
    tagDataAvailable: topTags.isNotEmpty,
  );
}

List<String> _stringList(Object? raw) {
  if (raw is String) {
    // author 可能是「甲、乙」这类多名串；单名不切。
    return [
      for (final part in raw.split(RegExp(r'[,，、/]')))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }
  if (raw is Iterable) {
    return [
      for (final v in raw)
        if (v.toString().trim().isNotEmpty) v.toString().trim(),
    ];
  }
  return const [];
}

/// 总时长文案：x小时y分钟 / y分钟 / 不足1分钟。
String formatWatchDuration(double seconds) {
  if (seconds <= 0) return '0分钟';
  final totalMin = (seconds / 60).round();
  if (totalMin <= 0) return '不足1分钟';
  final hours = totalMin ~/ 60;
  final mins = totalMin % 60;
  if (hours == 0) return '$mins分钟';
  return mins == 0 ? '$hours小时' : '$hours小时$mins分钟';
}
