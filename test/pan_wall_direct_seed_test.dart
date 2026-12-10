// 海报墙点卡直达种子（2026-11-30 镜像批件①）：
// 刮削记录带原始文件名 → 墙条目透传 → 客户端种子口 →
// 引擎预置后 detail/resolve 冷开命中，不再依赖实时列表
// 回填；老记录（无文件名）JSON 兼容。
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_client.dart';
import 'package:fqapp/cloud_drive/cloud_drive_engine.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this.result);
  final PanScrapedMeta? result;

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
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async => result;
}

PanScrapeService _service(PanScrapedMeta? result, PanScrapeCache cache) {
  final d = PanScrapeDefaults.settings;
  final settings = PanScrapeSettings(
    autoScrape: d.autoScrape,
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
  return PanScrapeService(
    settings: settings,
    adapters: {'fake': _FakeAdapter(result)},
    cache: cache,
    sleeper: (_) async {},
  );
}

const _meta = PanScrapedMeta(
  title: '刮到的标题',
  cover: 'https://img.example/c.jpg',
  code: 'IPX-001',
  sourceSite: 'fake',
);

/// 记录种子调用的假网关。
class _SeedGateway implements CloudCatalogGateway {
  CloudDriveFile? seededFile;
  String? seededProvider;
  var seedResult = true;

  @override
  Future<CatalogPage> catalog({
    required String source,
    required int page,
    required String query,
    required String category,
  }) async => CatalogPage(const []);

  @override
  Future<DramaDetail> detail(Drama drama) => throw UnimplementedError();

  @override
  Future<PlaybackPlan> resolve(Drama drama, Episode episode) =>
      throw UnimplementedError();

  @override
  Future<bool> seedFileEntry({
    required String providerId,
    required CloudDriveFile file,
  }) async {
    seededProvider = providerId;
    seededFile = file;
    return seedResult;
  }
}

/// 桩 provider：directLink 只认 file.id 回固定直链。
class _StubProvider extends CloudDriveProvider {
  @override
  String get id => 'stub';
  @override
  String get displayName => '桩网盘';
  @override
  String get appName => 'stub';
  @override
  String get rootFolderId => '0';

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
  ) async => const CloudFolderPage(files: [], hasMore: false);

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
  ) async => CloudDirectLink(url: 'https://cdn.example/${file.id}');

  @override
  Future<CloudDriveFile> createFolder(
    http.Client client,
    CloudCredentials credentials,
    String parentId,
    String name,
  ) => throw UnimplementedError();

  @override
  Future<void> moveFile(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
    String targetFolderId, {
    String? targetFolderPath,
  }) => throw UnimplementedError();
}

void main() {
  group('刮削记录带文件名', () {
    test('JSON 往返：带 fn 读回一致；空文件名不写 fn、老记录读回为空', () {
      const withName = PanScrapeCacheRecord(
        atMs: 5,
        identityKey: 'code:IPX-001',
        meta: _meta,
        fileName: 'IPX-001.mp4',
      );
      final json = withName.toJson();
      expect(json['fn'], 'IPX-001.mp4');
      expect(PanScrapeCacheRecord.fromJson(json).fileName, 'IPX-001.mp4');

      const noName = PanScrapeCacheRecord(
        atMs: 5,
        identityKey: 'code:IPX-001',
        meta: _meta,
      );
      expect(noName.toJson().containsKey('fn'), isFalse);
      // 老记录（没有 fn 键）读回为空串，不炸。
      final legacy = PanScrapeCacheRecord.fromJson({
        'at': 5,
        'idk': 'code:IPX-001',
        'meta': _meta.toJson(),
      });
      expect(legacy.fileName, '');
    });

    test('服务写记录：正负结果都带原始文件名', () async {
      final cache = PanScrapeMemoryCache();
      final okService = _service(_meta, cache);
      await okService.scrape(
        panIdentify('IPX-001.mp4'),
        itemKey: 'pan115|pan115:f1',
      );
      final positive = await cache.byItem('pan115|pan115:f1');
      expect(positive?.fileName, 'IPX-001.mp4');
      expect(positive?.meta, isNotNull);

      final negService = _service(null, cache);
      await negService.scrape(
        panIdentify('ZZZ-999.mkv'),
        itemKey: 'pan115|pan115:f2',
      );
      final negative = await cache.byItem('pan115|pan115:f2');
      expect(negative?.meta, isNull);
      expect(negative?.fileName, 'ZZZ-999.mkv');
    });
  });

  group('墙条目透传文件名', () {
    test('buildPanMediaWall：条目带出记录的文件名', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|pan115:f1': const PanScrapeCacheRecord(
            atMs: 10,
            identityKey: 'code:IPX-001',
            meta: _meta,
            fileName: 'IPX-001.mp4',
          ),
        },
        providerScope: {'pan115'},
      );
      final entry = data.recent.single;
      expect(entry.fileName, 'IPX-001.mp4');
      expect(entry.itemId, 'pan115:f1');
    });

    test('buildPanContinueWatching：从刮削记录借文件名', () {
      final entries = buildPanContinueWatching(
        history: const [
          {
            'id': 'cloud:pan115:f1',
            'title': '历史标题',
            'cover': '',
            'position': 600,
            'duration': 3600,
            'time': 100,
          },
        ],
        providerScope: {'pan115'},
        scrapedByItemKey: {
          'pan115|cloud:pan115:f1': const PanMediaWallEntry(
            itemKey: 'pan115|cloud:pan115:f1',
            providerId: 'pan115',
            itemId: 'cloud:pan115:f1',
            identityKey: 'code:IPX-001',
            categoryId: 'coded',
            title: '刮到的标题',
            cover: 'https://img.example/c.jpg',
            backdrop: '',
            rating: '',
            year: '',
            atMs: 1,
            scraped: true,
            isFolder: false,
            fileName: 'IPX-001.mp4',
          ),
        },
      );
      expect(entries.single.fileName, 'IPX-001.mp4');
    });
  });

  group('客户端种子口', () {
    test('seedFileEntry：按文件名定 kind 拼文件种给网关', () async {
      final gateway = _SeedGateway();
      final client = CloudDriveContentClient(
        providerId: 'baidu',
        gateway: gateway,
      );
      final ok = await client.seedFileEntry(
        fileId: '12345',
        fileName: '某片.mkv',
      );
      expect(ok, isTrue);
      expect(gateway.seededProvider, 'baidu');
      expect(gateway.seededFile?.id, '12345');
      expect(gateway.seededFile?.name, '某片.mkv');
      expect(gateway.seededFile?.kind, CloudFileKind.video);
      expect(gateway.seededFile?.isFolder, isFalse);
    });

    test('seedFileEntry：文件名为空回 false、不打网关；网关回 false 透传', () async {
      final gateway = _SeedGateway();
      final client = CloudDriveContentClient(
        providerId: 'baidu',
        gateway: gateway,
      );
      expect(
        await client.seedFileEntry(fileId: '12345', fileName: ''),
        isFalse,
      );
      expect(gateway.seededFile, isNull);
      gateway.seedResult = false;
      expect(
        await client.seedFileEntry(fileId: '12345', fileName: '某片.mkv'),
        isFalse,
      );
    });
  });

  group('引擎预置入口', () {
    late CloudDriveEngine engine;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CloudCredentialStore(prefs);
      await store.save(
        'stub',
        const CloudCredentials(fields: {'cookie': 'a=b'}, savedAtMs: 1),
      );
      engine = CloudDriveEngine(
        credentialStore: store,
        httpClient: http_testing.MockClient(
          (_) async => http.Response('{}', 200),
        ),
        showSuspectedAds: () => false,
        providers: {'stub': _StubProvider()},
      );
    });

    test('seed 后 detail 命中、resolve 不再抛找不到', () async {
      const drama = Drama(
        id: 'stub:f1',
        source: 'cloud:stub',
        title: 'f1',
      );
      // 种之前：冷开未命中（既有口径）：三路恢复都找不回来，
      // 如实报找不到，不再谎称“已过期”。
      final before = await engine.detail(drama);
      expect(before.warning, contains('找不到该文件的信息'));
      expect(before.warning, isNot(contains('已过期')));
      await expectLater(
        engine.resolve(drama, Episode(const {'id': 'f1', 'title': 'x'}, 1)),
        throwsA(
          isA<AppFailure>().having(
            (e) => e.message,
            'message',
            contains('找不到该文件的信息'),
          ),
        ),
      );

      final seeded = engine.seedFileEntry(
        'stub',
        const CloudDriveFile(
          id: 'f1',
          name: '某片.mkv',
          isFolder: false,
          kind: CloudFileKind.video,
        ),
      );
      expect(seeded, isTrue);
      final detail = await engine.detail(drama);
      expect(detail.warning, isNot(contains('文件信息已过期')));
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.id, 'f1');
      final plan = await engine.resolve(
        drama,
        Episode(const {'id': 'f1', 'title': '某片.mkv'}, 1),
      );
      expect(plan.url, 'https://cdn.example/f1');
    });

    test('seed 不覆盖已有真身；未知网盘回 false', () async {
      expect(
        engine.seedFileEntry(
          'nope',
          const CloudDriveFile(
            id: 'f1',
            name: '某片.mkv',
            isFolder: false,
            kind: CloudFileKind.video,
          ),
        ),
        isFalse,
      );
      engine.seedFileEntry(
        'stub',
        const CloudDriveFile(
          id: 'f2',
          name: '第一版.mkv',
          isFolder: false,
          kind: CloudFileKind.video,
        ),
      );
      // 同 id 再种不同名：不覆盖，详情里仍是第一版。
      engine.seedFileEntry(
        'stub',
        const CloudDriveFile(
          id: 'f2',
          name: '第二版.mkv',
          isFolder: false,
          kind: CloudFileKind.video,
        ),
      );
      final detail = await engine.detail(
        const Drama(id: 'stub:f2', source: 'cloud:stub', title: 'f2'),
      );
      expect(detail.episodes.single.title, '第一版.mkv');
    });
  });
}
