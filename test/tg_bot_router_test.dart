// TG 机器人消息路由：磁力进演员库、海阔口令进规则区、
// 两路互不挡、重复不重导、空消息无路由、轮询器接线。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_magnet_import.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/tg_bot_magnet.dart';
import 'package:fqapp/cloud_drive/tg_bot_router.dart';
import 'package:fqapp/hiker/haikuo_clipboard.dart';
import 'package:fqapp/hiker/haikuo_store.dart';

const _magnet1 =
    'magnet:?xt=urn:btih:0123456789ABCDEF0123456789ABCDEF01234567'
    '&dn=SSIS-001';
const _magnet2 =
    'magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    '&dn=IPX-002';

Map<String, dynamic> _rule({String title = '测试规则'}) => {
  'title': title,
  'author': '作者',
  'type': 'video',
  'url': 'hiker://empty##https://example.com/list',
  'col_type': 'movie_3',
  'find_rule': 'js:\nsetResult([]);',
  'searchFind': '',
};

String _shareCode(String title) {
  final payload = base64Encode(utf8.encode(jsonEncode(_rule(title: title))));
  return '海阔视界规则分享，当前分享的是：小程序￥home_rule￥$payload￥';
}

TgBotMessageRouter _router({
  TgBotMagnetImporter? importMagnet,
  TgBotHaikuoImporter? importHaikuo,
  TgBotHaikuoSeenStore? seenStore,
}) => TgBotMessageRouter(
  importMagnetToLibrary:
      importMagnet ??
      MagnetImportStore(
        localLookup: (_) async => null,
        onlineLookup: (_) async => null,
      ).importText,
  importHaikuo: importHaikuo ?? (_) async => throw StateError('测试未注入海阔导入'),
  seenStore: seenStore ?? InMemoryTgBotHaikuoSeenStore(),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('磁力路', () {
    test('纯磁力进演员库：added 1；再跑一次 duplicate 1', () async {
      final router = _router();
      final first = await router.routeText('看这个 $_magnet1');
      expect(first.hasRouted, isTrue);
      expect(first.magnetsFound, 1);
      expect(first.magnetsAdded, 1);
      expect(first.magnetsDuplicate, 0);
      expect(first.haikuoFound, 0);
      expect(first.summaryText, contains('已导入演员库 1 条'));

      final again = await router.routeText('再发一次 $_magnet1');
      expect(again.magnetsAdded, 0);
      expect(again.magnetsDuplicate, 1);
      expect(again.summaryText, contains('磁力已在演员库 1 条'));
    });

    test('磁力导入一条抛错不挡其余条，失败记明原因', () async {
      final router = _router(
        importMagnet: (text) async {
          if (text.contains('0123456789ABCDEF')) {
            throw Exception('补全服务不可用');
          }
          return (added: 1, enriched: 0, duplicate: 0, invalid: 0);
        },
      );
      final result = await router.routeText('$_magnet1\n$_magnet2');
      expect(result.magnetsAdded, 1);
      expect(result.magnetFailures, hasLength(1));
      expect(result.magnetFailures.single.reason, contains('补全服务不可用'));
      expect(result.summaryText, contains('磁力导入失败 1 条'));
    });
  });

  group('海阔路', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('tg_router_haikuo_');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    TgBotMessageRouter realHaikuoRouter() => TgBotMessageRouter(
      importMagnetToLibrary: MagnetImportStore(
        localLookup: (_) async => null,
        onlineLookup: (_) async => null,
      ).importText,
      importHaikuo: (candidates) => importHaikuoCandidates(
        HaikuoStore(rootOverride: tempDir),
        candidates,
        origin: 'TG机器人',
      ),
      seenStore: InMemoryTgBotHaikuoSeenStore(),
    );

    test('纯海阔口令进规则区：成功名+重复跳过', () async {
      final router = realHaikuoRouter();
      final code = _shareCode('甲规则');
      final first = await router.routeText('分享一个 $code');
      expect(first.hasRouted, isTrue);
      expect(first.haikuoFound, 1);
      expect(first.haikuoImportedNames, ['甲规则']);
      expect(first.haikuoSkipped, 0);
      expect(first.summaryText, contains('已导入海阔规则 1 个'));
      expect(first.summaryText, contains('甲规则'));

      // 同一条口令再发：摘要已见过，跳过不重导。
      final again = await router.routeText('再发一次 $code');
      expect(again.haikuoImportedNames, isEmpty);
      expect(again.haikuoSkipped, 1);
      expect(again.summaryText, contains('海阔口令已导入过，跳过 1 条'));
    });

    test('混合消息两路都走', () async {
      final router = realHaikuoRouter();
      final result = await router.routeText('$_magnet1\n${_shareCode('乙规则')}');
      expect(result.magnetsAdded, 1);
      expect(result.haikuoImportedNames, ['乙规则']);
      expect(result.summaryText, contains('已导入演员库 1 条'));
      expect(result.summaryText, contains('已导入海阔规则 1 个'));
    });

    test('海阔导入失败不挡磁力，失败逐条带原因', () async {
      final router = TgBotMessageRouter(
        importMagnetToLibrary: MagnetImportStore(
          localLookup: (_) async => null,
          onlineLookup: (_) async => null,
        ).importText,
        importHaikuo: (_) async => throw Exception('云口令取回失败'),
        seenStore: InMemoryTgBotHaikuoSeenStore(),
      );
      final result = await router.routeText('$_magnet1\n${_shareCode('丙规则')}');
      expect(result.magnetsAdded, 1);
      expect(result.haikuoImportedNames, isEmpty);
      expect(result.haikuoFailures, hasLength(1));
      expect(result.haikuoFailures.single.reason, contains('云口令取回失败'));
      expect(result.summaryText, contains('海阔导入失败 1 条'));
    });

    test('海阔单条失败进结果（label + 原因）', () async {
      final router = _router(
        importHaikuo: (_) async => HaikuoBatchImportReport(
          items: const [
            HaikuoBatchItemOutcome(label: '丁规则', failure: '规则格式不对'),
          ],
          importedPrograms: const [],
        ),
      );
      final result = await router.routeText(_shareCode('丁规则'));
      expect(result.haikuoFailures, hasLength(1));
      expect(result.haikuoFailures.single.item, '丁规则');
      expect(result.haikuoFailures.single.reason, '规则格式不对');
      expect(result.summaryText, contains('丁规则（规则格式不对）'));
    });
  });

  group('无内容与汇总', () {
    test('空消息/普通文本无路由，summary 为空', () async {
      final router = _router();
      for (final text in const ['', '  \n ', '今晚吃什么？火锅还是烧烤']) {
        final result = await router.routeText(text);
        expect(result.hasRouted, isFalse);
        expect(result.summaryText, isEmpty);
      }
    });

    test('summaryText 文案：成功合一行，重复/跳过各一行', () {
      const result = TgBotRouteResult(
        magnetsFound: 2,
        magnetsAdded: 1,
        magnetsDuplicate: 1,
        magnetsEnriched: 1,
        haikuoFound: 2,
        haikuoImportedNames: ['甲规则'],
        haikuoSkipped: 1,
      );
      expect(result.hasRouted, isTrue);
      expect(
        result.summaryText,
        '已导入演员库 1 条、已导入海阔规则 1 个\n'
        '海阔规则：甲规则\n'
        '其中 1 条已补全信息\n'
        '磁力已在演员库 1 条\n'
        '海阔口令已导入过，跳过 1 条',
      );
    });
  });

  group('轮询器接线', () {
    String updatesBody(List<Map<String, dynamic>> results) =>
        jsonEncode({'ok': true, 'result': results});

    Map<String, dynamic> msg(int id, String text) => {
      'update_id': id,
      'message': {
        'text': text,
        'chat': {'id': 111},
      },
    };

    test('pollOnce 每条 update 调一次 onUpdateText（磁力提交之后）', () async {
      final routed = <String>[];
      final submitted = <String>[];
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            updatesBody([msg(1, '看这个 $_magnet1')]),
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
        listTasks: () async => const [],
        onEvent: (_) {},
        onUpdateText: (text) async {
          routed.add(text);
        },
      );
      final jobs = await poller.pollOnce();
      expect(jobs, hasLength(1));
      expect(submitted.single, contains('0123456789ABCDEF'));
      expect(routed, ['看这个 $_magnet1']);
    });

    test('onUpdateText 抛错不挡轮询、不挡磁力提交', () async {
      final submitted = <String>[];
      final poller = TgBotMagnetPoller(
        fetchUpdates: ({int? offset, int? timeoutSeconds}) async =>
            updatesBody([msg(1, '看这个 $_magnet1')]),
        submit: (url) async {
          submitted.add(url);
          return const Pan115SubmitResult(ok: true);
        },
        listTasks: () async => const [],
        onEvent: (_) {},
        onUpdateText: (_) async => throw Exception('路由炸了'),
      );
      final jobs = await poller.pollOnce();
      expect(jobs, hasLength(1));
      expect(submitted.single, contains('0123456789ABCDEF'));
      expect(poller.lastError, isNull);
    });
  });
}
