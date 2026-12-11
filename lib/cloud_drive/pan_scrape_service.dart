/// 网盘刮削编排服务：识别 → 查缓存 → 按分型站点链逐站
/// 回退 → 字段级合并 → 成功门槛判定 → 落缓存 → 分类。
///
/// 纪律（调查 §4.5/§4.6 与用户令）：
/// - 单站限速：同站两次请求间隔不低于设置档（JavDB 2 秒
///   防封 IP）；失败重试有上限（适配器抛错才重试，查不到
///   不重试、不空打站点）；
/// - 增量刮：正缓存认住、不按龄过期（2026-12-04 用户
///   报障定版：已刮条目只有本身变了才重刮——变没变由后
///   台队列的指纹账判定、指纹变才 force，本层不再拿时间
///   作废已刮成果）；负缓存 6 小时内不重试；手动重刮
///   （force）绕过缓存；
/// - 刮成即停：合并结果封面＋标题齐（成功门槛）立刻停链，
///   不再打扰后面的站；
/// - 成人链总开关关时，番号/无码/FC2/cid/国产型直接落
///   未刮（不发任何请求），影视型不受影响。
library;

import 'dart:async';
import 'dart:io';

import '../actress/actress_film_library.dart';
import '../actress/actress_working_db.dart';
import 'pan_scrape_adapter.dart';
import 'pan_scrape_adapters_impl.dart';
import 'pan_scrape_archive.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_actress.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_models.dart';
import 'pan_scrape_settings.dart';

/// 女优头像补数（合并后按名补缺，测试注入点）。
typedef PanAvatarFiller = Future<String> Function(String name);

/// 导入库在某时刻之后换过没有（换库后负缓存复核的探针，
/// 测试注入点）：生产缺省比工作库文件 mtime——mtime 比
/// 记录写下时间新＝换过库；文件不在／读不到／任何异常都
/// 回 false（旧负照认，不因探针失败多打站）。
typedef PanLocalDbChangedSince = Future<bool> Function(int atMs);

/// 一次刮削的结局。
class PanScrapeOutcome {
  const PanScrapeOutcome({
    required this.identity,
    required this.meta,
    required this.complete,
    required this.categoryId,
    required this.fromCache,
    required this.visitedSites,
    this.chainErrored = false,
  });

  final PanScrapeIdentity identity;

  /// 合并后的元数据；全链落空为 null。
  final PanScrapedMeta? meta;

  /// 是否刮成（成功门槛：封面＋标题齐）。
  final bool complete;

  /// 归档分类 id（pan_scrape_archive 定稿名单）。
  final String categoryId;

  final bool fromCache;

  /// 本次实际打过的站（记账/排障用）。
  final List<String> visitedSites;

  /// 本次链上有没有站是「抛错重试用尽」而非「查不到」：
  /// 后台队列判「终局未识别」时用——抛错不算链走完，
  /// 不能据此判广告（2026-11-29 广告处置口径）。
  final bool chainErrored;
}

class PanScrapeService {
  PanScrapeService({
    required this.settings,
    PanScrapeDeps? deps,
    Map<String, PanScrapeAdapter>? adapters,
    PanScrapeCache? cache,
    PanAvatarFiller? avatarFiller,
    PanActressNameMatcher? actressMatcher,
    PanLocalDbChangedSince? localDbChangedSince,
    Future<void> Function(Duration)? sleeper,
    int Function()? nowMs,
    // 等站锁放行的上限：站锁是 Completer 链，holder 悬住
    // （底层取数永不返回）时后来者会永远等下去、整站堵死。
    // 合法最长持有约 80 秒（3 次 × 25 秒取数超时），取 180 秒
    // 余量：到时强行越过 holder 继续。
    this.lockWaitTimeout = const Duration(seconds: 180),
  }) : deps = deps ?? PanScrapeDeps(),
       adapters = adapters ?? panBuildAdapters(),
       cache =
           cache ?? PanScrapePrefsCache(maxEntries: settings.maxCacheEntries),
       _avatarFiller = avatarFiller,
       _actressMatcher = actressMatcher,
       _localDbChangedSince =
           localDbChangedSince ?? _defaultLocalDbChangedSince,
       _sleeper = sleeper ?? ((d) => Future<void>.delayed(d)),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 导入库换过没有（生产缺省，见 [PanLocalDbChangedSince]）：
  /// 工作库文件 mtime 比记录写下时间新＝换过库。导入换库
  /// 是同路径改名顶替，mtime 就是导入时刻，旧记录的 atMs
  /// 一定比它早；mtime 不新＝没换过。
  static Future<bool> _defaultLocalDbChangedSince(int atMs) async {
    try {
      final signature = filmDbFileSignature(
        File(await actressWorkingDbPath()),
      );
      final modifiedMs = signature?.modifiedMs;
      if (modifiedMs == null) return false;
      return modifiedMs > atMs;
    } catch (_) {
      return false;
    }
  }

  final PanScrapeSettings settings;
  final PanScrapeDeps deps;
  final Map<String, PanScrapeAdapter> adapters;
  final PanScrapeCache cache;

  /// 等站锁放行的上限（见构造器注释）。
  final Duration lockWaitTimeout;
  final PanAvatarFiller? _avatarFiller;
  final PanActressNameMatcher? _actressMatcher;
  final PanLocalDbChangedSince _localDbChangedSince;
  final Future<void> Function(Duration) _sleeper;
  final int Function() _nowMs;

  final _lastHitMs = <String, int>{};
  final _siteLocks = <String, Future<void>>{};

  bool get _adultAllowed => settings.adultChainEnabled;

  bool _isAdultKind(PanScrapeKind kind) => kind != PanScrapeKind.film;

  /// 女优名匹配器（测试注入假件；缺省生产装配，JavDB 请求
  /// 走本服务的站限速——与站点链共用同一把站锁与上次命中表）。
  PanActressNameMatcher get _matcher =>
      _actressMatcher ??
      (_productionMatcher ??=
          PanActressNameMatcher.production(throttleSite: _throttleSite));

  PanActressNameMatcher? _productionMatcher;

  /// 等上一把站锁放行：正常几秒内放行；holder 悬住时不等死，
  /// 到时强行越过（见 [lockWaitTimeout]）。
  Future<void> _waitForLock(Future<void> previous) async {
    try {
      await previous.timeout(lockWaitTimeout);
    } on TimeoutException {
      // holder 悬住了：越过它继续跑，免得整站永久堵死。
    }
  }

  /// 单站限速（只占等待段）：与 [_fetchWithRateLimit] 共用
  /// 同一把站锁与上次命中表，JavDB 女优名匹配的 search／
  /// 详情各占一次（JavDB 2 秒档）。
  Future<void> _throttleSite(String siteId) async {
    final previous = _siteLocks[siteId] ?? Future<void>.value();
    final completer = Completer<void>();
    _siteLocks[siteId] = completer.future;
    await _waitForLock(previous);
    try {
      final rate = settings.rateFor(siteId);
      final last = _lastHitMs[siteId];
      if (last != null && rate.minInterval > Duration.zero) {
        final wait = rate.minInterval.inMilliseconds - (_nowMs() - last);
        if (wait > 0) await _sleeper(Duration(milliseconds: wait));
      }
      _lastHitMs[siteId] = _nowMs();
    } finally {
      completer.complete();
    }
  }

  /// 刮一个条目。[itemKey] 是网盘条目唯一键（providerId|
  /// 条目 id），缓存按它与识别钥匙双索引。
  Future<PanScrapeOutcome> scrape(
    PanScrapeIdentity identity, {
    required String itemKey,
    bool force = false,
    // 父文件夹是纯女优名时传该女优名（自动队列从文件夹名识别后
    // 传入）：链查不到时据此关联，不编造。
    String? parentActressName,
    // 原始文件的大小/时长（自动队列手里有原始文件时传入）：
    // 写缓存时随记录落盘，墙上 mp4 大小/时长广告口径用；
    // 没给时（多媒体页手动重刮手里没有原始文件）put 按旧值
    // 保留口径处理，不清掉。
    int sizeBytes = 0,
    int? durationSeconds,
  }) async {
    // 成人链总开关：关了就不刮成人型（不发请求、不写负
    // 缓存——开关重开后应能立即刮）。
    if (_isAdultKind(identity.kind) && !_adultAllowed) {
      return PanScrapeOutcome(
        identity: identity,
        meta: null,
        complete: false,
        categoryId: 'unidentified',
        fromCache: false,
        visitedSites: const [],
      );
    }

    if (!force) {
      final cached =
          await cache.byItem(itemKey) ??
          await cache.byIdentity(identity.stableKey);
      if (cached != null) {
        // 正记录认住：刮到过就是刮到过，不看记录年龄——
        // 过期重刮的正当理由只有条目本身变了（队列指纹
        // 变→force 进来）或用户手动重刮（force），时间
        // 流逝本身不作废已刮成果。
        if (!cached.isNegative) {
          return _outcome(
            identity,
            cached.meta,
            fromCache: true,
            visited: const [],
          );
        }
        // 负记录只是「上次没刮到」：仍按负缓存时长到期
        // 重试，新片入库/站点恢复后能补上。
        final age = _nowMs() - cached.atMs;
        // 女优名文件夹（2026-12-11 报障：大橋未久等夹名在
        // 「未识别」里出不来）：film 钥匙的负记录回答的是
        // 「按片名查不到」，不能否决「是不是人名」——女优
        // 名匹配（演员库→JavDB）没跑过时不认这条负记录，
        // 放行到下面的女优分支重跑匹配；actress 钥匙的负
        // 记录才是「人名也查过、影视链也查过」的终局结论，
        // 照旧认住。film 钥匙的负记录主要来自女优分型落地
        // 前（2026-12-10 前）的刮削，那时裸人名全走 film。
        final filmNegativeVeto =
            identity.kind == PanScrapeKind.actress &&
            cached.identityKey.startsWith('film:');
        if (age < settings.negativeCacheTtl.inMilliseconds &&
            !filmNegativeVeto) {
          // 换库后负缓存复核（2026-12-11 追补令）：库换过时旧负
          // 不能否决本地，只重查本地——命中就覆盖旧负回正，
          // 仍查不到就认旧负、不走在线。
          final localMeta = await _recheckLocalAfterDbChange(
            identity,
            cached.atMs,
          );
          if (localMeta != null) {
            await cache.put(
              itemKey,
              identity.stableKey,
              localMeta,
              fileName: identity.rawName,
            );
            return _outcome(
              identity,
              localMeta,
              fromCache: false,
              visited: [
                identity.kind == PanScrapeKind.actress
                    ? 'actress:${localMeta.sourceSite}'
                    : 'local',
              ],
            );
          }
          return _outcome(identity, null, fromCache: true, visited: const []);
        }
      }
    }

    // 裸女优名（2026-12-10 报障修）：先跑女优名匹配（本地
    // 演员库→JavDB），命中直接落缓存归「女优作品」；没命中
    // 转 film 链按片名查——两边都落空才记负缓存、带原因。
    var effective = identity;
    var actressMissed = false;
    if (identity.kind == PanScrapeKind.actress) {
      final name = identity.actressName ?? identity.rawName;
      if (!force) {
        // actress 钥匙的负记录（2026-12-11 起落空记 actress
        // 钥匙，见下面 cache.put）：人名匹配与影视链都跑过、
        // 都落空，6h 内直接认负，不重复打演员库/JavDB。
        // film 钥匙的负记录不认——它只说明按片名查不到（见
        // 上面顶层注释），认它会把女优分型落地前已刮成 film
        // 负的夹名永远钉在未识别里。identityKey 须与钥匙本
        // 身一致（缓存索引残留会把别的钥匙的记录指过来）。
        final actressNeg = await cache.byIdentity(identity.stableKey);
        if (actressNeg != null &&
            actressNeg.isNegative &&
            actressNeg.identityKey == identity.stableKey &&
            _nowMs() - actressNeg.atMs <
                settings.negativeCacheTtl.inMilliseconds) {
          // 换库后复核（同上）：库换过时只重查本地，命中回正、
          // 仍查不到认旧负，不重打 JavDB。
          final localMeta = await _recheckLocalAfterDbChange(
            identity,
            actressNeg.atMs,
          );
          if (localMeta != null) {
            await cache.put(
              itemKey,
              identity.stableKey,
              localMeta,
              fileName: identity.rawName,
            );
            return _outcome(
              identity,
              localMeta,
              fromCache: false,
              visited: ['actress:${localMeta.sourceSite}'],
            );
          }
          return _outcome(identity, null, fromCache: true, visited: const []);
        }
      }
      final matched = await _matchActress(name);
      if (matched != null) {
        final meta = _metaOfActressMatch(matched);
        await cache.put(
          itemKey,
          identity.stableKey,
          meta,
          fileName: identity.rawName,
          sizeBytes: sizeBytes,
          durationSeconds: durationSeconds,
        );
        return _outcome(
          identity,
          meta,
          fromCache: false,
          visited: ['actress:${matched.sourceSite}'],
        );
      }
      actressMissed = true;
      effective = PanScrapeIdentity(
        kind: PanScrapeKind.film,
        rawName: identity.rawName,
        parsed: identity.parsed,
      );
    }

    final chain = settings.chainFor(effective.chainKey);    final bySite = <String, PanScrapedMeta>{};
    final visited = <String>[];
    var chainErrored = false;
    PanScrapedMeta? merged;
    for (final siteId in chain) {
      final adapter = adapters[siteId];
      if (adapter == null) continue;
      visited.add(siteId);
      final fetched = await _fetchWithRateLimit(adapter, effective);
      if (fetched.errored) chainErrored = true;
      final meta = fetched.meta;
      if (meta != null && !meta.isEmpty) {
        bySite[siteId] = meta;
        merged = PanScrapeMerger.merge(bySite, settings);
        if (_isComplete(merged)) break;
      }
    }
    merged ??= bySite.isEmpty ? null : PanScrapeMerger.merge(bySite, settings);
    if (merged != null && merged.isEmpty) merged = null;

    // 父文件夹是纯女优名（2026-12-11 报障）：文件夹名是用户
    // 自己分的归属，不是编的数据——链查不到 / 查到了没女优
    // 时按文件夹归属关联，不让它掉进「未识别」。
    final parentName = (parentActressName ?? '').trim();
    if (parentName.isNotEmpty) {
      if (merged == null) {
        merged = PanScrapedMeta(
          title: effective.rawName,
          actresses: [parentName],
          sourceSite: 'folder',
          fieldSources: const {'title': 'file', 'actresses': 'folder'},
        );
      } else if (merged.actresses.isEmpty) {
        merged = PanScrapedMeta(
          title: merged.title,
          originalTitle: merged.originalTitle,
          cover: merged.cover,
          poster: merged.poster,
          coverNoWatermark: merged.coverNoWatermark,
          stills: merged.stills,
          overview: merged.overview,
          actresses: [parentName],
          actressAvatars: merged.actressAvatars,
          rating: merged.rating,
          releaseDate: merged.releaseDate,
          series: merged.series,
          maker: merged.maker,
          director: merged.director,
          durationMinutes: merged.durationMinutes,
          code: merged.code,
          tmdbId: merged.tmdbId,
          sourceSite: merged.sourceSite,
          fieldSources: {
            ...merged.fieldSources,
            'actresses': 'folder',
          },
        );
      }
    }

    // 头像补缺：合并后仍缺头像的女优名，按 gFriends 等
    // 头像源补（注入了 filler 才做；补不到留空不编造）。
    if (merged != null &&
        _avatarFiller != null &&
        merged.actresses.isNotEmpty) {
      final avatars = Map<String, String>.from(merged.actressAvatars);
      var changed = false;
      for (final name in merged.actresses) {
        if (avatars.containsKey(name)) continue;
        try {
          final url = await _avatarFiller(name);
          if (url.isNotEmpty) {
            avatars[name] = url;
            changed = true;
          }
        } catch (_) {}
      }
      if (changed) {
        merged = PanScrapedMeta(
          title: merged.title,
          originalTitle: merged.originalTitle,
          cover: merged.cover,
          poster: merged.poster,
          coverNoWatermark: merged.coverNoWatermark,
          stills: merged.stills,
          overview: merged.overview,
          actresses: merged.actresses,
          actressAvatars: avatars,
          rating: merged.rating,
          releaseDate: merged.releaseDate,
          series: merged.series,
          maker: merged.maker,
          director: merged.director,
          durationMinutes: merged.durationMinutes,
          code: merged.code,
          tmdbId: merged.tmdbId,
          sourceSite: merged.sourceSite,
          fieldSources: merged.fieldSources,
        );
      }
    }

    // 正负结果都带上原始文件名：海报墙点卡直达靠它种条目。
    // 负记录带原因：认不出的不再只丢进未识别（2026-12-10）。
    final reason = merged == null
        ? _unidentifiedReason(
            identity: effective,
            visited: visited,
            chainErrored: chainErrored,
            actressMissed: actressMissed,
            actressName: identity.actressName ?? identity.rawName,
          )
        : '';
    // 落空记 actress 钥匙（2026-12-11）：女优名匹配与影视链
    // 都落空的终局结论，记在女优名自己的钥匙下——下次同名
    // 条目（换个夹/换个盘）直接认负，不重复打匹配；若记 film
    // 钥匙，女优分支认不到自己的负记录、还会把这条 film 负
    // 当成「按片名查不到」放行重跑，负缓存对女优名失效。
    // 只改落空（merged == null）时；影视链刮到的正记录仍
    // 按 film 钥匙记，墙按钥匙重建的分型才不会串。
    await cache.put(
      itemKey,
      actressMissed && merged == null
          ? identity.stableKey
          : effective.stableKey,
      merged,
      fileName: identity.rawName,
      reason: reason,
      sizeBytes: sizeBytes,
      durationSeconds: durationSeconds,
    );
    return _outcome(
      effective,
      merged,
      fromCache: false,
      visited: visited,
      chainErrored: chainErrored,
    );
  }

  /// 女优名匹配（本地库→JavDB）：抛错一律按没匹配上处理，
  /// 调用方继续走影视链，不让匹配失败炸掉整次刮削。
  Future<PanActressMatch?> _matchActress(String name) async {
    try {
      return await _matcher.match(name);
    } catch (_) {
      return null;
    }
  }

  /// 女优名匹配（只问本地库，换库后负缓存复核用）：抛错
  /// 按没匹配上处理，不问 JavDB、不走在线。
  Future<PanActressMatch?> _matchActressLocal(String name) async {
    try {
      return await _matcher.matchLocal(name);
    } catch (_) {
      return null;
    }
  }

  /// 女优匹配结果 → 刮削元数据（女优分支与换库复核共用）：
  /// 标题与 actresses 用库里规范名，卡面图头像优先。
  PanScrapedMeta _metaOfActressMatch(PanActressMatch matched) =>
      PanScrapedMeta(
        title: matched.canonicalName,
        cover: matched.cover,
        poster: matched.displayCover,
        actresses: [matched.canonicalName],
        actressAvatars: matched.avatar.isNotEmpty
            ? {matched.canonicalName: matched.avatar}
            : const {},
        sourceSite: matched.sourceSite,
        fieldSources: {
          'title': matched.sourceSite,
          'cover': matched.sourceSite,
          'actresses': matched.sourceSite,
        },
      );

  /// 换库后负缓存复核（2026-12-11 追补令：刮削侧读导入库、
  /// 本地优先）：负记录只说明「写记录时本地＋在线都没查到」。
  /// 导入换库后本地数据变了，旧负不能再否决本地——库文件
  /// mtime 比记录写下时间新（＝换过库）时，只重查本地：
  /// - 女优名走匹配器本地路（演员库），带番号的走 local
  ///   适配器（演员库 entriesForCodes）；
  /// - 本地命中回元数据（调用方覆盖旧负回正）；本地仍查不
  ///   到回 null（调用方认旧负，不走在线——在线侧写记录时
  ///   已查过，6h 内不重复打）。
  /// 没本地源（普通影视／国产标题型：本地库是番号／人名
  /// 键的，查不了）或库没换过，直接回 null。
  Future<PanScrapedMeta?> _recheckLocalAfterDbChange(
    PanScrapeIdentity identity,
    int atMs,
  ) async {
    final hasLocalSource =
        identity.kind == PanScrapeKind.actress ||
        (identity.code != null && identity.code!.isNotEmpty);
    if (!hasLocalSource) return null;
    bool changed;
    try {
      changed = await _localDbChangedSince(atMs);
    } catch (_) {
      changed = false;
    }
    if (!changed) return null;
    if (identity.kind == PanScrapeKind.actress) {
      final name = identity.actressName ?? identity.rawName;
      final matched = await _matchActressLocal(name);
      if (matched == null) return null;
      return _metaOfActressMatch(matched);
    }
    final localAdapter = adapters['local'];
    if (localAdapter == null) return null;
    final fetched = await _fetchWithRateLimit(localAdapter, identity);
    final meta = fetched.meta;
    if (meta == null || meta.isEmpty) return null;
    return meta;
  }

  /// 没刮到的原因（写进负缓存记录，墙上未识别卡面直接给
  /// 原因）：先分「请求失败还是查不到」，再分「人名还是
  /// 片名」——查不到与请求失败、演员库与影视库各讲清楚。
  String _unidentifiedReason({
    required PanScrapeIdentity identity,
    required List<String> visited,
    required bool chainErrored,
    required bool actressMissed,
    String actressName = '',
  }) {
    if (chainErrored) {
      return '站点请求失败（网络或限流），不是查不到——后台会自动重试';
    }
    if (actressMissed) {
      if (visited.isNotEmpty) {
        return '「$actressName」在演员库查不到，JavDB 也没搜到同名女优；按片名查影视库也没结果';
      }
      return '「$actressName」在演员库查不到，JavDB 也没搜到同名女优；影视链没配站，没法按片名查';
    }
    if (visited.isNotEmpty) {
      final parsed = identity.parsed;
      final title = parsed != null && parsed.seriesTitle.isNotEmpty
          ? parsed.seriesTitle
          : identity.rawName;
      return '片名在影视库查不到：$title';
    }
    return '没有可用的刮削链（对应站点全关或未配）';
  }

  bool _isComplete(PanScrapedMeta meta) =>
      settings.successNeedsCoverAndTitle ? meta.isComplete : !meta.isEmpty;

  PanScrapeOutcome _outcome(
    PanScrapeIdentity identity,
    PanScrapedMeta? meta, {
    required bool fromCache,
    required List<String> visited,
    bool chainErrored = false,
  }) {
    return PanScrapeOutcome(
      identity: identity,
      meta: meta,
      complete: meta != null && _isComplete(meta),
      categoryId: panClassify(identity, meta),
      fromCache: fromCache,
      visitedSites: visited,
      chainErrored: chainErrored,
    );
  }

  /// 单站取数：串行化同站请求＋最小间隔＋重试上限。
  /// 返回 (meta, errored)：errored 表示本站是抛错重试用尽
  /// （与「查不到」回 null 区分，见 [PanScrapeOutcome.chainErrored]）。
  Future<({PanScrapedMeta? meta, bool errored})> _fetchWithRateLimit(
    PanScrapeAdapter adapter,
    PanScrapeIdentity identity,
  ) async {
    final siteId = adapter.id;
    final previous = _siteLocks[siteId] ?? Future<void>.value();
    final completer = Completer<void>();
    _siteLocks[siteId] = completer.future;
    await _waitForLock(previous);
    try {
      final rate = settings.rateFor(siteId);
      final last = _lastHitMs[siteId];
      if (last != null && rate.minInterval > Duration.zero) {
        final wait = rate.minInterval.inMilliseconds - (_nowMs() - last);
        if (wait > 0) await _sleeper(Duration(milliseconds: wait));
      }
      final ctx = PanScrapeContext(
        identity: identity,
        settings: settings,
        deps: deps,
      );
      PanScrapedMeta? result;
      var errored = false;
      var attempts = 0;
      while (true) {
        attempts++;
        _lastHitMs[siteId] = _nowMs();
        try {
          result = await adapter.fetch(ctx);
          break;
        } catch (_) {
          if (attempts > rate.maxRetries) {
            result = null;
            errored = true;
            break;
          }
        }
      }
      return (meta: result, errored: errored);
    } finally {
      completer.complete();
    }
  }
}
