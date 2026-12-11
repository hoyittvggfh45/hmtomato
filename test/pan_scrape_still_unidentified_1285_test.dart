/// 女优名文件夹仍未识别定根批（2026-12-11 17:56 用户报障）：
/// 12.83 服务层修了 film 负否决＋女优匹配、12.84 修了换库旧连接，
/// 但真机 12.84 上大橋未久、涼森れむ等 12 个女优名文件夹仍在
/// 「未识别」里。
///
/// 定根：掉链点在自动队列，不在服务层——这些夹 12.83 之前已按
/// film 刮成负记录、已办指纹账（_doneFp，落盘
/// fanren_pan_scrape_auto_queue_v1）也已记下；此后每一轮发现
/// 都在 offerFiles 被指纹跳过，scrape() 根本没被调，服务层的
/// film 负否决与女优匹配、12.84 的换库指纹守卫全都跑不到，墙
/// 上就一直挂着旧的 film 钥匙负记录。
/// 修法：已办指纹账加识别代际戳（kPanScrapeRecognitionEpoch）：
/// 代际变了旧账整批失效、下一轮重喂一次（刮削缓存本身不动：
/// 正记录走缓存不打站；负记录按现行逻辑重判）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_actress.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

Future<void> settle([int turns = 80]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// 试验台明确开刮削：生产默认是关（2026-12-11 手动启动批），
/// 试验台不跟默认走（同 manual_start 批的 opt-in 口径）。
PanScrapeSettings _testSettings() =>
    PanScrapeDefaults.settings.copyWith(autoScrape: true);

CloudDriveFile folderFile(String id, String name) => CloudDriveFile(
  id: id,
  name: name,
  isFolder: true,
  kind: CloudFileKind.folder,
  sizeBytes: 100,
  modifiedMs: 1,
);

class _NullAdapter extends PanScrapeAdapter {
  var calls = 0;

  @override
  PanScrapeSiteSpec get spec => const PanScrapeSiteSpec(
    id: 'tmdb',
    name: '假 TMDB',
    kinds: {PanScrapeKind.film},
    fields: {'title', 'cover'},
    method: 'api',
  );

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    calls++;
    return null;
  }
}

/// 截图里的 12 个女优名文件夹（2026-12-11 17:54 真机，未识别筛子下）。
const _inLibrary = [
  '大橋未久',
  '涼森れむ',
  '新ありな',
  '田中レモン',
  '三浦步美',
  '波多野結衣',
  '加藤あやの',
  '倉木華',
];

/// 库里没有的：トニー大木（男优）、鮫島（裸姓）、野島誠（男优）、
/// 細田あつし（男优）——如实留在未识别，不编造。
const _notInLibrary = ['トニー大木', '鮫島', '野島誠', '細田あつし'];

const _allNames = [..._inLibrary, ..._notInLibrary];

void main() {
  group('识别代际戳：旧已办账失效', () {
    test('Prefs store：落盘写当代际戳，旧账（无 epoch 键）读作 0', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PanAutoQueuePrefsStore();
      await store.save(
        pending: const [],
        disposals: const [],
        organizes: const [],
        done: const {'k': 'v'},
      );
      final loaded = await store.load();
      expect(loaded.epoch, kPanScrapeRecognitionEpoch);
      expect(loaded.done, {'k': 'v'});
      // 模拟 12.84 及以前的旧账：手写一条没有 epoch 键的 JSON。
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        PanAutoQueuePrefsStore.storageKey,
        jsonEncode({'done': {'k': 'v'}}),
      );
      final old = await store.load();
      expect(old.epoch, 0);
      expect(old.done, {'k': 'v'});
    });

    test('内存 store：save 写当代际，load 原样读回', () async {
      final store = PanAutoQueueMemoryStore();
      store.savedEpoch = 0;
      store.savedDone = {'k': 'v'};
      expect((await store.load()).epoch, 0);
      await store.save(
        pending: const [],
        disposals: const [],
        organizes: const [],
        done: const {'k': 'v'},
      );
      final loaded = await store.load();
      expect(loaded.epoch, kPanScrapeRecognitionEpoch);
      expect(loaded.done, {'k': 'v'});
    });
  });

  group('队列层：旧账女优名文件夹重喂一次', () {
    const fixedNow = 1000000;
    late PanScrapeMemoryCache cache;
    late PanAutoQueueMemoryStore stateStore;
    late _NullAdapter tmdb;
    var matcherCalls = 0;

    PanActressNameMatcher folderMatcher() {
      final covers = {
        for (final n in _inLibrary)
          n: 'https://example.invalid/cover/$n.jpg',
      };
      final avatars = {
        for (final n in _inLibrary)
          n: 'https://example.invalid/avatar/$n.jpg',
      };
      return PanActressNameMatcher(
        localLookup: (candidates) async {
          matcherCalls++;
          for (final c in candidates) {
            final cover = covers[c];
            if (cover != null) {
              return PanActressMatch(
                canonicalName: c,
                cover: cover,
                avatar: '',
                sourceSite: 'actress-db',
              );
            }
          }
          return null;
        },
        javdbLookup: (_, _) async => null,
        avatarLookup: (name) async => avatars[name] ?? '',
      );
    }

    PanScrapeAutoQueue buildQueue({required int savedEpoch}) {
      final service = PanScrapeService(
        settings: _testSettings(),
        adapters: {'tmdb': tmdb},
        cache: cache,
        actressMatcher: folderMatcher(),
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
      final pages = <String, Map<int, ({List<CloudDriveFile> files, bool hasMore})>>{
        'pan115|root': {
          1: (
            files: [
              for (var i = 0; i < _allNames.length; i++)
                folderFile('f$i', _allNames[i]),
            ],
            hasMore: false,
          ),
        },
      };
      return PanScrapeAutoQueue(
        service: service,
        lister: (providerId, folderId, page) async =>
            pages['$providerId|$folderId']?[page] ??
            (files: const <CloudDriveFile>[], hasMore: false),
        rootFolderIdOf: (_) => 'root',
        disposalStore: PanAdDisposalMemoryStore(),
        stateStore: stateStore,
        adMover: ({required providerId, required fileId}) async => true,
        adRestorer:
            ({required providerId, required fileId, required targetFolderId}) async =>
                true,
        sleeper: (_) async {},
        nowMs: () => fixedNow,
        backoffs: const [
          Duration(milliseconds: 10),
          Duration(milliseconds: 20),
          Duration(milliseconds: 30),
        ],
        pageDelay: Duration.zero,
        pageRetryDelay: Duration.zero,
      );
    }

    /// 模拟 12.83 之前的真机状态：12 个夹都按 film 刮成负记录
    /// （film 钥匙），已办指纹账也已记下；旧账没有代际戳。
    Future<void> seedOldState() async {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
      stateStore = PanAutoQueueMemoryStore();
      stateStore.savedEpoch = 0;
      for (var i = 0; i < _allNames.length; i++) {
        final name = _allNames[i];
        final file = folderFile('f$i', name);
        final itemKey = panAutoItemKey('pan115', 'f$i');
        await cache.put(
          itemKey,
          'film:$name||',
          null,
          fileName: name,
          reason: '片名在影视库查不到：$name',
        );
        stateStore.savedDone[itemKey] = panAutoFingerprint('pan115', file);
      }
    }

    Future<void> runRound(PanScrapeAutoQueue queue) async {
      await queue.restore();
      queue.onLoggedInProviders({'pan115'});
      for (var i = 0; i < 120; i++) {
        await settle(10);
        final p = queue.progress.value['pan115'];
        if (p != null && p.scrapeDone == _allNames.length) break;
      }
      expect(
        queue.progress.value['pan115']?.scrapeDone,
        _allNames.length,
        reason: '12 个夹首轮都应办完',
      );
    }

    setUp(() {
      tmdb = _NullAdapter();
      matcherCalls = 0;
    });

    test('旧账（epoch 0）：12 个夹重喂，8 个命中进女优作品、4 个如实留未识别', () async {
      await seedOldState();
      final queue = buildQueue(savedEpoch: 0);
      await runRound(queue);

      // 女优匹配跑到了——不是指纹跳过：12 个夹各打一次。
      expect(matcherCalls, _allNames.length);

      final records = await cache.allRecords();
      final wall = buildPanMediaWall(
        records: records,
        providerScope: {'pan115'},
      );
      final actressGroup = wall.groups.where((g) => g.id == 'actress');
      expect(actressGroup.length, 1);
      final actressTitles = {
        for (final e in actressGroup.single.entries) e.title,
      };
      expect(actressTitles, _inLibrary.toSet());
      // 命中夹：封面取女优头像。
      for (final e in actressGroup.single.entries) {
        expect(
          e.cover,
          'https://example.invalid/avatar/${e.title}.jpg',
          reason: '${e.title} 卡面应用女优头像',
        );
      }
      // 没命中夹：仍在未识别，但钥匙已是 actress 钥匙（重判过，
      // 不是旧 film 钥匙），原因写清演员库查不到。
      expect(
        {for (final e in wall.unidentified) e.title},
        _notInLibrary.toSet(),
      );
      for (var i = 0; i < _allNames.length; i++) {
        final name = _allNames[i];
        if (_notInLibrary.contains(name)) {
          final record = records[panAutoItemKey('pan115', 'f$i')]!;
          expect(record.isNegative, isTrue);
          expect(record.identityKey, panIdentify(name).stableKey);
          expect(record.identityKey, startsWith('actress:'));
          expect(record.reason, contains('演员库'));
        }
      }
      // 命中夹的旧 film 负记录已被新 actress 正记录覆盖（同一条目键）。
      for (var i = 0; i < _inLibrary.length; i++) {
        final name = _inLibrary[i];
        final record = records[panAutoItemKey('pan115', 'f$i')]!;
        expect(record.isNegative, isFalse);
        expect(record.identityKey, panIdentify(name).stableKey);
        expect(record.meta!.actresses, [name]);
      }
    });

    test('同代账（epoch 当前）：旧账认住，12 个夹不再重喂', () async {
      await seedOldState();
      stateStore.savedEpoch = kPanScrapeRecognitionEpoch;
      final queue = buildQueue(savedEpoch: kPanScrapeRecognitionEpoch);
      await queue.restore();
      queue.onLoggedInProviders({'pan115'});
      await settle(100);
      // 一个都没重喂：女优匹配一次没打。
      expect(matcherCalls, 0);
      final records = await cache.allRecords();
      final wall = buildPanMediaWall(
        records: records,
        providerScope: {'pan115'},
      );
      expect(wall.unidentified.length, _allNames.length);
      expect(
        wall.groups.where((g) => g.id == 'actress'),
        isEmpty,
        reason: '同代账下旧 film 负记录原样留在未识别',
      );
    });
  });

  group('换库后负缓存复核：本地优先（2026-12-11 追补令）', () {
    const fixedNow = 2000000;
    late PanScrapeMemoryCache cache;
    late _NullAdapter tmdb;
    late _LocalHitAdapter localAdapter;
    var dbChanged = false;
    var localCalls = 0;
    var javdbCalls = 0;

    PanActressNameMatcher testMatcher({
      Set<String> localHits = const {'大橋未久'},
      bool javdbHits = false,
    }) {
      return PanActressNameMatcher(
        localLookup: (candidates) async {
          localCalls++;
          for (final c in candidates) {
            if (localHits.contains(c)) {
              return PanActressMatch(
                canonicalName: c,
                cover: 'https://example.invalid/cover/$c.jpg',
                avatar: 'https://example.invalid/avatar/$c.jpg',
                sourceSite: 'actress-db',
              );
            }
          }
          return null;
        },
        javdbLookup: (name, keys) async {
          javdbCalls++;
          if (javdbHits) {
            return PanActressMatch(
              canonicalName: name,
              cover: 'https://example.invalid/javdb/$name.jpg',
              avatar: '',
              sourceSite: 'javdb',
            );
          }
          return null;
        },
        avatarLookup: (name) async => '',
      );
    }

    PanScrapeService buildService({PanActressNameMatcher? matcher}) {
      return PanScrapeService(
        settings: _testSettings(),
        adapters: {'local': localAdapter, 'tmdb': tmdb},
        cache: cache,
        actressMatcher: matcher ?? testMatcher(),
        localDbChangedSince: (_) async => dbChanged,
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
    }

    setUp(() {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
      tmdb = _NullAdapter();
      localAdapter = _LocalHitAdapter();
      dbChanged = false;
      localCalls = 0;
      javdbCalls = 0;
    });

    test('女优名：库换过＋本地命中→覆盖旧负回正，不问 JavDB、不走影视链', () async {
      dbChanged = true;
      const itemKey = 'pan115|folder:f0';
      await cache.put(
        itemKey,
        'actress:大橋未久',
        null,
        fileName: '大橋未久',
        reason: '演员库查不到',
      );
      final outcome = await buildService().scrape(
        panIdentify('大橋未久'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.title, '大橋未久');
      expect(outcome.meta!.sourceSite, 'actress-db');
      expect(outcome.categoryId, 'actress');
      expect(outcome.fromCache, isFalse);
      expect(outcome.visitedSites, ['actress:actress-db']);
      expect(localCalls, 1);
      expect(javdbCalls, 0, reason: '本地命中不走在线');
      expect(tmdb.calls, 0, reason: '本地命中不走影视链');
      // 旧负已被正记录覆盖（同一条目键）。
      final record = (await cache.allRecords())[itemKey]!;
      expect(record.isNegative, isFalse);
      expect(record.identityKey, 'actress:大橋未久');
    });

    test('女优名：库没换过→旧负照认，本地一次不问', () async {
      dbChanged = false;
      const itemKey = 'pan115|folder:f0';
      await cache.put(
        itemKey,
        'actress:大橋未久',
        null,
        fileName: '大橋未久',
        reason: '演员库查不到',
      );
      final outcome = await buildService().scrape(
        panIdentify('大橋未久'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNull);
      expect(outcome.fromCache, isTrue);
      expect(localCalls, 0);
      expect(javdbCalls, 0);
    });

    test('女优名：库换过但本地仍查不到→认旧负，JavDB 不重打', () async {
      dbChanged = true;
      const itemKey = 'pan115|folder:f0';
      await cache.put(
        itemKey,
        'actress:麻美ゆま',
        null,
        fileName: '麻美ゆま',
        reason: '演员库查不到',
      );
      // JavDB 那边其实能命中——复核只重查本地，命中不了
      // 也不许回头打 JavDB（在线侧写记录时已查过）。
      final outcome = await buildService(
        matcher: testMatcher(localHits: const {}, javdbHits: true),
      ).scrape(panIdentify('麻美ゆま'), itemKey: itemKey);
      expect(outcome.meta, isNull);
      expect(outcome.fromCache, isTrue);
      expect(localCalls, 1);
      expect(javdbCalls, 0);
      expect(tmdb.calls, 0);
    });

    test('女优名：film 负＋actress 负双记录时走 actress 关口复核', () async {
      dbChanged = true;
      const itemKey = 'pan115|folder:f0';
      await cache.put(
        itemKey,
        'film:大橋未久||',
        null,
        fileName: '大橋未久',
        reason: '片名在影视库查不到：大橋未久',
      );
      await cache.put(
        'pan115|folder:other',
        'actress:大橋未久',
        null,
        fileName: '大橋未久',
        reason: '演员库查不到',
      );
      final outcome = await buildService().scrape(
        panIdentify('大橋未久'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.sourceSite, 'actress-db');
      expect(outcome.categoryId, 'actress');
      expect(javdbCalls, 0);
    });

    test('番号：库换过＋本地命中→覆盖旧负回正，在线站一个不打', () async {
      dbChanged = true;
      const itemKey = 'pan115|file:same044';
      await cache.put(
        itemKey,
        'code:SAME-044',
        null,
        fileName: 'SAME-044',
        reason: '番号查不到',
      );
      final outcome = await buildService().scrape(
        panIdentify('SAME-044'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.title, 'SAME-044 作品');
      expect(outcome.meta!.sourceSite, 'local');
      expect(outcome.fromCache, isFalse);
      expect(outcome.visitedSites, ['local']);
      expect(localAdapter.calls, 1);
      expect(tmdb.calls, 0, reason: '本地命中不走在线');
      final record = (await cache.allRecords())[itemKey]!;
      expect(record.isNegative, isFalse);
    });

    test('番号：库没换过→旧负照认，local 适配器一次不调', () async {
      dbChanged = false;
      const itemKey = 'pan115|file:same044';
      await cache.put(
        itemKey,
        'code:SAME-044',
        null,
        fileName: 'SAME-044',
        reason: '番号查不到',
      );
      final outcome = await buildService().scrape(
        panIdentify('SAME-044'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNull);
      expect(outcome.fromCache, isTrue);
      expect(localAdapter.calls, 0);
    });

    test('生产缺省探针：测试环境无平台通道→探针失败回 false，旧负照认、不抛错', () async {
      const itemKey = 'pan115|folder:f0';
      await cache.put(
        itemKey,
        'actress:大橋未久',
        null,
        fileName: '大橋未久',
        reason: '演员库查不到',
      );
      final service = PanScrapeService(
        settings: _testSettings(),
        adapters: {'local': localAdapter, 'tmdb': tmdb},
        cache: cache,
        actressMatcher: testMatcher(),
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
      final outcome = await service.scrape(
        panIdentify('大橋未久'),
        itemKey: itemKey,
      );
      expect(outcome.meta, isNull);
      expect(outcome.fromCache, isTrue);
      expect(localCalls, 0);
    });
  });
}

/// 本地番号适配器假件：SAME-044 命中、其余查不到。
class _LocalHitAdapter extends PanScrapeAdapter {
  var calls = 0;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs['local']!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    calls++;
    if (ctx.identity.code == 'SAME-044') {
      return const PanScrapedMeta(
        title: 'SAME-044 作品',
        cover: 'https://example.invalid/same044.jpg',
        code: 'SAME-044',
        sourceSite: 'local',
      );
    }
    return null;
  }
}
