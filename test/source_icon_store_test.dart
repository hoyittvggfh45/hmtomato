import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/source_icon_store.dart';

/// 1.2.0 清单第 9 项：源图标自定义导入新增 URL 导入（相册选图同款
/// 落盘登记，只存本地路径，之后渲染不联网）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SourceIconStore.instance.resetForTest();
    tmp = await Directory.systemTemp.createTemp('source_icon_test_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  group('importFromUrl', () {
    test('图片下载到本地并登记，customIconFor 读回本地路径', () async {
      final client = MockClient((request) async {
        expect(request.url.toString(), 'https://cdn/icon.png');
        return http.Response.bytes(
          [0x89, 0x50, 0x4E, 0x47],
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      final store = SourceIconStore.instance;
      final saved = await store.importFromUrl(
        'host:a.com',
        'https://cdn/icon.png',
        client: client,
        dir: tmp,
      );
      expect(saved, isNotNull);
      expect(saved!.startsWith(tmp.path), isTrue);
      expect(File(saved).existsSync(), isTrue);
      expect(store.customIconFor('host:a.com'), saved);
    });

    test('非 http 地址、非 200、空体、非图片都拒绝', () async {
      final store = SourceIconStore.instance;
      expect(
        await store.importFromUrl('host:a.com', 'ftp://cdn/icon.png', dir: tmp),
        isNull,
      );
      expect(
        await store.importFromUrl('host:a.com', 'not-a-url', dir: tmp),
        isNull,
      );
      final badStatus = MockClient((_) async => http.Response('x', 404));
      expect(
        await store.importFromUrl(
          'host:a.com',
          'https://cdn/icon.png',
          client: badStatus,
          dir: tmp,
        ),
        isNull,
      );
      final notImage = MockClient(
        (_) async =>
            http.Response('hello', 200, headers: {'content-type': 'text/html'}),
      );
      expect(
        await store.importFromUrl(
          'host:a.com',
          'https://cdn/page',
          client: notImage,
          dir: tmp,
        ),
        isNull,
      );
      expect(store.customIconFor('host:a.com'), isNull);
    });

    test('无后缀但 Content-Type 是图片时也收', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'image/jpeg'},
        ),
      );
      final saved = await SourceIconStore.instance.importFromUrl(
        'host:a.com',
        'https://cdn/icon',
        client: client,
        dir: tmp,
      );
      expect(saved, isNotNull);
      expect(saved, endsWith('.png'));
    });
  });

  group('importFromFile / clear', () {
    test('复制进本地目录登记；清掉回落空', () async {
      final source = File('${tmp.path}/orig.png')..writeAsBytesSync([9, 9, 9]);
      final destDir = Directory('${tmp.path}/dest')..createSync();
      final store = SourceIconStore.instance;
      final saved = await store.importFromFile(
        'host:a.com',
        source.path,
        dir: destDir,
      );
      expect(saved, isNotNull);
      expect(saved, '${destDir.path}/host_a.com.png');
      expect(store.customIconFor('host:a.com'), saved);
      await store.clearCustomIcon('host:a.com');
      expect(store.customIconFor('host:a.com'), isNull);
    });

    test('源文件不存在、非图片后缀都拒绝', () async {
      final store = SourceIconStore.instance;
      expect(
        await store.importFromFile(
          'host:a.com',
          '${tmp.path}/nope.png',
          dir: tmp,
        ),
        isNull,
      );
      final txt = File('${tmp.path}/a.txt')..writeAsStringSync('x');
      expect(
        await store.importFromFile('host:a.com', txt.path, dir: tmp),
        isNull,
      );
    });

    test('登记的文件被删后 customIconFor 回 null（不画死链）', () async {
      final store = SourceIconStore.instance;
      await store.setCustomIcon('host:a.com', '${tmp.path}/gone.png');
      expect(store.customIconFor('host:a.com'), isNull);
    });
  });
}
