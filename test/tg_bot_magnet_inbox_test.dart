import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/magnet_import_dialog.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/tg_bot_magnet.dart';

const _h1 = '0123456789ABCDEF0123456789ABCDEF01234567';
const _h2 = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _m1 = 'magnet:?xt=urn:btih:$_h1&dn=SSIS-001';
const _m2 = 'magnet:?xt=urn:btih:$_h2&dn=IPX-002';

String _body(List<Map<String, Object>> msgs) => jsonEncode({
  'ok': true,
  'result': [
    for (final m in msgs) {'update_id': m['id'], 'message': m},
  ],
});

void main() {
  setUp(() {
    TgBotMagnetInbox.instance.resetForTest();
    TgBotMagnetPoller.resetForTest();
  });

  tearDown(() {
    TgBotMagnetInbox.instance.resetForTest();
    TgBotMagnetPoller.resetForTest();
  });

  group('fetchTgBotMagnetLinks 只拉取不提交', () {
    test('多条消息提磁力、按顺序去重', () async {
      final links = await fetchTgBotMagnetLinks(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async => _body([
          {'id': 1, 'text': '看这个 $_m1'},
          {'id': 2, 'text': '还有 $_m2 和 $_m1'},
          {'id': 3, 'text': '没有链接的文本'},
        ]),
      );
      expect(links, [_m1, _m2]);
    });

    test('响应坏了回空不抛', () async {
      final links = await fetchTgBotMagnetLinks(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            '{"ok":false}',
      );
      expect(links, isEmpty);
    });

    test('拉取抛错直接往上抛（调用方报）', () async {
      expect(
        fetchTgBotMagnetLinks(
          fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
              throw Exception('断网'),
        ),
        throwsException,
      );
    });

    test('timeoutSeconds 透传：弹层手动拉取传 0（短轮询）', () async {
      var seenTimeout = -1;
      final links = await fetchTgBotMagnetLinks(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          seenTimeout = timeoutSeconds ?? -1;
          return _body([]);
        },
        timeoutSeconds: 0,
      );
      expect(seenTimeout, 0);
      expect(links, isEmpty);
    });
  });

  group('mergeNewMagnetLinks', () {
    test('空输入框全填', () {
      final merged = mergeNewMagnetLinks('', [_m1, _m2]);
      expect(merged.added, 2);
      expect(merged.text, '$_m1\n$_m2');
    });

    test('已在输入框里的不重复填', () {
      final merged = mergeNewMagnetLinks(_m1, [_m1, _m2]);
      expect(merged.added, 1);
      expect(merged.text, '$_m1\n$_m2');
    });

    test('全重复时文本不动、added 为 0', () {
      final merged = mergeNewMagnetLinks('$_m1\n$_m2', [_m2, _m1]);
      expect(merged.added, 0);
      expect(merged.text, '$_m1\n$_m2');
    });
  });

  group('TgBotMagnetInbox 后台收件箱', () {
    test('refresh 拉一次进缓存，重复拉不重复进', () async {
      final inbox = TgBotMagnetInbox.instance;
      final body = _body([
        {'id': 1, 'text': _m1},
        {'id': 2, 'text': _m2},
      ]);
      final added = await inbox.refresh(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async => body,
      );
      expect(added, 2);
      expect(inbox.links, [_m1, _m2]);
      expect(inbox.lastFetchedAt, isNotNull);
      final addedAgain = await inbox.refresh(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async => body,
      );
      expect(addedAgain, 0);
      expect(inbox.links, [_m1, _m2]);
    });

    test('无 key 时 refresh 静默回 0', () async {
      SharedPreferences.setMockInitialValues({});
      final inbox = TgBotMagnetInbox.instance;
      expect(await inbox.refresh(), 0);
      expect(inbox.links, isEmpty);
    });

    test('startBackgroundRefresh 无 key 时不起定时器、不拉取', () async {
      SharedPreferences.setMockInitialValues({});
      final inbox = TgBotMagnetInbox.instance;
      await inbox.startBackgroundRefresh();
      expect(inbox.links, isEmpty);
    });

    test('startBackgroundRefresh 启动拉一次、再调不重复起', () async {
      final inbox = TgBotMagnetInbox.instance;
      final fetch =
          ({int? offset, int? timeoutSeconds}) async => _body([
            {'id': 1, 'text': _m1},
          ]);
      await inbox.startBackgroundRefresh(fetchUpdates: fetch);
      expect(inbox.links, [_m1]);
      // 再调一次不重复起定时器（缓存仍 1 条，不重复拉）。
      await inbox.startBackgroundRefresh(fetchUpdates: fetch);
      expect(inbox.links, [_m1]);
    });

    test('409 后收件箱停拉：第二次 refresh 不再打网络', () async {
      final inbox = TgBotMagnetInbox.instance;
      var calls = 0;
      Future<String> fail({int? offset, int? timeoutSeconds}) async {
        calls++;
        throw const TgBotConflictException();
      }
      expect(await inbox.refresh(fetchUpdates: fail), 0);
      expect(inbox.hasConflict, isTrue);
      expect(inbox.lastError, contains('已在别处轮询'));
      expect(await inbox.refresh(fetchUpdates: fail), 0);
      expect(calls, 1);
    });

    test('卡片轮询在跑时收件箱跳过拉取（进程内单实例）', () async {
      final inbox = TgBotMagnetInbox.instance;
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async => _body([]),
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
        pollInterval: const Duration(seconds: 30),
      );
      await poller.start();
      try {
        var calls = 0;
        expect(
          await inbox.refresh(
            fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
              calls++;
              return _body([]);
            },
          ),
          0,
        );
        expect(calls, 0);
      } finally {
        poller.stop();
      }
    });
  });

  group('磁力入库弹层 TG 自动填充', () {
    Future<Future<String?>> openDialog(
      WidgetTester tester, {
      Future<List<String>> Function()? fetch,
      List<String>? initial,
    }) async {
      late Future<String?> dialogResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                dialogResult = showMagnetImportDialog(
                  context: context,
                  fetchTgBotMagnets: fetch,
                  initialBotMagnets: initial,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('nvku-magnet-import-input')),
        findsOneWidget,
      );
      return dialogResult;
    }

    String inputText(WidgetTester tester) =>
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('nvku-magnet-import-input')),
            )
            .controller!
            .text;

    testWidgets('打开即预填收件箱磁力，点拉取再填新条、重复不填', (tester) async {
      var calls = 0;
      final pending = await openDialog(
        tester,
        initial: [_m1],
        fetch: () async {
          calls++;
          return calls == 1 ? [_m1, _m2] : [_m1, _m2];
        },
      );
      // 打开即预填 1 条。
      expect(inputText(tester), _m1);
      expect(find.textContaining('已从 TG 机器人拉取 1 条'), findsOneWidget);

      // 点拉取：新填 1 条。
      await tester.tap(find.byKey(const ValueKey('nvku-magnet-import-pull')));
      await tester.pumpAndSettle();
      expect(inputText(tester), '$_m1\n$_m2');
      expect(find.textContaining('已填入 1 条新磁力'), findsOneWidget);

      // 再点拉取：全重复，明示不填。
      await tester.tap(find.byKey(const ValueKey('nvku-magnet-import-pull')));
      await tester.pumpAndSettle();
      expect(inputText(tester), '$_m1\n$_m2');
      expect(find.textContaining('都已在输入框里'), findsOneWidget);

      // 点入库回填入框文本。
      await tester.tap(find.text('入库'));
      await tester.pumpAndSettle();
      expect(await pending, '$_m1\n$_m2');
    });

    testWidgets('机器人里没有新磁力时明示', (tester) async {
      await openDialog(
        tester,
        initial: const [],
        fetch: () async => const [],
      );
      expect(inputText(tester), isEmpty);
      await tester.tap(find.byKey(const ValueKey('nvku-magnet-import-pull')));
      await tester.pumpAndSettle();
      expect(find.textContaining('机器人里没有新磁力'), findsOneWidget);
    });

    testWidgets('没保存 key 时提示去设置里保存（登入页云服务）', (tester) async {
      await openDialog(
        tester,
        initial: const [],
        fetch: () async => throw StateError('no-token'),
      );
      await tester.tap(find.byKey(const ValueKey('nvku-magnet-import-pull')));
      await tester.pumpAndSettle();
      expect(find.textContaining('先去设置'), findsOneWidget);
    });

    testWidgets('拉取失败时报原因、不清空已填文本', (tester) async {
      await openDialog(
        tester,
        initial: [_m1],
        fetch: () async => throw Exception('断网'),
      );
      await tester.tap(find.byKey(const ValueKey('nvku-magnet-import-pull')));
      await tester.pumpAndSettle();
      expect(find.textContaining('拉取失败'), findsOneWidget);
      expect(inputText(tester), _m1);
    });
  });
}
