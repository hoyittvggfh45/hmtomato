import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/follow_stats.dart';
import 'package:fqapp/services/follow_store.dart';
import 'package:fqapp/services/watch_stats_store.dart';

FollowTarget _target({
  FollowKind kind = FollowKind.actress,
  String key = 'Alice',
  DateTime? addedAt,
  DateTime? lastCheckedAt,
  Set<String> baselineIds = const {},
  Set<String> unreadIds = const {},
}) => FollowTarget(
  kind: kind,
  targetKey: normalizeTargetKey(key),
  displayName: key,
  addedAt: addedAt ?? DateTime(2026, 12, 10),
  lastCheckedAt: lastCheckedAt,
  baselineIds: baselineIds,
  unreadIds: unreadIds,
);

FollowCheckOutcome _ok(List<String> ids) => FollowCheckOutcome(
  status: FollowCheckStatus.ok,
  items: [for (final id in ids) FollowCheckItem(id: id, title: id)],
);

void main() {
  group('关注种类与 key', () {
    test('8 类齐全且标签为中文', () {
      expect(FollowKind.values, hasLength(8));
      expect(
        FollowKind.values.map((k) => k.label).toList(),
        ['女优', '男优', '导演', '题材', '发行商', '厂牌', '系列', '标签'],
      );
      expect(FollowKind.fromKey('actress'), FollowKind.actress);
      expect(FollowKind.fromKey('tag'), FollowKind.tag);
      expect(FollowKind.fromKey('nope'), isNull);
    });

    test('目标键归一：去空白小写，kind+key 稳定', () {
      expect(normalizeTargetKey('  Alice  白 '), 'alice白');
      expect(followKeyFor(FollowKind.actress, ' Alice '), 'actress:alice');
      expect(
        followKeyFor(FollowKind.studio, 'S1'),
        isNot(followKeyFor(FollowKind.actress, 'S1')),
      );
    });

    test('落盘带 followKind + targetKey，非法记录拒收', () {
      final target = _target();
      final back = FollowTarget.fromMap(target.toMap());
      expect(back?.kind, FollowKind.actress);
      expect(back?.targetKey, 'alice');
      expect(back?.key, 'actress:alice');
      expect(FollowTarget.fromMap({'followKind': 'nope', 'targetKey': 'x'}), isNull);
      expect(
        FollowTarget.fromMap({'followKind': 'tag', 'targetKey': '   '}),
        isNull,
      );
      expect(FollowTarget.fromMap({'followKind': 'tag'}), isNull);
    });
  });

  group('查新：基线不误报', () {
    final now = DateTime(2026, 12, 10, 12);

    test('首查只建基线，未读为 0', () {
      final next = _target().applyCheck(_ok(['a', 'b']), now);
      expect(next.baselineIds, {'a', 'b'});
      expect(next.unreadCount, 0);
      expect(next.lastCheckedAt, now);
      expect(next.hasBaseline, isTrue);
    });

    test('次查只计新增，重复查新不重复计', () {
      var target = _target().applyCheck(_ok(['a', 'b']), now);
      target = target.applyCheck(
        _ok(['a', 'b', 'c', 'd']),
        now.add(const Duration(hours: 7)),
      );
      expect(target.unreadIds, {'c', 'd'});
      expect(target.baselineIds, {'a', 'b', 'c', 'd'});
      final again = target.applyCheck(
        _ok(['a', 'b', 'c', 'd']),
        now.add(const Duration(hours: 14)),
      );
      expect(again.unreadIds, {'c', 'd'});
    });

    test('降级/失败不碰基线与未读，只记尝试时间', () {
      var target = _target().applyCheck(_ok(['a']), now);
      final degraded = target.applyCheck(
        FollowCheckOutcome.degraded,
        now.add(const Duration(hours: 7)),
      );
      expect(degraded.baselineIds, {'a'});
      expect(degraded.unreadCount, 0);
      expect(degraded.degraded, isTrue);
      expect(degraded.lastCheckedAt, now);
      final failed = target.applyCheck(
        FollowCheckOutcome.failed,
        now.add(const Duration(hours: 7)),
      );
      expect(failed.baselineIds, {'a'});
      expect(failed.degraded, isFalse);
    });

    test('标已读清空未读，基线不动，下轮只报更新的', () {
      var target = _target().applyCheck(_ok(['a']), now);
      target = target.applyCheck(
        _ok(['a', 'b']),
        now.add(const Duration(hours: 7)),
      );
      expect(target.unreadCount, 1);
      final read = target.markRead();
      expect(read.unreadCount, 0);
      expect(read.baselineIds, {'a', 'b'});
      final next = read.applyCheck(
        _ok(['a', 'b', 'c']),
        now.add(const Duration(hours: 14)),
      );
      expect(next.unreadIds, {'c'});
    });

    test('6 小时到期才查，不到期不查', () {
      final target = _target(lastCheckedAt: now);
      expect(target.isCheckDue(now.add(const Duration(hours: 5, minutes: 59))), isFalse);
      expect(target.isCheckDue(now.add(const Duration(hours: 6))), isTrue);
      expect(_target().isCheckDue(now), isTrue);
    });

    test('同域名 30 分钟冷却，空域名不冷却', () {
      final last = {'example.com': now};
      expect(canCheckDomain('example.com', last, now.add(const Duration(minutes: 29))), isFalse);
      expect(canCheckDomain('example.com', last, now.add(const Duration(minutes: 30))), isTrue);
      expect(canCheckDomain('', last, now), isTrue);
      expect(canCheckDomain('other.com', last, now), isTrue);
    });

    test('未读总数汇总', () {
      final targets = [
        _target(unreadIds: {'x'}),
        _target(key: 'Bob', unreadIds: {'y', 'z'}),
      ];
      expect(totalUnread(targets), 3);
    });
  });

  group('观影心跳', () {
    final t0 = DateTime(2026, 12, 10, 12);

    WatchHeartbeat makeHeartbeat({double start = 0}) {
      final heartbeat = WatchHeartbeat();
      heartbeat.tick(at: t0, positionSeconds: start, playing: true);
      return heartbeat;
    }

    test('正常播放累计，暂停/缓冲不计', () {
      final heartbeat = makeHeartbeat();
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 5)), positionSeconds: 5, playing: true),
        5,
      );
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 8)), positionSeconds: 8, playing: false),
        0,
      );
      // 暂停段不计：恢复首 tick 位置没前进（仍在 8 秒处），计 0；
      // 再播 2 秒位置到 10 才计 2。
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 10)), positionSeconds: 8, playing: true),
        0,
      );
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 12)), positionSeconds: 10, playing: true),
        2,
      );
      expect(heartbeat.pending, 7);
      expect(heartbeat.totalCredited, 7);
    });

    test('位置不前进（挂机卡住）不计', () {
      final heartbeat = makeHeartbeat(start: 10);
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 5)), positionSeconds: 10, playing: true),
        0,
      );
      expect(heartbeat.pending, 0);
    });

    test('单次间隔超 6 秒不计（后台回来不补）', () {
      final heartbeat = makeHeartbeat();
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 30)), positionSeconds: 30, playing: true),
        0,
      );
      // 下一轮恢复正常累计（以本次 tick 为新种子）。
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 33)), positionSeconds: 33, playing: true),
        3,
      );
    });

    test('seek 跳变不计该段，跳变后重新累计', () {
      final heartbeat = makeHeartbeat();
      heartbeat.tick(at: t0.add(const Duration(seconds: 5)), positionSeconds: 5, playing: true);
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 7)), positionSeconds: 100, playing: true),
        0,
      );
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 9)), positionSeconds: 102, playing: true),
        2,
      );
      expect(heartbeat.pending, 7);
    });

    test('倍速播放仍按墙钟累计（2 倍速 5 秒计 5 秒）', () {
      final heartbeat = makeHeartbeat();
      expect(
        heartbeat.tick(at: t0.add(const Duration(seconds: 5)), positionSeconds: 10, playing: true),
        5,
      );
      expect(heartbeat.pending, 5);
    });

    test('drain 取走待落盘秒数，totalCredited 不清零', () {
      final heartbeat = makeHeartbeat();
      heartbeat.tick(at: t0.add(const Duration(seconds: 4)), positionSeconds: 4, playing: true);
      expect(heartbeat.drain(), 4);
      expect(heartbeat.pending, 0);
      expect(heartbeat.totalCredited, 4);
      expect(heartbeat.drain(), 0);
    });
  });

  group('完播判定', () {
    test('位置比 ≥92% 算完播', () {
      expect(isCompleted(positionSeconds: 92, durationSeconds: 100), isTrue);
      expect(isCompleted(positionSeconds: 91.9, durationSeconds: 100), isFalse);
    });

    test('剩余 ≤5 秒算完播', () {
      expect(isCompleted(positionSeconds: 50, durationSeconds: 54), isTrue);
      expect(isCompleted(positionSeconds: 50, durationSeconds: 56), isFalse);
    });

    test('有效观看比 ≥95% 算完播', () {
      expect(
        isCompleted(positionSeconds: 10, durationSeconds: 100, effectiveSeconds: 95),
        isTrue,
      );
      expect(
        isCompleted(positionSeconds: 10, durationSeconds: 100, effectiveSeconds: 94),
        isFalse,
      );
    });

    test('时长未知不算完播', () {
      expect(isCompleted(positionSeconds: 10, durationSeconds: 0), isFalse);
      expect(isCompleted(positionSeconds: -1, durationSeconds: 100), isFalse);
    });
  });

  group('删除墓碑', () {
    final now = DateTime(2026, 12, 10);

    test('记删后 180 天内命中，过期不命中', () {
      final tombstones = WatchTombstones();
      tombstones.record('v1', now);
      expect(tombstones.contains('v1', now.add(const Duration(days: 179))), isTrue);
      expect(tombstones.contains('v1', now.add(const Duration(days: 181))), isFalse);
      expect(tombstones.contains('v2', now), isFalse);
    });

    test('超 1200 条淘汰最旧', () {
      final tombstones = WatchTombstones();
      for (var i = 0; i < 1205; i++) {
        tombstones.record('v$i', now.add(Duration(seconds: i)));
      }
      expect(tombstones.deletedAtMs, hasLength(1200));
      expect(tombstones.contains('v0', now), isFalse);
      expect(tombstones.contains('v4', now), isFalse);
      expect(tombstones.contains('v5', now), isTrue);
      expect(tombstones.contains('v1204', now), isTrue);
    });

    test('prune 删过期，toMap/fromMap 往返', () {
      final tombstones = WatchTombstones();
      tombstones.record('old', now.subtract(const Duration(days: 200)));
      // 直接 prune：过期 1 条被删；record 时的内部 prune 已做过一次，
      // 这里不再经过 record，避免重复计数。
      expect(tombstones.prune(now), 1);
      tombstones.record('new', now);
      expect(tombstones.prune(now), 0);
      final back = WatchTombstones.fromMap(tombstones.toMap());
      expect(back.contains('new', now), isTrue);
      expect(back.contains('old', now), isFalse);
    });
  });

  group('观影聚合（批6覆盖注入口径）', () {
    test('只算视频类总时长，完播去重留最新，墓碑排除', () {
      final now = DateTime(2026, 12, 10);
      final tombstones = WatchTombstones();
      tombstones.record('gone', now);
      final summary = summarizeForDashboard(
        history: [
          {'contentId': 'v1', 'kind': 'film', 'position': 95, 'duration': 100},
          // 同一作品旧条（位置低）不应覆盖新条的完播判定。
          {'contentId': 'v1', 'kind': 'film', 'position': 10, 'duration': 100},
          {'contentId': 'v2', 'kind': 'video', 'position': 10, 'duration': 100},
          {'contentId': 'b1', 'kind': 'book', 'position': 100, 'duration': 100},
          {'contentId': 'gone', 'kind': 'film', 'position': 100, 'duration': 100},
        ],
        daySeconds: {
          '2026-12-09': {'v1': 3600, 'b1': 9999, 'gone': 500},
          '2026-12-10': {'v2': 60},
        },
        kindById: {'v1': 'film', 'v2': 'video', 'b1': 'book', 'gone': 'film'},
        tombstones: tombstones,
        now: now,
      );
      // 总时长只算视频：3600 + 60（小说 9999 与墓碑 500 不计）。
      expect(summary.totalSeconds, 3660);
      expect(summary.daySeconds, {'2026-12-09': 3600, '2026-12-10': 60});
      expect(summary.completedIds, {'v1'});
    });

    test('完播判定喂有效秒数：位置不足但有效观看比 ≥95% 算完播（B-B3）', () {
      final now = DateTime(2026, 12, 10);
      final summary = summarizeForDashboard(
        history: [
          {'contentId': 'v3', 'kind': 'film', 'position': 10, 'duration': 100},
          {'contentId': 'v4', 'kind': 'film', 'position': 10, 'duration': 100},
        ],
        daySeconds: {
          '2026-12-10': {'v3': 96, 'v4': 90},
        },
        kindById: {'v3': 'film', 'v4': 'film'},
        now: now,
      );
      expect(summary.completedIds, {'v3'});
    });
  });

  group('FollowStore（Hive）', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fqapp-follow-stats-');
      Hive.init(temp.path);
      await FollowStore.instance.init();
      await WatchStatsStore.instance.init();
    });

    tearDown(() async {
      await Hive.close();
      for (final name in ['follow_stats', 'watch_stats']) {
        try {
          await Hive.deleteBoxFromDisk(name);
        } catch (_) {}
      }
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    });

    test('toggle/查新/标已读/删除全流程', () async {
      final store = FollowStore.instance;
      expect(
        await store.toggle(
          kind: FollowKind.actress,
          targetKey: ' Alice ',
          displayName: 'Alice',
          domain: 'example.com',
        ),
        isTrue,
      );
      expect(store.contains(FollowKind.actress, 'alice'), isTrue);
      expect(store.records(), hasLength(1));
      // 未接线查新器：checkDue 不写盘、不标降级。
      expect(await store.checkDue(), 0);
      expect(store.records().single.degraded, isFalse);
      expect(store.records().single.hasBaseline, isFalse);

      // 接线假查新器：首查建基线不误报，次查计新增。
      store.checker = (target) async {
        if (target.baselineIds.isEmpty) return _ok(['a', 'b']);
        return _ok(['a', 'b', 'c']);
      };
      expect(await store.checkDue(now: DateTime(2026, 12, 10, 12)), 1);
      var target = store.records().single;
      expect(target.baselineIds, {'a', 'b'});
      expect(target.unreadCount, 0);
      expect(await store.checkDue(now: DateTime(2026, 12, 10, 19)), 1);
      target = store.records().single;
      expect(target.unreadIds, {'c'});
      expect(store.unreadTotal, 1);
      await store.markRead(FollowKind.actress, 'alice');
      expect(store.unreadTotal, 0);
      // 取消关注再关注：同一 key 切换。
      expect(
        await store.toggle(
          kind: FollowKind.actress,
          targetKey: 'alice',
          displayName: 'Alice',
        ),
        isFalse,
      );
      expect(store.records(), isEmpty);
      store.checker = null;
    });

    test('同域名查新受冷却，降级不推进基线', () async {
      final store = FollowStore.instance;
      await store.toggle(
        kind: FollowKind.tag,
        targetKey: 'tagA',
        displayName: 'tagA',
        domain: 'example.com',
      );
      await store.toggle(
        kind: FollowKind.tag,
        targetKey: 'tagB',
        displayName: 'tagB',
        domain: 'example.com',
      );
      var calls = 0;
      store.checker = (target) async {
        calls++;
        return _ok(['x']);
      };
      // 首轮两条都到期：第一条查完记域名时间，第二条被冷却挡住。
      expect(await store.checkDue(now: DateTime(2026, 12, 10, 12)), 1);
      expect(calls, 1);
      // 冷却过后第二条可查。
      expect(await store.checkDue(now: DateTime(2026, 12, 10, 12, 31)), 1);
      expect(calls, 2);
      store.checker = null;
    });

    test('mergeExternalFollows 读入批6女优收藏记录', () async {
      final store = FollowStore.instance;
      final added = await store.mergeExternalFollows([
        {
          'followKind': 'actress',
          'targetKey': ' Alice ',
          'displayName': 'Alice',
          'addedAt': DateTime(2026, 12, 9).millisecondsSinceEpoch,
        },
        {'followKind': 'actress', 'targetKey': 'alice', 'displayName': 'Alice'},
        {'followKind': 'nope', 'targetKey': 'x'},
        {'followKind': 'tag', 'targetKey': '   '},
        {'followKind': 'tag', 'targetKey': '剧情', 'displayName': '剧情'},
      ]);
      expect(added, 2);
      expect(store.records().map((t) => t.key), containsAll(['actress:alice', 'tag:剧情']));
      // 再合并一次不重复。
      expect(
        await store.mergeExternalFollows([
          {'followKind': 'actress', 'targetKey': 'alice'},
        ]),
        0,
      );
    });

    test('WatchStatsStore 墓碑落盘与命中', () async {
      final stats = WatchStatsStore.instance;
      await stats.recordDeleted('v1');
      await stats.recordDeletedAll(['v2', 'v3']);
      expect(stats.isDeleted('v1'), isTrue);
      expect(stats.isDeleted('v2'), isTrue);
      expect(stats.isDeleted('v9'), isFalse);
      expect(stats.tombstones().deletedAtMs, hasLength(3));
    });
  });
}
