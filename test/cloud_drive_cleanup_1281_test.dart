// 网盘页清理（1281）+ 设置合并（1281）验收（刮削留着版，2026-12-10
// 用户定：刮削不移除，留着修识别；本文件只验清理与合并，不验识别）：
// 1) 首页网盘档精简态：网盘切换／搜索框／视图切换／刮削设置／登入按钮
//    全不在，默认是媒体库海报墙（空态有「打开文件夹」进文件夹）；
// 2) 完整主体（设置「网盘浏览」）：网盘切换与搜索、媒体库／文件夹切
//    换都在，刮削设置／登入按钮不在；
// 3) 设置「数据」类：网盘浏览／云服务（登入并入）／刮削设置三项，点
//    进去各到原页面；「网络」与「服务」合成「网络与服务」一项，点进
//    同一页两边内容都在；
// 4) TG 机器人卡片在登入页（CloudDriveScreen）里，不在 115 离线任务页。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_drive_browse_page.dart';
import 'package:fqapp/cloud_drive/cloud_drive_client.dart';
import 'package:fqapp/cloud_drive/cloud_drive_factory.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_drive_screen.dart';
import 'package:fqapp/cloud_drive/cloud_drive_settings.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_multimedia_body.dart';
import 'package:fqapp/cloud_drive/cloud_pan115_offline_page.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings_page.dart';
import 'package:fqapp/pages/network_service_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/egress_http.dart';
import 'package:fqapp/services/proxy_auto.dart';
import 'package:fqapp/services/proxy_settings.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/tmdb/tmdb_metadata.dart';

/// 假网关：按 (source, category, query) 记账并回夹具页。
class _FakeGateway implements CloudCatalogGateway {
  _FakeGateway(this.pages);

  final Map<String, CatalogPage> pages;

  @override
  Future<CatalogPage> catalog({
    required String source,
    required int page,
    required String query,
    required String category,
  }) async {
    return pages['$source|$category|$query'] ?? CatalogPage(const []);
  }

  @override
  Future<DramaDetail> detail(Drama drama) => throw UnimplementedError();

  @override
  Future<PlaybackPlan> resolve(Drama drama, Episode episode) =>
      throw UnimplementedError();

  @override
  Future<bool> seedFileEntry({
    required String providerId,
    required CloudDriveFile file,
  }) async => false;
}

Drama _folder(String source, String folderId, String title) => Drama(
  id: '$source:folder:$folderId',
  source: source,
  title: title,
  kind: 'folder',
  folderId: folderId,
);

Drama _video(String source, String fileId, String title) =>
    Drama(id: '$source:$fileId', source: source, title: title);

SourceEntry _drive(String providerId, String name) => SourceEntry(
  id: 'cloud:$providerId',
  name: name,
  kind: SourceKind.cloudDrive,
  extra: const {'contentType': 'video'},
);

CloudMultimediaBody _body({bool showControls = true}) {
  final gateway = _FakeGateway({
    'cloud:pan115||': CatalogPage([
      _folder('cloud:pan115', 'fld1', '电影收藏'),
      _video('cloud:pan115', 'f1', '某部电影.mkv'),
    ]),
    'cloud:pan115|fld1|': CatalogPage([
      _video('cloud:pan115', 'f9', '夹中片.mp4'),
    ]),
  });
  return CloudMultimediaBody(
    showControls: showControls,
    driveEntries: () => [_drive('pan115', '115网盘')],
    clientFactory: (id) =>
        CloudDriveContentClient(providerId: id, gateway: gateway),
    // 假刮削管线：墙组装不走真站，快且稳。
    coverFetcher: (_) async => '',
    metadataFetcher:
        ({required String title, String? year, String? typeHint}) async =>
            null,
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 凭证工厂与设置单例是进程级缓存：每用例复位，否则上个用例
    // FakeAsync 区里完成的 future 在本用例 await 时续跑不醒，
    // 登入页一直 loading（TG 卡片用例即因此挂）。与代理 store
    // 的 resetForTest 同款口径。
    CloudDriveFactory.resetForTest();
    CloudDriveSettings.resetForTest();
    themeModeNotifier.value = ThemeMode.light;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    // 代理 store 是进程单例：复位后下次 load 重新读盘（与旧代理单测同款，
    // 否则上个用例留下的 3 秒系统代理读超时定时器会在本用例收尾时报残留）。
    ProxySettingsStore.instance.resetForTest();
    ProxyAutoService.instance.resetForTest();
    EgressHttp.resetForTest();
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  group('精简态网盘页（首页网盘档）', () {
    testWidgets('控制行全不在，默认是媒体库墙', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _body(showControls: false))),
      );
      await _settle(tester);

      expect(find.byKey(const ValueKey('pan-multimedia-body')), findsOneWidget);
      // 媒体库／文件夹切换不在。
      expect(
        find.byKey(const ValueKey('pan-multimedia-view-wall')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-view-folder')),
        findsNothing,
      );
      expect(find.text('媒体库'), findsNothing);
      // 搜索网盘视频搜索框不在（整行撤下，刷新钮同行）。
      expect(
        find.byKey(const ValueKey('pan-multimedia-search')),
        findsNothing,
      );
      expect(find.text('搜索网盘视频'), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-multimedia-refresh')),
        findsNothing,
      );
      // 全部网盘／115网盘切换不在。
      expect(
        find.byKey(const ValueKey('pan-multimedia-drive-chip-all')),
        findsNothing,
      );
      expect(find.widgetWithText(ChoiceChip, '全部网盘'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, '115网盘'), findsNothing);
      // 刮削设置／登入按钮不在（已移进设置）。
      expect(
        find.byKey(const ValueKey('pan-multimedia-scrape-settings')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-manage')),
        findsNothing,
      );
      // 默认媒体库墙：假管线下无刮削成果，走墙空态。
      expect(find.text('还没有刮削成果'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pan-media-wall-open-folder')),
        findsOneWidget,
      );
    });

    testWidgets('墙空态进文件夹、回墙路在', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _body(showControls: false))),
      );
      await _settle(tester);

      await tester.tap(
        find.byKey(const ValueKey('pan-media-wall-open-folder')),
      );
      await _settle(tester);
      expect(find.text('电影收藏'), findsOneWidget);
      expect(find.text('某部电影.mkv'), findsOneWidget);
      // 精简态文件夹视图给「返回媒体库」，点回墙。
      expect(
        find.byKey(const ValueKey('pan-multimedia-back-to-wall')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('pan-multimedia-back-to-wall')),
      );
      await _settle(tester);
      expect(find.text('还没有刮削成果'), findsOneWidget);
      expect(find.text('电影收藏'), findsNothing);
    });

    testWidgets('点文件夹下钻、面包屑返回回根', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _body(showControls: false))),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('pan-media-wall-open-folder')),
      );
      await _settle(tester);

      await tester.tap(find.text('电影收藏'));
      await _settle(tester);
      expect(find.text('夹中片.mp4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pan-multimedia-back')));
      await _settle(tester);
      expect(find.text('电影收藏'), findsOneWidget);
      expect(find.text('夹中片.mp4'), findsNothing);
    });

    testWidgets('未登录空态：去网盘登录钮还在', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CloudMultimediaBody(
              showControls: false,
              driveEntries: _noDrives,
              // 假管线：空态与管线无关，但不挂后台队列——队列是进程
              // 级单例、带 30 秒定时器，挂上会让收尾报定时器残留。
              coverFetcher: _noCover,
              metadataFetcher: _noMetadata,
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('还没有登录任何网盘'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pan-multimedia-login-button')),
        findsOneWidget,
      );
    });
  });

  group('完整主体（设置「网盘浏览」）', () {
    testWidgets('网盘切换、搜索与视图切换都在，刮削设置／登入按钮不在', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _body(showControls: true))),
      );
      await _settle(tester);

      expect(
        find.byKey(const ValueKey('pan-multimedia-search')),
        findsOneWidget,
      );
      expect(find.widgetWithText(ChoiceChip, '全部网盘'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '115网盘'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pan-multimedia-view-wall')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-view-folder')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-scrape-settings')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-manage')),
        findsNothing,
      );
      // 切到文件夹视图，文件夹网格在。
      await tester.tap(find.byKey(const ValueKey('pan-multimedia-view-folder')));
      await _settle(tester);
      expect(find.text('电影收藏'), findsOneWidget);
      expect(find.text('某部电影.mkv'), findsOneWidget);
    });
  });

  group('设置页落点', () {
    Future<void> pumpSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
    }

    Future<void> openData(WidgetTester tester) async {
      await pumpSettings(tester);
      await tester.tap(find.text('数据'));
      await tester.pumpAndSettle();
    }

    testWidgets('数据类有网盘浏览／云服务／刮削设置三项', (tester) async {
      await openData(tester);
      expect(find.text('网盘浏览'), findsOneWidget);
      expect(find.text('云服务'), findsOneWidget);
      expect(find.text('刮削设置'), findsOneWidget);
    });

    testWidgets('网盘浏览点进去是完整网盘主体', (tester) async {
      await openData(tester);
      await tester.tap(find.text('网盘浏览'));
      await _settle(tester);
      expect(find.byType(CloudDriveBrowsePage), findsOneWidget);
      // 未登录空态：完整主体从这里进，登录入口仍在。
      expect(find.text('还没有登录任何网盘'), findsOneWidget);
      // 真实主体挂过后台队列（30 秒定时器）：用例体内停表，
      // 收尾检查跑在 tearDown 之前，tearDown 里停来不及。
      PanScrapeAutoBootstrap.resetForTest();
    });

    testWidgets('云服务点进去是登入页（CloudDriveScreen）', (tester) async {
      await openData(tester);
      await tester.tap(find.text('云服务'));
      await _settle(tester);
      expect(find.byType(CloudDriveScreen), findsOneWidget);
    });

    testWidgets('刮削设置点进去是原刮削设置页', (tester) async {
      await openData(tester);
      await tester.tap(find.text('刮削设置'));
      await tester.pumpAndSettle();
      expect(find.byType(PanScrapeSettingsPage), findsOneWidget);
    });

    testWidgets('网络与服务只剩一项，点进同一页两边都在', (tester) async {
      // 先把代理 store 读盘预热（读系统代理的 3 秒超时定时器在这里
      // 耗尽），进页后 body 的 load() 不再重复起定时器；与旧代理
      // 单测同款做法。testWidgets 里定时器是 FakeTimer、没人 pump
      // 就不走，直接 await 会死锁——必须走 runAsync（真实异步区）。
      await tester.runAsync(() => ProxySettingsStore.instance.load());
      await pumpSettings(tester);
      expect(find.text('网络与服务'), findsOneWidget);
      expect(find.text('网络'), findsNothing);
      expect(find.text('服务'), findsNothing);

      await tester.tap(find.text('网络与服务'));
      await tester.pumpAndSettle();
      expect(find.byType(NetworkServicePage), findsOneWidget);
      // 上半页代理设置：当前出口状态卡。
      expect(find.text('当前出口'), findsOneWidget);
      // 下半页本地接口：段标题 + 本地代理卡片 + 接口列表入口。
      expect(find.text('本地接口'), findsOneWidget);
      expect(find.text('本地代理'), findsOneWidget);
      expect(find.text('查看可用接口'), findsOneWidget);
    });
  });

  group('TG 机器人设置在登入里', () {
    testWidgets('登入页有机器人卡片，未登录 115 时明示先登录', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: CloudDriveScreen()),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('tg-bot-magnet-card')), findsOneWidget);
      expect(find.text('TG 机器人收磁力'), findsOneWidget);
      expect(find.byKey(const ValueKey('tg-bot-token-input')), findsOneWidget);
      expect(find.byKey(const ValueKey('tg-bot-poll-switch')), findsOneWidget);
      expect(find.textContaining('需先登录 115 网盘'), findsOneWidget);
    });

    testWidgets('115 离线任务页不再挂机器人卡片，其余功能在', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CloudPan115OfflinePage(
            loadTasks: () async => const <Pan115OfflineTask>[],
            loadQuota: () async => null,
            searchFiles: (_) async => const [],
          ),
        ),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('tg-bot-magnet-card')),
        findsNothing,
      );
      expect(find.text('剪贴板自动离线'), findsOneWidget);
      expect(find.text('磁力链接（可批量粘贴多条）'), findsOneWidget);
    });
  });
}

List<SourceEntry> _noDrives() => const [];

Future<String> _noCover(String _) async => '';

Future<TmdbMetadata?> _noMetadata({
  required String title,
  String? year,
  String? typeHint,
}) async =>
    null;
