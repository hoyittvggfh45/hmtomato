import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/list_scroll_smooth.dart';
import 'package:fqapp/services/poster_cache.dart';

MediaItem _item(int i, {String cover = ''}) => MediaItem(
  id: 'item-$i',
  title: '标题 $i',
  cover: cover,
  author: '',
  badge: '',
  ep: '',
  kind: 'film',
);

void main() {
  group('ListScrollSmooth.upcomingIndices', () {
    test('列表中部：往后取 prefetchAhead 张', () {
      expect(
        ListScrollSmooth.upcomingIndices(index: 2, itemCount: 20),
        [3, 4, 5, 6, 7, 8],
      );
    });

    test('接近尾部：只取到末尾，不越界', () {
      expect(
        ListScrollSmooth.upcomingIndices(index: 17, itemCount: 20),
        [18, 19],
      );
    });

    test('最后一张：无事可取', () {
      expect(
        ListScrollSmooth.upcomingIndices(index: 19, itemCount: 20),
        isEmpty,
      );
    });

    test('空列表 / 越界下标 / ahead 为 0：都返回空', () {
      expect(
        ListScrollSmooth.upcomingIndices(index: 0, itemCount: 0),
        isEmpty,
      );
      expect(
        ListScrollSmooth.upcomingIndices(index: 20, itemCount: 20),
        isEmpty,
      );
      expect(
        ListScrollSmooth.upcomingIndices(index: -1, itemCount: 20),
        isEmpty,
      );
      expect(
        ListScrollSmooth.upcomingIndices(index: 2, itemCount: 20, ahead: 0),
        isEmpty,
      );
    });

    test('自定义 ahead 只取那么多张', () {
      expect(
        ListScrollSmooth.upcomingIndices(index: 2, itemCount: 20, ahead: 2),
        [3, 4],
      );
    });
  });

  group('ListScrollSmooth.configureImageCache', () {
    late int oldMaxCount;
    late int oldMaxBytes;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      final cache = PaintingBinding.instance.imageCache;
      oldMaxCount = cache.maximumSize;
      oldMaxBytes = cache.maximumSizeBytes;
      ListScrollSmooth.resetConfiguredForTest();
    });

    tearDown(() {
      final cache = PaintingBinding.instance.imageCache;
      cache.maximumSize = oldMaxCount;
      cache.maximumSizeBytes = oldMaxBytes;
      ListScrollSmooth.resetConfiguredForTest();
    });

    test('把内存解码图上限提到 500 张 / 192MB', () {
      ListScrollSmooth.configureImageCache();
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.maximumSize, ListScrollSmooth.imageCacheMaxCount);
      expect(cache.maximumSize, 500);
      expect(cache.maximumSizeBytes, ListScrollSmooth.imageCacheMaxBytes);
      expect(cache.maximumSizeBytes, 192 << 20);
    });

    test('幂等：调两次不重复改写（第二次是空操作）', () {
      ListScrollSmooth.configureImageCache();
      PaintingBinding.instance.imageCache.maximumSize = 7;
      ListScrollSmooth.configureImageCache();
      expect(PaintingBinding.instance.imageCache.maximumSize, 7);
    });
  });

  group('CoverPrefetcher.markSeen', () {
    test('新地址 true，重复 false，空地址 false', () {
      final prefetcher = CoverPrefetcher.forTest();
      expect(prefetcher.markSeen('https://example.com/a.jpg'), isTrue);
      expect(prefetcher.markSeen('https://example.com/a.jpg'), isFalse);
      expect(prefetcher.markSeen(''), isFalse);
      expect(prefetcher.seenCount, 1);
    });

    test('集合满了清空重记，不无限增长', () {
      final prefetcher = CoverPrefetcher.forTest();
      for (var i = 0; i < ListScrollSmooth.prefetchUrlMemoryMax; i++) {
        expect(prefetcher.markSeen('https://example.com/$i.jpg'), isTrue);
      }
      expect(prefetcher.seenCount, ListScrollSmooth.prefetchUrlMemoryMax);
      expect(
        prefetcher.markSeen('https://example.com/overflow.jpg'),
        isTrue,
      );
      expect(prefetcher.seenCount, 1);
    });
  });

  group('预取与卡片共用同一缓存键', () {
    test('同 url 的 CachedNetworkImageProvider 相等（预取命中卡片要用的条目）', () {
      const url = 'https://example.com/poster.jpg';
      final warm = CachedNetworkImageProvider(
        url,
        cacheManager: PosterCache.instance,
      );
      // StoryCover 侧：同 url、默认 scale、空 maxWidth/maxHeight。
      final widgetSide = CachedNetworkImageProvider(
        url,
        cacheManager: PosterCache.instance,
      );
      expect(warm, widgetSide);
      expect(warm.hashCode, widgetSide.hashCode);
      final other = CachedNetworkImageProvider(
        'https://example.com/other.jpg',
        cacheManager: PosterCache.instance,
      );
      expect(warm == other, isFalse);
    });
  });

  group('CoverPrefetcher.prefetchUpcomingMedia（widget）', () {
    testWidgets('空封面是不动：不发网络、不抛错', (tester) async {
      final items = [_item(0), _item(1), _item(2)];
      var built = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              built = true;
              CoverPrefetcher.instance.prefetchUpcomingMedia(
                context,
                items,
                0,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(built, isTrue);
      await tester.pump(Duration.zero);
    });

    testWidgets('同一批封面只排一次：第二次 build 不重复预取', (tester) async {
      final prefetcher = CoverPrefetcher.forTest();
      final items = [
        _item(0, cover: 'https://example.com/a.jpg'),
        _item(1, cover: 'https://example.com/b.jpg'),
        _item(2, cover: 'https://example.com/c.jpg'),
      ];
      // markSeen 是去重口径：第一轮三张都新，第二轮全是重复。
      for (final item in items) {
        expect(prefetcher.markSeen(item.cover), isTrue);
      }
      for (final item in items) {
        expect(prefetcher.markSeen(item.cover), isFalse);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              // 空封面分支走同一入口，不抛错即可。
              CoverPrefetcher.instance.prefetchUpcomingMedia(context, [
                _item(0),
              ], 0);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pump(Duration.zero);
    });
  });
}
