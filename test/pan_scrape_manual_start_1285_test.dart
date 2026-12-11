/// 手动启动刮削验收（2026-12-11 手动启动批，用户令「不要自动刮，
/// 要从设置刮削哪里添加一个启动刮削开关」）。
/// 覆盖四件：
/// 1) 默认关＋老存档一次性迁移（值对象与落盘层）；
/// 2) 打开即全量重刮：已办账清掉重喂、旧结果按 put 口径覆盖
///    不先清、负记录绕过；
/// 3) 开关没开时重刮请求不做事；还没登录盘时请求留到登录时
///    补消费；
/// 4) 设置页开关：默认关、由关变开调一次启动回调、由开变关
///    不调、进行中副标题显「刮削中：done/total」。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings_page.dart';

Future<void> settle([int turns = 80]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _FakeAdapter extends PanScrapeAdapter {
  PanScrapedMeta? Function(String code)? impl;
  int calls = 0;

  @override
  PanScrapeSiteSpec get spec => const PanScrapeSiteSpec(
    id: 'fake',
    name: '假站',
    kinds: {
      PanScrapeKind.coded,
      PanScrapeKind.uncensored,
      PanScrapeKind.fc2,
      PanScrapeKind.cid,
      PanScrapeKind.film,
      PanScrapeKind.domestic,
    },
    fields: {'title', 'cover'},
    method: 'api',
  );

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    calls++;
    return impl?.call(ctx.identity.code ?? '');
  }
}

PanScrapeSettings _rigSettings({bool autoScrape = true}) {
  final d = PanScrapeDefaults.settings;
  return PanScrapeSettings(
    // 队列试验台明确开刮削：生产默认是关（2026-12-11 手动
    // 启动批），试验台不跟默认走。
    autoScrape: autoScrape,
    adultChainEnabled: d.adultChainEnabled,
    chains: const {
      'coded': ['fake'],
      'uncensored': ['fake'],
      'fc2': ['fake'],
      'cid': ['fake'],
      'film': ['fake'],
      'domestic': ['fake'],
    },
    enabledSites: const {'fake'},
    fieldPriority: d.fieldPriority,
    siteRate: const {
      'fake': (minInterval: Duration.zero, maxRetries: 0),
    },
    successNeedsCoverAndTitle: d.successNeedsCoverAndTitle,
    preferHdCover: d.preferHdCover,
    preferVerticalPoster: d.preferVerticalPoster,
    cacheTtl: d.cacheTtl,
    negativeCacheTtl: d.negativeCacheTtl,
    maxCacheEntries: d.maxCacheEntries,
    concurrency: d.concurrency,
    perPageCap: d.perPageCap,
    tmdbLanguage: d.tmdbLanguage,
    javdbCookie: d.javdbCookie,
    javdbImageCdnRewrite: d.javdbImageCdnRewrite,
    enabledCategories: d.enabledCategories,
    archiveViewEnabled: d.archiveViewEnabled,
    realMoveEnabled: d.realMoveEnabled,
  );
}

CloudDriveFile _file(String id, String name) => CloudDriveFile(
  id: id,
  name: name,
  isFolder: false,
  kind: CloudFileKind.video,
  sizeBytes: 100,
  modifiedMs: 1,
);

const _metaV1 = PanScrapedMeta(
  title: '刮到的标题',
  cover: 'https://img.example/cover.jpg',
  code: 'IPX-123',
  sourceSite: 'fake',
);

const _metaV2 = PanScrapedMeta(
  title: '重刮后的标题',
  cover: 'https://img.example/cover2.jpg',
  code: 'IPX-123',
  sourceSite: 'fake',
);

/// 最小队列试验台：根目录一只 IPX-123.mp4，假时钟、内存存储。
class _MiniRig {
  _MiniRig({int maxAttempts = 3, Map<String, String>? savedDone})
    : adapter = _FakeAdapter(),
      cache = PanScrapeMemoryCache(),
      stateStore = PanAutoQueueMemoryStore(),
      disposalStore = PanAdDisposalMemoryStore() {
    if (savedDone != null) stateStore.savedDone = savedDone;
    service = PanScrapeService(
      settings: _rigSettings(),
      adapters: {'fake': adapter},
      cache: cache,
      sleeper: (_) async {},
    );
    queue = PanScrapeAutoQueue(
      service: service,
      lister: (providerId, folderId, page) async {
        listerCalls.add('$providerId|$folderId|$page');
        if (folderId != 'root') {
          return (files: const <CloudDriveFile>[], hasMore: false);
        }
        return (
          files: <CloudDriveFile>[_file('f1', 'IPX-123.mp4')],
          hasMore: false,
        );
      },
      rootFolderIdOf: (_) => 'root',
      disposalStore: disposalStore,
      stateStore: stateStore,
      adMover: ({required providerId, required fileId}) async => true,
      adRestorer:
          ({
            required providerId,
            required fileId,
            required targetFolderId,
          }) async => true,
      sleeper: (_) async {},
      nowMs: () => now,
      backoffs: const [
        Duration(milliseconds: 10),
        Duration(milliseconds: 20),
      ],
      pageDelay: Duration.zero,
      pageRetryDelay: Duration.zero,
      maxAttempts: maxAttempts,
    );
  }

  final _FakeAdapter adapter;
  final PanScrapeMemoryCache cache;
  final PanAutoQueueMemoryStore stateStore;
  final PanAdDisposalMemoryStore disposalStore;
  late final PanScrapeService service;
  late final PanScrapeAutoQueue queue;
  final listerCalls = <String>[];
  var now = 1000000;

  Future<void> login() async {
    queue.onLoggedInProviders({'pan115'});
    await settle();
  }

  Future<String?> cachedTitle() async {
    final record = await cache.byItem(panAutoItemKey('pan115', 'f1'));
    return record?.meta?.title;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('默认关＋老存档一次性迁移', () {
    test('出厂默认：启动刮削关', () {
      expect(PanScrapeDefaults.settings.autoScrape, isFalse);
      expect(PanScrapeDefaults.settings.scrapeStartVersion, 1);
    });

    test('老存档（无版本标记、自动刮开）读进来强制关，其余原样保留', () {
      final legacy =
          PanScrapeDefaults.settings.copyWith(autoScrape: true).toJson()
            ..remove('scrapeStartVersion');
      expect(legacy.containsKey('scrapeStartVersion'), isFalse);
      final loaded = PanScrapeSettings.fromJson(
        legacy,
        defaults: PanScrapeDefaults.settings,
      );
      expect(loaded.autoScrape, isFalse);
      expect(loaded.scrapeStartVersion, 1);
      expect(
        loaded.enabledSites,
        PanScrapeDefaults.settings.enabledSites,
      );
    });

    test('新存档（版本 1）按存档值走，不再重复迁移', () {
      final on = PanScrapeSettings.fromJson(
        PanScrapeDefaults.settings
            .copyWith(autoScrape: true, scrapeStartVersion: 1)
            .toJson(),
        defaults: PanScrapeDefaults.settings,
      );
      expect(on.autoScrape, isTrue);
      final off = PanScrapeSettings.fromJson(
        PanScrapeDefaults.settings
            .copyWith(autoScrape: false, scrapeStartVersion: 1)
            .toJson(),
        defaults: PanScrapeDefaults.settings,
      );
      expect(off.autoScrape, isFalse);
    });

    test('落盘 round-trip：显式打开后读回仍是开，不被迁移打回关', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PanScrapeSettingsStore();
      await store.save(
        PanScrapeDefaults.settings.copyWith(autoScrape: true),
      );
      expect((await store.load()).autoScrape, isTrue);
    });

    test('落盘层：直接写入的老 JSON（无版本标记）读进来是关', () async {
      final legacy =
          PanScrapeDefaults.settings.copyWith(autoScrape: true).toJson()
            ..remove('scrapeStartVersion');
      SharedPreferences.setMockInitialValues({
        PanScrapeSettingsStore.storageKey: jsonEncode(legacy),
      });
      final store = PanScrapeSettingsStore();
      expect((await store.load()).autoScrape, isFalse);
    });
  });

  group('打开即全量重刮', () {
    test('重刮覆盖旧结果、不先清：标题从 v1 变 v2，计数回 1', () async {
      final rig = _MiniRig();
      rig.adapter.impl = (_) => _metaV1;
      await rig.login();
      expect(rig.adapter.calls, 1);
      expect(await rig.cachedTitle(), '刮到的标题');
      expect(rig.queue.progress.value.aggregate.scrapeDone, 1);

      rig.adapter.impl = (_) => _metaV2;
      rig.queue.requestRescrape();
      await settle();
      expect(rig.adapter.calls, 2);
      expect(await rig.cachedTitle(), '重刮后的标题');
      expect(rig.queue.progress.value.aggregate.scrapeDone, 1);
    });

    test('负记录绕过：先刮不到写负缓存、进未识别处置，重刮回退再跑链刮到', () async {
      final rig = _MiniRig(maxAttempts: 1);
      rig.adapter.impl = (_) => null;
      await rig.login();
      expect(rig.adapter.calls, 1);
      expect(await rig.cachedTitle(), isNull);
      // 链跑完落空：已办账记下、处置进「广告·未识别」夹。
      final disposed = await rig.disposalStore.all();
      expect(disposed, hasLength(1));
      expect(disposed.first.reason, 'unidentified');
      expect(disposed.first.restored, isFalse);

      rig.adapter.impl = (_) => _metaV1;
      rig.queue.requestRescrape();
      await settle();
      expect(rig.adapter.calls, 2);
      expect(await rig.cachedTitle(), '刮到的标题');
      // 未识别处置已回退（销账），文件重刮到了。
      expect(
        (await rig.disposalStore.all()).every((r) => r.restored),
        isTrue,
      );
    });

    test('广告处置不动：type 处置的重刮轮仍跳过、不回退', () async {
      final rig = _MiniRig();
      await rig.disposalStore.record(
        PanAdDisposalRecord(
          itemKey: panAutoItemKey('pan115', 'f1'),
          providerId: 'pan115',
          fileId: 'f1',
          name: 'IPX-123.mp4',
          fromFolderId: 'root',
          mode: 'virtual',
          reason: 'type',
          atMs: 1,
        ),
      );
      await rig.queue.restore();
      rig.adapter.impl = (_) => _metaV1;
      await rig.login();
      expect(rig.adapter.calls, 0);
      rig.queue.requestRescrape();
      await settle();
      expect(rig.adapter.calls, 0);
      expect(
        (await rig.disposalStore.all()).first.restored,
        isFalse,
      );
    });

    test('开关没开时重刮请求不做事', () async {
      final rig = _MiniRig();
      rig.queue.reloadSettings(
        PanScrapeService(
          settings: _rigSettings(autoScrape: false),
          adapters: {'fake': rig.adapter},
          cache: rig.cache,
          sleeper: (_) async {},
        ),
      );
      rig.queue.requestRescrape();
      await settle();
      expect(rig.adapter.calls, 0);
      expect(rig.listerCalls, isEmpty);
    });

    test('还没登录盘时请求留到登录时补消费', () async {
      final file = _file('f1', 'IPX-123.mp4');
      final fp = panAutoFingerprint('pan115', file);
      final rig = _MiniRig(
        savedDone: {panAutoItemKey('pan115', 'f1'): fp},
      );
      await rig.queue.restore();
      rig.adapter.impl = (_) => _metaV1;
      // 对照：不重刮、只登录——指纹不变跳过，链不跑。
      final control = _MiniRig(
        savedDone: {panAutoItemKey('pan115', 'f1'): fp},
      );
      await control.queue.restore();
      control.adapter.impl = (_) => _metaV1;
      await control.login();
      expect(control.adapter.calls, 0);

      // 开关打开时还没登录：请求只记下，不跑；登录时补消费重刮。
      rig.queue.requestRescrape();
      expect(rig.adapter.calls, 0);
      await rig.login();
      expect(rig.adapter.calls, 1);
      expect(await rig.cachedTitle(), '刮到的标题');
    });
  });

  group('设置页启动刮削开关', () {
    Future<void> pumpPage(
      WidgetTester tester, {
      required PanScrapeSettings initial,
      Future<void> Function()? onStartScrape,
      ValueListenable<PanScrapeProgressSnapshot>? progressOverride,
    }) async {
      tester.view.physicalSize = const Size(390, 20000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: PanScrapeSettingsPage(
            initial: initial,
            store: PanScrapeSettingsStore(),
            onStartScrape: onStartScrape,
            progressOverride: progressOverride,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('默认关；由关变开调一次启动回调，由开变关不调', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var startCalls = 0;
      await pumpPage(
        tester,
        initial: PanScrapeDefaults.settings,
        onStartScrape: () async {
          startCalls++;
        },
      );
      final tile = find.byKey(const ValueKey('pan-setting-start-scrape'));
      expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
      expect(find.text('启动刮削'), findsOneWidget);
      expect(startCalls, 0);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
      expect(startCalls, 1);
      expect(
        (await PanScrapeSettingsStore().load()).autoScrape,
        isTrue,
      );

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
      expect(startCalls, 1);
    });

    testWidgets('进行中副标题显「刮削中：done/total」', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final progress = ValueNotifier<PanScrapeProgressSnapshot>(
        PanScrapeProgressSnapshot({
          'pan115': PanScrapeProviderProgress(
            providerId: 'pan115',
            discovering: true,
            discoveryCapped: false,
            discovered: 10,
            scrapeDone: 3,
            scrapeTotal: 10,
            disposing: 0,
          ),
        }),
      );
      await pumpPage(
        tester,
        initial: PanScrapeDefaults.settings.copyWith(autoScrape: true),
        progressOverride: progress,
      );
      expect(find.textContaining('刮削中：3/10'), findsOneWidget);
    });
  });
}
