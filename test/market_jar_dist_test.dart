import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fxp/fxp_package.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';
import 'package:fqapp/services/jar_bridge.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// jar 分发补齐专项（2026-12-06）：市场 jar 包点装全程证据——
/// 判定改真（看包内形态、jar 真绿、未知形态条目级给原因）、
/// jar 真包点装（落盘在位＋哈希对平＋登记成站＋卸载摘净）、
/// jarMd5 不符拒装、py 包回归不倒。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory support;

  MarketPluginEntry entryOf({
    required String pluginId,
    required List<int> bytes,
    String name = '测试包',
    String version = '1.0.0',
    String category = '影视',
  }) {
    return MarketPluginEntry.fromJson({
      'pluginId': pluginId,
      'name': name,
      'version': version,
      'url': 'packages/${pluginId.split('.').last}.exe',
      'format': 'fxp1',
      'sha256': sha256.convert(bytes).toString(),
      'size': bytes.length,
      'stations': 0,
      'category': category,
      'updatedAt': '2026-12-06',
    })!;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('jardist_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return support.path;
      if (call.method == 'getApplicationDocumentsDirectory') {
        return support.path;
      }
      if (call.method == 'getTemporaryDirectory') return support.path;
      return null;
    });
    SourceRegistry.instance.debugResetForTest();
  });

  tearDown(() async {
    PluginMarketStore.downloadBytesForTest = null;
    JarBridge.debugForceSupported = null;
    SourceRegistry.instance.debugResetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    if (await support.exists()) await support.delete(recursive: true);
  });

  group('判定改真（看包内形态）', () {
    List<MarketPluginEntry> fixtureEntries() {
      final text = File('test/fixtures/market_index.json').readAsStringSync();
      final decoded = jsonDecode(text) as Map<String, dynamic>;
      final entries = <MarketPluginEntry>[];
      for (final row in decoded['plugins'] as List) {
        if (row is! Map) continue;
        final entry =
            MarketPluginEntry.fromJson(Map<String, dynamic>.from(row));
        if (entry != null) entries.add(entry);
      }
      return entries;
    }

    test('fxpKindOfPluginId 取形态段', () {
      expect(fxpKindOfPluginId('com.fanren.plugin.jar.zakahgdjv'), 'jar');
      expect(fxpKindOfPluginId('com.fanren.plugin.py.ai2026'), 'py');
      expect(fxpKindOfPluginId('com.example.mediaProxy'), '');
      expect(fxpKindOfPluginId('com.fanren.plugin'), '');
    });

    test('索引里 51 条 jar 全部真绿（可装、原因空）', () {
      final jars =
          fixtureEntries().where((e) => e.fxpKind == 'jar').toList();
      expect(jars.length, 51);
      for (final entry in jars) {
        expect(entry.installable, isTrue, reason: entry.pluginId);
        expect(entry.unsupportedReason, isEmpty, reason: entry.pluginId);
      }
    });

    // 2026-12-09 app/env 分类删除后，60 条 app/env 不再可装：绿点从 168
    // 降到 109（py 57 + jar 51 + hiker 1；其余 59 条无格式条目全是
    // app/env，live 全红、module 在非空壳版不可装）。
    test('全索引绿点分布（109 绿：海阔包接桥转绿，py 57 绿、live 全红）', () {
      final entries = fixtureEntries();
      expect(entries.where((e) => e.installable).length, 109);
      final pys = entries.where((e) => e.fxpKind == 'py').toList();
      expect(pys.length, 57);
      expect(pys.every((e) => e.installable), isTrue);
      final lives = entries.where((e) => e.fxpKind == 'live').toList();
      expect(lives, isNotEmpty);
      for (final entry in lives) {
        expect(entry.installable, isFalse, reason: entry.pluginId);
        expect(entry.unsupportedReason, contains('直播源管理'));
      }
      for (final entry
          in entries.where((e) => e.fxpKind == 'module')) {
        expect(entry.installable, isFalse, reason: entry.pluginId);
        expect(entry.unsupportedReason, contains('模块包'));
      }
    });

    test('未知形态戴影视类目不再假绿：条目级就给中文原因', () {
      final entry = entryOf(
        pluginId: 'com.fanren.plugin.mystery.demo',
        bytes: const [1, 2, 3],
        category: '影视',
      );
      expect(entry.installable, isFalse);
      expect(entry.unsupportedReason, '这类插件本版没有对应的运行入口');
    });

    test('随包 JS 形态条目级给实话原因', () {
      final entry = entryOf(
        pluginId: 'com.fanren.plugin.idj.missav',
        bytes: const [1, 2, 3],
        category: 'idj',
      );
      expect(entry.installable, isFalse);
      expect(entry.unsupportedReason, contains('JS 载荷'));
    });
  });

  group('jar 真包点装', () {
    const samples = [
      'com_fanren_plugin_jar_zakahgdjv',
      'com_fanren_plugin_jar_zakakm2',
      'com_fanren_plugin_jar_zakasihu',
    ];

    for (final sample in samples) {
      test('$sample：点装落盘登记、卸载摘净', () async {
        JarBridge.debugForceSupported = true;
        final bytes =
            await File('test/fixtures/samples/$sample.fxp').readAsBytes();
        final parsed = parseFxpPackage(bytes);
        final manifest = parsed.manifest;
        final row = manifest.stations.single;
        expect(row.kind, 'jarImport');
        final entry = entryOf(
          pluginId: manifest.pluginId,
          bytes: bytes,
          name: manifest.name,
          version: manifest.version,
        );
        PluginMarketStore.downloadBytesForTest = (_) async => bytes;
        final store = PluginMarketStore.instance;
        final outcome = await store.install(entry);
        expect(outcome.ok, isTrue, reason: outcome.message);
        expect(outcome.addedSites, 1);

        final registry = SourceRegistry.instance;
        await registry.load();
        final jarSites = registry.custom
            .where((e) => e.kind == SourceKind.jarImport)
            .toList();
        expect(jarSites.length, 1);
        final site = jarSites.single;
        expect(
          site.extra['configId'],
          startsWith('fxp_com_fanren_plugin_jar_'),
        );
        expect('${site.extra['className']}', endsWith(row.className));
        expect(site.extra['md5'], row.jarMd5);

        // 落盘文件在位且与包内载荷逐字节对平、md5 对平登记值。
        final dropped = File(site.address);
        expect(await dropped.exists(), isTrue);
        final droppedBytes = await dropped.readAsBytes();
        expect(droppedBytes, parsed.files['$fxpJarDir/${row.jarFile}']);
        expect(JarBridge.md5Hex(droppedBytes), row.jarMd5);

        final installed = await store.installedVersions();
        expect(installed[manifest.pluginId], manifest.version);

        final un = await store.uninstall(entry);
        expect(un.ok, isTrue, reason: un.message);
        await registry.load();
        expect(
          registry.custom.where((e) => e.kind == SourceKind.jarImport),
          isEmpty,
        );
        expect(await dropped.exists(), isFalse);
        expect(
          await Directory(
                  '${support.path}/fxp_plugins/${manifest.pluginId}')
              .exists(),
          isFalse,
        );
        final after = await store.installedVersions();
        expect(after.containsKey(manifest.pluginId), isFalse);
      });
    }

    test('jarMd5 与载荷不符：整单拒装、不落盘不登记', () async {
      JarBridge.debugForceSupported = true;
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.jar.md5bad',
        name: '坏 md5 测试包',
        version: '1.0.0',
        stations: [
          {
            'id': 'jar:test:md5bad:FakeSpider',
            'name': '坏 md5 站',
            'zone': 'video',
            'contentType': 'video',
            'adult': false,
            'sort': 0,
            'kind': 'jarImport',
            'jarFile': 'fake.jar',
            'className': 'FakeSpider',
            'jarMd5': '00000000000000000000000000000000',
            'homeUrl': '',
            'ext': '',
          },
        ],
        payloads: [
          (type: 'jar', name: 'fake.jar', bytes: const [1, 2, 3, 4, 5]),
        ],
      );
      final entry = entryOf(
        pluginId: 'com.fanren.plugin.jar.md5bad',
        bytes: bytes,
        name: '坏 md5 测试包',
      );
      PluginMarketStore.downloadBytesForTest = (_) async => bytes;
      final outcome = await PluginMarketStore.instance.install(entry);
      expect(outcome.ok, isFalse);
      expect(outcome.message, isNot(contains('本机不支持')));
      final registry = SourceRegistry.instance;
      await registry.load();
      expect(
        registry.custom.where((e) => e.kind == SourceKind.jarImport),
        isEmpty,
      );
      expect(
        await Directory(
                '${support.path}/fxp_plugins/com.fanren.plugin.jar.md5bad')
            .exists(),
        isFalse,
      );
    });
  });

  group('py 包回归', () {
    test('py 真包点装登记 pyImport 站行、卸载摘除', () async {
      final bytes = await File(
              'test/fixtures/samples/com_fanren_plugin_py_ai2026.fxp')
          .readAsBytes();
      final parsed = parseFxpPackage(bytes);
      final entry = entryOf(
        pluginId: parsed.manifest.pluginId,
        bytes: bytes,
        name: parsed.manifest.name,
        version: parsed.manifest.version,
      );
      PluginMarketStore.downloadBytesForTest = (_) async => bytes;
      final store = PluginMarketStore.instance;
      final outcome = await store.install(entry);
      expect(outcome.ok, isTrue, reason: outcome.message);
      expect(outcome.addedSites, 1);
      final registry = SourceRegistry.instance;
      await registry.load();
      expect(
        registry.custom.where((e) => e.kind == SourceKind.pyImport),
        isNotEmpty,
      );
      final un = await store.uninstall(entry);
      expect(un.ok, isTrue, reason: un.message);
      await registry.load();
      expect(
        registry.custom.where((e) => e.kind == SourceKind.pyImport),
        isEmpty,
      );
    });
  });
}
