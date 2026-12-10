// TG 机器人收磁力 → 115 自动离线：key 存取（本地、无默认值）、
// getUpdates 解析、轮询提交去重、完成判定。
//
// 2026-12-10 网盘页清理（1281）：机器人卡片从 115 离线任务页
// 移进登入页（CloudDriveScreen）；widget 测试改泵卡片本体
// [TgBotMagnetCard]，断言同一套交互（填 key 保存、开轮询收磁力、
// 完成通知、可播），离线任务页不再挂它。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/tg_bot_magnet.dart';
import 'package:fqapp/cloud_drive/tg_bot_magnet_card.dart';

const _token =
    '123456789:AAEabcdefghijklmnopqrstuvwxyz0123456789';
const _h1 = '0123456789ABCDEF0123456789ABCDEF01234567';
const _h2 = 'FEDCBA9876543210FEDCBA9876543210FEDCBA98';

String _updatesBody(List<Map<String, dynamic>> results) =>
    jsonEncode({'ok': true, 'result': results});

Map<String, dynamic> _msg(int id, String text) => {
  'update_id': id,
  'message': {
    'text': text,
    'chat': {'id': 111},
  },
};

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TgBotMagnetPoller.resetForTest();
  });

  group('key 存取', () {
    test('没保存时是 null（无默认值、无内置 key）', () async {
      final prefs = await SharedPreferences.getInstance();
      final store = TgBotTokenStore(CloudCredentialStore(prefs));
      expect(store.loadToken(), isNull);
      expect(store.hasToken, isFalse);
    });

    test('保存/读取/清除一轮，非法形状拒绝保存', () async {
      final prefs = await SharedPreferences.getInstance();
      final store = TgBotTokenStore(CloudCredentialStore(prefs));
      expect(await store.saveToken('not-a-token'), isFalse);
      expect(await store.saveToken('123:short'), isFalse);
      expect(await store.saveToken(_token), isTrue);
      expect(store.loadToken(), _token);
      expect(store.hasToken, isTrue);
      expect(await store.clearToken(), isTrue);
      expect(store.loadToken(), isNull);
    });

    test('形状校验：数字 id + 冒号 + 30 位以上字符', () {
      expect(tgBotTokenLooksValid(_token), isTrue);
      expect(tgBotTokenLooksValid('  $_token  '), isTrue);
      expect(tgBotTokenLooksValid(''), isFalse);
      expect(tgBotTokenLooksValid('abc:AAEabcdefghijklmnopqrstuvwxyz0123'),
          isFalse);
      expect(tgBotTokenLooksValid('123456:short'), isFalse);
    });

    test('上屏只露末 4 位', () {
      expect(tgBotTokenTail(_token), '****6789');
      expect(tgBotTokenTail(''), '****');
    });

    test('getUpdates 地址：key 只在 path，不进日志字段', () {
      final url = tgBotGetUpdatesUrl(_token, offset: 7, timeoutSeconds: 25);
      expect(url.toString(), contains('/bot$_token/getUpdates'));
      expect(url.queryParameters['offset'], '7');
      expect(url.queryParameters['timeout'], '25');
    });
  });

  group('getUpdates 解析', () {
    test('message / channel_post / caption 都认，无文本跳过', () {
      final updates = tgBotUpdatesOf(
        _updatesBody([
          _msg(1, 'magnet:?xt=urn:btih:$_h1'),
          {
            'update_id': 2,
            'channel_post': {
              'caption': 'magnet:?xt=urn:btih:$_h2',
              'chat': {'id': 222},
            },
          },
          {'update_id': 3, 'message': {'photo': [], 'chat': {'id': 1}}},
          {'update_id': 4},
        ]),
      );
      expect(updates.map((u) => u.updateId), [1, 2]);
      expect(updates[1].chatId, 222);
    });

    test('ok 非真 / 体裁坏了回空不抛', () {
      expect(tgBotUpdatesOf('{"ok":false,"result":[]}'), isEmpty);
      expect(tgBotUpdatesOf('not json'), isEmpty);
      expect(tgBotUpdatesOf('{"ok":true,"result":{}}'), isEmpty);
    });
  });

  group('轮询提交', () {
    Future<TgBotMagnetPoller> makePoller({
      required List<Map<String, dynamic>> updates,
      required List<String> submitted,
      List<Pan115OfflineTask> tasks = const [],
      Future<bool> Function(String fingerprint)? wasSubmitted,
      void Function(TgMagnetJob job)? onEvent,
    }) async {
      var calls = 0;
      return TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          calls++;
          if (calls > 1) return _updatesBody([]);
          return _updatesBody(updates);
        },
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
        listTasks: () async => tasks,
        wasSubmitted: wasSubmitted,
        onEvent: onEvent ?? (_) {},
      );
    }

    test('一轮提磁力提交、offset 前进、重复消息不重交', () async {
      final submitted = <String>[];
      final poller = await makePoller(
        updates: [
          _msg(10, 'magnet:?xt=urn:btih:$_h1 和 magnet:?xt=urn:btih:$_h2'),
          _msg(11, 'magnet:?xt=urn:btih:$_h1'), // 同哈希重复
          _msg(12, '没有链接的文本'),
        ],
        submitted: submitted,
      );
      final created = await poller.pollOnce();
      expect(created.length, 2);
      expect(submitted.length, 2);
      expect(created.every((j) => j.status == TgMagnetJobStatus.submitted),
          isTrue);
      // 第二轮空更新：不再提交。
      final created2 = await poller.pollOnce();
      expect(created2, isEmpty);
      expect(submitted.length, 2);
    });

    test('本地指纹表已交过：不重交、记 alreadySubmitted', () async {
      final submitted = <String>[];
      final poller = await makePoller(
        updates: [_msg(1, 'magnet:?xt=urn:btih:$_h1')],
        submitted: submitted,
        wasSubmitted: (_) async => true,
      );
      final created = await poller.pollOnce();
      expect(submitted, isEmpty);
      expect(created.single.status, TgMagnetJobStatus.alreadySubmitted);
    });

    test('提交抛错：记 failed，不挡下一条', () async {
      var n = 0;
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            _updatesBody([
              _msg(1, 'magnet:?xt=urn:btih:$_h1 magnet:?xt=urn:btih:$_h2'),
            ]),
        submit: (url) async {
          n++;
          if (n == 1) throw Exception('boom');
          return const Pan115SubmitResult(ok: true);
        },
        listTasks: () async => const [],
        onEvent: (_) {},
      );
      final created = await poller.pollOnce();
      expect(created.map((j) => j.status), [
        TgMagnetJobStatus.failed,
        TgMagnetJobStatus.submitted,
      ]);
      expect(created.first.message, contains('提交失败'));
    });

    test('拉取失败抛错、lastError 不记旧错；成功后清掉', () async {
      var fail = true;
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          if (fail) throw Exception('net down');
          return _updatesBody([]);
        },
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
      );
      await expectLater(poller.pollOnce(), throwsException);
      // _tick 把错记进 lastError：走 start 的路径验证一次。
      await poller.start();
      expect(poller.lastError, isNotNull);
      fail = false;
      poller.stop();
      await poller.pollOnce();
      expect(poller.lastError, isNull);
      expect(poller.lastPollAt, isNotNull);
    });
  });

  group('完成判定', () {
    test('任务按 infohash 完成：completed 带任务名、推事件', () async {
      final events = <TgMagnetJob>[];
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            _updatesBody([_msg(1, 'magnet:?xt=urn:btih:$_h1')]),
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => [
          Pan115OfflineTask(
            infoHash: _h1.toLowerCase(),
            name: 'ABC-123.mp4',
            percent: 1,
            done: true,
          ),
        ],
        onEvent: events.add,
      );
      await poller.pollOnce();
      final job = poller.jobs.single;
      expect(job.status, TgMagnetJobStatus.completed);
      expect(job.taskName, 'ABC-123.mp4');
      expect(events.last.status, TgMagnetJobStatus.completed);
    });

    test('任务失败：failed；没出现且未超时：保持 submitted', () async {
      var tasks = <Pan115OfflineTask>[
        const Pan115OfflineTask(
          infoHash: 'deadbeef',
          name: 'x.mp4',
          percent: 0.5,
          done: false,
        ),
      ];
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            _updatesBody([_msg(1, 'magnet:?xt=urn:btih:$_h1')]),
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => tasks,
        onEvent: (_) {},
      );
      await poller.pollOnce();
      // 匹配不上 deadbeef 任务：保持 submitted。
      expect(poller.jobs.single.status, TgMagnetJobStatus.submitted);
      // 同 hash 任务变失败态：再查一次变 failed。
      tasks = [
        Pan115OfflineTask(
          infoHash: _h1.toLowerCase(),
          name: 'ABC-123.mp4',
          percent: 0,
          done: false,
          failed: true,
        ),
      ];
      await poller.checkCompletions();
      expect(poller.jobs.single.status, TgMagnetJobStatus.failed);
    });

    test('超 maxWait 未完成：timedOut', () async {
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            _updatesBody([_msg(1, 'magnet:?xt=urn:btih:$_h1')]),
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        maxWait: Duration.zero,
        onEvent: (_) {},
      );
      await poller.pollOnce();
      expect(poller.jobs.single.status, TgMagnetJobStatus.timedOut);
    });
  });

  group('409 冲突与 webhook（2026-12-10 磁力入库 409 报障）', () {
    test('productionFetch 遇 409 抛冲突异常，不再是含糊的轮询失败', () async {
      final fetch = TgBotMagnetPoller.productionFetch(
        MockClient(
          (_) async => http.Response(
            '{"ok":false,"description":"Conflict: terminated by other getUpdates request"}',
            409,
          ),
        ),
        _token,
      );
      await expectLater(fetch(), throwsA(isA<TgBotConflictException>()));
      // 冲突文案讲清是别处在轮询或挂了 webhook、本机已停。
      try {
        await fetch();
        fail('应抛冲突异常');
      } on TgBotConflictException catch (e) {
        expect(e.message, contains('已在别处轮询'));
        expect(e.message, contains('已停止轮询'));
      }
    });

    test('productionFetch 401 仍是 key 无效、500 仍是普通轮询失败', () async {
      final badKey = TgBotMagnetPoller.productionFetch(
        MockClient((_) async => http.Response('{"ok":false}', 401)),
        _token,
      );
      await expectLater(badKey(), throwsA(isA<Exception>()));
      try {
        await badKey();
        fail('应抛错');
      } catch (e) {
        expect(e.toString(), contains('key 无效'));
      }
      final serverError = TgBotMagnetPoller.productionFetch(
        MockClient((_) async => http.Response('oops', 500)),
        _token,
      );
      await expectLater(serverError(), throwsA(isA<Exception>()));
    });

    test('fetchWebhookUrl：挂了回地址、没挂回空串、查失败回空串', () async {
      final withHook = await TgBotMagnetPoller.getWebhookUrl(
        MockClient(
          (_) async => http.Response(
            '{"ok":true,"result":{"url":"https://example.com/hook"}}',
            200,
          ),
        ),
        _token,
      );
      expect(withHook, 'https://example.com/hook');
      final noHook = await TgBotMagnetPoller.getWebhookUrl(
        MockClient(
          (_) async => http.Response('{"ok":true,"result":{"url":""}}', 200),
        ),
        _token,
      );
      expect(noHook, '');
      final failed = await TgBotMagnetPoller.getWebhookUrl(
        MockClient((_) async => http.Response('nope', 500)),
        _token,
      );
      expect(failed, '');
    });

    test('409 停轮询不重试：首轮即停，定时器不再跑', () async {
      var calls = 0;
      var conflicts = 0;
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          calls++;
          throw const TgBotConflictException();
        },
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
        pollInterval: const Duration(milliseconds: 50),
      );
      poller.onConflict = (_) => conflicts++;
      await poller.start();
      expect(poller.running, isFalse);
      expect(poller.hasConflict, isTrue);
      expect(calls, 1);
      expect(conflicts, 1);
      expect(poller.lastError, contains('已在别处轮询'));
      // 定时器已停：再等两轮间隔也不会再拉。
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(calls, 1);
      poller.stop();
    });

    test('webhook 已挂：start 不起轮询、不拉取，报冲突', () async {
      var calls = 0;
      final reasons = <String>[];
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          calls++;
          return _updatesBody([]);
        },
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
        fetchWebhookUrl: () async => 'https://example.com/hook',
      );
      poller.onConflict = reasons.add;
      await poller.start();
      expect(poller.running, isFalse);
      expect(calls, 0);
      expect(reasons.single, contains('webhook'));
      expect(poller.lastError, contains('webhook'));
    });

    test('webhook 没挂：start 正常起轮询', () async {
      var calls = 0;
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
          calls++;
          return _updatesBody([]);
        },
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
        fetchWebhookUrl: () async => '',
      );
      await poller.start();
      expect(poller.running, isTrue);
      expect(calls, 1);
      poller.stop();
      expect(poller.running, isFalse);
    });

    test('单实例守卫：轮询在跑时 anyRunning 为真，停后为假', () async {
      expect(TgBotMagnetPoller.anyRunning, isFalse);
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            _updatesBody([]),
        submit: (_) async => const Pan115SubmitResult(ok: true),
        listTasks: () async => const [],
        onEvent: (_) {},
      );
      await poller.start();
      expect(TgBotMagnetPoller.anyRunning, isTrue);
      poller.stop();
      expect(TgBotMagnetPoller.anyRunning, isFalse);
    });
  });

  testWidgets('登入页机器人卡片：填 key 保存、开轮询收磁力、完成通知、可播', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final store = TgBotTokenStore(CloudCredentialStore(prefs));
    final submitted = <String>[];
    final opened = <String>[];
    var fetchCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TgBotMagnetCard(
            loadTasks: () async => const [],
            searchFiles: (_) async => [
              const CloudDriveFile(
                id: 'f1',
                name: 'ABC-123.mp4',
                isFolder: false,
                kind: CloudFileKind.video,
              ),
            ],
            openFile: (_, file) async {
              opened.add(file.name);
            },
            submitMagnet: (url) async {
              submitted.add(url);
              return const Pan115SubmitResult(ok: true);
            },
            botTokenStore: store,
            buildBotPoller:
                ({
                  required fetchUpdates,
                  required submit,
                  required listTasks,
                  required onEvent,
                }) => TgBotMagnetPoller(
                  fetchUpdates: ({int? offset, int? timeoutSeconds}) async {
                    fetchCalls++;
                    if (fetchCalls > 1) return _updatesBody([]);
                    return _updatesBody([
                      _msg(1, 'magnet:?xt=urn:btih:$_h1'),
                    ]);
                  },
                  submit: submit,
                  listTasks: () async => [
                    Pan115OfflineTask(
                      infoHash: _h1.toLowerCase(),
                      name: 'ABC-123.mp4',
                      percent: 1,
                      done: true,
                    ),
                  ],
                  onEvent: onEvent,
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 未保存 key 就开轮询：被拦下并提示。
    await tester.tap(find.byKey(const ValueKey('tg-bot-poll-switch')));
    await tester.pumpAndSettle();
    expect(find.textContaining('先在上面保存'), findsOneWidget);

    // 填非法 key：拒绝保存。
    await tester.enterText(
      find.byKey(const ValueKey('tg-bot-token-input')),
      'bad-key',
    );
    await tester.tap(find.byKey(const ValueKey('tg-bot-token-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('key 格式不对'), findsOneWidget);
    expect(store.loadToken(), isNull);

    // 填真 key 保存：只露末 4 位。
    await tester.enterText(
      find.byKey(const ValueKey('tg-bot-token-input')),
      _token,
    );
    await tester.tap(find.byKey(const ValueKey('tg-bot-token-save')));
    await tester.pumpAndSettle();
    expect(store.loadToken(), _token);
    expect(find.textContaining('已保存'), findsWidgets);

    // 开轮询：收到磁力 → 提交 → 任务已完成 → 通知 + 播放入口。
    await tester.tap(find.byKey(const ValueKey('tg-bot-poll-switch')));
    await tester.pumpAndSettle();
    expect(submitted.single, contains(_h1));
    expect(find.textContaining('离线完成'), findsWidgets);
    expect(find.byKey(const ValueKey('tg-bot-job-0')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tg-bot-job-play-0')));
    await tester.pumpAndSettle();
    expect(opened, ['ABC-123.mp4']);
  });
}
