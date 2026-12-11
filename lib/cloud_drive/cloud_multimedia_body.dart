/// 网盘多媒体主体（修仙版）：已登录网盘的媒体库浏览，对齐主聊
/// 魔蚁 MultimediaScreen 的形态与语义，按修仙版既有链路落地：
///
/// - 数据走 [CloudDriveContentClient]（站号 `cloud:<网盘id>`）：
///   网盘源切换（全部网盘聚合 + 逐家）、文件夹下钻（条目 id 的
///   `folder:` 前缀）、搜索（根目录走 [CloudDriveContentClient.search]、
///   下钻后走 [CloudDriveContentClient.searchIn]），与网盘当站的
///   片库流同一套引擎、同一份目录缓存；
/// - 卡片是海报墙（复用首页 [HomeMediaCard]）：文件夹与视频同格，
///   文件夹带「文件夹」角标；点文件夹下钻，点视频走
///   [openDramaSiteItem] 既有详情/播放链，不另开播放路径；
/// - 后台刮削补数（不阻塞列表、失败静默回落、不编数据）：文件名
///   解析后走 TMDB（[TmdbService]，自魔蚁 lib/tmdb 移植）补海报/
///   标题/简介与年份·类型副题；带番号的条目（含文件夹）另走
///   [PanCoverScrapeService] 按番号补真封面（本地女优库 → JavDB）。
///   魔蚁那条「成人刮削优先」前置链依赖魔蚁仓储的站源可见性
///   存储，修仙版没有对应物，未搬——番号作品由番号封面链兜底；
/// - 刮后真实归档（2026-11-28 补移动批）：刮出结果后经
///   [PanScrapeArchiver] 过三道闸，把刮成且分类明确的文件
///   移进网盘根下的分类文件夹（五家引擎建夹/移动已点亮，
///   逐条记账、失败不连坐、缓存归档标记防重复移）；
/// - 视图缓存与静默刷新、聚合去重、单盘失败落告警行，都照魔蚁
///   口径；未登录时是空态 + 「去网盘登录」跳 [CloudDriveScreen]
///   （登录/凭证/上传/离线管理页，与本主体分工不混）。
///
/// 首页「网盘」档的内容区用它（分类行右侧固定入口选中后显示）；
/// 登录管理仍走 [CloudDriveScreen]，从本主体的「管理」按钮或
/// 未登录空态进入，回来后自动重读登录态。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../services/drama_site_content.dart';
import '../services/library_store.dart';
import '../services/drama_site_play.dart';
import '../services/source_registry.dart';
import '../tmdb/tmdb_config.dart';
import '../tmdb/tmdb_metadata.dart';
import '../tmdb/tmdb_service.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_shelf.dart';
import 'cloud_cover_scrape.dart';
import 'cloud_drive_client.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'pan_scrape_adapter.dart';
import 'pan_scrape_actress.dart';
import 'pan_scrape_ad_disposal.dart';
import 'pan_scrape_archiver.dart';
import 'pan_scrape_auto_queue.dart';
import 'pan_scrape_move_executor.dart';
import 'pan_scrape_user_move.dart';
import 'pan_media_wall.dart';
import 'pan_scrape_adapters_impl.dart';
import 'pan_scrape_archive.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_models.dart';
import 'pan_scrape_progress_bar.dart';
import 'pan_scrape_service.dart';
import 'pan_scrape_settings.dart';
import 'cloud_drive_screen.dart';
import 'cloud_drive_stations.dart';

/// 网盘客户端工厂（测试注入假网关的客户端；缺省按网盘 id 现建，
/// 与站表 clientFor 的 cloud 分支同一构造）。
typedef PanMediaClientFactory =
    CloudDriveContentClient Function(String providerId);

/// 番号封面取数（测试注入；缺省走 [PanCoverScrapeService] 真链）。
typedef PanMediaCoverFetcher = Future<String> Function(String code);

/// TMDB 元数据取数（测试注入；缺省走 [TmdbService] 真链）。
typedef PanMediaMetadataFetcher =
    Future<TmdbMetadata?> Function({
      required String title,
      String? year,
      String? typeHint,
    });

/// 点视频卡的打开动作（测试注入；缺省走 [openDramaSiteItem]）。
typedef PanMediaOpenItem =
    void Function(BuildContext context, String siteId, DramaSiteItem item);

/// 已登录网盘条目读取（测试注入；缺省读 [CloudDriveStations.entries]）。
typedef PanMediaDriveEntries = List<SourceEntry> Function();

class CloudMultimediaBody extends StatefulWidget {
  const CloudMultimediaBody({
    super.key,
    this.clientFactory,
    this.coverFetcher,
    this.metadataFetcher,
    this.onOpenItem,
    this.driveEntries,
    this.onOpenCloudLogin,
    this.scrapeSettings,
    this.actressMatcher,
    this.showControls = true,
  });

  final PanMediaClientFactory? clientFactory;
  final PanMediaCoverFetcher? coverFetcher;
  final PanMediaMetadataFetcher? metadataFetcher;
  final PanMediaOpenItem? onOpenItem;
  final PanMediaDriveEntries? driveEntries;

  /// 未登录空态/管理按钮的跳转；缺省推 [CloudDriveScreen]。
  final VoidCallback? onOpenCloudLogin;

  /// 刮削设置覆盖（测试/外层指定时用；缺省读设置存取，
  /// 读不到用出厂默认档）。
  final PanScrapeSettings? scrapeSettings;

  /// 女优名匹配器覆盖（测试注入；缺省走生产装配——假管线
  /// 下默认空匹配器，不许碰真网络）。
  final PanActressNameMatcher? actressMatcher;

  /// 是否画控制行（网盘切换／搜索／视图切换）。首页网盘档
  /// 只留浏览本身时传 false（2026-12-10 网盘页清理 1281），
  /// 控制行全撤进设置「数据」类「网盘浏览」的完整主体。
  final bool showControls;

  @override
  State<CloudMultimediaBody> createState() => _CloudMultimediaBodyState();
}

/// 一条带归属网盘的条目（聚合视图里点卡/下钻要知道回哪个网盘）。
class _PanEntry {
  const _PanEntry(this.providerId, this.item);
  final String providerId;
  final DramaSiteItem item;
  String get key => '$providerId|${item.id}';
  bool get isFolder => CloudDriveContentClient.isFolderItemId(item.id);

  /// 引擎聚合的虚拟「全部」夹：点了是聚合视图，不参与刮削。
  bool get isAggregateFolder =>
      item.id == '${CloudDriveContentClient.folderItemPrefix}__all__';
}

class _CloudMultimediaBodyState extends State<CloudMultimediaBody> {
  static const _pageCacheCap = 32;

  final _searchController = TextEditingController();
  final _clients = <String, CloudDriveContentClient>{};

  List<SourceEntry> _drives = const [];
  String _driveIdsStamp = '';
  String _selectedSource = '';
  final _drillStack =
      <({String providerId, String categoryId, String title})>[];
  var _entries = const <_PanEntry>[];
  var _loading = false;
  var _error = '';
  var _warning = '';

  /// _error 是否为限流友好提示（普通文字色、不是故障红字）。
  var _errorIsNotice = false;

  /// 刮削后的展示副本（条目 key → 副本），原条目身份不变。
  final _display = <String, DramaSiteItem>{};

  /// 刮削管线（pan_scrape_*）：合并元数据与归档分类按条目
  /// key 存，卡面/副题/分类筛选都读它。
  final _scrapeMeta = <String, PanScrapedMeta>{};
  final _scrapeCategory = <String, String>{};
  PanScrapeService? _scrapeService;

  /// 刮后真实归档编排器（补移动批）：与刮削服务共用同一
  /// 份缓存（归档标记打在那里）；服务重建时一并作废。
  PanScrapeArchiver? _archiver;

  /// 后台自动刮削队列（2026-11-29 后台自动批）：进程级单
  /// 例，登录起轮发现＋后台刮＋广告处置；本页只挂它的进
  /// 度条与虚拟集中呈现，页面生死不影响队列。
  PanScrapeAutoQueue? _autoQueue;

  /// 虚拟集中（移不动转虚拟）的条目键集合：正常列表里隐
  /// 藏、只在「广告·未识别」集合里露面。
  var _virtualDisposedKeys = const <String>{};
  String _categoryFilter = '';

  /// 视图模式：true＝媒体库海报墙（默认，主体是刮削缓存
  /// 里的成果），false＝文件夹浏览（次级入口，原样保留）。
  var _showWall = true;

  /// 海报墙数据（刮削缓存组墙结果）；null＝还没组过。
  PanMediaWallData? _wallData;
  var _wallLoading = false;

  /// 后台队列上一帧是否在跑（由活转闲＝一轮刮完，重组墙）。
  var _queueWasActive = false;
  final _pageCache = <String, ({List<_PanEntry> entries, String warning})>{};
  var _generation = 0;
  var _tmdbConfig = const TmdbConfig();

  late PanScrapeSettings _scrapeSettings =
      widget.scrapeSettings ?? PanScrapeDefaults.settings;

  bool get _fakePipeline =>
      widget.coverFetcher != null || widget.metadataFetcher != null;

  PanScrapeService get _service {
    final existing = _scrapeService;
    if (existing != null) return existing;
    final PanScrapeService built;
    if (_fakePipeline) {
      built = PanScrapeService(
        settings: _scrapeSettings,
        adapters: {
          'local': _FakeCoverAdapter(widget.coverFetcher ?? (_) async => ''),
          'tmdb': _FakeTmdbAdapter(
            widget.metadataFetcher ??
                ({
                  required String title,
                  String? year,
                  String? typeHint,
                }) async => null,
            _tmdbConfig,
          ),
          for (final spec in panScrapeSiteSpecs.values)
            if (spec.id != 'local' && spec.id != 'tmdb')
              spec.id: PanSpecOnlyAdapter(spec),
        },
        cache: PanScrapeMemoryCache(),
        // 假管线不许碰真网络：女优匹配默认空匹配器（不问库
        // 不问 JavDB），命中由调用方经 actressMatcher 注入。
        actressMatcher:
            widget.actressMatcher ?? PanActressNameMatcher.none(),
        sleeper: (_) async {},
      );
    } else {
      final gfriends = PanGfriendsAvatarSource();
      final deps = PanScrapeDeps(tmdbConfig: _tmdbConfig);
      built = PanScrapeService(
        settings: _scrapeSettings,
        deps: deps,
        // 与后台队列共用同一份缓存实例：两边同写同读一份，
        // 免得两个 PrefsCache 实例整表互覆（后台自动批）。
        cache: PanScrapeAutoQueue.sharedCacheFor(_scrapeSettings),
        avatarFiller: (name) => gfriends.avatarFor(name, deps),
        actressMatcher: widget.actressMatcher,
      );
    }
    _scrapeService = built;
    return built;
  }

  CloudDriveContentClient _client(String providerId) => _clients.putIfAbsent(
    providerId,
    () =>
        widget.clientFactory?.call(providerId) ??
        CloudDriveContentClient(providerId: providerId),
  );

  static String _providerIdOf(SourceEntry entry) =>
      entry.id.startsWith('cloud:') ? entry.id.substring(6) : entry.id;

  @override
  void initState() {
    super.initState();
    _syncDrives();
    unawaited(_loadTmdbConfig());
    if (widget.scrapeSettings == null && !_fakePipeline) {
      unawaited(_loadScrapeSettings());
    }
    if (_drives.isNotEmpty) unawaited(_load());
    if (_drives.isNotEmpty) unawaited(_loadWall());
    if (!_fakePipeline) unawaited(_attachAutoQueue());
  }

  /// 挂上后台自动队列：起单例（首开本页时装配）、订阅处置
  /// 变更、把当前登录集合喂给它。队列起不来不挡浏览。
  /// 队列已在（切页签回来）：同步挂上，进度条按当前快照
  /// 立刻显示，不用等装配那趟异步。
  Future<void> _attachAutoQueue() async {
    final existing = PanScrapeAutoBootstrap.queueOrNull;
    if (existing != null) {
      _bindAutoQueue(existing);
      return;
    }
    try {
      final queue = await PanScrapeAutoBootstrap.start();
      if (!mounted) return;
      _bindAutoQueue(queue);
      if (mounted) setState(() {});
    } catch (_) {
      // 后台队列是补数设施，装配失败静默、页面照常浏览。
    }
  }

  /// 订阅队列并把当前登录集合喂给它（首挂／复挂共用）：
  /// 同集重调也会触发队列续跑（掉队任务起新轮再喂）。
  void _bindAutoQueue(PanScrapeAutoQueue queue) {
    _autoQueue = queue;
    queue.disposalVersion.addListener(_onDisposalChanged);
    queue.organizeVersion.addListener(_onDisposalChanged);
    _queueWasActive = queue.progress.value.active;
    queue.progress.addListener(_onQueueProgress);
    unawaited(_reloadVirtualDisposed());
    queue.onLoggedInProviders(_drives.map(_providerIdOf).toSet());
  }

  void _onDisposalChanged() {
    unawaited(_reloadVirtualDisposed());
    unawaited(_loadWall());
  }

  /// 后台队列一轮刮完（进度由活转闲）后重组海报墙：新刮
  /// 到的成果不用等用户切页就上墙。
  void _onQueueProgress() {
    final queue = _autoQueue;
    if (queue == null) return;
    final active = queue.progress.value.active;
    if (_queueWasActive && !active) unawaited(_loadWall());
    _queueWasActive = active;
  }

  Future<void> _reloadVirtualDisposed() async {
    final queue = _autoQueue;
    if (queue == null) return;
    try {
      final keys = await queue.disposalStore.virtualItemKeys();
      if (!mounted) return;
      setState(() => _virtualDisposedKeys = keys);
    } catch (_) {
      // 账本读不到时不藏任何条目（防误藏，与处置口径一致）。
    }
  }

  Future<void> _loadScrapeSettings() async {
    try {
      final loaded = await PanScrapeSettingsStore().load();
      if (!mounted) return;
      setState(() {
        _scrapeSettings = loaded;
        _scrapeService = null;
        _archiver = null;
      });
      unawaited(_loadWall());
      unawaited(PanScrapeAutoBootstrap.reloadSettings(loaded));
    } catch (_) {
      // 读不到就用出厂默认档，刮削是补数、不挡列表。
    }
  }

  Future<void> _loadTmdbConfig() async {
    try {
      final config = await TmdbConfig.load();
      if (mounted) setState(() => _tmdbConfig = config);
    } catch (_) {
      // 配置读不到就用缺省配置：刮削是补数，失败静默不挡列表。
    }
  }

  /// 重读已登录网盘条目；集合变了（登录/退出回来）就重置视图，
  /// 与魔蚁 didUpdateWidget 的口径一致。返回是否发生重置。
  bool _syncDrives() {
    final entries = widget.driveEntries?.call() ?? CloudDriveStations.entries;
    final stamp = entries.map((e) => e.id).join(',');
    if (stamp == _driveIdsStamp && _drives.isNotEmpty) return false;
    final changed = stamp != _driveIdsStamp;
    _drives = entries;
    _driveIdsStamp = stamp;
    if (changed) {
      _selectedSource = '';
      _drillStack.clear();
      _display.clear();
      _scrapeMeta.clear();
      _scrapeCategory.clear();
      _categoryFilter = '';
      _pageCache.clear();
      _entries = const [];
      _wallData = null;
      // 登录集合变了同步给后台队列：新登录起发现轮、退出清队。
      _autoQueue?.onLoggedInProviders(entries.map(_providerIdOf).toSet());
    }
    return changed;
  }

  @override
  void dispose() {
    _generation++;
    _autoQueue?.disposalVersion.removeListener(_onDisposalChanged);
    _autoQueue?.organizeVersion.removeListener(_onDisposalChanged);
    _autoQueue?.progress.removeListener(_onQueueProgress);
    _searchController.dispose();
    super.dispose();
  }

  String _pageKey(String query) {
    if (_drillStack.isNotEmpty) {
      final top = _drillStack.last;
      return 'drill|${top.providerId}|${top.categoryId}|$query';
    }
    return 'root|$_selectedSource|$query';
  }

  void _cachePage(String key, List<_PanEntry> entries, String warning) {
    _pageCache.remove(key);
    _pageCache[key] = (entries: entries, warning: warning);
    while (_pageCache.length > _pageCacheCap) {
      _pageCache.remove(_pageCache.keys.first);
    }
  }

  Future<void> _load({bool clearFirst = false, bool dropCache = false}) async {
    if (_syncDrives() && _drives.isEmpty) {
      setState(() {
        _loading = false;
        _error = '';
        _errorIsNotice = false;
        _warning = '';
      });
      return;
    }
    final query = _searchController.text.trim();
    final key = _pageKey(query);
    if (dropCache) _pageCache.remove(key);
    if (!dropCache) {
      final cached = _pageCache[key];
      if (cached != null) {
        final generation = ++_generation;
        setState(() {
          _entries = cached.entries;
          _warning = cached.warning;
          _loading = false;
          _error = '';
          _errorIsNotice = false;
        });
        unawaited(_enrichAll(cached.entries, generation));
        unawaited(_refreshInBackground(key, query, generation));
        return;
      }
    }
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
      _errorIsNotice = false;
      if (clearFirst) _entries = const [];
    });
    try {
      final result = await _fetchView(query);
      if (!mounted || generation != _generation) return;
      _cachePage(key, result.entries, result.warning);
      setState(() {
        _entries = result.entries;
        _warning = result.warning;
        _loading = false;
      });
      unawaited(_enrichAll(result.entries, generation));
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        if (isScrapeRateLimitError(error)) {
          // 限流不是故障：友好文案＋普通色，不许显成故障
          // 红字；其余失败原样不动。2026-12-11 起限流停下
          // 不再自动续跑，文案不许再写「自动放慢/稍后继续」。
          _error = '${_currentDriveName()} 请求太频繁，已停下，请稍后手动刷新重试';
          _errorIsNotice = true;
        } else {
          _error = _errorText(error);
          _errorIsNotice = false;
        }
      });
    }
  }

  /// 当前视图所属网盘名（限流文案用）：下钻中取所在盘、
  /// 否则取选中盘；聚合视图取第一家。
  String _currentDriveName() {
    if (_drillStack.isNotEmpty) return _driveName(_drillStack.last.providerId);
    if (_selectedSource.isNotEmpty) return _driveName(_selectedSource);
    if (_drives.isNotEmpty) return _driveName(_providerIdOf(_drives.first));
    return '网盘';
  }

  /// 缓存命中后的静默刷新：现拉与缓存比对，有变化才换上并回写；
  /// 没变化/失败都不动界面（照魔蚁口径）。
  Future<void> _refreshInBackground(
    String key,
    String query,
    int generation,
  ) async {
    try {
      final result = await _fetchView(query);
      if (!mounted || generation != _generation) return;
      final cached = _pageCache[key];
      if (cached == null || _sameEntries(cached.entries, result.entries)) {
        return;
      }
      _cachePage(key, result.entries, result.warning);
      setState(() {
        _entries = result.entries;
        _warning = result.warning;
      });
      unawaited(_enrichAll(result.entries, generation));
    } catch (_) {
      // 静默刷新失败：继续显示缓存页。
    }
  }

  bool _sameEntries(List<_PanEntry> a, List<_PanEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].item.title != b[i].item.title ||
          a[i].item.cover != b[i].item.cover) {
        return false;
      }
    }
    return true;
  }

  /// 取当前视图：下钻中只取所在夹；否则按选中网盘取，或聚合
  /// 全部网盘（去重、单盘失败落告警）。单目标失败抛给上层落错误态。
  Future<({List<_PanEntry> entries, String warning})> _fetchView(
    String query,
  ) async {
    if (_drillStack.isNotEmpty) {
      final top = _drillStack.last;
      final client = _client(top.providerId);
      final items = query.isEmpty
          ? (await client.catalog(top.categoryId, 1)).items
          : await client.searchIn(top.categoryId, query);
      return (
        entries: [for (final item in items) _PanEntry(top.providerId, item)],
        warning: '',
      );
    }
    final targets = _selectedSource.isEmpty
        ? _drives.map(_providerIdOf).toList()
        : [_selectedSource];
    if (targets.length == 1) {
      final client = _client(targets.first);
      final items = query.isEmpty
          ? (await client.catalog(
              CloudDriveContentClient.rootCategoryId,
              1,
            )).items
          : await client.search(query);
      return (
        entries: [for (final item in items) _PanEntry(targets.first, item)],
        warning: '',
      );
    }
    final entries = <_PanEntry>[];
    final seen = <String>{};
    final warnings = <String>[];
    for (final providerId in targets) {
      try {
        final client = _client(providerId);
        final items = query.isEmpty
            ? (await client.catalog(
                CloudDriveContentClient.rootCategoryId,
                1,
              )).items
            : await client.search(query);
        for (final item in items) {
          final entry = _PanEntry(providerId, item);
          if (seen.add(entry.key)) entries.add(entry);
        }
      } catch (error) {
        final name = _driveName(providerId);
        warnings.add('$name 加载失败：${_errorText(error)}');
      }
    }
    return (entries: entries, warning: warnings.join(' '));
  }

  String _driveName(String providerId) {
    for (final entry in _drives) {
      if (_providerIdOf(entry) == providerId) return entry.name;
    }
    return providerId;
  }

  String _errorText(Object error) {
    final text = error.toString();
    return text.isEmpty ? '加载失败，请检查网络后重试' : text;
  }

  // --------------------------------------------------------------------------
  // 刮削补数（后台、静默回落）
  // --------------------------------------------------------------------------

  DramaSiteItem _displayOf(_PanEntry entry) =>
      _display[entry.key] ?? entry.item;

  /// 刮削管线（pan_scrape_service）：识别分型 → 缓存 →
  /// 站点链回退 → 字段合并 → 分类，后台跑、不挡浏览与
  /// 播放；结果只改展示副本（标题/封面/副题），原条目身
  /// 份与打开链不动。未刮/刮不到时保持原文件名原样。
  Future<void> _enrichAll(List<_PanEntry> entries, int generation) async {
    final candidates = entries
        .where((e) => !e.isAggregateFolder)
        .take(_scrapeSettings.perPageCap)
        .toList();
    if (candidates.isEmpty) return;
    final service = _service;
    var next = 0;
    Future<void> worker() async {
      while (mounted && generation == _generation) {
        if (next >= candidates.length) return;
        final entry = candidates[next++];
        await _scrapeOne(service, entry, force: false);
        if (!mounted || generation != _generation) return;
      }
    }

    await Future.wait([
      for (var i = 0; i < _scrapeSettings.concurrency; i++) worker(),
    ]);
  }

  Future<void> _scrapeOne(
    PanScrapeService service,
    _PanEntry entry, {
    required bool force,
  }) async {
    // 广告类扩展名（2026-12-11：txt/html/apk/exe 刮出来基本是
    // 游戏推广广告）：不发刮削请求、不写缓存记录，与自动队列
    // 入队筛同一口径。文件夹不拦（夹名可能带点，刮名补封面）。
    if (!entry.item.id.startsWith('folder:') &&
        panAutoAdExtensions.contains(fileExtension(entry.item.title))) {
      return;
    }
    final identity = panIdentify(entry.item.title);
    final PanScrapeOutcome outcome;
    if (!_scrapeSettings.autoScrape && !force) {
      // 自动刮关：只认缓存里已有的结果，不发新请求。
      final cached =
          await service.cache.byItem(entry.key) ??
          await service.cache.byIdentity(identity.stableKey);
      if (cached == null) return; // 没刮过：不下分类结论
      if (cached.isNegative) {
        if (mounted) {
          setState(() => _scrapeCategory[entry.key] = 'unidentified');
        }
        return;
      }
      outcome = PanScrapeOutcome(
        identity: identity,
        meta: cached.meta,
        complete: cached.meta!.isComplete,
        categoryId: panClassify(identity, cached.meta),
        fromCache: true,
        visitedSites: const [],
      );
    } else {
      outcome = await service.scrape(
        identity,
        itemKey: entry.key,
        force: force,
      );
    }
    if (!mounted) return;
    setState(() {
      _scrapeCategory[entry.key] = outcome.categoryId;
      final meta = outcome.meta;
      if (meta == null) return;
      _scrapeMeta[entry.key] = meta;
      final base = _display[entry.key] ?? entry.item;
      final scrapedCover = meta.displayCover(
        preferVertical: _scrapeSettings.preferVerticalPoster,
      );
      _display[entry.key] = DramaSiteItem(
        id: base.id,
        title: meta.title.isNotEmpty ? meta.title : base.title,
        cover: scrapedCover.isNotEmpty ? scrapedCover : base.cover,
        remark: base.remark,
      );
    });
    _maybeArchive(entry, outcome);
  }

  PanScrapeArchiver get _archiverInstance {
    final existing = _archiver;
    if (existing != null) return existing;
    final built = PanScrapeArchiver(
      settings: _scrapeSettings,
      cache: _service.cache,
      executorFor: (_) => EnginePanDriveMoveExecutor(
        engineProvider: CloudDriveFactory.engine,
      ),
    );
    _archiver = built;
    return built;
  }

  /// 刮后真实归档（补移动批）：开关开、非文件夹、非注入
  /// 假管线时，后台把刮成且分类明确的条目移进网盘分类
  /// 文件夹。三道闸与幂等都在归档器里把；这里失败全静
  /// 默（归档是补数动作、不挡浏览，逐条原因在归档器记账
  /// 里）。注意：条目移走后当前页的展示副本仍在，刷新/
  /// 重进文件夹后以网盘实况为准。
  void _maybeArchive(_PanEntry entry, PanScrapeOutcome outcome) {
    if (!_scrapeSettings.realMoveEnabled) return;
    if (_fakePipeline) return;
    if (entry.item.id.startsWith('folder:')) return;
    unawaited(_archive(entry, outcome));
  }

  /// 条目当前所在文件夹（记账用）：取下钻栈里该网盘最深
  /// 一层的文件夹 id；没下钻过就是根目录（记空串）。
  String _currentFolderIdOf(String providerId) {
    for (final level in _drillStack.reversed) {
      if (level.providerId != providerId) continue;
      const prefix = 'folder:';
      return level.categoryId.startsWith(prefix)
          ? level.categoryId.substring(prefix.length)
          : level.categoryId;
    }
    return '';
  }

  Future<void> _archive(_PanEntry entry, PanScrapeOutcome outcome) async {
    try {
      await _archiverInstance.archiveOne(
        PanArchiveJob(
          providerId: entry.providerId,
          itemKey: entry.key,
          itemId: entry.item.id,
          fileName: entry.item.title,
          fromFolderId: _currentFolderIdOf(entry.providerId),
          outcome: outcome,
        ),
      );
    } catch (_) {
      // 归档失败静默：原因在归档器记账里，文件仍在原地。
    }
  }

  /// 手动重刮（长按卡片）：绕缓存强制重走链，结果用
  /// SnackBar 明示——刮成报标题、没刮到报保持原名。
  Future<void> _rescrapeEntry(_PanEntry entry) async {
    final outcome = await _service.scrape(
      panIdentify(entry.item.title),
      itemKey: entry.key,
      force: true,
    );
    if (!mounted) return;
    await _scrapeOne(_service, entry, force: false);
    _showRescrapeResult(outcome);
  }

  void _showRescrapeResult(PanScrapeOutcome outcome) {
    final messenger = ScaffoldMessenger.of(context);
    if (outcome.meta != null && outcome.complete) {
      messenger.showSnackBar(
        SnackBar(content: Text('已刮到：${outcome.meta!.title}')),
      );
    } else if (outcome.meta != null) {
      messenger.showSnackBar(const SnackBar(content: Text('刮到部分信息，封面或标题仍缺')));
    } else {
      messenger.showSnackBar(const SnackBar(content: Text('没刮到，保持原文件名')));
    }
  }

  // --------------------------------------------------------------------------
  // 媒体库海报墙（默认视图）：主体是刮削缓存里的成果
  // --------------------------------------------------------------------------

  /// 读刮削缓存组墙：范围＝选中网盘（或全部已登录盘），
  /// 虚拟集中键摘去广告组。缓存读不到时保留旧墙、不报错
  /// （墙是呈现层，失败静默与全页补数口径一致）。
  Future<void> _loadWall() async {
    if (_drives.isEmpty) return;
    if (mounted) setState(() => _wallLoading = true);
    try {
      final records = await _service.cache.allRecords();
      if (!mounted) return;
      final scope = _selectedSource.isEmpty
          ? _drives.map(_providerIdOf).toSet()
          : {_selectedSource};
      var wall = buildPanMediaWall(
        records: records,
        providerScope: scope,
        virtualDisposedKeys: _virtualDisposedKeys,
        preferVerticalPoster: _scrapeSettings.preferVerticalPoster,
      );
      // 继续观看段：读既有播放历史（记忆播放同一份历史
      // 盒），只取网盘条目；历史读不到就没这段，不挡墙。
      try {
        final history = LibraryStore.instance.historySnapshot();
        final scrapedByItemKey = <String, PanMediaWallEntry>{
          for (final entry in [
            ...wall.recent,
            for (final group in wall.groups) ...group.entries,
            ...wall.unidentified,
          ])
            entry.itemKey: entry,
        };
        wall = wall.withContinueWatching(
          buildPanContinueWatching(
            history: history,
            providerScope: scope,
            scrapedByItemKey: scrapedByItemKey,
          ),
        );
      } catch (_) {
        // 历史盒未就绪（测试/首启）：继续观看段留空。
      }
      setState(() {
        _wallData = wall;
        _wallLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _wallLoading = false);
    }
  }

  /// 点继续观看卡：重建条目走既有打开链，播放器打开后
  /// 按历史自动续播（续播判定在播放侧，本页不重复实现）。
  /// 文件条目先按墙卡同口径种条目直达（见 [_openWallFile]）。
  void _onTapContinueWatching(PanContinueWatchingEntry entry) {
    final panEntry = _PanEntry(
      entry.providerId,
      DramaSiteItem(id: entry.itemId, title: entry.title, cover: entry.cover),
    );
    unawaited(
      _openWallFile(
        providerId: entry.providerId,
        itemId: entry.itemId,
        fileName: entry.fileName,
        panEntry: panEntry,
      ),
    );
  }

  /// 点墙上卡片（2026-11-30 镜像批件①直达口径）：文件夹
  /// 维持原下钻；文件条目凭刮削记录自带的文件名先给引擎
  /// 种条目再走既有打开链，不再依赖实时列表回填——回填
  /// 失败不许把用户弹去文件夹视图或打开坏详情页，定位
  /// 不了就留在墙面给中文原因。
  void _onTapWallEntry(PanMediaWallEntry entry) {
    final panEntry = _PanEntry(
      entry.providerId,
      DramaSiteItem(id: entry.itemId, title: entry.title, cover: entry.cover),
    );
    if (entry.isFolder) {
      setState(() => _showWall = false);
      _onTapEntry(panEntry);
      return;
    }
    unawaited(
      _openWallFile(
        providerId: entry.providerId,
        itemId: entry.itemId,
        fileName: entry.fileName,
        panEntry: panEntry,
      ),
    );
  }

  /// 墙上文件条目的直达打开：文件名缺（老记录）→ 不导
  /// 航、留在墙面给原因；有文件名 → 经登记表取该站客户
  /// 端，是网盘客户端就先种条目，种成才走原打开链，种
  /// 不成（未登录等）同样留在墙面给原因。取不到网盘客
  /// 户端（测试注入打开链等情形）不误伤、直接走原链。
  Future<void> _openWallFile({
    required String providerId,
    required String itemId,
    required String fileName,
    required _PanEntry panEntry,
  }) async {
    if (fileName.isEmpty) {
      _showWallNotice('这条记录是早先刮的，缺文件名没法直达，进文件夹打开一次就恢复');
      return;
    }
    DramaSiteContentClient? client;
    try {
      client = await SourceRegistry.instance.clientFor('cloud:$providerId');
    } catch (_) {
      client = null;
    }
    if (!mounted) return;
    if (client is CloudDriveContentClient) {
      final seeded = await client.seedFileEntry(
        fileId: _wallFileIdOf(itemId),
        fileName: fileName,
      );
      if (!mounted) return;
      if (!seeded) {
        _showWallNotice('${_driveName(providerId)} 还没登录或暂时取不到这条文件，先在文件夹里打开一次');
        return;
      }
    }
    _onTapEntry(panEntry);
  }

  /// 条目 id → 网盘文件 id：墙条目是 dramaId 形
  /// （`<网盘>:<文件id>`），继续观看是历史 id 形
  /// （`cloud:<网盘>:<文件id>`），都归一到文件 id。
  String _wallFileIdOf(String itemId) {
    var id = itemId;
    if (id.startsWith('cloud:')) id = id.substring('cloud:'.length);
    return CloudDriveEngine.fileIdOf(id);
  }

  void _showWallNotice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// 墙上长按强刮：身份由稳定钥匙重建（缓存里没有原始
  /// 文件名），刮完重组墙并按既有口径报结果。
  Future<void> _rescrapeWallEntry(PanMediaWallEntry entry) async {
    final outcome = await _service.scrape(
      panIdentityFromStableKey(entry.identityKey, meta: entry.meta),
      itemKey: entry.itemKey,
      force: true,
    );
    if (!mounted) return;
    unawaited(_loadWall());
    _showRescrapeResult(outcome);
  }

  // --------------------------------------------------------------------------
  // 手动移动（2026-12-11 补用户入口批）：长按操作单 →
  // 选目标目录 → 引擎 moveDriveFileToFolderById（各家
  // provider.moveFile）→ 成功同步刮削记录位置并刷新当
  // 前列表。移动接口本体不动，只加这一层入口与同步。
  // --------------------------------------------------------------------------

  /// 墙上条目长按：操作单（重新刮削／移动到…）。来源位
  /// 置取刮削记录的 folderId（老记录没记过＝未知，不拦）。
  Future<void> _showWallEntryActions(PanMediaWallEntry entry) async {
    final record = await _service.cache.byItem(entry.itemKey);
    await _showEntryActions(
      providerId: entry.providerId,
      itemKey: entry.itemKey,
      fileId: _wallFileIdOf(entry.itemId),
      title: entry.title,
      isFolder: entry.isFolder,
      sourceFolderId: record?.folderId ?? '',
      sourceFolderPath: record?.folderPath ?? '',
      sourceKnown: record != null && record.folderId.isNotEmpty,
      onRescrape: () => _rescrapeWallEntry(entry),
    );
  }

  /// 文件夹视图条目长按：操作单（重新刮削／移动到…）。
  /// 来源位置就是当前下钻到的文件夹（没下钻＝根目录，
  /// 位置已知）。聚合虚拟夹（folder:__all__）不是真文件
  /// 夹，不给移动、只保留重刮。
  Future<void> _showFolderEntryActions(_PanEntry entry) async {
    if (entry.isAggregateFolder) {
      await _rescrapeEntry(entry);
      return;
    }
    final currentPath = _drillStack
        .where((level) => level.providerId == entry.providerId)
        .map((level) => level.title)
        .join('/');
    await _showEntryActions(
      providerId: entry.providerId,
      itemKey: entry.key,
      fileId: CloudDriveEngine.fileIdOf(entry.item.id),
      title: _displayOf(entry).title,
      isFolder: entry.isFolder,
      sourceFolderId: _currentFolderIdOf(entry.providerId),
      sourceFolderPath: currentPath,
      sourceKnown: true,
      onRescrape: () => _rescrapeEntry(entry),
    );
  }

  /// 长按操作单：重新刮削（既有行为）与移动到…（新增）。
  Future<void> _showEntryActions({
    required String providerId,
    required String itemKey,
    required String fileId,
    required String title,
    required bool isFolder,
    required String sourceFolderId,
    required String sourceFolderPath,
    required bool sourceKnown,
    required Future<void> Function() onRescrape,
  }) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ListTile(
              key: const ValueKey('pan-entry-action-rescrape'),
              leading: const Icon(Icons.refresh),
              title: const Text('重新刮削'),
              onTap: () => Navigator.of(context).pop('rescrape'),
            ),
            ListTile(
              key: const ValueKey('pan-entry-action-move'),
              leading: const Icon(Icons.drive_file_move_outlined),
              title: const Text('移动到…'),
              onTap: () => Navigator.of(context).pop('move'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'rescrape') {
      await onRescrape();
      return;
    }
    await _moveEntry(
      providerId: providerId,
      itemKey: itemKey,
      fileId: fileId,
      isFolder: isFolder,
      sourceFolderId: sourceFolderId,
      sourceFolderPath: sourceFolderPath,
      sourceKnown: sourceKnown,
    );
  }

  /// 手动移动全程：选目标夹 → 编排器执行＋同步记录位
  /// 置 → 成功刷新当前列表（墙重组墙、文件夹视图重拉
  /// 列表），失败只报原因、原记录与条目都不动。
  Future<void> _moveEntry({
    required String providerId,
    required String itemKey,
    required String fileId,
    required bool isFolder,
    required String sourceFolderId,
    required String sourceFolderPath,
    required bool sourceKnown,
  }) async {
    final engine = await CloudDriveFactory.engine();
    final rootId = engine.driveRootFolderId(providerId);
    // 来源已知时空串＝根目录，归一到真根 id（各家根 id
    // 形态不一：'0'/'root'/'/'/''，只认引擎的口径）；
    // 来源未知（墙上老记录没记过位置）时不归一、不拦。
    final effectiveSource = sourceKnown
        ? (sourceFolderId.isEmpty ? rootId : sourceFolderId)
        : '';
    final start = PanMoveTargetFolder(
      folderId: sourceKnown ? effectiveSource : rootId,
      folderPath: sourceKnown ? sourceFolderPath : '',
      name: sourceKnown && sourceFolderPath.isNotEmpty
          ? sourceFolderPath.split('/').last
          : '根目录',
    );
    final target = await _pickMoveTarget(
      providerId: providerId,
      engine: engine,
      start: start,
      sourceFolderId: effectiveSource,
      excludeFolderId: isFolder ? fileId : '',
    );
    if (target == null || !mounted) return;
    final mover = PanScrapeUserMove(
      cache: _service.cache,
      moveFile:
          ({
            required String providerId,
            required String fileId,
            required String targetFolderId,
          }) => engine.moveDriveFileToFolderById(
            providerId: providerId,
            fileId: fileId,
            targetFolderId: targetFolderId,
          ),
    );
    final result = await mover.move(
      providerId: providerId,
      itemKey: itemKey,
      fileId: fileId,
      targetFolderId: target.folderId,
      targetFolderPath: target.folderPath,
      sourceFolderId: effectiveSource,
    );
    if (!mounted) return;
    if (result.moved) {
      _showWallNotice(
        '已移入「${target.folderPath.isEmpty ? '根目录' : target.folderPath}」',
      );
      if (_showWall) {
        unawaited(_loadWall());
      } else {
        unawaited(_load(dropCache: true));
      }
    } else {
      _showWallNotice(result.reason);
    }
  }

  /// 选目标文件夹：从 [start] 夹起列子文件夹（只列夹、
  /// 最多翻 3 页），点夹名下钻、左上返回上一级，底部
  /// 「移入当前文件夹」即选当前夹。移文件夹时自身不列
  /// 出（进不去自己的子孙，不会把夹移进自己肚子里）；
  /// 当前夹就是来源夹时移入按钮置灰（编排器同夹守卫的
  /// 界面侧对应）。取消回 null。
  Future<PanMoveTargetFolder?> _pickMoveTarget({
    required String providerId,
    required CloudDriveEngine engine,
    required PanMoveTargetFolder start,
    required String sourceFolderId,
    required String excludeFolderId,
  }) async {
    return showDialog<PanMoveTargetFolder>(
      context: context,
      builder: (dialogContext) {
        final trail = <PanMoveTargetFolder>[start];
        var folders = <PanMoveTargetFolder>[];
        var loading = false;
        var error = '';
        var started = false;
        late StateSetter setDialogState;

        Future<void> loadFolders(PanMoveTargetFolder folder) async {
          setDialogState(() {
            loading = true;
            error = '';
          });
          try {
            final found = <PanMoveTargetFolder>[];
            for (var page = 1; page <= 3; page++) {
              final result = await engine.listDriveFolderFiles(
                providerId,
                folder.folderId,
                page,
              );
              for (final file in result.files) {
                if (!file.isFolder || file.id == excludeFolderId) continue;
                final path = folder.folderPath.isEmpty
                    ? file.name
                    : '${folder.folderPath}/${file.name}';
                found.add(
                  PanMoveTargetFolder(
                    folderId: file.id,
                    folderPath: path,
                    name: file.name,
                  ),
                );
              }
              if (!result.hasMore) break;
            }
            if (dialogContext.mounted) {
              setDialogState(() {
                folders = found;
                loading = false;
              });
            }
          } catch (e) {
            if (dialogContext.mounted) {
              setDialogState(() {
                error = '文件夹列表拉不到：$e';
                loading = false;
              });
            }
          }
        }

        return StatefulBuilder(
          builder: (context, setState) {
            setDialogState = setState;
            if (!started) {
              started = true;
              unawaited(loadFolders(trail.last));
            }
            final current = trail.last;
            final isSource =
                sourceFolderId.isNotEmpty &&
                current.folderId == sourceFolderId;
            return AlertDialog(
              title: const Text('移动到…'),
              content: SizedBox(
                width: double.maxFinite,
                height: 360,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (trail.length > 1)
                          IconButton(
                            key: const ValueKey('pan-move-target-back'),
                            icon: const Icon(Icons.arrow_back),
                            tooltip: '返回上一级',
                            onPressed: () {
                              setDialogState(() => trail.removeLast());
                              unawaited(loadFolders(trail.last));
                            },
                          ),
                        Expanded(
                          child: Text(
                            trail.map((f) => f.name).join(' / '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: loading
                          ? const Center(
                              child: CircularProgressIndicator(),
                            )
                          : error.isNotEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(error, textAlign: TextAlign.center),
                                  const SizedBox(height: 12),
                                  FilledButton(
                                    onPressed: () =>
                                        unawaited(loadFolders(current)),
                                    child: const Text('重试'),
                                  ),
                                ],
                              ),
                            )
                          : folders.isEmpty
                          ? const Center(
                              child: Text('这里没有子文件夹，可直接移入当前文件夹'),
                            )
                          : ListView.builder(
                              itemCount: folders.length,
                              itemBuilder: (context, index) {
                                final folder = folders[index];
                                return ListTile(
                                  key: ValueKey(
                                    'pan-move-target-${folder.folderId}',
                                  ),
                                  leading: const Icon(Icons.folder_outlined),
                                  title: Text(folder.name),
                                  trailing: const Icon(
                                    Icons.chevron_right,
                                  ),
                                  onTap: () {
                                    setDialogState(
                                      () => trail.add(folder),
                                    );
                                    unawaited(loadFolders(folder));
                                  },
                                );
                              },
                            ),
                    ),
                    if (isSource)
                      const Text(
                        '已经在这个文件夹里了',
                        style: TextStyle(fontSize: 12),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('pan-move-target-confirm'),
                  onPressed: isSource
                      ? null
                      : () => Navigator.of(context).pop(current),
                  child: const Text('移入当前文件夹'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 组头「全部 ›」：切文件夹视图并套对应分类筛选（筛选
  /// chip 在当前设置下不可见时只切视图、不套筛选，免得
  /// 筛了却没地方取消）。空串＝最近更新组，不筛选。
  void _onWallSeeAll(String categoryId) {
    setState(() {
      _showWall = false;
      if (categoryId.isEmpty) {
        _categoryFilter = '';
      } else if (categoryId == panAdCollectionCategoryId ||
          _scrapeSettings.archiveViewEnabled) {
        _categoryFilter = categoryId;
      }
    });
    if (_entries.isEmpty) unawaited(_load(clearFirst: true));
  }

  // 2026-12-10 网盘页清理（1281）：_openScrapeSettings 已删——
  // 刮削设置入口进设置「数据」类，设置改完由那边的入口调
  // PanScrapeAutoBootstrap.reloadSettings 重建后台队列。

  // --------------------------------------------------------------------------
  // 交互
  // --------------------------------------------------------------------------

  void _onTapEntry(_PanEntry entry) {
    if (entry.isFolder) {
      setState(() {
        _drillStack.add((
          providerId: entry.providerId,
          categoryId: entry.item.id,
          title: entry.item.title,
        ));
        _searchController.clear();
      });
      unawaited(_load(clearFirst: true));
      return;
    }
    final display = _displayOf(entry);
    final siteId = 'cloud:${entry.providerId}';
    final opener = widget.onOpenItem;
    if (opener != null) {
      opener(context, siteId, display);
    } else {
      unawaited(openDramaSiteItem(context, siteId, display));
    }
  }

  void _onBack() {
    if (_drillStack.isEmpty) return;
    setState(() {
      _drillStack.removeLast();
      _searchController.clear();
    });
    unawaited(_load(clearFirst: true));
  }

  void _onSelectDrive(String providerId) {
    if (_selectedSource == providerId) return;
    setState(() {
      _selectedSource = providerId;
      _drillStack.clear();
      _searchController.clear();
    });
    unawaited(_load(clearFirst: true));
    unawaited(_loadWall());
  }

  Future<void> _openCloudLogin() async {
    final opener = widget.onOpenCloudLogin;
    if (opener != null) {
      opener();
      return;
    }
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const CloudDriveScreen()));
    if (!mounted) return;
    // 登录/退出可能已发生：重读条目并重拉当前视图。
    _syncDrives();
    unawaited(_load(clearFirst: true, dropCache: true));
    unawaited(_loadWall());
  }

  String? _subtitleFor(_PanEntry entry) {
    final scraped = _scrapeMeta[entry.key];
    if (scraped != null) {
      final parts = <String>[
        if (scraped.releaseDate.isNotEmpty)
          scraped.releaseDate.length >= 4
              ? scraped.releaseDate.substring(0, 4)
              : scraped.releaseDate,
        if (scraped.actresses.isNotEmpty) scraped.actresses.first,
        if (scraped.rating.isNotEmpty) '评分 ${scraped.rating}',
      ];
      if (parts.isNotEmpty) return parts.join(' · ');
    }
    return null;
  }

  // --------------------------------------------------------------------------
  // 界面
  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (_drives.isEmpty) return _loggedOutView();
    return Column(
      key: const ValueKey('pan-multimedia-body'),
      children: [
        if (_autoQueue != null)
          PanScrapeProgressBar(
            queue: _autoQueue!,
            focusProviderId: _selectedSource,
          ),
        if (widget.showControls) _driveRow(),
        if (widget.showControls) _searchRow(),
        if (widget.showControls) _viewToggleRow(),
        if (!widget.showControls && !_showWall) _backToWallRow(),
        if (!_showWall &&
            (_scrapeSettings.archiveViewEnabled ||
                _entries.any((e) => _virtualDisposedKeys.contains(e.key))))
          _categoryRow(),
        if (!_showWall && _drillStack.isNotEmpty) _breadcrumbRow(),
        if (_error.isNotEmpty && _entries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Text(
              _error,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                // 限流提示用普通文字色，不显故障红。
                color: _errorIsNotice
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        if (_warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Text(
              _warning,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _loggedOutView() {
    return Center(
      key: const ValueKey('pan-multimedia-empty'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 48),
            const SizedBox(height: 12),
            const Text('还没有登录任何网盘', style: TextStyle(fontSize: 16)),
            const SizedBox(height: 8),
            const Text(
              '登录 115 / 夸克 / 阿里 / 百度 / 移动云盘后，'
              '这里会把网盘里的视频按海报墙显示出来',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('pan-multimedia-login-button'),
              onPressed: () => unawaited(_openCloudLogin()),
              child: const Text('去网盘登录'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _driveRow() {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 4, 2, 2),
            child: Row(
              children: [
                ChoiceChip(
                  key: const ValueKey('pan-multimedia-drive-chip-all'),
                  label: const Text('全部网盘'),
                  selected: _selectedSource.isEmpty,
                  onSelected: (_) => _onSelectDrive(''),
                ),
                const SizedBox(width: 8),
                for (final entry in _drives) ...[
                  ChoiceChip(
                    key: ValueKey('pan-multimedia-drive-chip-${entry.id}'),
                    label: Text(entry.name),
                    selected: _selectedSource == _providerIdOf(entry),
                    onSelected: (_) => _onSelectDrive(_providerIdOf(entry)),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ),
        // 2026-12-10 网盘页清理（1281）：刮削设置与网盘登录与管理
        // 两颗按钮从本页撤下——刮削设置进设置「数据」类，登入并入
        // 已有项「云服务」；功能本身还在，只是不在网盘页上。
      ],
    );
  }

  /// 精简态（showControls 为 false）文件夹视图的回墙路：
  /// 视图切换行已撤，文件夹里给一个「返回媒体库」；墙数据
  /// 已在时不重拉（只切视图），没组过墙才拉一次。
  Widget _backToWallRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      child: Row(
        children: [
          TextButton.icon(
            key: const ValueKey('pan-multimedia-back-to-wall'),
            icon: const Icon(Icons.grid_view, size: 16),
            label: const Text('返回媒体库'),
            onPressed: () {
              if (_showWall) return;
              setState(() => _showWall = true);
              if (_wallData == null) unawaited(_loadWall());
            },
          ),
        ],
      ),
    );
  }

  /// 刮后分类筛选行（虚拟归档视图）：只列当前页真出现
  /// 过、且设置里勾选启用的分类；选中后海报墙只显该类。
  /// 广告处置的虚拟集中集合（「广告·未识别」）也挂在这行：
  /// 与归档视图开关无关，本页有虚拟集中条目时就出现。
  Widget _categoryRow() {
    final present = <String>{
      for (final entry in _entries)
        if (_scrapeCategory[entry.key] != null) _scrapeCategory[entry.key]!,
    };
    final chips = [
      if (_scrapeSettings.archiveViewEnabled)
        for (final category in panScrapeCategories)
          if (present.contains(category.id) &&
              _scrapeSettings.enabledCategories.contains(category.id))
            category,
    ];
    final hasAdEntries = _entries.any(
      (e) => _virtualDisposedKeys.contains(e.key),
    );
    if (chips.isEmpty && !hasAdEntries) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      child: Row(
        children: [
          ChoiceChip(
            key: const ValueKey('pan-multimedia-category-all'),
            label: const Text('全部分类'),
            selected: _categoryFilter.isEmpty,
            onSelected: (_) => setState(() => _categoryFilter = ''),
          ),
          const SizedBox(width: 8),
          for (final category in chips) ...[
            ChoiceChip(
              key: ValueKey('pan-multimedia-category-${category.id}'),
              label: Text(category.label),
              selected: _categoryFilter == category.id,
              onSelected: (_) => setState(() => _categoryFilter = category.id),
            ),
            const SizedBox(width: 8),
          ],
          if (hasAdEntries) ...[
            ChoiceChip(
              key: const ValueKey('pan-multimedia-category-ad_unidentified'),
              label: const Text(panAdCollectionLabel),
              selected: _categoryFilter == panAdCollectionCategoryId,
              onSelected: (_) =>
                  setState(() => _categoryFilter = panAdCollectionCategoryId),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  /// 视图切换行：媒体库（默认）／文件夹。文件夹视图降为
  /// 次级入口、默认不打开，但随时可达。
  Widget _viewToggleRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      child: Row(
        children: [
          ChoiceChip(
            key: const ValueKey('pan-multimedia-view-wall'),
            avatar: const Icon(Icons.grid_view, size: 16),
            label: const Text('媒体库'),
            selected: _showWall,
            onSelected: (_) {
              if (_showWall) return;
              setState(() => _showWall = true);
              unawaited(_loadWall());
            },
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            key: const ValueKey('pan-multimedia-view-folder'),
            avatar: const Icon(Icons.folder_open_outlined, size: 16),
            label: const Text('文件夹'),
            selected: !_showWall,
            onSelected: (_) {
              if (!_showWall) return;
              setState(() => _showWall = false);
              if (_entries.isEmpty) unawaited(_load(clearFirst: true));
            },
          ),
        ],
      ),
    );
  }

  Widget _searchRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('pan-multimedia-search'),
              controller: _searchController,
              decoration: const InputDecoration(
                hintText: '搜索网盘视频',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) {
                // 搜索是文件夹视图的能力：在墙上提交自动
                // 切过去，结果与既有搜索完全一致。
                if (_showWall) setState(() => _showWall = false);
                unawaited(_load());
              },
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const ValueKey('pan-multimedia-refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () => _showWall
                ? unawaited(_loadWall())
                : unawaited(_load(dropCache: true)),
          ),
        ],
      ),
    );
  }

  Widget _breadcrumbRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('pan-multimedia-back'),
            icon: const Icon(Icons.arrow_back),
            tooltip: '返回上一级',
            onPressed: _onBack,
          ),
          Expanded(
            child: Text(
              _drillStack.map((e) => e.title).join(' / '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() => _showWall ? _wallBody() : _folderBody();

  /// 媒体库墙：还没组过/组墙中先转圈；缓存里一点成果都
  /// 没有时给空态（后台在刮会自动上墙，也可先去文件夹）。
  Widget _wallBody() {
    final data = _wallData;
    if (data == null || (_wallLoading && data.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }
    if (data.isEmpty) {
      return Center(
        key: const ValueKey('pan-media-wall-empty'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.movie_outlined, size: 48),
              const SizedBox(height: 12),
              const Text('还没有刮削成果', style: TextStyle(fontSize: 16)),
              const SizedBox(height: 8),
              const Text(
                '后台刮到的影片会自动出现在这里，按电影、剧集、'
                '女优作品分组摆成海报墙；等不及也可以先去文件夹里看',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('pan-media-wall-open-folder'),
                onPressed: () {
                  setState(() => _showWall = false);
                  if (_entries.isEmpty) unawaited(_load(clearFirst: true));
                },
                child: const Text('打开文件夹'),
              ),
            ],
          ),
        ),
      );
    }
    return PanMediaWallView(
      data: data,
      onTapEntry: _onTapWallEntry,
      onLongPressEntry: (entry) => unawaited(_showWallEntryActions(entry)),
      onSeeAllGroup: _onWallSeeAll,
      onTapContinue: _onTapContinueWatching,
      providerNameOf: _driveName,
    );
  }

  Widget _folderBody() {
    if (_loading && _entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error.isNotEmpty && _entries.isEmpty) {
      return Center(
        key: const ValueKey('pan-multimedia-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(_load(dropCache: true)),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_entries.isEmpty) {
      return const Center(child: Text('这里空空如也'));
    }
    // 虚拟集中条目（广告处置移不动的）：正常视图与归档分
    // 类里都隐藏，只在「广告·未识别」集合里露面。
    final visible = _categoryFilter == panAdCollectionCategoryId
        ? [
            for (final entry in _entries)
              if (_virtualDisposedKeys.contains(entry.key)) entry,
          ]
        : _categoryFilter.isEmpty
        ? [
            for (final entry in _entries)
              if (!_virtualDisposedKeys.contains(entry.key)) entry,
          ]
        : [
            for (final entry in _entries)
              if (!_virtualDisposedKeys.contains(entry.key) &&
                  (_scrapeCategory[entry.key] ?? 'unidentified') ==
                      _categoryFilter)
                entry,
          ];
    if (visible.isEmpty) {
      return const Center(child: Text('该分类下暂无条目'));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        const columns = 3;
        final cardWidth =
            (constraints.maxWidth -
                homeGutter * 2 -
                (columns - 1) * homeGridGap) /
            columns;
        final scaler = MediaQuery.textScalerOf(context);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(homeGutter, 8, homeGutter, 12),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: homeGridGap,
            mainAxisSpacing: 20,
            mainAxisExtent: homeCardExtent(context, cardWidth, scaler),
          ),
          itemCount: visible.length,
          itemBuilder: (context, index) {
            final entry = visible[index];
            final display = _displayOf(entry);
            return GestureDetector(
              key: ValueKey('pan-media-wrap-${entry.key}'),
              behavior: HitTestBehavior.deferToChild,
              onLongPress: () => unawaited(_showFolderEntryActions(entry)),
              child: HomeMediaCard(
                key: ValueKey('pan-media-${entry.key}'),
                item: MediaItem(
                  id: display.id,
                  title: display.title,
                  cover: display.cover,
                  author: '',
                  badge: entry.isFolder ? '文件夹' : '',
                  ep: _subtitleFor(entry) ?? display.remark,
                  kind: 'film',
                ),
                coverWidth: cardWidth,
                onTap: () => _onTapEntry(entry),
              ),
            );
          },
        );
      },
    );
  }
}

/// 测试注入的假本地适配器：把 widget 的 coverFetcher 包成
/// 「本地库」一站（回封面即视为本地命中）。
class _FakeCoverAdapter extends PanScrapeAdapter {
  _FakeCoverAdapter(this._fetch);
  final PanMediaCoverFetcher _fetch;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs['local']!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    final code = ctx.identity.code;
    if (code == null || code.isEmpty) return null;
    final cover = await _fetch(code);
    if (cover.isEmpty) return null;
    return PanScrapedMeta(
      cover: cover,
      poster: cover,
      code: code,
      sourceSite: 'local',
    );
  }
}

/// 测试注入的假 TMDB 适配器：把 widget 的 metadataFetcher
/// 包成 TMDB 一站，映射口径与 PanTmdbAdapter 一致。
class _FakeTmdbAdapter extends PanScrapeAdapter {
  _FakeTmdbAdapter(this._fetch, this._config);
  final PanMediaMetadataFetcher _fetch;
  final TmdbConfig _config;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs['tmdb']!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    final parsed = ctx.identity.parsed;
    if (parsed == null) return null;
    final meta = await _fetch(title: parsed.searchTitle, year: parsed.year);
    if (meta == null) return null;
    return PanScrapedMeta(
      title: meta.title,
      originalTitle: meta.originalTitle,
      cover: meta.backdropUrl(_config),
      poster: meta.posterUrl(_config),
      overview: meta.overview,
      rating: meta.voteAverage?.toString() ?? '',
      releaseDate: meta.year,
      tmdbId: meta.tmdbId,
      sourceSite: 'tmdb',
    );
  }
}
