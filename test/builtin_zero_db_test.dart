import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 内置站零数据库依赖验收（2026-11-29 用户令「我内置站点要
/// 什么数据库」→ 口径：内置站零数据库依赖）：
///
/// 模拟「用户什么都没导入」的状态：登记表里只有包内资产装出
/// 的内置站（打包站点库行 bundled=true + 代码内嵌核心站），
/// 用户导入的库一个都不在场（站点库更新包/合并库/女优库），
/// 断言内置站仍可显示（切站弹窗分账、短剧名单、直播原生源）、
/// 可打开（打包站客户端按行内路径直建、核心站工厂直通，
/// 都不被「未导入任何库」拦）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late List<LiveSource> savedSqlSources;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('zero_db_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return temp.path;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    SourceRegistry.instance.debugResetForTest();
    savedSqlSources = LiveSources.sqlSources;
    LiveSources.sqlSources = [];
    addTearDown(() => LiveSources.sqlSources = savedSqlSources);
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('无用户导入库时，包内资产装出的影视内置站可显示可打开', () async {
    // 打包站的代码文件（包内资产装载时落盘的形态）。
    final codeFile = File('${temp.path}/zzplain1.py');
    await codeFile.writeAsString('class Spider:\n    pass\n');
    final registry = SourceRegistry.instance;
    registry.debugSqlStationsOverride = [
      SiteLibraryStation(
        siteId: 'seed_zzplain1',
        canonId: 'zzplain1',
        name: '打包普通站',
        kind: 'pyImport',
        zone: 'video',
        contentType: 'video',
        isAdult: false,
        sortOrder: 0,
        fileName: 'zzplain1.py',
        codeFilePath: codeFile.path,
      ),
    ];
    registry.debugSqlImportedOverride = true;
    registry.debugSqlBundledOverride = true;
    await registry.syncSqlSites();
    // 可显示：进切站弹窗内置区。
    final entries = videoZoneSiteEntries(registry.custom);
    final shown = entries.where((e) => e.id == 'seed_zzplain1');
    expect(shown, hasLength(1));
    expect(shown.single.zone, SiteGridZone.builtin);
    // 可打开：客户端按行内代码路径直建，不查任何导入库状态。
    final client = await registry.clientFor('seed_zzplain1');
    expect(client, isNotNull);
  });

  test('零库时短剧内置站名单仍在', () async {
    await SourceRegistry.instance.load();
    final sites = SourceRegistry.instance.visibleDramaSites();
    expect(sites, isNotEmpty);
  });

  test('零库时内置站可打开：工厂客户端直通，不被未导入拦', () async {
    final registry = SourceRegistry.instance;
    registry.debugSqlStationsOverride = const [];
    registry.debugSqlImportedOverride = false;
    registry.debugSqlBundledOverride = false;
    // 先跑一程「未导入」对账（事故二里把 sql 行撤掉的那条路），
    // 再开站：核心站的打开不能被连坐。
    await registry.syncSqlSites();
    expect(registry.hasDramaContentClient('hongguo'), isTrue);
    final client = await registry.clientFor('hongguo');
    expect(client, isNotNull);
  });

  test('零库时直播原生源仍在：默认源回落哔哩哔哩、不崩', () {
    expect(SiteLibraryService.instance.imported, isFalse);
    final builtin = LiveSources.builtin;
    expect(builtin.length, 2);
    expect(LiveSources.defaultSource.id, 'bilibili');
  });
}
