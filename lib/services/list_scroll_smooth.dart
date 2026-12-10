import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';

import '../models/media_item.dart';
import 'local_media_proxy.dart';
import 'poster_cache.dart';
import 'shell_proxy_url.dart';

/// 全站列表滑动优化（12.80）：图片缓存复用、预加载、减少重建。
///
/// 只管滚动性能，不碰业务逻辑与 UI 外观。五区（影视区 / 演员库 / 搜索 /
/// 短剧 / 直播）的主列表共用这里的常量与预取器：
///
/// - `scrollCacheExtent`：默认 250px 只够提前一屏不到的量，快滑必现解码卡顿；
///   网格取 1200、列表取 800，让封面在进视口前完成解码。
/// - `addAutomaticKeepAlives: false`：列表卡本身无跨屏保活需求
///   （StoryCover 的重试态丢了可重建），关掉后离屏卡状态及时释放，
///   长列表不再越滑越重。
/// - 预取：`CoverPrefetcher` 在 itemBuilder 里把后 [prefetchAhead] 张
///   封面提前放进缓存。键与 `StoryCover` 完全一致——
///   `CachedNetworkImageProvider` 的 `==`/`hashCode` 只认
///   `(url, scale, maxWidth, maxHeight)`，预取用同一 url、同一
///   `PosterCache.instance`、空 `maxWidth`，所以预取命中的就是卡片
///   稍后要用的同一条内存缓存，不会重复解码。
/// - 内存缓存上限：默认 100MB；一张 `memCacheWidth` 后的解码封面约
///   0.7MB，长滑 150 张就逐出重解。提到 192MB / 500 张，与磁盘
///   256MB 预算同量级；小米 TRIM 通道（`FairMemoryService`）仍可
///   随时清掉内存缓存，不动磁盘。
abstract final class ListScrollSmooth {
  /// 网格列表（影视区 / 演员库 / 搜索网格 / 短剧）视口外预渲染量。
  static const ScrollCacheExtent gridCacheExtent =
      ScrollCacheExtent.pixels(1200.0);

  /// 纯行列表（直播频道 / EPG）视口外预渲染量。
  static const ScrollCacheExtent listCacheExtent =
      ScrollCacheExtent.pixels(800.0);

  /// 每次预取往后看几张封面。
  static const int prefetchAhead = 6;

  /// 内存解码图上限：张数。
  static const int imageCacheMaxCount = 500;

  /// 内存解码图上限：字节（192MB）。
  static const int imageCacheMaxBytes = 192 << 20;

  /// 预取去重集合上限；满了清空重记（旧地址早已进磁盘缓存，重取无害）。
  static const int prefetchUrlMemoryMax = 2000;

  static bool _configured = false;

  /// 启动时调一次（`main.dart` 的 `_prepareRuntime` 里，磁盘预算清扫旁）。
  /// 幂等；测试里可直接调，断言用 `PaintingBinding.instance.imageCache`。
  static void configureImageCache() {
    if (_configured) return;
    _configured = true;
    final cache = PaintingBinding.instance.imageCache;
    cache.maximumSize = imageCacheMaxCount;
    cache.maximumSizeBytes = imageCacheMaxBytes;
  }

  /// 仅供测试：让下一次 [configureImageCache] 重新生效。
  @visibleForTesting
  static void resetConfiguredForTest() {
    _configured = false;
  }

  /// 第 [index] 张之后、还值得预取的下标（不含自身，不越界）。
  /// 纯函数，可单测。
  static List<int> upcomingIndices({
    required int index,
    required int itemCount,
    int ahead = prefetchAhead,
  }) {
    if (itemCount <= 0 || index < 0 || index >= itemCount || ahead <= 0) {
      return const [];
    }
    final end = (index + ahead).clamp(0, itemCount - 1);
    if (end <= index) return const [];
    return List<int>.generate(end - index, (i) => index + 1 + i);
  }
}

/// 封面预取器：去重 + 异步预热，不在 build 里起 setState。
///
/// 同一地址只预取一次（进程内集合去重）；失败静默——预取失败不影响
/// 卡片自己的加载与重试（`StoryCover` 照常走自己的失败退避）。
/// 预取在 microtask 里发：itemBuilder 内只做去重判断，不启动网络，
/// 滚动中连续 build 也不会重复排队。
class CoverPrefetcher {
  static final CoverPrefetcher instance = CoverPrefetcher._();

  CoverPrefetcher._();

  /// 仅供测试：不共用单例的去重集合。
  @visibleForTesting
  CoverPrefetcher.forTest();

  final Set<String> _seen = <String>{};

  /// 去重集合当前大小（测试用）。
  @visibleForTesting
  int get seenCount => _seen.length;

  /// 地址是否值得预取：空地址 / 已预取过返回 false；新地址记入集合。
  /// 集合满了先清空（旧地址已进磁盘缓存，重取无害）。
  @visibleForTesting
  bool markSeen(String url) {
    if (url.isEmpty || _seen.contains(url)) return false;
    if (_seen.length >= ListScrollSmooth.prefetchUrlMemoryMax) {
      _seen.clear();
    }
    _seen.add(url);
    return true;
  }

  /// 预取 [covers]（已是 `resolveCoverUrl` 后的地址 + 头表）。
  void prefetch(
    BuildContext context,
    Iterable<({String url, Map<String, String> headers})> covers,
  ) {
    final targets = <({String url, Map<String, String> headers})>[];
    for (final cover in covers) {
      if (cover.url.isEmpty) continue;
      if (markSeen(cover.url)) targets.add(cover);
    }
    if (targets.isEmpty) return;
    scheduleMicrotask(() {
      if (!context.mounted) return;
      for (final target in targets) {
        final provider = CachedNetworkImageProvider(
          target.url,
          headers: target.headers.isEmpty ? null : target.headers,
          cacheManager: PosterCache.instance,
        );
        unawaited(
          precacheImage(
            provider,
            context,
          ).then<void>((_) {}, onError: (_, _) {}),
        );
      }
    });
  }

  /// 预取 [items] 里第 [index] 张之后的封面（与 `StoryCover` 同一套
  /// `resolveCoverUrl` 地址解析，代理图 / 海阔后缀图同样可预取）。
  void prefetchUpcomingMedia(
    BuildContext context,
    List<MediaItem> items,
    int index, {
    int ahead = ListScrollSmooth.prefetchAhead,
  }) {
    prefetchUpcoming(
      context,
      itemCount: items.length,
      index: index,
      coverOf: (i) => items[i].cover,
      headersOf: (i) => items[i].coverHeaders,
      ahead: ahead,
    );
  }

  /// 预取一组裸封面地址（如演员库站内作品卡的 `coverUrl`，无头表）。
  void prefetchUpcomingCovers(
    BuildContext context,
    List<String> coverUrls,
    int index, {
    int ahead = ListScrollSmooth.prefetchAhead,
  }) {
    prefetchUpcoming(
      context,
      itemCount: coverUrls.length,
      index: index,
      coverOf: (i) => coverUrls[i],
      ahead: ahead,
    );
  }

  /// 预取通用入口：按下标取封面地址（与可选头表），避免调用方为
  /// 预取单独拼一份地址列表。
  void prefetchUpcoming(
    BuildContext context, {
    required int itemCount,
    required int index,
    required String Function(int index) coverOf,
    Map<String, String> Function(int index)? headersOf,
    int ahead = ListScrollSmooth.prefetchAhead,
  }) {
    final indices = ListScrollSmooth.upcomingIndices(
      index: index,
      itemCount: itemCount,
      ahead: ahead,
    );
    if (indices.isEmpty) return;
    final proxyBase = LocalMediaProxy.instance.baseUrl;
    prefetch(
      context,
      indices.map((i) {
        final resolved = resolveCoverUrl(
          coverOf(i),
          proxyBase: proxyBase,
          extraHeaders: headersOf?.call(i),
        );
        return (
          url: resolved.url,
          headers: resolved.headers ?? const <String, String>{},
        );
      }),
    );
  }
}
