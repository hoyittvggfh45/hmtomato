// 磁力自动索引 + 一键离线：番号提取/清晰度档、索引内按番号去重
// （优先已离线、其次清晰度高；无番号按 infohash）、额度 1500
// （115 总数优先、取不到走本地指纹计数并明示口径）、一键提交
// 汇总（已离线跳过、失败不挡其余、额度满即停）、后台收集器、
// 索引页组件（一键离线走假件）。全部注入假件，不碰真网真账号。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/cloud_drive/auto_offline.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_drive_settings.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/magnet_index.dart';
import 'package:fqapp/cloud_drive/magnet_index_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _h1 = '0123456789ABCDEF0123456789ABCDEF01234567';
const _h2 = 'FEDCBA9876543210FEDCBA9876543210FEDCBA98';
const _h3 = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

String _magnet(String hash, {String dn = ''}) =>
    'magnet:?xt=urn:btih:$hash${dn.isEmpty ? '' : '&dn=$dn'}';

MagnetIndexEntry _entry(
  String hash, {
  String code = '',
  String title = '',
  String source = '全局搜索',
}) => MagnetIndexEntry(
  url: _magnet(hash, dn: title),
  infoHash: hash.toLowerCase(),
  code: code,
  codeKey: code.isEmpty ? '' : code.replaceAll('-', ''),
  title: title,
  source: source,
);

MagnetIndexOneClick _oneClick({
  Set<String> submittedFingerprints = const {},
  Set<String> taskHashes = const {},
  Future<MagnetIndexQuota> Function()? resolveQuota,
  Future<Pan115SubmitResult> Function(String url)? submit,
  bool enabled = true,
  bool loggedIn = true,
}) {
  final submitted = <String>{};
  return MagnetIndexOneClick(
    isEnabled: () async => enabled,
    isLoggedIn: () async => loggedIn,
    wasSubmitted: (fp) async => submittedFingerprints.contains(fp),
    markSubmitted: (fp) async {
      submitted.add(fp);
    },
    taskHasInfoHash: (hash) async => taskHashes.contains(hash),
    submit: submit ?? (_) async => const Pan115SubmitResult(ok: true),
    resolveQuota:
        resolveQuota ??
        () async => const MagnetIndexQuota(
          used: 0,
          source: MagnetIndexQuotaSource.localFingerprints,
        ),
  );
}

void main() {
  group('番号提取', () {
    test('SSIS-123 / 小写无杠 / FC2-PPV 认得出，1080P 不算番号', () {
      expect(magnetIndexCodeOf('SSIS-123 1080p'), 'SSIS-123');
      expect(magnetIndexCodeOf('abw123'), 'ABW123');
      expect(magnetIndexCodeOf('FC2-PPV-1234567'), 'FC2-PPV-1234567');
      expect(magnetIndexCodeOf('1080p H264'), '');
      expect(magnetIndexCodeOf('没有番号的标题'), '');
    });

    test('清晰度档：2160/4K > 1080 > 720 > 480 > 未注明', () {
      expect(magnetClarityRank('SSIS-123 2160p'), 4);
      expect(magnetClarityRank('SSIS-123 4K'), 4);
      expect(magnetClarityRank('SSIS-123 1080p'), 3);
      expect(magnetClarityRank('SSIS-123 720p'), 2);
      expect(magnetClarityRank('SSIS-123 480p'), 1);
      expect(magnetClarityRank('SSIS-123'), 0);
      expect(
        magnetClarityRank('SSIS-123 1080p') >
            magnetClarityRank('SSIS-123 720p'),
        isTrue,
      );
    });
  });

  group('索引识别', () {
    test('文本建索引：dn 作标题、番号从 dn 取', () {
      final entries = indexMagnetsFromText(
        '看这个 magnet:?xt=urn:btih:$_h1&dn=SSIS-123+1080p',
        source: '全局搜索',
      );
      expect(entries.length, 1);
      expect(entries.first.code, 'SSIS-123');
      expect(entries.first.infoHash, _h1.toLowerCase());
      expect(entries.first.source, '全局搜索');
      expect(entries.first.status, MagnetIndexStatus.pending);
    });

    test('无 dn 时番号从调用方标题取', () {
      final entries = indexMagnetsFromText(
        _magnet(_h1),
        source: '详情页磁力行',
        title: 'SSIS-123',
      );
      expect(entries.first.code, 'SSIS-123');
    });
  });

  group('索引内去重', () {
    test('同一番号多条只留一条：清晰度高的胜出', () {
      final entries = dedupeMagnetEntries([
        _entry(_h1, code: 'SSIS-123', title: 'SSIS-123 720p'),
        _entry(_h2, code: 'SSIS-123', title: 'SSIS-123 1080p'),
      ]);
      expect(entries.length, 1);
      expect(entries.first.infoHash, _h2.toLowerCase());
    });

    test('同一番号多条：已离线过的优先于清晰度高的', () {
      final low = _entry(_h1, code: 'SSIS-123', title: 'SSIS-123 720p');
      final entries = dedupeMagnetEntries(
        [_entry(_h2, code: 'SSIS-123', title: 'SSIS-123 1080p'), low],
        submittedFingerprints: {low.fingerprint},
      );
      expect(entries.length, 1);
      expect(entries.first.infoHash, _h1.toLowerCase());
    });

    test('无番号：同 infohash 只留一条，不同 hash 都留', () {
      final entries = dedupeMagnetEntries([
        _entry(_h1, title: 'a'),
        _entry(_h1, title: 'b'),
        _entry(_h2, title: 'c'),
      ]);
      expect(entries.length, 2);
      expect(entries.first.title, 'a');
    });

    test('同一番号不同 hash 也只留一条', () {
      final entries = dedupeMagnetEntries([
        _entry(_h1, code: 'SSIS-123', title: 'SSIS-123 720p'),
        _entry(_h2, code: 'SSIS-123', title: 'SSIS-123 720p'),
      ]);
      expect(entries.length, 1);
    });
  });

  group('额度', () {
    test('115 任务总数优先：总数在用总数，口径写 115 总数', () async {
      final quota = await resolveMagnetIndexQuota(
        tasksTotal: () async => 42,
        localSubmittedCount: () async => 7,
      );
      expect(quota.used, 42);
      expect(quota.source, MagnetIndexQuotaSource.tasksTotal);
      expect(quota.sourceLabel, contains('115 离线任务总数'));
      expect(quota.remaining, 1458);
      expect(quota.isFull, isFalse);
    });

    test('115 总数取不到：走本地指纹计数，口径明示本地计数', () async {
      final quota = await resolveMagnetIndexQuota(
        tasksTotal: () async => null,
        localSubmittedCount: () async => 9,
      );
      expect(quota.used, 9);
      expect(quota.source, MagnetIndexQuotaSource.localFingerprints);
      expect(quota.sourceLabel, contains('本地已提交计数'));
      expect(quota.label, contains('9/1500'));
    });

    test('任务总数解析：只认总数键，裸 count 不认', () {
      expect(pan115TasksTotalOf('{"data":{"total":120,"tasks":[]}}'), 120);
      expect(pan115TasksTotalOf('{"data":{"count":30,"tasks":[]}}'), isNull);
      expect(pan115TasksTotalOf('not json'), isNull);
      expect(pan115TasksTotalOf('{"data":{"total_count":"55"}}'), 55);
    });
  });

  group('一键离线', () {
    test('全部未离线：逐条提交，汇总已提交 N 条', () async {
      final submitted = <String>[];
      final result = await _oneClick(
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123'), _entry(_h2, code: 'ABW-456')]);
      expect(result.submitted, 2);
      expect(result.alreadyOffline, 0);
      expect(result.failed, isEmpty);
      expect(result.stoppedByQuota, isFalse);
      expect(result.message, contains('已提交 2 条'));
      expect(submitted.length, 2);
      expect(
        result.entries.every((e) => e.status == MagnetIndexStatus.submitted),
        isTrue,
      );
    });

    test('已在离线中/已离线过：指纹表命中与任务命中都跳过不提交', () async {
      final submitted = <String>[];
      final byFingerprint = _entry(
        _h1,
        code: 'SSIS-123',
        title: 'SSIS-123 720p',
      );
      final byTask = _entry(_h2, code: 'ABW-456');
      final fresh = _entry(_h3, code: 'HMNF-789');
      final result = await _oneClick(
        submittedFingerprints: {byFingerprint.fingerprint},
        taskHashes: {_h2.toLowerCase()},
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
      ).run([byFingerprint, byTask, fresh]);
      expect(result.submitted, 1);
      expect(result.alreadyOffline, 2);
      expect(submitted, [fresh.url]);
      expect(result.message, contains('已在离线中/已离线过 2 条'));
    });

    test('提交失败带中文原因、不挡其余', () async {
      final result = await _oneClick(
        submit: (url) async {
          if (url.toLowerCase().contains(_h1.toLowerCase())) {
            throw CloudDriveException('配额不足');
          }
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123'), _entry(_h2, code: 'ABW-456')]);
      expect(result.submitted, 1);
      expect(result.failed.length, 1);
      expect(result.failed.first.message, contains('配额不足'));
      expect(result.message, contains('失败 1 条'));
      expect(
        result.entries
            .firstWhere((e) => e.infoHash == _h1.toLowerCase())
            .status,
        MagnetIndexStatus.failed,
      );
    });

    test('额度满：一条不提交，提示额度已满（1500/1500）', () async {
      var calls = 0;
      final result = await _oneClick(
        resolveQuota: () async => const MagnetIndexQuota(
          used: 1500,
          source: MagnetIndexQuotaSource.tasksTotal,
        ),
        submit: (_) async {
          calls++;
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123')]);
      expect(calls, 0);
      expect(result.submitted, 0);
      expect(result.stoppedByQuota, isTrue);
      expect(result.message, '离线额度已满（1500/1500），请先清理/等完成');
    });

    test('额度只剩 1 条：提交 1 条后即停，其余不动', () async {
      final submitted = <String>[];
      final result = await _oneClick(
        resolveQuota: () async => const MagnetIndexQuota(
          used: 1499,
          source: MagnetIndexQuotaSource.tasksTotal,
        ),
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123'), _entry(_h2, code: 'ABW-456')]);
      expect(result.submitted, 1);
      expect(result.stoppedByQuota, isTrue);
      expect(submitted.length, 1);
      expect(result.message, contains('离线额度已满'));
    });

    test('未登录不提交，汇总写明未登录', () async {
      var calls = 0;
      final result = await _oneClick(
        loggedIn: false,
        submit: (_) async {
          calls++;
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123')]);
      expect(calls, 0);
      expect(result.message, contains('未登录 115 网盘'));
    });

    test('开关关不提交，汇总写明已关闭', () async {
      var calls = 0;
      final result = await _oneClick(
        enabled: false,
        submit: (_) async {
          calls++;
          return const Pan115SubmitResult(ok: true);
        },
      ).run([_entry(_h1, code: 'SSIS-123')]);
      expect(calls, 0);
      expect(result.message, contains('磁力索引已关闭'));
    });
  });

  group('索引库', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('入库去重：同一番号只留一条；按词匹配番号/标题', () async {
      final store = MagnetIndexStore.shared;
      final added = await store.addEntries([
        _entry(_h1, code: 'SSIS-123', title: 'SSIS-123 720p'),
        _entry(_h2, code: 'SSIS-123', title: 'SSIS-123 1080p'),
        _entry(_h3, code: '', title: '无番号合集'),
      ]);
      expect(added, 2);
      final all = await store.load();
      expect(all.length, 2);
      expect(await store.matching('SSIS-123'), hasLength(1));
      expect(await store.matching('无番号'), hasLength(1));
      expect(await store.matching('不存在的词'), isEmpty);
    });

    test('后台收集器：开关关不收，开着收进库、异常不抛', () async {
      await MagnetIndexBackgroundCollector.collect(
        texts: [_magnet(_h1, dn: 'SSIS-123')],
        source: '全局搜索',
        isEnabled: () async => false,
      );
      expect(await MagnetIndexStore.shared.load(), isEmpty);
      await MagnetIndexBackgroundCollector.collect(
        texts: [_magnet(_h1, dn: 'SSIS-123')],
        source: '全局搜索',
        isEnabled: () async => true,
      );
      final entries = await MagnetIndexStore.shared.load();
      expect(entries.length, 1);
      expect(entries.first.code, 'SSIS-123');
    });
  });

  group('索引页组件', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        SubmittedOfflineLinks.prefsKey: ['bt:${_h3.toLowerCase()}'],
        MagnetIndexStore.prefsKey: jsonEncode([
          _entry(_h1, code: 'SSIS-123', title: 'SSIS-123 1080p').toJson(),
          _entry(_h2, code: 'ABW-456', title: 'ABW-456').toJson(),
          _entry(_h3, code: 'HMNF-789', title: 'HMNF-789').toJson(),
        ]),
        CloudDriveSettings.magnetIndexEnabledKey: true,
      });
    });

    testWidgets('额度行写明本地计数口径，一键离线跳过已离线、提交其余', (tester) async {
      final submitted = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MagnetIndexPage(
            loadTasks: () async => const [],
            loadTasksTotal: () async => null,
            isLoggedIn: () async => true,
            submitMagnet: (url) async {
              submitted.add(url);
              return const Pan115SubmitResult(ok: true);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 115 总数取不到 → 本地指纹计数 1 条，口径明示。
      expect(find.textContaining('1/1500'), findsOneWidget);
      expect(find.textContaining('本地已提交计数'), findsOneWidget);
      expect(find.textContaining('SSIS-123'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('magnet-index-entry-2')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('magnet-index-oneclick')));
      await tester.pumpAndSettle();
      expect(submitted.length, 2);
      expect(
        submitted.any((u) => u.toLowerCase().contains(_h3.toLowerCase())),
        isFalse,
      );
      expect(find.textContaining('已提交 2 条'), findsWidgets);
      expect(find.textContaining('已在离线中/已离线过 1 条'), findsWidgets);
    });
  });
}
