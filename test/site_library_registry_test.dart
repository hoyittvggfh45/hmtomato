import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/source_management_page.dart';
import 'package:fqapp/services/builtin_core_mode.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/services/zakatv_builtin.dart';

/// 站点库注册链验收：buildSqlSiteEntries 纯函数建行、syncSqlSites
/// 对账增删（只动 sqlManaged 行）、旧内置行一次性迁移清理；激活
/// 门禁已摘除（2026-11-29 复盘）：未导入态工厂客户端也直通。
/// SiteLibraryService 用 SourceRegistry 上的 debug override 接缝
/// 注入假状态，不碰真库文件。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final registry = SourceRegistry.instance;
  late Directory supportDir;

  const fakeStations = <SiteLibraryStation>[
    SiteLibraryStation(
      siteId: 'seed_missav',
      canonId: 'missav',
      name: '🔞MissAV',
      kind: 'pyImport',
      zone: 'video',
      contentType: 'video',
      isAdult: true,
      sortOrder: 1,
      fileName: 'missav.py',
      codeSha256: 'aa',
      codeFilePath: '/tmp/sql/missav.py',
    ),
    SiteLibraryStation(
      siteId: 'seed_legado1',
      canonId: 'legado1',
      name: '测试书源',
      kind: 'legadoImport',
      zone: 'novel',
      contentType: 'novel',
      isAdult: false,
      sortOrder: 2,
      verifyNote: '出口未验',
      fileName: 'legado_legado1.json',
      codeSha256: 'bb',
      codeFilePath: '/tmp/sql/legado_legado1.json',
    ),
    SiteLibraryStation(
      siteId: 'jar:zakatv:ZakaTest',
      canonId: 'test',
      name: '测试 jar 站',
      kind: 'jarImport',
      zone: 'video',
      contentType: 'video',
      isAdult: false,
      sortOrder: 3,
      className: 'com.github.catvod.spider.ZakaTest',
      jarAssetId: 'jar:zakatv',
      ext: '{"a":1}',
    ),
    SiteLibraryStation(
      siteId: 'jar:youtube:YouTube',
      canonId: 'youtube',
      name: 'YouTube',
      kind: 'jarImport',
      zone: 'video',
      contentType: 'video',
      isAdult: false,
      sortOrder: 4,
      className: 'com.github.catvod.spider.YouTube',
      jarAssetId: 'jar:youtube',
      extFilePath: '/tmp/sql/youtube3.json',
    ),
    SiteLibraryStation(
      siteId: 'hongguo',
      canonId: 'hongguo',
      name: '红果',
      kind: 'nativeGate',
      zone: 'drama',
      contentType: 'video',
      isAdult: false,
      sortOrder: 5,
    ),
  ];

  setUpAll(() async {
    // 本文件测站点库全登记：核心模式全开。
    BuiltinCoreMode.debugSetInstalled(true);
    supportDir = Directory.systemTemp.createTempSync('sql_reg_support');
    // 名单资产假件：roster.json 尚未进 pubspec 资产声明时真名单读
    // 不到，渲染测试要确定性——只对名单键回一份小名单，其余资产
    // 键回 null（各读取方都是 fail-soft）。必须在首次 load 前装，
    // SiteLibraryService 的名单缓存只读一次。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = message == null
              ? ''
              : utf8.decode(message.buffer.asUint8List());
          if (key != 'assets/site_library/roster.json') return null;
          return ByteData.sublistView(
            utf8.encode(
              jsonEncode({
                'stations': [
                  {
                    'id': 'hongguo',
                    'name': '红果',
                    'zone': 'drama',
                    'adult': false,
                    'sort': 0,
                    'kind': 'nativeGate',
                  },
                  {
                    'id': 'sqlplain',
                    'name': '名单普通站',
                    'zone': 'video',
                    'adult': false,
                    'sort': 1,
                    'kind': 'pyImport',
                  },
                  {
                    'id': 'missav',
                    'name': '🔞MissAV名单',
                    'zone': 'video',
                    'adult': true,
                    'sort': 2,
                    'kind': 'pyImport',
                  },
                ],
              }),
            ),
          );
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            switch (call.method) {
              case 'getApplicationDocumentsDirectory':
              case 'getApplicationSupportDirectory':
              case 'getTemporaryDirectory':
                return supportDir.path;
              default:
                return null;
            }
          },
        );
    Map<String, dynamic> row(
      String id,
      String kind,
      Map<String, dynamic> extra,
    ) => {
      'id': id,
      'name': id,
      'kind': kind,
      'address': '',
      'detail': '',
      'enabled': true,
      'extra': extra,
    };
    SharedPreferences.setMockInitialValues({
      'juhe_custom_sources': jsonEncode([
        // 用户自导 py（builtin 不为 true）：迁移与对账都不许动。
        row('import_user1', 'pyImport', {
          'path': '/tmp/user/one.py',
          'ext': '',
          'contentType': 'video',
        }),
        // 用户自导 jar（builtin 不为 true）：同上。
        row('import_userjar', 'jarImport', {
          'configId': 'custom1',
          'className': 'com.example.User',
          'jarUrl': 'https://example.com/u.jar',
          'md5': '',
          'ext': '',
          'contentType': 'video',
        }),
        // 旧内置种子行（builtin+seedId）：迁移摘除。
        row('seed_oldpy', 'pyImport', {
          'path': '/tmp/seed/old.py',
          'ext': '',
          'contentType': 'video',
          'builtin': true,
          'seedId': 'oldpy',
        }),
        // 旧内置 jar 行（builtin+jarImport）：迁移摘除。
        row('jar:zakatv:ZakaOld', 'jarImport', {
          'configId': 'zakatv',
          'className': 'com.github.catvod.spider.ZakaOld',
          'jarUrl': 'asset:assets/jars/zakatv.jar',
          'md5': zakatvJarMd5,
          'ext': '',
          'contentType': 'video',
          'builtin': true,
        }),
      ]),
    });
    await registry.load();
  });

  tearDown(() {
    registry.debugSqlStationsOverride = null;
    registry.debugSqlImportedOverride = null;
    registry.debugSqlBundledOverride = null;
  });

  test('一次性迁移：旧内置种子/jar 行摘除，用户自导行保留', () {
    final ids = registry.custom.map((e) => e.id).toSet();
    expect(ids.contains('seed_oldpy'), isFalse);
    expect(ids.contains('jar:zakatv:ZakaOld'), isFalse);
    expect(ids.contains('import_user1'), isTrue);
    expect(ids.contains('import_userjar'), isTrue);
  });

  test('buildSqlSiteEntries：py/legado/jar 建行，nativeGate 不建行', () {
    final entries = buildSqlSiteEntries(fakeStations);
    expect(entries, hasLength(4));
    final byId = {for (final e in entries) e.id: e};

    final py = byId['seed_missav']!;
    expect(py.kind, SourceKind.pyImport);
    expect(py.address, 'missav.py');
    expect(py.extra['path'], '/tmp/sql/missav.py');
    expect(py.extra['ext'], '');
    expect(py.extra['contentType'], 'video');
    expect(py.extra['builtin'], isFalse);
    expect(py.extra['sqlManaged'], isTrue);
    expect(py.extra['sqlCanon'], 'missav');
    expect(py.extra.containsKey('hasExplore'), isFalse);

    final legado = byId['seed_legado1']!;
    expect(legado.kind, SourceKind.legadoImport);
    expect(legado.extra['hasExplore'], isTrue);
    expect(legado.extra['verifyNote'], '出口未验');

    final jar = byId['jar:zakatv:ZakaTest']!;
    expect(jar.kind, SourceKind.jarImport);
    expect(jar.extra['configId'], 'zakatv');
    expect(jar.extra['className'], 'com.github.catvod.spider.ZakaTest');
    expect(jar.extra['jarUrl'], 'asset:assets/jars/zakatv.jar');
    expect(jar.extra['md5'], zakatvJarMd5);
    expect(jar.extra['ext'], '{"a":1}');
    expect(jar.extra.containsKey('extPath'), isFalse);
    expect(jar.extra['sqlManaged'], isTrue);

    final yt = byId['jar:youtube:YouTube']!;
    expect(yt.extra['configId'], 'youtube');
    expect(yt.extra['jarUrl'], 'asset:assets/jars/youtube.jar');
    expect(yt.extra['md5'], youtubeJarMd5);
    expect(yt.extra['ext'], '');
    expect(yt.extra['extPath'], '/tmp/sql/youtube3.json');

    expect(byId.containsKey('hongguo'), isFalse);
  });

  test('buildSqlSiteEntries：bundled 时每行带 bundled 标记，默认不带', () {
    final plain = buildSqlSiteEntries(fakeStations);
    for (final e in plain) {
      expect(e.extra.containsKey('bundled'), isFalse, reason: e.id);
    }
    final bundled = buildSqlSiteEntries(fakeStations, bundled: true);
    expect(bundled, hasLength(4));
    for (final e in bundled) {
      expect(e.extra['bundled'], isTrue, reason: e.id);
      // builtin 不动（打包标记与 builtin 是两回事）。
      expect(e.extra['builtin'], isFalse, reason: e.id);
    }
  });

  test('syncSqlSites：打包装载时 SQL 行带 bundled 标记', () async {
    registry.debugSqlStationsOverride = fakeStations;
    registry.debugSqlImportedOverride = true;
    registry.debugSqlBundledOverride = true;
    await registry.syncSqlSites();
    final py = registry.customById('seed_missav')!;
    expect(py.extra['sqlManaged'], isTrue);
    expect(py.extra['bundled'], isTrue);
    // 关掉打包标记再对账：标记被撤（extra 变化触发重写）。
    registry.debugSqlBundledOverride = false;
    await registry.syncSqlSites();
    expect(
      registry.customById('seed_missav')!.extra.containsKey('bundled'),
      isFalse,
    );
  });

  test('syncSqlSites：导入建 SQL 行、未导入全撤，用户行不动', () async {
    registry.debugSqlStationsOverride = fakeStations;
    registry.debugSqlImportedOverride = true;
    await registry.syncSqlSites();
    var ids = registry.custom.map((e) => e.id).toSet();
    expect(ids.contains('seed_missav'), isTrue);
    expect(ids.contains('seed_legado1'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaTest'), isTrue);
    expect(ids.contains('jar:youtube:YouTube'), isTrue);
    expect(ids.contains('import_user1'), isTrue);
    expect(ids.contains('import_userjar'), isTrue);

    // 用户关掉的 SQL 站，对账不复活。
    await registry.setCustomEnabled('seed_missav', false);
    await registry.syncSqlSites();
    expect(registry.customById('seed_missav')!.enabled, isFalse);
    await registry.setCustomEnabled('seed_missav', true);

    registry.debugSqlImportedOverride = false;
    await registry.syncSqlSites();
    ids = registry.custom.map((e) => e.id).toSet();
    expect(ids.contains('seed_missav'), isFalse);
    expect(ids.contains('seed_legado1'), isFalse);
    expect(ids.contains('jar:zakatv:ZakaTest'), isFalse);
    expect(ids.contains('jar:youtube:YouTube'), isFalse);
    expect(ids.contains('import_user1'), isTrue);
    expect(ids.contains('import_userjar'), isTrue);
  });

  test('边界：站点库未导入时自导行与插件行不受影响，SQL 行不在', () async {
    // 远程插件站照旧走 syncIdjPluginSites 装好登记（与站点库无关）。
    IdjPluginStore.probeHandler =
        ({
          required String pluginId,
          required String script,
          required Map<String, dynamic> manifest,
        }) async {};
    IdjPluginStore.siteKeyTaken = null;
    try {
      await registry.idjStore.installBundleText(_idjBundleText());
      await registry.syncIdjPluginSites();
      expect(registry.customById('idj_demo'), isNotNull);

      // 站点库未导入（版本不符未激活时 service.imported 同样为
      // false，走同一条名单态路径）：SQL 行全不在，但存量行原样。
      registry.debugSqlStationsOverride = fakeStations;
      registry.debugSqlImportedOverride = false;
      await registry.syncSqlSites();

      expect(
        registry.custom.where((e) => e.extra['sqlManaged'] == true),
        isEmpty,
      );
      expect(registry.customById('seed_missav'), isNull);
      // 用户自导行还在且 clientFor 可达（注册表层）。
      expect(registry.customById('import_user1'), isNotNull);
      expect(registry.customById('import_userjar'), isNotNull);
      expect(await registry.clientFor('import_user1'), isNotNull);
      // 插件行还在且 clientFor 可达。
      expect(registry.customById('idj_demo'), isNotNull);
      expect(await registry.clientFor('idj_demo'), isNotNull);
    } finally {
      await registry.idjStore.uninstall('com.idj.ext.demo');
      await registry.syncIdjPluginSites();
      IdjPluginStore.probeHandler = null;
    }
  });

  test('无门禁：未导入态工厂客户端直通（取消激活口径）', () async {
    // 激活时代的门禁闸已摘除：站点库未导入时，原生站的工厂
    // 客户端照常可用，不再回 null、不再弹「未激活」。
    registry.debugSqlImportedOverride = false;
    expect(await registry.clientFor('hongguo'), isNotNull);
    expect(registry.hasDramaContentClient('hongguo'), isTrue);
    expect(await registry.clientFor('original'), isNotNull);

    registry.debugSqlImportedOverride = true;
    expect(await registry.clientFor('hongguo'), isNotNull);
    expect(registry.hasDramaContentClient('hongguo'), isTrue);
  });

  unimportedGroup();
}

/// 未导入态整组验收：全新态加载、未导入态管理页渲染（无
/// 「未激活」节、有顶部统一导入入口）、原生站工厂客户端不被
/// 拦、界面无英文异常原文。激活门禁与未激活名单行已于
/// 2026-11-29 复盘整套摘除，本组按新口径钉死。
void unimportedGroup() {
  final registry = SourceRegistry.instance;

  test('unimported_fresh_state：空偏好 load 不抛、无 SQL 行无旧内置行', () async {
    registry.debugResetForTest();
    SharedPreferences.setMockInitialValues({});
    await registry.load();
    await registry.syncSqlSites();
    expect(SiteLibraryService.instance.imported, isFalse);
    expect(
      registry.custom.where((e) => e.extra['sqlManaged'] == true),
      isEmpty,
    );
    expect(
      registry.custom.where(
        (e) =>
            e.extra['builtin'] == true &&
            (e.extra['seedId'] != null || e.kind == SourceKind.jarImport),
      ),
      isEmpty,
    );
    expect(registry.custom, isEmpty);
  });

  test('unimported_no_gate：未导入态番茄与红果都可达（无门禁）', () async {
    registry.debugSqlImportedOverride = false;
    expect(await registry.clientFor('original'), isNotNull);
    expect(await registry.clientFor('hongguo'), isNotNull);
    expect(registry.hasDramaContentClient('hongguo'), isTrue);
    registry.debugSqlImportedOverride = null;
  });

  testWidgets('unimported_page_render：管理页无未激活节、有顶部导入入口', (tester) async {
    registry.debugSqlImportedOverride = false;
    try {
      await tester.pumpWidget(const MaterialApp(home: SourceManagementPage()));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      // 激活残留整套摘除：整页不得出现「未激活」字样与锁行。
      expect(find.text('未激活（站点库未导入）'), findsNothing);
      expect(find.textContaining('未激活'), findsNothing);
      expect(find.textContaining('站点库未导入'), findsNothing);
      // 2026-12-08 用户令：「导入数据库」入口整套摘掉（导入统一走
      // 数据库管理页与页尾逐文件导入），这里必须找不到。
      expect(
        find.byKey(const ValueKey('source-management-unified-import')),
        findsNothing,
      );
      expect(find.text('导入数据库'), findsNothing);
      // 「导入」节里留的是源检测入口。
      expect(
        find.byKey(const ValueKey('source-management-detect')),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('Bad state'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      registry.debugSqlImportedOverride = null;
    }
  });

  testWidgets('section_collapse：分节头点收/展开、重进默认全展开', (tester) async {
    registry.debugSqlImportedOverride = false;
    try {
      await tester.pumpWidget(const MaterialApp(home: SourceManagementPage()));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      // 用首节「导入」验折叠机制（各节同一套 _section 实现；
      // 本机测试环境里本页长列表滚动定位不可靠——基线同败的
      // source_management_test 滚动用例即此症，故不靠滚动）。
      const importKey = ValueKey('source-management-detect');
      const importHeaderKey = ValueKey('source-management-section-import');
      // 默认展开：导入卡在。
      expect(find.byKey(importKey), findsOneWidget);
      expect(find.byKey(importHeaderKey), findsOneWidget);
      // 点分节头收起：卡消失、分节头还在。
      await tester.tap(find.byKey(importHeaderKey));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(importKey), findsNothing);
      expect(find.byKey(importHeaderKey), findsOneWidget);
      // 再点展开：卡回来。
      await tester.tap(find.byKey(importHeaderKey));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(importKey), findsOneWidget);
      // 先收起再重进页面：折叠状态不落盘，回到默认全展开。
      await tester.tap(find.byKey(importHeaderKey));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(importKey), findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpWidget(const MaterialApp(home: SourceManagementPage()));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(importKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      registry.debugSqlImportedOverride = null;
    }
  });
}

/// 演示插件包（与 source_registry_idj_test 同款最小包）。
String _idjBundleText() => jsonEncode({
  'manifest': {
    'schema': 1,
    'id': 'com.idj.ext.demo',
    'name': '演示插件',
    'version': '1.0.0',
    'entry': 'main.js',
    'type': 'video',
    'adult': false,
    'capabilities': ['home', 'category', 'detail', 'play'],
    'permissions': {
      'http': ['example.com'],
      'media': ['example.com'],
      'cloudflare': false,
      'storage': false,
      'login': false,
    },
  },
  'files': {'main.js': 'export default {};'},
});
