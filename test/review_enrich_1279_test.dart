import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/favorite_enrich.dart';
import 'package:fqapp/services/request_budget.dart';
import 'package:fqapp/services/review_aggregate.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/series_detail/film_short_reviews.dart';

const _javdbDetailHtml = '''
<html><body>
<div class="movie-panel-info">
<p><strong>番號:</strong> SSIS-123</p>
</div>
<section id="reviews">
<div class="review-item">
  <span class="username">阿明</span>
  <span class="score-stars">★★★★</span>
  <div class="review-content">剧情节奏很好，值得一看。</div>
  <time datetime="2026-01-02">2026-01-02</time>
  <span><i class="fa-thumbs-up"></i> 12</span>
</div>
<div class="review-item">
  <span class="username">小红</span>
  <div class="review-content">演技在线！</div>
</div>
</section>
</body></html>
''';

const _javlibraryDetailHtml = '''
<html><body>
<div id="video_id"><table><tr><td class="header">识别码:</td>
<td class="text">SSIS-123</td></tr></table></div>
<div id="video_comments">
<div class="comment">
  <span class="user">Ken</span>
  <div class="comment-text">剧情节奏很好 值得一看</div>
  <span>2026/01/03</span>
</div>
<div class="comment">
  <span class="user">Yuki</span>
  <div class="comment-text">画质不错</div>
</div>
</div>
</body></html>
''';

const _javbusHtml = '''
<html><head><meta property="og:image" content="https://img.example/cover.jpg"></head>
<body>
<h3>SSIS-123 示例标题</h3>
<a class="bigImage" href="https://img.example/big.jpg"><img src="x"></a>
<p><span class="header">識別碼:</span> SSIS-123</p>
<p><span class="header">發行日期:</span> 2026-01-01</p>
<p><span class="header">長度:</span> 120分鐘</p>
<p><span class="header">製作商:</span> <a href="/studio/1">示例制作</a></p>
<p><span class="header">系列:</span> <a href="/series/1">示例系列</a></p>
<p><span class="genre"><a href="/genre/1">剧情</a></span>
<span class="genre"><a href="/genre/2">高清中文字幕</a></span></p>
<span class="star-name"><a href="/star/1">演员甲</a></span>
<span class="star-name"><a href="/star/2">演员乙</a></span>
</body></html>
''';

void main() {
  group('短评去重', () {
    test('跨源同条（标点/空格差异）只留一份并吸收评分点赞', () {
      final merged = mergeShortReviews([
        const ShortReview(
          source: ShortReviewSource.javdbWeb,
          author: '阿明',
          content: '剧情节奏很好，值得一看。',
          score: 4,
          likes: 12,
        ),
        const ShortReview(
          source: ShortReviewSource.javlibrary,
          author: 'Ken',
          content: '剧情节奏很好 值得一看',
        ),
        const ShortReview(source: ShortReviewSource.site, content: '演技在线'),
        const ShortReview(source: ShortReviewSource.site, content: '  '),
      ]);
      expect(merged.length, 2);
      expect(merged.first.source, ShortReviewSource.javdbWeb);
      expect(merged.first.score, 4);
      expect(merged.first.likes, 12);
    });

    test('全半角折叠同键', () {
      expect(shortReviewDedupKey('ＡＢＣ１２３'), shortReviewDedupKey('abc123'));
    });
  });

  group('短评解析与认亲', () {
    test('JavDB 网页短评解析', () {
      final reviews = javdbWebReviewsOf(_javdbDetailHtml, code: 'SSIS-123');
      expect(reviews.length, 2);
      expect(reviews.first.author, '阿明');
      expect(reviews.first.score, 4);
      expect(reviews.first.likes, 12);
    });

    test('JavDB 页番号对不上回空（防串片）', () {
      expect(javdbWebReviewsOf(_javdbDetailHtml, code: 'ABP-999'), isEmpty);
    });

    test('JavLibrary 评论解析 + 串片回空', () {
      final reviews = javlibraryReviewsOf(
        _javlibraryDetailHtml,
        code: 'SSIS-123',
      );
      expect(reviews.length, 2);
      expect(reviews.first.author, 'Ken');
      expect(
        javlibraryReviewsOf(_javlibraryDetailHtml, code: 'ABP-999'),
        isEmpty,
      );
    });

    test('站内评论字段拆条', () {
      final reviews = siteReviewsOf({'评论': '路人甲：不错\n纯正文一条', '演员': '演员甲'});
      expect(reviews.length, 2);
      expect(reviews.first.author, '路人甲');
      expect(reviews.last.author, '');
    });
  });

  group('请求预算', () {
    test('单次上限 4.5s、总预算截断、JavBus 放宽 8s', () {
      var now = DateTime(2026);
      final budget = RequestBudget(clock: () => now);
      expect(budget.allowance(), const Duration(milliseconds: 4500));
      expect(budget.allowance(javbus: true), const Duration(seconds: 8));
      now = now.add(const Duration(seconds: 4));
      // 总预算剩 2s，普通请求被截断到 2s；JavBus 仍有 4s。
      expect(budget.allowance(), const Duration(seconds: 2));
      expect(budget.allowance(javbus: true), const Duration(seconds: 4));
      now = now.add(const Duration(seconds: 2));
      expect(budget.allowance(), Duration.zero);
      now = now.add(const Duration(seconds: 2));
      expect(budget.allowance(javbus: true), Duration.zero);
    });

    test('预算耗尽不发请求、超时回兜底', () async {
      var now = DateTime(2026);
      final budget = RequestBudget(clock: () => now);
      now = now.add(const Duration(seconds: 10));
      var called = false;
      final value = await budget.run(() async {
        called = true;
        return 1;
      }, fallback: 0);
      expect(value, 0);
      expect(called, isFalse);

      final fast = RequestBudget(
        total: const Duration(milliseconds: 30),
        perRequest: const Duration(milliseconds: 20),
      );
      final timedOut = await fast.run(
        () => Future.delayed(const Duration(milliseconds: 200), () => 1),
        fallback: 0,
      );
      expect(timedOut, 0);
    });
  });

  group('短评聚合缓存（C-B2/C-B3）', () {
    test('C-B2：聚合不再拉 JavDB 源（评论只留页签内）', () async {
      var javlibraryCalls = 0;
      final aggregator = ShortReviewAggregator(
        javlibraryFetch: (url) async {
          javlibraryCalls++;
          return _javlibraryDetailHtml;
        },
      );
      final reviews = await aggregator.reviewsForCode('SSIS-123');
      expect(reviews.length, 2);
      expect(javlibraryCalls, 1);
      // 全是 JavLibrary 源：没有 JavDB 网页源可供重复。
      expect(
        reviews.every((r) => r.source != ShortReviewSource.javdbWeb),
        isTrue,
      );
    });

    test('C-B3：空结果短时缓存 5 分钟，到期再试；非空写缓存', () async {
      var now = DateTime(2026);
      var calls = 0;
      var serveReviews = false;
      final aggregator = ShortReviewAggregator(
        javlibraryFetch: (url) async {
          calls++;
          return serveReviews ? _javlibraryDetailHtml : '<html></html>';
        },
        clock: () => now,
      );
      final empty = await aggregator.reviewsForCode('SSIS-123');
      expect(empty, isEmpty);
      expect(aggregator.cacheHas('SSIS-123'), isFalse);
      expect(aggregator.emptyCached('SSIS-123'), isTrue);
      final callsAfterEmpty = calls;
      expect(callsAfterEmpty, greaterThan(0));
      // 5 分钟内重进不重发请求。
      final emptyAgain = await aggregator.reviewsForCode('SSIS-123');
      expect(emptyAgain, isEmpty);
      expect(calls, callsAfterEmpty);
      // 到期后重发，拿到结果写缓存。
      now = now.add(const Duration(minutes: 6));
      expect(aggregator.emptyCached('SSIS-123'), isFalse);
      serveReviews = true;
      final filled = await aggregator.reviewsForCode('SSIS-123');
      expect(filled.length, 2);
      expect(calls, greaterThan(callsAfterEmpty));
      expect(aggregator.cacheHas('SSIS-123'), isTrue);
      final callsAfterFill = calls;
      final cached = await aggregator.reviewsForCode('SSIS-123');
      expect(cached.length, 2);
      expect(calls, callsAfterFill);
    });

    test('C-B3：同番号并发进页只发一份请求', () async {
      var calls = 0;
      final aggregator = ShortReviewAggregator(
        javlibraryFetch: (url) async {
          calls++;
          await Future.delayed(const Duration(milliseconds: 50));
          return _javlibraryDetailHtml;
        },
      );
      final results = await Future.wait([
        aggregator.reviewsForCode('SSIS-123'),
        aggregator.reviewsForCode('SSIS-123'),
        aggregator.reviewsForCode('ssis 123'),
      ]);
      expect(calls, 1);
      expect(results[0].length, 2);
      expect(results[1].length, 2);
      expect(results[2].length, 2);
    });
  });

  group('收藏补全解析与校验', () {
    test('JavBus 解析 + 营销标签清洗', () {
      final fill = javbusDetailOf(_javbusHtml, code: 'SSIS-123');
      expect(fill.title, '示例标题');
      expect(fill.cover, 'https://img.example/big.jpg');
      expect(fill.cast, ['演员甲', '演员乙']);
      expect(fill.tags, ['剧情']);
      expect(fill.maker, '示例制作');
      expect(fill.durationText, '120 分钟');
    });

    test('識別碼对不上整源丢弃', () {
      expect(javbusDetailOf(_javbusHtml, code: 'ABP-999').isEmpty, isTrue);
      expect(identifierMatches('SSIS-123', 'ssis123'), isTrue);
      expect(identifierMatches('SSIS-124', 'SSIS-123'), isFalse);
      // DTI 日期码下划线/连字符互认，序号差一位不认。
      expect(identifierMatches('010123_001', '010123-001'), isTrue);
      expect(identifierMatches('010123_002', '010123-001'), isFalse);
    });

    test('营销标签清洗', () {
      expect(
        cleanMarketingTags([
          '剧情',
          '高清',
          '中文字幕',
          '独家首发',
          'SSIS-123',
          '剧情',
          'HD',
        ], code: 'SSIS-123'),
        ['剧情'],
      );
    });

    test('JavBus 跳过业余系列与 DTI 日期码', () {
      expect(javbusSkipsCode('FC2-PPV-1234567'), isTrue);
      expect(javbusSkipsCode('259LUXU-123'), isTrue);
      expect(javbusSkipsCode('010123_001'), isTrue);
      expect(javbusSkipsCode('SSIS-123'), isFalse);
    });

    test('DTI 官方解析认亲', () {
      const html = '''
<html><head>
<meta property="og:title" content="示例作品 - 1pondo">
<meta property="og:image" content="https://img.example/dti.jpg">
</head><body>
<p>010123_001</p>
<a href="/actress/1">演员丙</a>
<a href="/genre/1">剧情</a>
<p>配信日: 2026/01/01</p>
</body></html>''';
      final fill = dtiDetailOf(
        html,
        code: '010123-001',
        base: 'https://www.1pondo.tv',
      );
      expect(fill.title, '示例作品');
      expect(fill.cast, ['演员丙']);
      expect(
        dtiDetailOf(
          html,
          code: '010123_002',
          base: 'https://www.1pondo.tv',
        ).isEmpty,
        isTrue,
      );
    });

    test('JAV Database 解析认亲', () {
      const html = '''
<html><head>
<meta property="og:title" content="SSIS-123 示例标题 - JAV Database">
<meta property="og:image" content="https://img.example/db.jpg">
</head><body>
<p><strong>ID:</strong> SSIS-123</p>
<p><strong>Studio:</strong> <a href="/studios/1">示例制作</a></p>
<p><strong>Release Date:</strong> 2026-01-01</p>
<a href="/idols/1">演员甲</a>
<a href="/genres/1">剧情</a>
<a href="/genres/2">VIP独家</a>
</body></html>''';
      final fill = javdatabaseDetailOf(html, code: 'SSIS-123');
      expect(fill.title, '示例标题');
      expect(fill.maker, '示例制作');
      expect(fill.tags, ['剧情']);
      expect(javdatabaseDetailOf(html, code: 'ABP-999').isEmpty, isTrue);
    });
  });

  group('收藏四源顺序', () {
    test('JavBus 补齐即停，不再请求后源', () async {
      final requested = <String>[];
      final enricher = FavoriteEnricher(
        javbusFetch: (url) async {
          requested.add(url);
          return _javbusHtml;
        },
        webFetch: (url) async {
          requested.add(url);
          return '<html></html>';
        },
        javdbFill: (code) async {
          requested.add('javdb');
          return const FavoriteFill();
        },
      );
      final fill = await enricher.enrich('SSIS-123');
      expect(fill.cardComplete, isTrue);
      expect(fill.sourceTrail, ['JavBus']);
      expect(requested.length, 1);
    });

    test('业余系列跳 JavBus，落 JavDB 再落 JAV Database', () async {
      final order = <String>[];
      final enricher = FavoriteEnricher(
        javbusFetch: (url) async {
          order.add('javbus');
          return _javbusHtml;
        },
        webFetch: (url) async {
          order.add(url);
          return '<html></html>';
        },
        javdbFill: (code) async {
          order.add('javdb');
          return const FavoriteFill(title: '只有标题');
        },
      );
      final fill = await enricher.enrich('FC2-PPV-1234567');
      expect(order.first, 'javdb');
      expect(order.last, contains('javdatabase'));
      expect(fill.title, '只有标题');
    });

    test('已有字段齐全零请求', () async {
      var calls = 0;
      final enricher = FavoriteEnricher(
        javbusFetch: (url) async {
          calls++;
          return '';
        },
        webFetch: (url) async {
          calls++;
          return '';
        },
      );
      final fill = await enricher.enrich(
        'SSIS-123',
        seed: const FavoriteFill(
          title: '已有',
          cover: 'https://img.example/a.jpg',
          cast: ['演员甲'],
        ),
      );
      expect(fill.title, '已有');
      expect(calls, 0);
    });
  });

  group('C-B4 收藏补全会话级已查结缓存', () {
    FavoriteEnricher enricher(List<String> requested) => FavoriteEnricher(
      javbusFetch: (url) async {
        requested.add(url);
        return _javbusHtml;
      },
      webFetch: (url) async {
        requested.add(url);
        return '<html></html>';
      },
      javdbFill: (code) async {
        requested.add('javdb');
        return const FavoriteFill();
      },
    );

    test('同番号第二次 enrich 不重发请求，来源轨迹保留', () async {
      final requested = <String>[];
      final e = enricher(requested);
      final first = await e.enrich('SSIS-123');
      expect(first.cardComplete, isTrue);
      expect(first.sourceTrail, ['JavBus']);
      expect(requested.length, 1);
      final second = await e.enrich('SSIS-123');
      expect(second.cardComplete, isTrue);
      expect(second.sourceTrail, ['JavBus']);
      expect(requested.length, 1);
    });

    test('空结果也缓存：四源全空时第二次不重发请求', () async {
      var calls = 0;
      final e = FavoriteEnricher(
        javbusFetch: (url) async {
          calls++;
          return '<html></html>';
        },
        webFetch: (url) async {
          calls++;
          return '<html></html>';
        },
        javdbFill: (code) async {
          calls++;
          return const FavoriteFill();
        },
      );
      final first = await e.enrich('SSIS-123');
      expect(first.isEmpty, isTrue);
      expect(calls, greaterThan(0));
      final callsAfterFirst = calls;
      final second = await e.enrich('SSIS-123');
      expect(second.isEmpty, isTrue);
      expect(calls, callsAfterFirst);
    });

    test('缓存只含源头字段：不同 seed 不互相污染已有字段', () async {
      final requested = <String>[];
      final e = enricher(requested);
      // 第一次 seed 带自家标题（条目已有字段），源头只补封面/演员。
      final first = await e.enrich(
        'SSIS-123',
        seed: const FavoriteFill(title: '自家标题'),
      );
      expect(first.title, '自家标题');
      // 第二次 seed 为空：标题应是源头取回的真标题，不是第一次的 seed。
      final second = await e.enrich('SSIS-123');
      expect(second.title, '示例标题');
      expect(requested.length, 1);
    });

    test('同番号并发 enrich 只取一次', () async {
      var calls = 0;
      final e = FavoriteEnricher(
        javbusFetch: (url) async {
          calls++;
          await Future.delayed(const Duration(milliseconds: 50));
          return _javbusHtml;
        },
        webFetch: (url) async => '<html></html>',
        javdbFill: (code) async => const FavoriteFill(),
      );
      final results = await Future.wait([
        e.enrich('SSIS-123'),
        e.enrich('SSIS-123'),
      ]);
      expect(calls, 1);
      expect(results[0].cardComplete, isTrue);
      expect(results[1].cardComplete, isTrue);
    });
  });

  group('书架回填只填空位', () {
    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final directory = await Directory.systemTemp.createTemp(
        'fqapp-review-enrich-',
      );
      Hive.init(directory.path);
      await ShelfStore.instance.init();
      await ShelfStore.instance.clear();
    });

    test('补封面作者、纯番号标题换真标题、已有字段不动', () async {
      final item = MediaItem(
        id: 'engine:site1:SSIS-123',
        seriesId: 'SSIS-123',
        title: 'SSIS-123',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'film',
      );
      await ShelfStore.instance.add(item);
      final key = ShelfStore.keyOf(item);
      final wrote = await ShelfStore.instance.fillMissingFields(
        key,
        title: '示例标题',
        cover: 'https://img.example/big.jpg',
        author: '演员甲 / 演员乙',
      );
      expect(wrote, isTrue);
      final record = ShelfStore.instance.records().single;
      expect(record.item.title, '示例标题');
      expect(record.item.cover, 'https://img.example/big.jpg');
      expect(record.item.author, '演员甲 / 演员乙');
      // 已有真标题/封面后，后续回填不覆盖。
      final wroteAgain = await ShelfStore.instance.fillMissingFields(
        key,
        title: '别片标题',
        cover: 'https://img.example/other.jpg',
        author: '别人',
      );
      expect(wroteAgain, isFalse);
      expect(ShelfStore.instance.records().single.item.title, '示例标题');
    });
  });

  group('短评区显隐', () {
    testWidgets('有短评出区带来源角标，空结果整区隐藏', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FilmShortReviewsSection(
              code: 'SSIS-123',
              loader: (code) async => const [
                ShortReview(
                  source: ShortReviewSource.javdbWeb,
                  author: '阿明',
                  content: '值得一看',
                  score: 4,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('film-short-reviews')), findsOneWidget);
      expect(find.text('JavDB'), findsOneWidget);
      expect(find.text('值得一看'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FilmShortReviewsSection(
              code: 'ABP-999',
              loader: (code) async => const [],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('film-short-reviews')), findsNothing);
    });
  });
}
