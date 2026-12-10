import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/fav_dashboard_page.dart';
import 'package:fqapp/services/actress_fav_store.dart';
import 'package:fqapp/services/fav_dashboard.dart';
import 'package:fqapp/services/film_strip_preview_preferences.dart';
import 'package:fqapp/services/follow_stats.dart'
    show summarizeForDashboard;

MediaItem _item(
  String id,
  String kind, {
  String title = '作品',
  String author = '',
  String badge = '',
  List<String> categories = const [],
}) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: author,
  badge: badge,
  ep: '',
  kind: kind,
  categories: categories,
);

FavEntry _entry(
  String id,
  String kind, {
  String title = '作品',
  String author = '',
  String badge = '',
  List<String> categories = const [],
  int addedMs = 0,
  bool auto = false,
}) => FavEntry(
  item: _item(
    id,
    kind,
    title: title,
    author: author,
    badge: badge,
    categories: categories,
  ),
  addedAt: DateTime.fromMillisecondsSinceEpoch(addedMs),
  auto: auto,
);

void main() {
  group('收藏筛选/排序/搜索', () {
    final entries = [
      _entry('1', 'film', title: '甲片', author: '波多野结衣', addedMs: 300),
      _entry('2', 'video', title: '乙剧', addedMs: 200, auto: true),
      _entry('3', 'book', title: '丙书', author: '作者甲', addedMs: 100),
      _entry('4', 'manju', title: '丁漫剧', addedMs: 400, auto: true),
      _entry(
        '5',
        'film',
        title: '戊片',
        badge: 'MissAV',
        categories: ['中文字幕'],
        addedMs: 500,
      ),
    ];

    test('筛选档：影视/短剧（含漫剧）/手动收藏', () {
      expect(
        applyFavQuery(entries, filter: FavFilter.film).map((e) => e.item.id),
        ['5', '1'],
      );
      expect(
        applyFavQuery(entries, filter: FavFilter.drama).map((e) => e.item.id),
        ['4', '2'],
      );
      expect(
        applyFavQuery(entries, filter: FavFilter.manual).map((e) => e.item.id),
        ['5', '1', '3'],
      );
      final counts = favFilterCounts(entries);
      expect(counts[FavFilter.all], 5);
      expect(counts[FavFilter.film], 2);
      expect(counts[FavFilter.manual], 3);
    });

    test('排序：最近/最早/标题/作者', () {
      expect(applyFavQuery(entries).first.item.id, '5');
      expect(
        applyFavQuery(entries, sort: FavSort.oldestAdded).first.item.id,
        '3',
      );
      expect(
        applyFavQuery(entries, sort: FavSort.title).map((e) => e.item.title),
        ['丁漫剧', '丙书', '乙剧', '戊片', '甲片'],
      );
      // 作者空串排最前、同作者按最近收藏兜底。
      final byAuthor = applyFavQuery(entries, sort: FavSort.author);
      expect(byAuthor.last.item.author, '波多野结衣');
    });

    test('搜索：标题/作者/角标/分类，大小写不敏感', () {
      expect(applyFavQuery(entries, query: '波多野').single.item.id, '1');
      expect(applyFavQuery(entries, query: 'missav').single.item.id, '5');
      expect(applyFavQuery(entries, query: '中文字幕').single.item.id, '5');
      expect(applyFavQuery(entries, query: '不存在'), isEmpty);
      expect(applyFavQuery(entries, query: '  '), hasLength(5));
    });
  });

  group('女优收藏排序/搜索', () {
    ActressFav fav(
      String name, {
      int works = 0,
      String date = '',
      int addedMs = 0,
    }) => ActressFav(
      name: name,
      worksCount: works,
      latestWorkDate: date,
      addedAt: DateTime.fromMillisecondsSinceEpoch(addedMs),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(addedMs),
    );

    final favs = [
      fav('甲', works: 10, date: '2026-01-01', addedMs: 100),
      fav('乙', works: 50, date: '', addedMs: 300),
      fav('丙', works: 30, date: '2026-12-01', addedMs: 200),
    ];

    test('四档排序，空日期沉底', () {
      expect(applyActressFavQuery(favs).map((f) => f.name), ['乙', '丙', '甲']);
      expect(
        applyActressFavQuery(
          favs,
          sort: ActressFavSort.works,
        ).map((f) => f.name),
        ['乙', '丙', '甲'],
      );
      expect(
        applyActressFavQuery(
          favs,
          sort: ActressFavSort.latestWork,
        ).map((f) => f.name),
        ['丙', '甲', '乙'],
      );
      expect(
        applyActressFavQuery(
          favs,
          sort: ActressFavSort.name,
        ).map((f) => f.name),
        ['丙', '乙', '甲'],
      );
      expect(applyActressFavQuery(favs, query: '乙').single.name, '乙');
    });

    test('nameKey 归一 + 追番合并预留字段落盘', () {
      final f = fav(' 波多野 结衣 ');
      expect(f.nameKey, '波多野结衣');
      expect(f.followKind, 'actress');
      expect(f.targetKey, '波多野结衣');
      final json = f.toJson();
      expect(json['followKind'], 'actress');
      expect(ActressFav.fromJson(json)?.name, '波多野 结衣');
      expect(ActressFav.fromJson({'name': ' '}), isNull);
    });
  });

  group('女优收藏存储', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('actress_fav');
      Hive.init(dir.path);
      await ActressFavStore.instance.init();
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('toggle/add 保留 addedAt/刷新快照/撤销恢复', () async {
      final store = ActressFavStore.instance;
      final t0 = DateTime.fromMillisecondsSinceEpoch(1000);
      final fav = ActressFav(
        name: '甲',
        worksCount: 3,
        addedAt: t0,
        updatedAt: t0,
      );
      expect(await store.toggle(fav), isTrue);
      expect(store.containsName('甲'), isTrue);
      expect(store.records().single.worksCount, 3);

      // 再次 add 只刷新快照，addedAt 不动。
      await store.add(
        ActressFav(
          name: '甲',
          worksCount: 9,
          avatarUrl: 'https://x/a.jpg',
          addedAt: DateTime.fromMillisecondsSinceEpoch(9999),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(9999),
        ),
      );
      final after = store.records().single;
      expect(after.worksCount, 9);
      expect(after.addedAt.millisecondsSinceEpoch, 1000);

      // 快照刷新：只更新已收藏、无变化不计数。
      expect(
        await store.refreshSnapshots([
          after.copyWith(worksCount: 12, latestWorkDate: '2026-12-01'),
          ActressFav(name: '乙', addedAt: t0, updatedAt: t0),
        ]),
        1,
      );
      expect(store.byName('甲')?.worksCount, 12);
      expect(store.byName('乙'), isNull);
      expect(await store.refreshSnapshots([store.byName('甲')!]), 0);

      expect(await store.toggle(fav), isFalse);
      expect(store.records(), isEmpty);
      await store.restoreAll([after]);
      expect(store.records().single.name, '甲');
    });
  });

  group('观影聚合', () {
    // 2026-12-09 是周三；本周一 12-07，上周一 11-30。
    final now = DateTime(2026, 12, 9, 20);
    Map<String, dynamic> hist(
      String id, {
      String kind = 'video',
      double position = 0,
      double duration = 0,
      int time = 0,
      String? author,
      List<String>? tags,
      String title = '片',
    }) => {
      'id': id,
      'kind': kind,
      'title': title,
      'position': position,
      'duration': duration,
      'progress': duration > 0 ? position / duration : 0.0,
      'time': time,
      'author': ?author,
      'tags': ?tags,
    };

    test('总时长只算视频类、完播判定、去重留最新', () {
      final dash = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [
            hist('a', position: 950, duration: 1000, time: 2), // 完播 95%
            hist('a', position: 10, duration: 1000, time: 1), // 旧条被去重
            hist('b', position: 100, duration: 1000, time: 3), // 未完播
            hist('c', position: 995, duration: 1000, time: 4), // 剩5秒完播
            hist('book1', kind: 'book', position: 1, duration: 1, time: 5),
          ],
          readTime: {
            'a': {'2026-12-9': 3600, '2026-12-7': 600},
            'b': {'2026-12-8': 1800, '2026-11-30': 900},
            'book1': {'2026-12-9': 7200}, // 阅读时长不进观影
            'unknown': {'2026-12-9': 9999}, // 对不上不计
          },
          readTimeKinds: {'a': 'video', 'b': 'video', 'book1': 'book'},
          now: now,
        ),
      );
      expect(dash.watchedTitles, 3);
      // a 位置 95%、c 剩 5 秒完播；b 位置只有 10%，但实测看了
      // 2700 秒 ≥ 1000 秒片长的 95%，按统一口径（B-B3）也算完播。
      expect(dash.completedTitles, 3);
      expect(dash.totalSeconds, 3600 + 600 + 1800 + 900);
      expect(dash.thisWeekSeconds, 3600 + 600 + 1800);
      expect(dash.lastWeekSeconds, 900);
      expect(dash.last7Days, hasLength(7));
      expect(dash.last7Days.last.seconds, 3600); // 今天
      expect(dash.last7Days.first.day, DateTime(2026, 12, 3));
    });

    test('常看女优/标签：历史字段 + 收藏补位，按时长排', () {
      final dash = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [
            hist('a', author: '甲、乙', tags: ['中文字幕'], title: '片A'),
            hist('b', title: '片B'), // 无女优/标签，靠收藏补位
            hist('c', author: '甲', tags: ['中文字幕', '高清'], title: '片C'),
          ],
          readTime: {
            'a': {'2026-12-9': 600},
            'b': {'2026-12-9': 3600},
            'c': {'2026-12-9': 1200},
          },
          readTimeKinds: {'a': 'film', 'b': 'film', 'c': 'film'},
          favorites: [
            _entry('b', 'film', title: '片B', author: '丙', categories: ['剧情']),
          ],
          now: now,
        ),
      );
      expect(dash.actressDataAvailable, isTrue);
      // 丙 3600s 第一；甲 1800s（a+c）第二；乙 600s 第三。
      expect(dash.topActresses.map((r) => r.name), ['丙', '甲', '乙']);
      expect(dash.topActresses[1].count, 2);
      expect(dash.topTags.first.name, '剧情');
      expect(dash.topTags.firstWhere((r) => r.name == '中文字幕').count, 2);
    });

    test('无女优/标签数据如实标记缺口；统计批覆盖注入生效', () {
      final bare = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [hist('a', position: 10, duration: 100)],
          readTime: const {},
          now: now,
        ),
      );
      expect(bare.actressDataAvailable, isFalse);
      expect(bare.tagDataAvailable, isFalse);
      expect(bare.completedTitles, 0);

      final overridden = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [hist('a', position: 10, duration: 100)],
          readTime: const {},
          now: now,
          totalSecondsOverride: 12345,
          daySecondsOverride: {'2026-12-9': 600},
          completedIdsOverride: {'a'},
        ),
      );
      expect(overridden.totalSeconds, 12345);
      expect(overridden.completedTitles, 1);
      expect(overridden.last7Days.last.seconds, 600);
    });

    test('完播判定统一：有效观看比 ≥95% 也算完播（B-B3，与 follow_stats 同口径）', () {
      // 位置只有一半，但实测有效秒数 ≥ 片长 95%。
      expect(
        isCompletedHistory(
          hist('x', position: 500, duration: 1000),
          effectiveSeconds: 960,
        ),
        isTrue,
      );
      expect(
        isCompletedHistory(
          hist('x', position: 500, duration: 1000),
          effectiveSeconds: 900,
        ),
        isFalse,
      );
      // 聚合层：readTime 日桶求和即有效秒数。
      final dash = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [hist('y', position: 500, duration: 1000, time: 1)],
          readTime: {'y': {'2026-12-9': 960}},
          readTimeKinds: {'y': 'video'},
          now: now,
        ),
      );
      expect(dash.completedTitles, 1);
      final dash2 = aggregateWatchDashboard(
        WatchDashboardInput(
          history: [hist('y', position: 500, duration: 1000, time: 1)],
          readTime: {'y': {'2026-12-9': 900}},
          readTimeKinds: {'y': 'video'},
          now: now,
        ),
      );
      expect(dash2.completedTitles, 0);
    });

    test('applyWatchStatsSummary：总时长/日桶/完播集经 override 喂进大屏（B-B2）', () {
      final input = WatchDashboardInput(
        history: [hist('a', position: 10, duration: 100)],
        readTime: const {},
        now: now,
      );
      final summary = summarizeForDashboard(
        history: [
          {'contentId': 'a', 'kind': 'film', 'position': 10, 'duration': 100},
        ],
        daySeconds: {'2026-12-9': {'a': 960}},
        kindById: {'a': 'film'},
        now: now,
      );
      expect(summary.totalSeconds, 960);
      expect(summary.completedIds, {'a'});
      final dash = aggregateWatchDashboard(
        applyWatchStatsSummary(input, summary),
      );
      expect(dash.totalSeconds, 960);
      expect(dash.completedTitles, 1);
      expect(dash.last7Days.last.seconds, 960);
    });

    test('时长文案', () {
      expect(formatWatchDuration(0), '0分钟');
      expect(formatWatchDuration(20), '不足1分钟');
      expect(formatWatchDuration(45 * 60), '45分钟');
      expect(formatWatchDuration(90 * 60), '1小时30分钟');
      expect(formatWatchDuration(120 * 60), '2小时');
    });
  });

  group('大屏页冒烟', () {
    testWidgets('三页签渲染 + 筛选/搜索/批量选择 + 预览开关同偏好', (tester) async {
      FilmStripPreviewPreferences.instance.resetForTest();
      final entries = [
        _entry('1', 'film', title: '甲片', author: '波多野结衣', addedMs: 300),
        _entry('2', 'book', title: '丙书', addedMs: 100),
      ];
      final favs = [
        ActressFav(
          name: '波多野结衣',
          worksCount: 42,
          latestWorkDate: '2026-12-01',
          latestWorkTitle: '新作',
          addedAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        ),
      ];
      String? openedEntry;
      String? openedActress;
      await tester.pumpWidget(
        MaterialApp(
          home: FavDashboardPage(
            entriesLoader: () => entries,
            actressFavsLoader: () => favs,
            watchSource: ExistingHistoryWatchStatsSource(
              historyOf: () => [
                {
                  'id': '1',
                  'kind': 'film',
                  'title': '甲片',
                  'position': 950.0,
                  'duration': 1000.0,
                  'time': 1,
                  'author': '波多野结衣',
                },
              ],
              readTimeOf: () => {
                '1': {'2026-12-9': 3600.0},
              },
              readTimeKindsOf: () => {'1': 'film'},
              favoritesOf: () => entries,
            ),
            onOpenEntry: (_, entry) => openedEntry = entry.item.id,
            onOpenActress: (_, fav) => openedActress = fav.name,
            refreshActressSnapshots: false,
            actressAvatarLookup: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('甲片'), findsOneWidget);
      expect(find.text('丙书'), findsOneWidget);

      // 筛选影视后只剩甲片。
      await tester.tap(find.byKey(const ValueKey('fav-filter-film')));
      await tester.pumpAndSettle();
      expect(find.text('丙书'), findsNothing);

      // 预览开关写同一偏好。
      expect(FilmStripPreviewPreferences.instance.enabled.value, isTrue);
      await tester.tap(find.byKey(const ValueKey('fav-cover-preview-switch')));
      await tester.pumpAndSettle();
      expect(FilmStripPreviewPreferences.instance.enabled.value, isFalse);
      await FilmStripPreviewPreferences.instance.set(true);

      // 点卡打开。
      await tester.tap(find.byKey(const ValueKey('fav-card-film:1')));
      expect(openedEntry, '1');

      // 女优页签。
      await tester.tap(find.text('女优收藏'));
      await tester.pumpAndSettle();
      expect(find.textContaining('作品 42 部'), findsOneWidget);
      expect(find.textContaining('最近更新 2026-12-01'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('actress-fav-波多野结衣')));
      expect(openedActress, '波多野结衣');

      // 观影页签。
      await tester.tap(find.text('观影'));
      await tester.pumpAndSettle();
      expect(find.text('1小时'), findsWidgets);
      expect(find.textContaining('完播'), findsWidgets);
      expect(find.text('周趋势'), findsOneWidget);
      expect(find.text('常看女优'), findsOneWidget);
    });
  });
}
