import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../actress/actress_adapter_repository.dart';
import '../actress/actress_adapter_store.dart';
import '../actress/actress_avatar.dart';
import '../actress/actress_database.dart';
import '../actress/actress_detail_page.dart';
import '../actress/actress_library_db.dart';
import '../actress/actress_models.dart';
import '../actress/actress_work_detail_page.dart';
import '../models/media_item.dart';
import '../services/actress_fav_store.dart';
import '../services/book_open_preferences.dart';
import '../services/drama_site_play.dart';
import '../services/fav_dashboard.dart';
import '../services/film_strip_preview_preferences.dart';
import '../services/follow_stats.dart' show summarizeForDashboard;
import '../services/follow_store.dart';
import '../services/library_store.dart';
import '../services/poster_cache.dart';
import '../services/shelf_store.dart';
import '../services/watch_stats_store.dart';
import '../widgets/cover_preview.dart';
import '../widgets/film_strip/film_strip_preview.dart' show FilmStripSource;
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'detail_page.dart';
import 'library_page.dart' show ShelfSection, shelfSectionOf;

/// 收藏与观影大屏（Momomo79 14 模块批 6）：三页签——
/// 收藏网格（筛选/排序/搜索/批量管理/封面预览开关）、
/// 女优收藏（头像/作品数/最近更新，点进女优作品网格）、
/// 观影数据（总时长/完播/常看女优/常看标签/周趋势）。
///
/// 数据口径见 fav_dashboard.dart 文件头：收藏读 ShelfStore、
/// 女优收藏读 ActressFavStore、观影读现有历史 + readTime 日桶
/// （经 [WatchStatsSource] 接口，统计批合并时换实现）。
class FavDashboardPage extends StatefulWidget {
  const FavDashboardPage({
    super.key,
    this.entriesLoader,
    this.actressFavsLoader,
    this.watchSource,
    this.onOpenEntry,
    this.onOpenActress,
    this.refreshActressSnapshots = true,
    this.actressAvatarLookup = true,
    this.initialTab = 0,
  });

  /// 打开时落在哪个页签：0 收藏网格、1 女优收藏、2 观影数据。
  /// 小程序页签的「历史」按钮用 2（观影数据读既有播放历史），
  /// 「收藏」按钮用 0。
  final int initialTab;

  /// 测试注入：收藏条目来源（默认 ShelfStore）。
  final List<FavEntry> Function()? entriesLoader;

  /// 测试注入：女优收藏来源（默认 ActressFavStore）。
  final List<ActressFav> Function()? actressFavsLoader;

  /// 测试注入：观影数据源（默认现有历史口径）。
  final WatchStatsSource? watchSource;

  /// 测试注入：点收藏卡的打开动作（默认走书架同款分流）。
  final void Function(BuildContext context, FavEntry entry)? onOpenEntry;

  /// 测试注入：点女优行的打开动作（默认进 ActressDetailPage 作品网格）。
  final void Function(BuildContext context, ActressFav fav)? onOpenActress;

  /// 打开时是否用女优库现数刷新收藏快照（测试关掉避免碰真库）。
  final bool refreshActressSnapshots;

  /// 女优头像是否按名走候选链补图（测试关掉避免真网）。
  final bool actressAvatarLookup;

  @override
  State<FavDashboardPage> createState() => _FavDashboardPageState();
}

class _FavDashboardPageState extends State<FavDashboardPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  FavFilter _filter = FavFilter.all;
  FavSort _sort = FavSort.recentAdded;
  String _query = '';
  bool _managing = false;
  final Set<String> _selected = {};
  ActressFavSort _actressSort = ActressFavSort.recentAdded;
  String _actressQuery = '';

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 2),
    );
    unawaited(FilmStripPreviewPreferences.instance.load());
    if (widget.refreshActressSnapshots && widget.actressFavsLoader == null) {
      unawaited(_refreshActressSnapshots());
    }
    // 大屏打开时把女优收藏并进追番关注（B-B1）：已有关注的跳过，
    // 只补此前收藏时还没合并进去的旧记录；失败不挡页面打开。
    if (widget.actressFavsLoader == null) {
      unawaited(_mergeActressFollows());
    }
  }

  Future<void> _mergeActressFollows() async {
    try {
      final favs = ActressFavStore.instance.records();
      if (favs.isEmpty) return;
      await FollowStore.instance.init();
      await FollowStore.instance.mergeExternalFollows(
        [for (final fav in favs) fav.toJson()],
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  List<FavEntry> _entries() =>
      widget.entriesLoader?.call() ??
      [
        for (final record in ShelfStore.instance.records())
          FavEntry(
            item: record.item,
            addedAt: record.addedAt,
            auto: record.auto,
          ),
      ];

  List<ActressFav> _actressFavs() =>
      widget.actressFavsLoader?.call() ?? ActressFavStore.instance.records();

  WatchDashboard _watch() {
    final now = DateTime.now();
    final source =
        widget.watchSource ??
        ExistingHistoryWatchStatsSource(
          historyOf: () => LibraryStore.instance.isInitialized
              ? LibraryStore.instance.historySnapshot()
              : const [],
          readTimeOf: () => LibraryStore.instance.isInitialized
              ? LibraryStore.instance.readTimeSnapshot()
              : const {},
          readTimeKindsOf: () => LibraryStore.instance.isInitialized
              ? LibraryStore.instance.readTimeKindSnapshot()
              : const {},
          favoritesOf: _entries,
        );
    final input = source.snapshot(now);
    // 统计聚合喂进大屏（B-B2）：历史 + readTime 日桶 + 墓碑算出总时长/
    // 日桶/完播集，经 override 字段注入；测试注入的 watchSource 原样
    // 走，不覆盖。聚合失败时退回输入本身的 readTime 口径。
    if (widget.watchSource != null || !LibraryStore.instance.isInitialized) {
      return aggregateWatchDashboard(input);
    }
    try {
      final history = LibraryStore.instance.historySnapshot();
      final kindById = LibraryStore.instance.readTimeKindSnapshot();
      for (final entry in history) {
        final id =
            (entry['contentId'] ?? entry['id'])?.toString() ?? '';
        if (id.isEmpty) continue;
        kindById.putIfAbsent(
          id,
          () => entry['kind']?.toString() ?? '',
        );
      }
      final summary = summarizeForDashboard(
        history: history,
        daySeconds: LibraryStore.instance.readTimeSnapshot(),
        kindById: kindById,
        tombstones: WatchStatsStore.instance.tombstones(),
        now: now,
      );
      return aggregateWatchDashboard(applyWatchStatsSummary(input, summary));
    } catch (_) {
      return aggregateWatchDashboard(input);
    }
  }

  /// 用女优库现数刷新收藏快照：作品数/头像/localId 取人物行，
  /// 最近更新取其作品里日期最大的一部（worksForPerson 排序口径
  /// 两分支不一，取前 60 部在 Dart 侧挑最大日期）。库不可用/
  /// 查不到人时静默保留旧快照，不编造。
  Future<void> _refreshActressSnapshots() async {
    try {
      final favs = ActressFavStore.instance.records();
      if (favs.isEmpty) return;
      final db = SqfliteActressDatabase.instance;
      final fresh = <ActressFav>[];
      for (final fav in favs) {
        ActressPerson? person;
        if (fav.localId > 0) person = await db.personById(fav.localId);
        if (person == null ||
            actressNameKey(person.displayName) != fav.nameKey) {
          final hits = await db.listPersons(
            sex: ActressSexFilter.all,
            sort: ActressSort.worksDesc,
            query: fav.name,
            offset: 0,
            limit: 10,
          );
          person = null;
          for (final hit in hits) {
            if (actressNameKey(hit.displayName) == fav.nameKey ||
                hit.aliases.any((a) => actressNameKey(a) == fav.nameKey)) {
              person = hit;
              break;
            }
          }
        }
        if (person == null) continue;
        var latestTitle = '';
        var latestDate = '';
        try {
          final works = await db.worksForPerson(
            person.localId,
            offset: 0,
            limit: 60,
          );
          for (final work in works) {
            if (work.date.compareTo(latestDate) > 0) {
              latestDate = work.date;
              latestTitle = work.displayTitle;
            }
          }
        } catch (_) {
          // 作品取不到只刷新人物行字段。
        }
        fresh.add(
          fav.copyWith(
            avatarUrl: person.avatarUrl,
            localId: person.localId,
            worksCount: person.displayWorks,
            latestWorkTitle: latestTitle,
            latestWorkDate: latestDate,
            updatedAt: DateTime.now(),
          ),
        );
      }
      if (fresh.isNotEmpty) {
        await ActressFavStore.instance.refreshSnapshots(fresh);
      }
    } catch (_) {
      // 女优库未导入/打不开：保留收藏快照显示。
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('收藏与观影'),
        centerTitle: false,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        foregroundColor: moyiInkNow,
        bottom: TabBar(
          controller: _tabs,
          labelColor: moyiInkNow,
          unselectedLabelColor: moyiMutedNow,
          tabs: const [
            Tab(text: '收藏'),
            Tab(text: '女优收藏'),
            Tab(text: '观影'),
          ],
        ),
      ),
      body: MoyiPageBackground(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            ShelfStore.instance.listenable,
            ActressFavStore.instance.listenable,
          ]),
          builder: (context, _) => TabBarView(
            controller: _tabs,
            children: [_buildFavTab(), _buildActressTab(), _buildWatchTab()],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 收藏页签
  // -------------------------------------------------------------------------

  Widget _buildFavTab() {
    final all = _entries();
    final counts = favFilterCounts(all);
    final visible = applyFavQuery(
      all,
      filter: _filter,
      sort: _sort,
      query: _query,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('fav-search'),
                  style: TextStyle(color: moyiInkNow),
                  decoration: InputDecoration(
                    hintText: '搜标题 / 作者 / 女优 / 标签',
                    hintStyle: TextStyle(color: moyiMutedNow),
                    prefixIcon: Icon(LucideIcons.search, color: moyiMutedNow),
                    isDense: true,
                    filled: true,
                    fillColor: moyiDarkCardFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<FavSort>(
                key: const ValueKey('fav-sort'),
                tooltip: '排序：${_sort.label}',
                icon: Icon(LucideIcons.arrow_up_down, color: moyiInkNow),
                onSelected: (sort) => setState(() => _sort = sort),
                itemBuilder: (_) => [
                  for (final sort in FavSort.values)
                    PopupMenuItem(
                      value: sort,
                      child: Text(
                        sort == _sort ? '✓ ${sort.label}' : sort.label,
                      ),
                    ),
                ],
              ),
              IconButton(
                key: const ValueKey('fav-manage'),
                tooltip: _managing ? '完成' : '批量管理',
                icon: Icon(
                  _managing ? LucideIcons.check : LucideIcons.list_checks,
                  color: moyiInkNow,
                ),
                onPressed: () => setState(() {
                  _managing = !_managing;
                  if (!_managing) _selected.clear();
                }),
              ),
            ],
          ),
        ),
        // 封面预览开关：与设置页「播放预览」同一偏好、同一口径
        // （FilmStripPreviewPreferences，关则三面都不自动预览）。
        ValueListenableBuilder<bool>(
          valueListenable: FilmStripPreviewPreferences.instance.enabled,
          builder: (context, enabled, _) => SwitchListTile(
            key: const ValueKey('fav-cover-preview-switch'),
            dense: true,
            title: Text('封面预览', style: TextStyle(color: moyiInkNow)),
            subtitle: Text(
              '与设置「播放预览」同一开关，关则只显示封面',
              style: TextStyle(color: moyiMutedNow, fontSize: 12),
            ),
            value: enabled,
            onChanged: (value) =>
                unawaited(FilmStripPreviewPreferences.instance.set(value)),
          ),
        ),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final filter in FavFilter.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    key: ValueKey('fav-filter-${filter.name}'),
                    label: Text('${filter.label} ${counts[filter] ?? 0}'),
                    selected: _filter == filter,
                    onSelected: (_) => setState(() => _filter = filter),
                  ),
                ),
            ],
          ),
        ),
        if (_managing)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                Text(
                  '已选 ${_selected.length} 项',
                  style: TextStyle(color: moyiMutedNow),
                ),
                const Spacer(),
                TextButton(
                  key: const ValueKey('fav-select-all'),
                  onPressed: () => setState(() {
                    final keys = {for (final e in visible) e.key};
                    if (_selected.containsAll(keys) && keys.isNotEmpty) {
                      _selected.removeAll(keys);
                    } else {
                      _selected.addAll(keys);
                    }
                  }),
                  child: const Text('全选当前'),
                ),
                TextButton(
                  key: const ValueKey('fav-remove-selected'),
                  onPressed: _selected.isEmpty
                      ? null
                      : () => unawaited(_removeSelected(all)),
                  child: const Text('移出收藏'),
                ),
              ],
            ),
          ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    all.isEmpty ? '还没有收藏\n在详情页点「加入书架」后会出现在这里' : '没有符合条件的收藏',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: moyiMutedNow),
                  ),
                )
              : GridView.builder(
                  key: const ValueKey('fav-grid'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.52,
                  ),
                  itemCount: visible.length,
                  itemBuilder: (context, index) => _favCard(visible[index]),
                ),
        ),
      ],
    );
  }

  Widget _favCard(FavEntry entry) {
    final item = entry.item;
    final selected = _selected.contains(entry.key);
    return InkWell(
      key: ValueKey('fav-card-${entry.key}'),
      onTap: () {
        if (_managing) {
          setState(() {
            if (!_selected.remove(entry.key)) _selected.add(entry.key);
          });
        } else if (widget.onOpenEntry != null) {
          widget.onOpenEntry!(context, entry);
        } else {
          unawaited(_openEntry(item));
        }
      },
      onLongPress: () => setState(() {
        _managing = true;
        _selected.add(entry.key);
      }),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: _cover(item),
                ),
                // 封面预览：收藏记录不存播放地址，只有条目本身带
                // http 直链（id/episodeId 是直链的导入条目）时才
                // 卡内预览，与导入库段 importedWorkPreviewable
                // 同口径；其余留封面，不为预览去现取流打站。
                if (_previewUrl(item) != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: CoverPreviewLayer(
                      previewId: 'fav:${entry.key}',
                      resolve: () async => FilmStripSource(_previewUrl(item)!),
                    ),
                  ),
                if (_managing)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Icon(
                      selected ? LucideIcons.circle_check : LucideIcons.circle,
                      color: selected ? Colors.lightGreenAccent : Colors.white,
                      size: 22,
                    ),
                  ),
                if (entry.auto)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        '历史',
                        style: TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: moyiInkNow,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            [
              if (item.author.isNotEmpty) item.author,
              if (item.badge.isNotEmpty) item.badge,
              _kindLabel(item.kind),
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: moyiMutedNow, fontSize: 11),
          ),
        ],
      ),
    );
  }

  String? _previewUrl(MediaItem item) {
    for (final raw in [item.episodeId ?? '', item.id]) {
      final url = raw.trim();
      if ((url.startsWith('http://') || url.startsWith('https://')) &&
          (url.contains('.m3u8') || url.contains('.mp4'))) {
        return url;
      }
    }
    return null;
  }

  Widget _cover(MediaItem item) {
    final fallback = ColoredBox(
      color: moyiDarkCardFill,
      child: Center(
        child: Text(
          item.title.isEmpty ? '?' : item.title.characters.first,
          style: TextStyle(color: moyiMutedNow, fontSize: 28),
        ),
      ),
    );
    final url = item.cover.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return fallback;
    }
    return CachedNetworkImage(
      cacheManager: PosterCache.instance,
      imageUrl: url,
      httpHeaders: item.coverHeaders.isEmpty ? null : item.coverHeaders,
      fit: BoxFit.cover,
      placeholder: (_, _) => fallback,
      errorWidget: (_, _, _) => fallback,
    );
  }

  String _kindLabel(String kind) => switch (kind) {
    'film' => '影视',
    'video' || 'manju' => '短剧',
    'manga' => '漫画',
    'audio' => '听书',
    _ => '小说',
  };

  Future<void> _removeSelected(List<FavEntry> all) async {
    final chosen = [
      for (final entry in all)
        if (_selected.contains(entry.key)) entry,
    ];
    if (chosen.isEmpty) return;
    // 与书架批量移出同口径：removeKeys（自动入架记墓碑防复活），
    // SnackBar 撤销按原 addedAt 写回。
    await ShelfStore.instance.removeKeys([
      for (final entry in chosen) ShelfStore.keyOf(entry.item),
    ]);
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _managing = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已移出 ${chosen.length} 项收藏'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () => unawaited(
            ShelfStore.instance.restoreAll([
              for (final entry in chosen)
                ShelfRecord(
                  item: entry.item,
                  addedAt: entry.addedAt,
                  auto: entry.auto,
                ),
            ]),
          ),
        ),
      ),
    );
  }

  /// 点卡打开：与书架页同一分流（演员库条目回作品详情、站内条目
  /// 走站内链、影视孤儿走兜底、其余进标准详情页），不另起播放器。
  Future<void> _openEntry(MediaItem item) async {
    final actressRef = _actressRefOf(item);
    if (actressRef != null) {
      final page = actressRef.startsWith('local:')
          ? ActressWorkDetailPage.local(
              vodId: actressRef.substring('local:'.length),
              fallback: ActressLibraryDbFallback.shared,
              repository: XiuxianAppRepository.shared,
            )
          : ActressWorkDetailPage.byCode(
              code: actressRef.startsWith('code:')
                  ? actressRef.substring('code:'.length)
                  : actressRef,
              title: item.title,
              poster: item.cover,
              fallback: ActressLibraryDbFallback.shared,
              repository: XiuxianAppRepository.shared,
            );
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => page),
      );
      return;
    }
    if (engineItemRef(item) != null) {
      await openBookDetail(context, item, entry: BookOpenEntry.shelf);
      return;
    }
    if (shelfSectionOf(item) == ShelfSection.film) {
      await openOrphanedVideoShelfItem(context, item);
      return;
    }
    await openBookDetail(context, item, entry: BookOpenEntry.shelf);
  }

  String? _actressRefOf(MediaItem item) {
    final source = item.source.trim();
    if (source.startsWith('actress:')) {
      final ref = source.substring('actress:'.length).trim();
      if (ref.isNotEmpty) return ref;
    }
    final id = item.id.trim();
    if (id.startsWith('actress:')) {
      final ref = id.substring('actress:'.length).trim();
      if (ref.isNotEmpty) return ref;
    }
    if (id.startsWith('code:') || id.startsWith('local:')) return id;
    return null;
  }

  // -------------------------------------------------------------------------
  // 女优收藏页签
  // -------------------------------------------------------------------------

  Widget _buildActressTab() {
    final visible = applyActressFavQuery(
      _actressFavs(),
      sort: _actressSort,
      query: _actressQuery,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('actress-fav-search'),
                  style: TextStyle(color: moyiInkNow),
                  decoration: InputDecoration(
                    hintText: '搜女优名',
                    hintStyle: TextStyle(color: moyiMutedNow),
                    prefixIcon: Icon(LucideIcons.search, color: moyiMutedNow),
                    isDense: true,
                    filled: true,
                    fillColor: moyiDarkCardFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                  ),
                  onChanged: (value) => setState(() => _actressQuery = value),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<ActressFavSort>(
                key: const ValueKey('actress-fav-sort'),
                tooltip: '排序：${_actressSort.label}',
                icon: Icon(LucideIcons.arrow_up_down, color: moyiInkNow),
                onSelected: (sort) => setState(() => _actressSort = sort),
                itemBuilder: (_) => [
                  for (final sort in ActressFavSort.values)
                    PopupMenuItem(
                      value: sort,
                      child: Text(
                        sort == _actressSort ? '✓ ${sort.label}' : sort.label,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    '还没有收藏的女优\n在女优详情页点星标收藏后会出现在这里',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: moyiMutedNow),
                  ),
                )
              : ListView.builder(
                  key: const ValueKey('actress-fav-list'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: visible.length,
                  itemBuilder: (context, index) => _actressRow(visible[index]),
                ),
        ),
      ],
    );
  }

  Widget _actressRow(ActressFav fav) {
    final subtitle = [
      '作品 ${fav.worksCount} 部',
      if (fav.latestWorkDate.isNotEmpty) '最近更新 ${fav.latestWorkDate}',
      if (fav.latestWorkTitle.isNotEmpty) fav.latestWorkTitle,
    ].join(' · ');
    return Card(
      color: moyiDarkCardFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: moyiDarkCardBorder),
      ),
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        key: ValueKey('actress-fav-${fav.nameKey}'),
        leading: ClipOval(
          child: SizedBox(
            width: 48,
            height: 48,
            child: ActressAvatarImage(
              name: fav.name,
              candidates: [fav.avatarUrl],
              lookup: widget.actressAvatarLookup,
              placeholder: ColoredBox(
                color: moyiDarkCardFill,
                child: Center(
                  child: Text(
                    fav.name.isEmpty ? '?' : fav.name.characters.first,
                    style: TextStyle(color: moyiMutedNow, fontSize: 20),
                  ),
                ),
              ),
            ),
          ),
        ),
        title: Text(
          fav.name,
          style: TextStyle(color: moyiInkNow, fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: moyiMutedNow, fontSize: 12),
        ),
        trailing: IconButton(
          key: ValueKey('actress-fav-remove-${fav.nameKey}'),
          tooltip: '取消收藏',
          icon: const Icon(LucideIcons.star, color: Colors.amber),
          onPressed: () => unawaited(_removeActressFav(fav)),
        ),
        onTap: () {
          if (widget.onOpenActress != null) {
            widget.onOpenActress!(context, fav);
          } else {
            unawaited(_openActress(fav));
          }
        },
      ),
    );
  }

  Future<void> _removeActressFav(ActressFav fav) async {
    await ActressFavStore.instance.removeNames([fav.name]);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已取消收藏 ${fav.name}'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () =>
              unawaited(ActressFavStore.instance.restoreAll([fav])),
        ),
      ),
    );
  }

  /// 点进女优作品网格：就是女优详情页（头像 + 作品网格）。
  /// localId 快捷定位；失效/为 0 时按名回查库，查不到如实提示
  /// （库未导入或该人不在库里），不编造页面。
  Future<void> _openActress(ActressFav fav) async {
    var localId = fav.localId;
    try {
      final db = SqfliteActressDatabase.instance;
      if (localId > 0) {
        final person = await db.personById(localId);
        if (person == null ||
            actressNameKey(person.displayName) != fav.nameKey) {
          localId = 0;
        }
      }
      if (localId == 0) {
        final hits = await db.listPersons(
          sex: ActressSexFilter.all,
          sort: ActressSort.worksDesc,
          query: fav.name,
          offset: 0,
          limit: 10,
        );
        for (final hit in hits) {
          if (actressNameKey(hit.displayName) == fav.nameKey ||
              hit.aliases.any((a) => actressNameKey(a) == fav.nameKey)) {
            localId = hit.localId;
            break;
          }
        }
      }
    } catch (_) {
      localId = 0;
    }
    if (!mounted) return;
    if (localId == 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('女优库里没找到 ${fav.name}，导入数据库后再试')));
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ActressDetailPage(
          localId: localId,
          repository: XiuxianAppRepository.shared,
          store: LocalStore.instance,
          database: SqfliteActressDatabase.instance,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 观影页签
  // -------------------------------------------------------------------------

  Widget _buildWatchTab() {
    final watch = _watch();
    if (watch.isEmpty) {
      return Center(
        child: Text(
          '还没有观影记录\n看过的视频会在这里汇总时长与完播',
          textAlign: TextAlign.center,
          style: TextStyle(color: moyiMutedNow),
        ),
      );
    }
    final maxDay = watch.last7Days.fold<double>(
      0,
      (a, p) => p.seconds > a ? p.seconds : a,
    );
    return ListView(
      key: const ValueKey('watch-dashboard'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Row(
          children: [
            _statCard('总时长', formatWatchDuration(watch.totalSeconds)),
            const SizedBox(width: 10),
            _statCard('看过', '${watch.watchedTitles} 部'),
            const SizedBox(width: 10),
            _statCard(
              '完播',
              '${watch.completedTitles} 部 · ${(watch.completionRate * 100).round()}%',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _sectionTitle('周趋势'),
        Card(
          color: moyiDarkCardFill,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: moyiDarkCardBorder),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本周 ${formatWatchDuration(watch.thisWeekSeconds)} · '
                  '上周 ${formatWatchDuration(watch.lastWeekSeconds)}',
                  style: TextStyle(color: moyiInkNow),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final point in watch.last7Days)
                      Expanded(
                        child: Column(
                          children: [
                            Container(
                              height: maxDay <= 0
                                  ? 4
                                  : 4 + 64 * (point.seconds / maxDay),
                              margin: const EdgeInsets.symmetric(horizontal: 6),
                              decoration: BoxDecoration(
                                color: point.seconds > 0
                                    ? Colors.pinkAccent
                                    : moyiDarkCardBorder,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _weekdayLabel(point.day),
                              style: TextStyle(
                                color: moyiMutedNow,
                                fontSize: 11,
                              ),
                            ),
                            Text(
                              point.seconds <= 0
                                  ? '0'
                                  : formatWatchDuration(point.seconds),
                              style: TextStyle(
                                color: moyiMutedNow,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionTitle('常看女优'),
        if (!watch.actressDataAvailable)
          _gapNote('历史记录暂未带女优信息，收藏条目的作者补位后会自动汇总；统计批落地后按心跳记录精确统计。')
        else
          for (final row in watch.topActresses) _rankRow(row),
        const SizedBox(height: 16),
        _sectionTitle('常看标签'),
        if (!watch.tagDataAvailable)
          _gapNote('历史记录暂未带标签信息，收藏条目的分类补位后会自动汇总；统计批落地后按心跳记录精确统计。')
        else
          for (final row in watch.topTags) _rankRow(row),
      ],
    );
  }

  String _weekdayLabel(DateTime day) =>
      const ['一', '二', '三', '四', '五', '六', '日'][day.weekday - 1];

  Widget _statCard(String label, String value) => Expanded(
    child: Card(
      color: moyiDarkCardFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: moyiDarkCardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        child: Column(
          children: [
            Text(
              value,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: moyiInkNow,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(color: moyiMutedNow, fontSize: 12)),
          ],
        ),
      ),
    ),
  );

  Widget _sectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      title,
      style: TextStyle(
        color: moyiInkNow,
        fontSize: 16,
        fontWeight: FontWeight.w800,
      ),
    ),
  );

  Widget _gapNote(String text) => Text(
    text,
    style: TextStyle(color: moyiMutedNow, fontSize: 12, height: 1.5),
  );

  Widget _rankRow(WatchRankRow row) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(row.name, style: TextStyle(color: moyiInkNow)),
        ),
        Text(
          '${row.count} 部'
          '${row.seconds > 0 ? ' · ${formatWatchDuration(row.seconds)}' : ''}',
          style: TextStyle(color: moyiMutedNow, fontSize: 12),
        ),
      ],
    ),
  );
}
