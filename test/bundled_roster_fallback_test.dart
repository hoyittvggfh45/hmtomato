import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 1127 对照考古定案三修法（2026-11-29）的回归钉：
/// ①资产直读组表——站点库行缺席时，包内 roster 直读组出的
/// 内置区与装库成功时同账（xp=0 基线 138，2026-12-05 删 baoyu 后 136：canon 321av 两行随分档移出 0 档）；
/// ②syncSqlSites 撤行护栏——盘上库还在、本程装载失败时保留
/// 存量行；库没了（文件不在）才照旧撤行；
/// ③失败上屏——装载失败原因进影视弹窗内置区空态文案。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    cultivationAdultTierGateDisabledForTesting = false;
  });

  tearDown(() {
    cultivationAdultTierGateDisabledForTesting = false;
  });

  group('资产直读组表', () {
    test('真 roster 资产解析出 638 站，jar 行资产/类名推导正确', () {
      final text = File(
        'assets/site_library/roster.json',
      ).readAsStringSync();
      final stations = parseBundledRosterStations(text);
      expect(stations.length, 638);
      final mjv = stations.firstWhere((s) => s.canonId == 'mjv011');
      expect(mjv.siteId, 'jar:zakatv:ZakaMjv011');
      expect(mjv.jarAssetId, 'zakatv');
      expect(mjv.className, 'ZakaMjv011');
      final seed = stations.firstWhere((s) => s.canonId == '91sanji');
      expect(seed.siteId, 'seed_91sanji');
      expect(seed.isAdult, isTrue);
    });

    test('直读组表 xp=0 内置区 = 136（与装库成功同账）', () {
      final text = File(
        'assets/site_library/roster.json',
      ).readAsStringSync();
      final stations = parseBundledRosterStations(text);
      final entries = buildSqlSiteEntries(stations, bundled: true);
      final zoned = videoZoneSiteEntries(entries, 0);
      final builtin = zoned
          .where((e) => e.zone == SiteGridZone.builtin)
          .length;
      expect(builtin, 136);
    });
  });

  group('syncSqlSites 撤行护栏', () {
    final registry = SourceRegistry.instance;

    SiteLibraryStation station() => const SiteLibraryStation(
      siteId: 'seed_plain1',
      canonId: 'plain1',
      name: '普通站',
      kind: 'pyImport',
      zone: 'video',
      contentType: 'video',
      isAdult: false,
      sortOrder: 0,
      fileName: 'plain1.py',
      codeFilePath: '/tmp/plain1.py',
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      registry.debugResetForTest();
      await registry.load();
    });

    tearDown(() {
      registry.debugResetForTest();
    });

    test('装载失败保留存量行，库没了才撤行', () async {
      // 先装成一程：登记表里有 sql 行。
      registry.debugSqlStationsOverride = [station()];
      registry.debugSqlImportedOverride = true;
      registry.debugSqlBundledOverride = true;
      await registry.syncSqlSites();
      expect(
        registry.custom.any((e) => e.id == 'seed_plain1'),
        isTrue,
      );

      // 本程装载失败（盘上库还在）：行必须保留。
      registry.debugSqlImportedOverride = false;
      registry.debugSqlLoadFailedOverride = true;
      await registry.syncSqlSites();
      expect(
        registry.custom.any((e) => e.id == 'seed_plain1'),
        isTrue,
        reason: '一程装载失败不许把存量行撤掉落盘',
      );

      // 库没了（未导入且非装载失败）：照旧撤行回名单态。
      registry.debugSqlLoadFailedOverride = false;
      await registry.syncSqlSites();
      expect(
        registry.custom.any((e) => e.id == 'seed_plain1'),
        isFalse,
      );
    });
  });

  testWidgets('弹窗内置区空态显示装载失败原因', (tester) async {
    final rootDir = Directory.systemTemp.createTempSync('idj_hint_root');
    final supportDir = Directory.systemTemp.createTempSync(
      'idj_hint_support',
    );
    addTearDown(() {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
      if (supportDir.existsSync()) {
        supportDir.deleteSync(recursive: true);
      }
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = IdjPluginStore(
      preferences: prefs,
      rootDir: rootDir,
      supportDir: supportDir,
      probe: ({required pluginId, required script, required manifest}) async {},
      uriValidator: (_) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SiteGridDialog(
            sites: const [],
            enablePluginZone: true,
            pluginStore: store,
            builtinEmptyHint: '内置站点装载失败：示例中文原因',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('内置站点装载失败：示例中文原因'), findsOneWidget);
  });
}
