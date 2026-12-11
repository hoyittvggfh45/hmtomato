/// 网盘自动整理验收（2026-11-30 定版批）：
/// - 规划器纯函数：专辑优先/夹名两式/已在专辑内只内归/
///   已整理跳过/无番号不整理/夹名清洗；
/// - 队列全链：刮成入队→刮削＋处置排空才跑→账本落账→
///   刮削记录位置同步→回退；多份并存、动不了跳过记账、
///   开关关不整理、非视频/无番号不整理、落盘续跑；
/// - 引擎：逐级找夹/建夹、已有不重建、路径缓存、锚点内
///   归夹、移动失败如实回、百度式路径参数；
/// - 设置与缓存：autoOrganize 默认开与 JSON 往返、记录
///   位置字段往返与 put 保留。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_engine.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_organize.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

Future<void> settle([int turns = 120]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('整理规划器（纯函数）', () {
    test('专辑优先：根目录文件归入 媒体库/主女优/番号夹', () {
      final plan = panOrganizePlanFor(
        code: 'IPX-123',
        title: '某标题',
        actresses: const ['三上悠亚', '明日花'],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(plan.action, PanOrganizeAction.move);
      expect(plan.anchorFolderId, '');
      expect(plan.segments, ['媒体库', '三上悠亚', 'IPX-123 三上悠亚']);
      expect(plan.codeFolderName, 'IPX-123 三上悠亚');
    });

    test('夹名两式：有女优用「番号 女优名」，无女优用「番号 标题」', () {
      final withActress = panOrganizePlanFor(
        code: 'SSIS-001',
        title: '标题不进夹名',
        actresses: const ['河北彩花'],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(withActress.codeFolderName, 'SSIS-001 河北彩花');
      expect(withActress.segments, ['媒体库', '河北彩花', 'SSIS-001 河北彩花']);

      final noActress = panOrganizePlanFor(
        code: 'SSIS-001',
        title: '只有标题',
        actresses: const [],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(noActress.codeFolderName, 'SSIS-001 只有标题');
      expect(noActress.segments, ['媒体库', 'SSIS-001 只有标题']);
    });

    test('无女优且无标题：夹名只用番号', () {
      final plan = panOrganizePlanFor(
        code: 'FC2-PPV-1234567',
        title: '',
        actresses: const [],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(plan.segments, ['媒体库', 'FC2-PPV-1234567']);
    });

    test('已在现成女优专辑内：只在专辑内归夹、不外搬（名单任意一位都算）', () {
      final plan = panOrganizePlanFor(
        code: 'IPX-123',
        title: '某标题',
        actresses: const ['三上悠亚', '明日花'],
        currentFolderId: 'albumB',
        currentFolderName: '明日花',
      );
      expect(plan.action, PanOrganizeAction.move);
      expect(plan.anchorFolderId, 'albumB');
      expect(plan.segments, ['IPX-123 三上悠亚']);
    });

    test('已在目标番号夹内：跳过不动', () {
      final plan = panOrganizePlanFor(
        code: 'IPX-123',
        title: '某标题',
        actresses: const ['三上悠亚'],
        currentFolderId: 'dir-code',
        currentFolderName: 'IPX-123 三上悠亚',
      );
      expect(plan.action, PanOrganizeAction.alreadyInPlace);
    });

    test('没有番号：不整理', () {
      final plan = panOrganizePlanFor(
        code: '',
        title: '某电影',
        actresses: const [],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(plan.action, PanOrganizeAction.skip);
    });

    test('夹名清洗：女优名里的路径分隔符换空格，判定仍稳定', () {
      final plan = panOrganizePlanFor(
        code: 'IPX-123',
        title: '',
        actresses: const ['三上/悠亚'],
        currentFolderId: 'root',
        currentFolderName: '',
      );
      expect(plan.segments, ['媒体库', '三上 悠亚', 'IPX-123 三上 悠亚']);
      expect(panOrganizeSanitizeSegment(' a\\b/c '), 'a b c');
    });
  });

  group('设置与缓存位置字段', () {
    test('autoOrganize 默认开、老存档缺键按开、关值往返保住', () {
      final defaults = PanScrapeDefaults.settings;
      expect(defaults.autoOrganize, isTrue);
      final fromEmpty = PanScrapeSettings.fromJson({}, defaults: defaults);
      expect(fromEmpty.autoOrganize, isTrue);
      final off = defaults.copyWith(autoOrganize: false);
      expect(off.toJson()['autoOrganize'], isFalse);
      final roundTrip = PanScrapeSettings.fromJson(
        off.toJson(),
        defaults: defaults,
      );
      expect(roundTrip.autoOrganize, isFalse);
    });

    test('缓存记录位置字段：JSON 往返 + put 同钥匙保留 + markLocation 改写', () async {
      final cache = PanScrapeMemoryCache();
      const meta = PanScrapedMeta(title: 't', cover: 'c', code: 'IPX-123');
      await cache.put('k1', 'idk1', meta);
      await cache.markLocation('k1', 'dir1', '媒体库/三上悠亚');
      var record = await cache.byItem('k1');
      expect(record!.folderId, 'dir1');
      expect(record.folderPath, '媒体库/三上悠亚');

      // 同一识别钥匙重刮 put：位置保留（put 不猜位置）。
      await cache.put('k1', 'idk1', meta);
      record = await cache.byItem('k1');
      expect(record!.folderId, 'dir1');

      // JSON 往返：fid/fpath 不丢、老 JSON 缺键回空。
      final restored = PanScrapeCacheRecord.fromJson(record.toJson());
      expect(restored.folderId, 'dir1');
      expect(restored.folderPath, '媒体库/三上悠亚');
      final legacy = PanScrapeCacheRecord.fromJson({'at': 1, 'idk': 'x'});
      expect(legacy.folderId, '');
      expect(legacy.folderPath, '');
    });

    test('整理账本落盘往返：记账/防重复/销账', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PanOrganizePrefsStore();
      const record = PanOrganizeRecord(
        itemKey: 'pan115|pan115:f1',
        providerId: 'pan115',
        fileId: 'f1',
        name: 'IPX-123.mp4',
        fromFolderId: 'root',
        fromFolderPath: '',
        toFolderId: 'dir9',
        toFolderPath: '媒体库/三上悠亚/IPX-123 三上悠亚',
        ok: true,
        reason: '已移入',
        atMs: 42,
      );
      await store.record(record);
      await store.record(record); // 成功记录不重复记
      final reloaded = PanOrganizePrefsStore();
      final all = await reloaded.all();
      expect(all, hasLength(1));
      expect(all.single.toFolderPath, '媒体库/三上悠亚/IPX-123 三上悠亚');
      expect(await reloaded.hasActiveOrganized(record.itemKey), isTrue);
      await reloaded.markRestored(record.itemKey);
      expect(await reloaded.hasActiveOrganized(record.itemKey), isFalse);
      expect((await reloaded.all()).single.restored, isTrue);
    });

    test('队列状态落盘往返：待整理任务不丢', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PanAutoQueuePrefsStore();
      const job = PanAutoOrganizeJob(
        providerId: 'pan115',
        fileId: 'f1',
        name: 'IPX-123.mp4',
        fromFolderId: 'root',
        fromFolderName: '',
        fromFolderPath: '',
        code: 'IPX-123',
        title: '某标题',
        actresses: ['三上悠亚'],
      );
      await store.save(
        pending: const [],
        disposals: const [],
        organizes: const [job],
        done: const {},
      );
      final loaded = await PanAutoQueuePrefsStore().load();
      expect(loaded.organizes, hasLength(1));
      expect(loaded.organizes.single.code, 'IPX-123');
      expect(loaded.organizes.single.actresses, ['三上悠亚']);
    });
  });

  group('队列全链（刮成→整理）', () {
    test('根目录刮成：入队整理、账本落账、记录位置同步到新夹', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(_video('f1', 'IPX-123.mp4'));

      expect(rig.orgCalls, hasLength(1));
      final call = rig.orgCalls.single;
      expect(call.anchor, '');
      expect(call.segments, ['媒体库', '三上悠亚', 'IPX-123 三上悠亚']);

      final records = await rig.orgStore.all();
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.ok, isTrue);
      expect(record.fromFolderId, 'root');
      expect(record.fromFolderPath, '');
      expect(record.toFolderId, 'dir-target');
      expect(record.toFolderPath, '媒体库/三上悠亚/IPX-123 三上悠亚');

      final cached = await rig.cache.byItem(panAutoItemKey('pan115', 'f1'));
      expect(cached, isNotNull);
      expect(cached!.folderId, 'dir-target');
      expect(cached.folderPath, '媒体库/三上悠亚/IPX-123 三上悠亚');
      expect(rig.queue.pendingOrganizeCount, 0);
    });

    test('已在女优专辑内：锚定专辑、只在专辑内建番号夹', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(
        _video('f1', 'IPX-123.mp4'),
        folderId: 'album1',
        folderName: '三上悠亚',
        folderPath: '三上悠亚',
      );
      expect(rig.orgCalls, hasLength(1));
      expect(rig.orgCalls.single.anchor, 'album1');
      expect(rig.orgCalls.single.segments, ['IPX-123 三上悠亚']);
      final record = (await rig.orgStore.all()).single;
      expect(record.fromFolderId, 'album1');
      expect(record.toFolderPath, '专辑/IPX-123 三上悠亚');
    });

    test('同番号多份：各自一条整理、同夹并存不互覆', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(_video('f1', 'IPX-123.mp4'));
      await rig.offer(_video('f2', 'IPX-123.mkv'));

      expect(rig.orgCalls, hasLength(2));
      expect(
        rig.orgCalls.map((c) => c.segments.join('/')).toSet(),
        {'媒体库/三上悠亚/IPX-123 三上悠亚'},
      );
      final records = await rig.orgStore.all();
      expect(records.where((r) => r.ok), hasLength(2));
      expect(records.map((r) => r.fileId).toSet(), {'f1', 'f2'});
      // 第一份的刮削记录位置同步到新夹；第二份走识别缓存
      // 命中、刮削层本就不给它单独立记录（既有口径），整理
      // 照常执行、账本照常落账，位置同步对它无记录可改。
      final first = await rig.cache.byItem(panAutoItemKey('pan115', 'f1'));
      expect(first!.folderId, 'dir-target');
      expect(await rig.cache.byItem(panAutoItemKey('pan115', 'f2')), isNull);
    });

    test('动不了：跳过记账、不硬来、记录位置留在原处', () async {
      final rig = _OrgRig(
        moverBehavior: () => const PanOrganizeMoveResult(
          moved: false,
          reason: '分享文件不可移动',
        ),
      );
      await rig.start();
      await rig.offer(_video('f1', 'IPX-123.mp4'));

      expect(rig.orgCalls, hasLength(1));
      final records = await rig.orgStore.all();
      expect(records, hasLength(1));
      expect(records.single.ok, isFalse);
      expect(records.single.reason, contains('分享文件不可移动'));
      final cached = await rig.cache.byItem(panAutoItemKey('pan115', 'f1'));
      expect(cached!.folderId, 'root');
      expect(cached.folderPath, '');
      expect(rig.queue.pendingOrganizeCount, 0);
    });

    test('日志回退：移回原夹、销账、记录位置改回原位置', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(_video('f1', 'IPX-123.mp4'));
      final key = panAutoItemKey('pan115', 'f1');

      final ok = await rig.queue.restoreOrganized(key);
      expect(ok, isTrue);
      expect(rig.restoreCalls, ['pan115|f1|root']);
      final record = (await rig.orgStore.all()).single;
      expect(record.restored, isTrue);
      final cached = await rig.cache.byItem(key);
      expect(cached!.folderId, 'root');
      expect(cached.folderPath, '');
    });

    test('开关关：刮照常、整理不入队不动文件', () async {
      final rig = _OrgRig(organizeEnabled: false);
      await rig.start();
      await rig.offer(_video('f1', 'IPX-123.mp4'));
      expect(rig.orgCalls, isEmpty);
      expect(await rig.cache.byItem(panAutoItemKey('pan115', 'f1')), isNotNull);
      expect(await rig.orgStore.all(), isEmpty);
    });

    test('非视频文件不整理（哪怕名字带番号）', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(
        const CloudDriveFile(
          id: 'f7',
          name: 'IPX-123.nfo',
          isFolder: false,
          kind: CloudFileKind.other,
          sizeBytes: 10,
          modifiedMs: 1,
        ),
      );
      expect(rig.orgCalls, isEmpty);
    });

    test('无番号的影视刮成不整理', () async {
      final rig = _OrgRig();
      await rig.start();
      await rig.offer(_video('f9', '某电影 2024.mp4'));
      expect(rig.orgCalls, isEmpty);
    });

    test('整理排在广告处置之后：处置没排空不许先跑', () async {
      final rig = _OrgRig();
      await rig.start();
      rig.adGate = Completer<bool>();
      // 番号夹内的 exe 直判处置先入队并卡在移动闸上。
      rig.queue.offerFiles(
        'pan115',
        folderId: 'dirCode',
        folderName: 'IPX-999',
        folderPath: 'IPX-999',
        files: const [
          CloudDriveFile(
            id: 'exe1',
            name: 'a.exe',
            isFolder: false,
            kind: CloudFileKind.other,
            sizeBytes: 10,
            modifiedMs: 1,
          ),
        ],
      );
      await settle(20);
      await rig.offer(_video('f1', 'IPX-123.mp4'));
      expect(rig.order, ['ad']);
      expect(rig.orgCalls, isEmpty);

      rig.adGate!.complete(true);
      await settle();
      expect(rig.order, ['ad', 'organize']);
      expect(rig.orgCalls, hasLength(1));
    });

    test('落盘续跑：待整理任务重启后接着跑', () async {
      final stateStore = PanAutoQueueMemoryStore();
      stateStore.savedOrganizes = const [
        PanAutoOrganizeJob(
          providerId: 'pan115',
          fileId: 'f1',
          name: 'IPX-123.mp4',
          fromFolderId: 'root',
          fromFolderName: '',
          fromFolderPath: '',
          code: 'IPX-123',
          title: '作品标题',
          actresses: ['三上悠亚'],
        ),
      ];
      final rig = _OrgRig(stateStore: stateStore);
      await rig.start();
      expect(rig.orgCalls, hasLength(1));
      expect(
        rig.orgCalls.single.segments,
        ['媒体库', '三上悠亚', 'IPX-123 三上悠亚'],
      );
      expect((await rig.orgStore.all()).single.ok, isTrue);
    });
  });

  group('引擎整理移动（桩 provider 文件树）', () {
    late _TreeStubProvider stub;
    late CloudDriveEngine engine;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CloudCredentialStore(prefs);
      await store.save(
        'stub',
        const CloudCredentials(fields: {'cookie': 'a=b'}, savedAtMs: 1),
      );
      stub = _TreeStubProvider();
      engine = CloudDriveEngine(
        credentialStore: store,
        httpClient: http_testing.MockClient(
          (_) async => http.Response('{}', 200),
        ),
        showSuspectedAds: () => false,
        providers: {'stub': stub},
      );
    });

    test('逐级建夹：媒体库→专辑→番号夹依次建、移入最末级', () async {
      stub.children['0'] = [_video('file1', 'IPX-123.mp4')];
      await engine.listDriveFolderFiles('stub', '0', 1);
      final result = await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'file1',
        anchorFolderId: '',
        segments: const ['媒体库', '三上悠亚', 'IPX-123 三上悠亚'],
      );
      expect(result.moved, isTrue);
      expect(
        stub.createCalls.map((c) => c.name),
        ['媒体库', '三上悠亚', 'IPX-123 三上悠亚'],
      );
      expect(stub.createCalls.first.parentId, '0');
      expect(stub.createCalls[1].parentId, stub.createCalls[0].createdId);
      expect(result.targetFolderPath, '媒体库/三上悠亚/IPX-123 三上悠亚');
      expect(stub.moveCalls.single.targetId, result.targetFolderId);
      expect(
        stub.moveCalls.single.targetPath,
        '/媒体库/三上悠亚/IPX-123 三上悠亚',
      );
    });

    test('已有夹不重建、路径缓存让第二件不再列根目录', () async {
      stub.children['0'] = [_video('file1', 'IPX-123.mp4')];
      await engine.listDriveFolderFiles('stub', '0', 1);
      await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'file1',
        anchorFolderId: '',
        segments: const ['媒体库', '三上悠亚', 'IPX-123 三上悠亚'],
      );
      // 第二件先经发现列取被引擎记住，再拍快照比对。
      stub.children['0'] = [
        ...(stub.children['0'] ?? const <CloudDriveFile>[]),
        _video('file2', 'IPX-123.mkv'),
      ];
      await engine.listDriveFolderFiles('stub', '0', 1);
      final createsSnapshot = stub.createCalls.length;
      final listCallsSnapshot = stub.listCalls.length;
      final result = await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'file2',
        anchorFolderId: '',
        segments: const ['媒体库', '三上悠亚', 'IPX-123 三上悠亚'],
      );
      expect(result.moved, isTrue);
      expect(stub.createCalls.length, createsSnapshot);
      expect(stub.listCalls.length, listCallsSnapshot);
    });

    test('锚点内归夹：只在专辑里建番号夹', () async {
      stub.children['0'] = const [
        CloudDriveFile(
          id: 'album1',
          name: '三上悠亚',
          isFolder: true,
          kind: CloudFileKind.folder,
        ),
      ];
      stub.children['album1'] = [_video('file1', 'IPX-123.mp4')];
      // 先经发现列取把专辑本体与文件记进引擎条目缓存。
      await engine.listDriveFolderFiles('stub', '0', 1);
      await engine.listDriveFolderFiles('stub', 'album1', 1);
      final result = await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'file1',
        anchorFolderId: 'album1',
        segments: const ['IPX-123 三上悠亚'],
      );
      expect(result.moved, isTrue);
      expect(stub.createCalls, hasLength(1));
      expect(stub.createCalls.single.parentId, 'album1');
      expect(result.targetFolderPath, '三上悠亚/IPX-123 三上悠亚');
    });

    test('移动失败：回 (false, 原因)，不抛错', () async {
      stub.children['0'] = [_video('file1', 'IPX-123.mp4')];
      await engine.listDriveFolderFiles('stub', '0', 1);
      stub.moveError = '分享受限';
      final result = await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'file1',
        anchorFolderId: '',
        segments: const ['媒体库'],
      );
      expect(result.moved, isFalse);
      expect(result.reason, contains('分享受限'));
    });

    test('带路径的家：移后条目缓存里的文件路径按新位置回填', () async {
      stub.children['0'] = const [
        CloudDriveFile(
          id: 'bf1',
          name: 'IPX-123.mp4',
          isFolder: false,
          kind: CloudFileKind.video,
          extra: {'path': '/旧夹/IPX-123.mp4'},
        ),
      ];
      await engine.listDriveFolderFiles('stub', '0', 1);
      final result = await engine.organizeMoveToFolderPath(
        providerId: 'stub',
        fileId: 'bf1',
        anchorFolderId: '',
        segments: const ['媒体库'],
      );
      expect(result.moved, isTrue);
      // 再移回根：这次 moveFile 拿到的文件本体应带新路径。
      await engine.moveDriveFileToFolderById(
        providerId: 'stub',
        fileId: 'bf1',
        targetFolderId: '0',
      );
      expect(stub.moveCalls.last.file.extra['path'], '/媒体库/IPX-123.mp4');
    });
  });
}

CloudDriveFile _video(String id, String name) => CloudDriveFile(
  id: id,
  name: name,
  isFolder: false,
  kind: CloudFileKind.video,
  sizeBytes: 100,
  modifiedMs: 1,
);

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this.handler);

  final Future<PanScrapedMeta?> Function(PanScrapeContext ctx) handler;
  var calls = 0;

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
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) {
    calls++;
    return handler(ctx);
  }
}

PanScrapeSettings _testSettings() {
  final d = PanScrapeDefaults.settings;
  return PanScrapeSettings(
    // 整理试验台明确开刮削：生产默认是关（2026-12-11 手动
    // 启动批），试验台不跟默认走。
    autoScrape: true,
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
    siteRate: const {'fake': (minInterval: Duration.zero, maxRetries: 0)},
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

const _actressMeta = PanScrapedMeta(
  title: '作品标题',
  cover: 'https://img.example/c.jpg',
  code: 'IPX-123',
  actresses: ['三上悠亚', '明日花'],
  sourceSite: 'fake',
);

const _filmMeta = PanScrapedMeta(
  title: '某电影',
  cover: 'https://img.example/f.jpg',
  sourceSite: 'fake',
);

/// 队列试验台：假服务（番号型回女优元数据、影视型回无番
/// 号元数据）、记录型整理移动器、内存存储。
class _OrgRig {
  _OrgRig({
    bool organizeEnabled = true,
    PanOrganizeMoveResult Function()? moverBehavior,
    PanAutoQueueMemoryStore? stateStore,
  }) : moverBehavior = moverBehavior,
       stateStore = stateStore ?? PanAutoQueueMemoryStore() {
    cache = PanScrapeMemoryCache();
    adapter = _FakeAdapter((ctx) async {
      if (ctx.identity.kind == PanScrapeKind.film) return _filmMeta;
      return _actressMeta;
    });
    service = PanScrapeService(
      settings: _testSettings(),
      adapters: {'fake': adapter},
      cache: cache,
      sleeper: (_) async {},
    );
    queue = PanScrapeAutoQueue(
      service: service,
      lister: (providerId, folderId, page) async =>
          (files: const <CloudDriveFile>[], hasMore: false),
      rootFolderIdOf: (_) => 'root',
      disposalStore: PanAdDisposalMemoryStore(),
      stateStore: this.stateStore,
      adMover: ({required providerId, required fileId}) async {
        order.add('ad');
        final gate = adGate;
        if (gate != null) return gate.future;
        return true;
      },
      adRestorer:
          ({required providerId, required fileId, required targetFolderId}) async =>
              true,
      organizeMover:
          ({
            required providerId,
            required fileId,
            required anchorFolderId,
            required segments,
          }) async {
            order.add('organize');
            orgCalls.add((
              providerId: providerId,
              fileId: fileId,
              anchor: anchorFolderId,
              segments: segments,
            ));
            final behavior = moverBehavior;
            if (behavior != null) return behavior();
            return PanOrganizeMoveResult(
              moved: true,
              targetFolderId: 'dir-target',
              targetFolderPath: anchorFolderId.isEmpty
                  ? segments.join('/')
                  : '专辑/${segments.join('/')}',
              reason: '已移入',
            );
          },
      organizeStore: orgStore,
      organizeRestorer:
          ({required providerId, required fileId, required targetFolderId}) async {
            restoreCalls.add('$providerId|$fileId|$targetFolderId');
            return true;
          },
      organizeDelay: Duration.zero,
      organizeEnabled: organizeEnabled,
      sleeper: (_) async {},
      nowMs: () => 1000000,
    );
  }

  final PanOrganizeMoveResult Function()? moverBehavior;
  final PanAutoQueueMemoryStore stateStore;
  final orgStore = PanOrganizeMemoryStore();
  late final PanScrapeMemoryCache cache;
  late final _FakeAdapter adapter;
  late final PanScrapeService service;
  late final PanScrapeAutoQueue queue;
  final orgCalls =
      <
        ({
          String providerId,
          String fileId,
          String anchor,
          List<String> segments,
        })
      >[];
  final restoreCalls = <String>[];
  final order = <String>[];
  Completer<bool>? adGate;

  Future<void> start() async {
    await queue.restore();
    queue.onLoggedInProviders({'pan115'});
    await settle();
  }

  Future<void> offer(
    CloudDriveFile f, {
    String folderId = 'root',
    String folderName = '',
    String folderPath = '',
  }) async {
    queue.offerFiles(
      'pan115',
      folderId: folderId,
      folderName: folderName,
      folderPath: folderPath,
      files: [f],
    );
    await settle();
  }
}

/// 内存文件树桩 provider：按夹 id 维护子项，建夹/移动全
/// 记录，可注入移动失败。
class _TreeStubProvider extends CloudDriveProvider {
  @override
  String get id => 'stub';
  @override
  String get displayName => '桩网盘';
  @override
  String get appName => 'stub';
  @override
  String get rootFolderId => '0';

  final children = <String, List<CloudDriveFile>>{'0': []};
  final listCalls = <String>[];
  final createCalls = <({String parentId, String name, String createdId})>[];
  final moveCalls =
      <({CloudDriveFile file, String targetId, String? targetPath})>[];
  String? moveError;
  var _seq = 0;

  @override
  void Function(String, CloudCredentials)? onCredentialsRefreshed;
  @override
  void Function(String, String)? onSessionExpired;

  @override
  Future<QrLoginSession> startQrLogin(http.Client client) =>
      throw UnimplementedError();

  @override
  Future<QrPollResult> pollQrLogin(
    http.Client client,
    QrLoginSession session,
  ) => throw UnimplementedError();

  @override
  Future<CloudFolderPage> listFolder(
    http.Client client,
    CloudCredentials credentials,
    String folderId,
    int page,
  ) async {
    listCalls.add(folderId);
    return CloudFolderPage(files: children[folderId] ?? const [], hasMore: false);
  }

  @override
  Future<List<CloudDriveFile>> search(
    http.Client client,
    CloudCredentials credentials,
    String keyword,
    String folderId,
  ) => throw UnsupportedError('桩无搜索');

  @override
  Future<CloudDirectLink> directLink(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
  ) => throw UnimplementedError();

  @override
  Future<CloudDriveFile> createFolder(
    http.Client client,
    CloudCredentials credentials,
    String parentId,
    String name,
  ) async {
    final folder = CloudDriveFile(
      id: 'dir-${++_seq}',
      name: name,
      isFolder: true,
      kind: CloudFileKind.folder,
    );
    createCalls.add((parentId: parentId, name: name, createdId: folder.id));
    children[parentId] = [...(children[parentId] ?? const []), folder];
    children[folder.id] = [];
    return folder;
  }

  @override
  Future<void> moveFile(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
    String targetFolderId, {
    String? targetFolderPath,
  }) async {
    final error = moveError;
    if (error != null) throw CloudDriveException(error);
    moveCalls.add((file: file, targetId: targetFolderId, targetPath: targetFolderPath));
  }
}
