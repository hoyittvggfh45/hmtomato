import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/site_icon_pack.dart';
import 'package:fqapp/widgets/site_icon_badge.dart';

/// 1.2.0 清单第 8 项：徽章包下载到本地 + 内置新图标包手动切换。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SiteIconPackService.instance.resetForTest();
    tmp = await Directory.systemTemp.createTemp('site_icon_pack_test_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  group('SiteIconPack.fromManifestJson', () {
    test('清单解析：空图标表回 null，空值跳过', () {
      expect(
        SiteIconPack.fromManifestJson({'name': 'x', 'icons': {}}, id: 'd'),
        isNull,
      );
      expect(SiteIconPack.fromManifestJson({'icons': 'nope'}, id: 'd'), isNull);
      final pack = SiteIconPack.fromManifestJson({
        'name': '测试包',
        'icons': {
          'host:a.com': 'https://cdn/a.png',
          'host:b.com': '',
          'host:c.com': '  ',
        },
      }, id: 'downloaded');
      expect(pack, isNotNull);
      expect(pack!.name, '测试包');
      expect(pack.icons, {'host:a.com': 'https://cdn/a.png'});
    });
  });

  group('badgeV2GradientIndex', () {
    test('同一站点键每次同一档，不同站可分档', () {
      expect(
        badgeV2GradientIndex('host:a.com'),
        badgeV2GradientIndex('host:a.com'),
      );
      final indexes = {
        for (final key in ['host:a.com', 'host:b.com', 'id:x', 'id:y', 'id:z'])
          badgeV2GradientIndex(key),
      };
      expect(indexes.length, greaterThan(1));
      for (final index in indexes) {
        expect(index, inInclusiveRange(0, badgeV2Gradients.length - 1));
      }
    });
  });

  group('resolveSiteIconRef 优先级', () {
    test('自定义 > 下载包 > 新版徽章 > 默认回落', () {
      expect(
        resolveSiteIconRef(
          siteKey: 'host:a.com',
          customIconPath: '/tmp/a.png',
          downloadedIconPath: '/tmp/b.png',
          useBadgeV2: true,
        ).kind,
        SiteIconRefKind.file,
      );
      expect(
        resolveSiteIconRef(
          siteKey: 'host:a.com',
          downloadedIconPath: '/tmp/b.png',
          useBadgeV2: true,
        ).kind,
        SiteIconRefKind.file,
      );
      expect(
        resolveSiteIconRef(siteKey: 'host:a.com', useBadgeV2: true).kind,
        SiteIconRefKind.badgeV2,
      );
      expect(
        resolveSiteIconRef(siteKey: 'host:a.com', useBadgeV2: false).kind,
        SiteIconRefKind.fallback,
      );
    });
  });

  group('SiteIconPackService.downloadPack', () {
    // http.Response(String) 没带 charset 时按 latin1 编码 body，中文直接
    // 抛错；这里用字节体 + utf8 声明，模拟真实服务端的回包。
    http.Response jsonResponse(Object json) => http.Response.bytes(
      utf8.encode(jsonEncode(json)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    test('清单 + 图标全落本地，登记后切包可用', () async {
      final png = [0x89, 0x50, 0x4E, 0x47];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('icons.json')) {
          return jsonResponse({
            'name': '测试包',
            'icons': {
              'host:a.com': 'https://cdn/a.png',
              'host:b.com': 'https://cdn/b.png',
            },
          });
        }
        return http.Response.bytes(png, 200);
      });
      final service = SiteIconPackService.instance;
      final pack = await service.downloadPack(
        'https://cdn/icons.json',
        client: client,
        dir: tmp,
      );
      expect(pack, isNotNull);
      expect(pack!.name, '测试包');
      expect(pack.icons.length, 2);
      for (final path in pack.icons.values) {
        expect(File(path).existsSync(), isTrue);
        expect(File(path).readAsBytesSync(), png);
      }
      // 已下载包的本地路径能解析出来（渲染只读本地）。
      expect(service.downloadedIconPath('host:a.com'), isNotNull);
      await service.setActivePack('downloaded');
      expect(service.useDownloaded, isTrue);
    });

    test('非 http 地址、清单拉不到、清单无图标都回 null 且不改当前包', () async {
      final service = SiteIconPackService.instance;
      expect(
        await service.downloadPack('ftp://x/icons.json', dir: tmp),
        isNull,
      );
      final badStatus = MockClient((_) async => http.Response('x', 404));
      expect(
        await service.downloadPack(
          'https://cdn/icons.json',
          client: badStatus,
          dir: tmp,
        ),
        isNull,
      );
      final empty = MockClient((_) async => jsonResponse({'icons': {}}));
      expect(
        await service.downloadPack(
          'https://cdn/icons.json',
          client: empty,
          dir: tmp,
        ),
        isNull,
      );
      expect(service.activePackId.value, SiteIconPackService.builtinDefaultId);
      expect(service.downloadedPack, isNull);
    });

    test('单张图标失败只跳过它，整包仍登记', () async {
      final client = MockClient((request) async {
        if (request.url.path.endsWith('icons.json')) {
          return jsonResponse({
            'name': '测试包',
            'icons': {
              'host:a.com': 'https://cdn/a.png',
              'host:b.com': 'https://cdn/b.png',
            },
          });
        }
        if (request.url.path.endsWith('a.png')) {
          return http.Response.bytes([1, 2, 3], 200);
        }
        return http.Response('no', 404);
      });
      final pack = await SiteIconPackService.instance.downloadPack(
        'https://cdn/icons.json',
        client: client,
        dir: tmp,
      );
      expect(pack, isNotNull);
      expect(pack!.icons.keys, ['host:a.com']);
    });
  });

  group('SiteIconBadge widget', () {
    testWidgets('默认包画回落件，新版徽章包画本地渐变徽章', (tester) async {
      const fallback = Text('回落');
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SiteIconBadge(
              siteKey: 'host:a.com',
              name: '测试站',
              fallback: fallback,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('回落'), findsOneWidget);
      expect(find.byKey(const ValueKey('site-icon-badge-v2')), findsNothing);

      await SiteIconPackService.instance.setActivePack(
        SiteIconPackService.builtinBadgeV2Id,
      );
      await tester.pump();
      expect(find.text('回落'), findsNothing);
      expect(find.byKey(const ValueKey('site-icon-badge-v2')), findsOneWidget);
      expect(find.text('测'), findsOneWidget);
    });
  });
}
