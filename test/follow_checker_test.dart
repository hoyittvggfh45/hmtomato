import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/follow_checker.dart';
import 'package:fqapp/services/follow_stats.dart';

String _card(String id, String number, String title) =>
    '<a href="/v/$id" class="box" title="$title">'
    '<img src="https://pic.example/$id.jpg">'
    '<strong>$number</strong></a>';

void main() {
  group('追番查新器接站源（B-B4）', () {
    test('女优类：JavDB 搜索页作品卡作查新条目，首个有结果的镜像为准', () async {
      final requested = <String>[];
      final checker = buildSiteFollowChecker(
        fetch: (url) async {
          requested.add(url);
          if (url.startsWith('https://m1.example')) {
            return '<html></html>';
          }
          return _card('abc', 'SSIS-123', '片A') + _card('def', 'SSIS-124', '片B');
        },
        javdbMirrors: ['https://m1.example', 'https://m2.example'],
      );
      final target = FollowTarget(
        kind: FollowKind.actress,
        targetKey: 'test',
        displayName: 'Test 女优',
        addedAt: DateTime(2026, 12, 10),
      );
      final outcome = await checker(target);
      expect(outcome.status, FollowCheckStatus.ok);
      expect(outcome.items.map((e) => e.id), ['abc', 'def']);
      expect(requested.first, contains('search?q='));
      expect(requested.first, contains('m1.example'));
      expect(requested.last, contains('m2.example'));
    });

    test('绑定了 domain+path 的关注直接取该页', () async {
      final requested = <String>[];
      final checker = buildSiteFollowChecker(
        fetch: (url) async {
          requested.add(url);
          return _card('x1', 'ABC-1', '片X');
        },
      );
      final target = FollowTarget(
        kind: FollowKind.actress,
        targetKey: 'test',
        displayName: 'Test',
        domain: 'javdb.example',
        path: '/actors/123',
        addedAt: DateTime(2026, 12, 10),
      );
      final outcome = await checker(target);
      expect(outcome.status, FollowCheckStatus.ok);
      expect(outcome.items.map((e) => e.id), ['x1']);
      expect(requested.single, 'https://javdb.example/actors/123');
    });

    test('其余类关注无站源可接：走降级，不更新基线', () async {
      var called = false;
      final checker = buildSiteFollowChecker(
        fetch: (url) async {
          called = true;
          return _card('a', 'A-1', '片');
        },
      );
      final target = FollowTarget(
        kind: FollowKind.series,
        targetKey: 's1',
        displayName: '系列',
        addedAt: DateTime(2026, 12, 10),
      );
      final outcome = await checker(target);
      expect(outcome, FollowCheckOutcome.degraded);
      expect(called, isFalse);
    });

    test('全部镜像都拉不到作品卡：走降级，不建空基线误报', () async {
      final checker = buildSiteFollowChecker(
        fetch: (url) async => '<html></html>',
        javdbMirrors: ['https://m1.example'],
      );
      final target = FollowTarget(
        kind: FollowKind.actress,
        targetKey: 'test',
        displayName: 'Test',
        addedAt: DateTime(2026, 12, 10),
      );
      expect(await checker(target), FollowCheckOutcome.degraded);
    });

    test('抓取抛错：走降级，不抛错', () async {
      final checker = buildSiteFollowChecker(
        fetch: (url) async => throw const SocketException('down'),
        javdbMirrors: ['https://m1.example'],
      );
      final target = FollowTarget(
        kind: FollowKind.actress,
        targetKey: 'test',
        displayName: 'Test',
        addedAt: DateTime(2026, 12, 10),
      );
      expect(await checker(target), FollowCheckOutcome.degraded);
    });
  });

  group('B-B1/B-B4 接线契约（源码）', () {
    String read(String path) => File(path).readAsStringSync();

    test('main 启动后给 FollowStore 接上站源查新器', () {
      final main = read('lib/main.dart');
      expect(main, contains('buildSiteFollowChecker()'));
      expect(main, contains('FollowStore.instance.checker'));
    });

    test('收藏女优时并进追番关注；大屏打开时补合并旧收藏', () {
      final detail = read('lib/actress/actress_detail_page.dart');
      expect(detail, contains('mergeExternalFollows'));
      final dashboard = read('lib/pages/fav_dashboard_page.dart');
      expect(dashboard, contains('mergeExternalFollows'));
      expect(dashboard, contains('_mergeActressFollows'));
    });

    test('大屏 _watch 把统计聚合喂进 override 字段', () {
      final dashboard = read('lib/pages/fav_dashboard_page.dart');
      expect(dashboard, contains('summarizeForDashboard'));
      expect(dashboard, contains('applyWatchStatsSummary'));
      expect(dashboard, contains('WatchStatsStore.instance.tombstones()'));
    });
  });
}
