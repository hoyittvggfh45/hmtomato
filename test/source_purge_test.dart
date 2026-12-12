import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/source_detect.dart';
import 'package:fqapp/services/source_purge.dart';
import 'package:fqapp/services/source_registry.dart';

DetectOutcome outcome(DetectState state, String detail) => DetectOutcome(
  siteId: 'x',
  name: '站',
  kindLabel: 'py',
  state: state,
  passed: state == DetectState.dead ? 0 : 2,
  total: 4,
  detail: detail,
  ms: 1,
  steps: const [],
);

SourceEntry entry(String id, {Map<String, dynamic> extra = const {}}) =>
    SourceEntry(
      id: id,
      name: id,
      kind: SourceKind.pyImport,
      extra: extra,
    );

void main() {
  group('purgeVerdictOf', () {
    test('三轮全失效判死', () {
      expect(
        purgeVerdictOf([
          outcome(DetectState.dead, '分类没出数据'),
          outcome(DetectState.dead, '列表空'),
          outcome(DetectState.dead, '详情没有选集'),
        ]),
        PurgeVerdict.dead,
      );
    });

    test('任一轮部分可用即活', () {
      expect(
        purgeVerdictOf([
          outcome(DetectState.dead, 'x'),
          outcome(DetectState.part, '分类 3'),
        ]),
        PurgeVerdict.alive,
      );
    });

    test('盾挡不判死', () {
      expect(
        purgeVerdictOf([
          outcome(DetectState.dead, 'HTTP 403 cloudflare'),
          outcome(DetectState.dead, 'HTTP 403'),
          outcome(DetectState.dead, 'Just a moment'),
        ]),
        PurgeVerdict.unknown,
      );
    });

    test('无法判定不判死', () {
      expect(
        purgeVerdictOf([
          outcome(DetectState.none, '检测超时'),
          outcome(DetectState.dead, 'x'),
          outcome(DetectState.dead, 'x'),
        ]),
        PurgeVerdict.unknown,
      );
    });
  });

  group('SourcePurgeService.run', () {
    test('导入站判死自动删、内置站只报告', () async {
      final deleted = <String>[];
      final report = await SourcePurgeService.run(
        [
          entry('imported'),
          entry('builtin', extra: {'sqlManaged': true}),
          entry('alive'),
        ],
        detectOne: (e) async => e.id == 'alive'
            ? outcome(DetectState.ok, '可用')
            : outcome(DetectState.dead, '分类与搜索都没出数据'),
        deleteBatch: (ids) async {
          deleted.addAll(ids);
          return ids.length;
        },
      );
      expect(deleted, ['imported']);
      expect(report.deleted.single.entry.id, 'imported');
      expect(report.summaryText, contains('判死未删（内置站只报告）：builtin'));
    });

    test('断网整批不删', () async {
      final deleted = <String>[];
      final report = await SourcePurgeService.run(
        [for (var i = 0; i < 6; i++) entry('s$i')],
        detectOne: (e) async =>
            outcome(DetectState.dead, 'SocketException: Connection failed'),
        deleteBatch: (ids) async {
          deleted.addAll(ids);
          return ids.length;
        },
      );
      expect(report.networkAbort, isTrue);
      expect(deleted, isEmpty);
    });

    test('中途取消已删如实列', () async {
      var calls = 0;
      final report = await SourcePurgeService.run(
        [entry('a'), entry('b')],
        isCancelled: () => calls > 3,
        detectOne: (e) async {
          calls++;
          return outcome(DetectState.dead, '分类没出数据');
        },
        deleteBatch: (ids) async => ids.length,
      );
      expect(report.sites, isNotEmpty);
    });
  });
}
