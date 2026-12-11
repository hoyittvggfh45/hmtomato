// 网盘刮削识别修复批（2026-12-11 用户真机报障）：
// 1. 带域名前缀的番号提不出来（madoubt.com 386839.xyz KAM-279
//    错提 COM-386839、odnbt.com@OFJE588 提不到）；
// 2. 纯女优名文件夹内的文件关联不到该女优、分类成「未识别」；
// 3. AV 文件夹详情页「暂无剧集」——夹内视频没当剧集列出来；
// 4. 刮到的条目没影片、不能播——光有标题没有可播地址算失败；
// 5. 广告刮进来——「開元棋牌.mp4」不该出现在影视列表里。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_cover_scrape.dart';
import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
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
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/film_detail_fill.dart';

class _NullAdapter extends PanScrapeAdapter {
  _NullAdapter(this._id);
  final String _id;
  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs[_id]!;
  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async => null;
}

PanScrapeService _service() => PanScrapeService(
  settings: PanScrapeDefaults.settings,
  adapters: {'local': _NullAdapter('local')},
  cache: PanScrapeMemoryCache(),
  sleeper: (_) async {},
);

class _StubProvider extends CloudDriveProvider {
  _StubProvider();
  final Map<String, List<CloudDriveFile>> folders = {};
  var throwOnList = false;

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
  Future<QrPollResult> pollQrLogin(http.Client client, QrLoginSession session) =>
      throw UnimplementedError();
  @override
  Future<CloudFolderPage> listFolder(
    http.Client client,
    CloudCredentials credentials,
    String folderId,
    int page,
  ) async {
    if (throwOnList) throw CloudDriveException('网盘接口 500');
    return CloudFolderPage(files: folders[folderId] ?? const [], hasMore: false);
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

Future<CloudDriveEngine> _engine(_StubProvider provider, Directory dir) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final store = CloudCredentialStore(prefs);
  await store.save(
    'stub',
    const CloudCredentials(fields: {'cookie': 'a=b'}, savedAtMs: 1),
  );
  return CloudDriveEngine(
    credentialStore: store,
    httpClient: http_testing.MockClient((_) async => http.Response('{}', 200)),
    showSuspectedAds: () => false,
    providers: {'stub': provider},
    catalogCacheDir: () async => dir,
  );
}

const _babFolder = CloudDriveFile(
  id: 'folder:BAB-188',
  name: 'BAB-188',
  isFolder: true,
  kind: CloudFileKind.folder,
);
const _babVideo1 = CloudDriveFile(
  id: 'v1',
  name: 'BAB-188.mp4',
  isFolder: false,
  kind: CloudFileKind.video,
  sizeBytes: 1500000000,
);
const _babVideo2 = CloudDriveFile(
  id: 'v2',
  name: 'BAB-188 1080p.mp4',
  isFolder: false,
  kind: CloudFileKind.video,
  sizeBytes: 2000000000,
);

void main() {
  group('域名前缀提码', () {
    test('madoubt.com 386839.xyz KAM-279 提 KAM-279，不提 COM-386839', () {
      expect(pan115ExtractCode('madoubt.com 386839.xyz KAM-279'), 'KAM-279');
      expect(panCoverExtractCode('madoubt.com 386839.xyz KAM-279'), 'KAM-279');
      expect(extractAvId(title: 'madoubt.com 386839.xyz KAM-279'), 'KAM-279');
      expect(
        resolveFilmCode(id: '', title: 'madoubt.com 386839.xyz KAM-279'),
        'KAM-279',
      );
      final id = panIdentify('madoubt.com 386839.xyz KAM-279');
      expect(id.kind, PanScrapeKind.coded);
      expect(id.code, 'KAM-279');
    });

    test('javkok.com@SNOS-397.mp4 提 SNOS-397（回归 guard）', () {
      expect(pan115ExtractCode('javkok.com@SNOS-397.mp4'), 'SNOS-397');
      expect(
        resolveFilmCode(id: '', title: 'javkok.com@SNOS-397.mp4'),
        'SNOS-397',
      );
      final id = panIdentify('javkok.com@SNOS-397.mp4');
      expect(id.kind, PanScrapeKind.coded);
      expect(id.code, 'SNOS-397');
    });

    test('odnbt.com@OFJE588 提 OFJE-588（连写番号）', () {
      expect(pan115ExtractCode('odnbt.com@OFJE588'), 'OFJE-588');
      expect(panCoverExtractCode('odnbt.com@OFJE588'), 'OFJE-588');
      final id = panIdentify('odnbt.com@OFJE588');
      expect(id.kind, PanScrapeKind.coded);
      expect(id.code, 'OFJE-588');
    });

    test('BAB-188 文件夹名提 BAB-188（回归 guard）', () {
      expect(panIdentify('BAB-188').code, 'BAB-188');
      expect(panIdentify('BAB-188').kind, PanScrapeKind.coded);
    });

    test('域名前缀剥掉后不误伤正常番号与影视名', () {
      expect(panIdentify('[hhd800.com] SSIS-001 1080p 中文字幕.mkv').code, 'SSIS-001');
      expect(panIdentify('流浪地球2.2023.2160p.WEB-DL.x265.mkv').kind, PanScrapeKind.film);
      expect(panIdentify('ssni00321.mp4').code, 'SSNI-00321');
    });
  });

  group('女优文件夹关联', () {
    test('女优文件夹内无码文件：链查不到也关联到该女优，不进未识别', () async {
      final outcome = await _service().scrape(
        panIdentify('odnbt.com@OFJE588'),
        itemKey: 'stub|v1',
        parentActressName: '瀬戸環奈',
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.actresses, contains('瀬戸環奈'));
      expect(outcome.categoryId, isNot('unidentified'));
    });

    test('女优文件夹内无番号文件：归女优作品分类，不进未识别', () async {
      final outcome = await _service().scrape(
        panIdentify('第1集.mp4'),
        itemKey: 'stub|v9',
        parentActressName: '瀬戸環奈',
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.actresses, contains('瀬戸環奈'));
      expect(outcome.categoryId, 'actress');
    });

    test('没有父女优时仍是未识别（不编造关联）', () async {
      final outcome = await _service().scrape(
        panIdentify('odnbt.com@OFJE588'),
        itemKey: 'stub|v1',
      );
      expect(outcome.categoryId, 'unidentified');
    });
  });

  group('文件夹详情剧集与可播', () {
    test('BAB-188 文件夹详情列出夹内视频当剧集，每集都能解出播放地址', () async {
      final dir = await Directory.systemTemp.createTemp('scrape_recog_a_');
      final provider = _StubProvider()
        ..folders['folder:BAB-188'] = [_babVideo1, _babVideo2];
      final engine = await _engine(provider, dir);
      engine.seedFileEntry('stub', _babFolder);
      const drama = Drama(
        id: 'stub:folder:BAB-188',
        source: 'cloud:stub',
        title: 'BAB-188',
        kind: 'folder',
      );
      final detail = await engine.detail(drama);
      expect(detail.episodes, hasLength(2));
      expect(detail.episodes.map((e) => e.id), containsAll(['v1', 'v2']));
      for (final episode in detail.episodes) {
        final plan = await engine.resolve(drama, episode);
        expect(plan.url, startsWith('https://cdn.example/'));
      }
      await dir.delete(recursive: true);
    });

    test('文件夹内广告视频不进剧集', () async {
      final dir = await Directory.systemTemp.createTemp('scrape_recog_b_');
      final ad = const CloudDriveFile(
        id: 'ad1',
        name: '開元棋牌.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
        sizeBytes: 3300000,
      );
      final provider = _StubProvider()
        ..folders['folder:BAB-188'] = [_babVideo1, ad];
      final engine = await _engine(provider, dir);
      engine.seedFileEntry('stub', _babFolder);
      const drama = Drama(
        id: 'stub:folder:BAB-188',
        source: 'cloud:stub',
        title: 'BAB-188',
        kind: 'folder',
      );
      final detail = await engine.detail(drama);
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.id, 'v1');
      await dir.delete(recursive: true);
    });

    test('文件夹取子项失败时不炸、如实报原因', () async {
      final dir = await Directory.systemTemp.createTemp('scrape_recog_c_');
      final provider = _StubProvider()..throwOnList = true;
      final engine = await _engine(provider, dir);
      engine.seedFileEntry('stub', _babFolder);
      const drama = Drama(
        id: 'stub:folder:BAB-188',
        source: 'cloud:stub',
        title: 'BAB-188',
        kind: 'folder',
      );
      final detail = await engine.detail(drama);
      expect(detail.episodes, isEmpty);
      expect(detail.warning, isNotEmpty);
      await dir.delete(recursive: true);
    });

    test('视频文件详情一集且可播（可播回归 guard）', () async {
      final dir = await Directory.systemTemp.createTemp('scrape_recog_d_');
      final provider = _StubProvider();
      final engine = await _engine(provider, dir);
      engine.seedFileEntry('stub', _babVideo1);
      const drama = Drama(
        id: 'stub:v1',
        source: 'cloud:stub',
        title: 'BAB-188.mp4',
      );
      final detail = await engine.detail(drama);
      expect(detail.episodes, hasLength(1));
      final plan = await engine.resolve(drama, detail.episodes.single);
      expect(plan.url, 'https://cdn.example/v1');
      await dir.delete(recursive: true);
    });
  });

  group('广告过滤', () {
    test('開元棋牌小视频判疑似广告', () {
      expect(
        scoreAdVideo(name: '開元棋牌.mp4', sizeBytes: 3300000).suspected,
        isTrue,
      );
      expect(
        scoreAdVideo(name: '博彩网站推广.mp4', sizeBytes: 10000000).suspected,
        isTrue,
      );
    });

    test('正常影片不误判：大片、带棋字的正常标题', () {
      expect(
        scoreAdVideo(
          name: 'madoubt.com 386839.xyz KAM-279',
          sizeBytes: 5400000000,
        ).suspected,
        isFalse,
      );
      expect(
        scoreAdVideo(name: '棋逢对手.2023.1080p.mkv', sizeBytes: 3000000000)
            .suspected,
        isFalse,
      );
    });

    test('墙上广告关键词条目不进影视分组，进广告组', () {
      final wall = buildPanMediaWall(
        records: {
          'stub|ad1': const PanScrapeCacheRecord(
            atMs: 2,
            identityKey: 'film:開元棋牌',
            fileName: '開元棋牌.mp4',
          ),
          'stub|v1': const PanScrapeCacheRecord(
            atMs: 1,
            identityKey: 'code:BAB-188',
            meta: PanScrapedMeta(title: 'BAB-188', cover: 'c', poster: 'p'),
            fileName: 'BAB-188.mp4',
          ),
        },
        providerScope: {'stub'},
      );
      expect(wall.ads.map((e) => e.itemKey), contains('stub|ad1'));
      expect(
        wall.groups.expand((g) => g.entries).map((e) => e.itemKey),
        isNot(contains('stub|ad1')),
      );
      expect(wall.unidentified.map((e) => e.itemKey), isNot(contains('stub|ad1')));
      expect(
        wall.groups.expand((g) => g.entries).map((e) => e.itemKey),
        contains('stub|v1'),
      );
    });
  });

  group('广告域名文件名（2026-12-11 xuu62.com.mp4 报障）', () {
    test('根因钉死：域名剥完剩空、提不到码、落 film，旧评分单信号不判', () {
      // 提码路只剥域名不拦文件：剥完剩 '.mp4'，提不到番号。
      expect(panStripAdDomains('xuu62.com.mp4'), '.mp4');
      expect(pan115ExtractCode('xuu62.com.mp4'), isNull);
      // 识别路：无码无 cid，落 film 型（不是广告型）。
      expect(panIdentify('xuu62.com.mp4').kind, PanScrapeKind.film);
      // 旧疑似评分要名字＋大小/时长两个信号：大小未知或偏大时
      // 名字 1 分也判不出——这就是它混进剧集第 1 集的原因。
      expect(
        scoreAdVideo(name: 'xuu62.com.mp4', sizeBytes: 0).suspected,
        isFalse,
      );
      expect(
        scoreAdVideo(name: 'xuu62.com.mp4', sizeBytes: 100 * 1024 * 1024)
            .suspected,
        isFalse,
      );
    });

    test('xuu62.com.mp4 类域名文件命中，各种写法都算', () {
      expect(panNameIsAdDomainFile('xuu62.com.mp4'), isTrue);
      expect(panNameIsAdDomainFile('www.xuu62.com.mp4'), isTrue);
      expect(panNameIsAdDomainFile('XUU62.COM.MP4'), isTrue);
      expect(panNameIsAdDomainFile('xuu62.com.cn.mp4'), isTrue);
      expect(panNameIsAdDomainFile('xuu62.com.xyz.mkv'), isTrue);
      expect(panNameIsAdDomainFile('xuu62.com'), isTrue);
    });

    test('正片保留：番号片、@域名正片、域名前缀真番号都不命中', () {
      expect(panNameIsAdDomainFile('same-044.mp4'), isFalse);
      expect(panNameIsAdDomainFile('SAME-044.mp4'), isFalse);
      expect(panNameIsAdDomainFile('odnbt.com@OFJE588.mp4'), isFalse);
      expect(panNameIsAdDomainFile('javkok.com@SNOS-397.mp4'), isFalse);
      expect(
        panNameIsAdDomainFile('madoubt.com 386839.xyz KAM-279.mp4'),
        isFalse,
      );
      expect(panNameIsAdDomainFile('棋逢对手.2023.1080p.mkv'), isFalse);
      expect(panNameIsAdDomainFile('my.movie.mp4'), isFalse);
      expect(panNameIsAdDomainFile('com.mp4'), isFalse);
      expect(panNameIsAdDomainFile('192.168.1.1.mp4'), isFalse);
      // 提码口径不回退：@域名正片仍提得到码。
      expect(pan115ExtractCode('odnbt.com@OFJE588.mp4'), 'OFJE-588');
      expect(pan115ExtractCode('javkok.com@SNOS-397.mp4'), 'SNOS-397');
    });

    test('开元棋牌旧口径不回退：关键词路仍判，域名路不抢', () {
      expect(panNameHasAdKeyword('開元棋牌.mp4'), isTrue);
      expect(panNameIsAdDomainFile('開元棋牌.mp4'), isFalse);
    });

    test('墙上域名文件条目进广告组，正片同夹保留', () {
      final wall = buildPanMediaWall(
        records: {
          'stub|ad2': const PanScrapeCacheRecord(
            atMs: 3,
            identityKey: 'film:xuu62.com.mp4',
            fileName: 'xuu62.com.mp4',
          ),
          'stub|ad1': const PanScrapeCacheRecord(
            atMs: 2,
            identityKey: 'film:開元棋牌',
            fileName: '開元棋牌.mp4',
          ),
          'stub|v1': const PanScrapeCacheRecord(
            atMs: 1,
            identityKey: 'code:SAME-044',
            meta: PanScrapedMeta(title: 'SAME-044', cover: 'c', poster: 'p'),
            fileName: 'same-044.mp4',
          ),
        },
        providerScope: {'stub'},
      );
      expect(
        wall.ads.map((e) => e.itemKey),
        containsAll(['stub|ad2', 'stub|ad1']),
      );
      expect(
        wall.groups.expand((g) => g.entries).map((e) => e.itemKey),
        isNot(contains('stub|ad2')),
      );
      expect(wall.unidentified.map((e) => e.itemKey), isNot(contains('stub|ad2')));
      expect(
        wall.groups.expand((g) => g.entries).map((e) => e.itemKey),
        contains('stub|v1'),
      );
    });

    test('SAME-044 文件夹详情：域名广告 mp4 不进剧集，正片只剩 1 集', () async {
      final dir = await Directory.systemTemp.createTemp('scrape_admp4_a_');
      // 50MB：旧评分名字 1 分＋大小 1 分仍不到 2 分，旧门拦不住，
      // 新域名门必须拦。
      const ad = CloudDriveFile(
        id: 'ad1',
        name: 'xuu62.com.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
        sizeBytes: 50000000,
      );
      const main = CloudDriveFile(
        id: 's1',
        name: 'same-044.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
        sizeBytes: 1500000000,
      );
      final provider = _StubProvider()
        ..folders['folder:SAME-044'] = [ad, main];
      final engine = await _engine(provider, dir);
      engine.seedFileEntry(
        'stub',
        const CloudDriveFile(
          id: 'folder:SAME-044',
          name: 'SAME-044',
          isFolder: true,
          kind: CloudFileKind.folder,
        ),
      );
      const drama = Drama(
        id: 'stub:folder:SAME-044',
        source: 'cloud:stub',
        title: 'SAME-044',
        kind: 'folder',
      );
      final detail = await engine.detail(drama);
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.id, 's1');
      expect(detail.episodes.single.title, 'same-044.mp4');
      await dir.delete(recursive: true);
    });
  });

  group('广告类扩展名与非视频分流（2026-12-11 txt/html/apk 报障）', () {
    test('txt/html/apk/exe 进广告组，不论有没有 meta', () {
      final wall = buildPanMediaWall(
        records: {
          'stub|t1': const PanScrapeCacheRecord(
            atMs: 4,
            identityKey: 'film:game-promo',
            meta: PanScrapedMeta(title: '游戏推广', cover: 'c', poster: 'p'),
            fileName: 'game-promo.txt',
          ),
          'stub|t2': const PanScrapeCacheRecord(
            atMs: 3,
            identityKey: 'film:promo-page',
            fileName: 'promo-page.html',
          ),
          'stub|t3': const PanScrapeCacheRecord(
            atMs: 2,
            identityKey: 'film:game-apk',
            meta: PanScrapedMeta(title: '游戏', cover: 'c', poster: 'p'),
            fileName: 'game.apk',
          ),
          'stub|t4': const PanScrapeCacheRecord(
            atMs: 1,
            identityKey: 'film:setup',
            fileName: 'setup.exe',
          ),
          'stub|v1': const PanScrapeCacheRecord(
            atMs: 5,
            identityKey: 'code:SAME-044',
            meta: PanScrapedMeta(title: 'SAME-044', cover: 'c', poster: 'p'),
            fileName: 'same-044.mp4',
          ),
        },
        providerScope: {'stub'},
      );
      final filmKeys =
          wall.groups.expand((g) => g.entries).map((e) => e.itemKey);
      expect(
        wall.ads.map((e) => e.itemKey),
        containsAll(['stub|t1', 'stub|t2', 'stub|t3', 'stub|t4']),
      );
      for (final key in ['stub|t1', 'stub|t2', 'stub|t3', 'stub|t4']) {
        expect(filmKeys, isNot(contains(key)));
        expect(wall.unidentified.map((e) => e.itemKey), isNot(contains(key)));
      }
      expect(filmKeys, contains('stub|v1'));
    });

    test('字幕/音频不是广告也不是影片，进其他组；文件夹原口径不动', () {
      final wall = buildPanMediaWall(
        records: {
          'stub|s1': const PanScrapeCacheRecord(
            atMs: 3,
            identityKey: 'code:SAME-044',
            meta: PanScrapedMeta(title: 'SAME-044', cover: 'c', poster: 'p'),
            fileName: 'SAME-044.srt',
          ),
          'stub|a1': const PanScrapeCacheRecord(
            atMs: 2,
            identityKey: 'film:song',
            meta: PanScrapedMeta(title: '歌', cover: 'c', poster: 'p'),
            fileName: 'song.mp3',
          ),
          'stub|f1': const PanScrapeCacheRecord(
            atMs: 1,
            identityKey: 'code:BAB-188',
            meta: PanScrapedMeta(title: 'BAB-188', cover: 'c', poster: 'p'),
            fileName: 'BAB-188',
          ),
        },
        providerScope: {'stub'},
      );
      final filmGroups =
          wall.groups.where((g) => g.id != panMediaWallOtherGroupId);
      final filmKeys =
          filmGroups.expand((g) => g.entries).map((e) => e.itemKey);
      final other = wall.groups
          .where((g) => g.id == panMediaWallOtherGroupId)
          .expand((g) => g.entries)
          .map((e) => e.itemKey);
      expect(other, containsAll(['stub|s1', 'stub|a1']));
      expect(wall.ads.map((e) => e.itemKey), isNot(contains('stub|s1')));
      expect(wall.ads.map((e) => e.itemKey), isNot(contains('stub|a1')));
      expect(filmKeys, isNot(contains('stub|s1')));
      expect(filmKeys, isNot(contains('stub|a1')));
      // 文件夹（无扩展名）原口径：仍进影视分组。
      expect(filmKeys, contains('stub|f1'));
    });

    test('同钥匙撞上：新字幕不顶掉旧正片，影视分组留正片', () {
      final wall = buildPanMediaWall(
        records: {
          'stub|v1': const PanScrapeCacheRecord(
            atMs: 1,
            identityKey: 'code:SAME-044',
            meta: PanScrapedMeta(title: 'SAME-044', cover: 'c', poster: 'p'),
            fileName: 'same-044.mp4',
          ),
          'stub|s1': const PanScrapeCacheRecord(
            atMs: 9,
            identityKey: 'code:SAME-044',
            meta: PanScrapedMeta(title: 'SAME-044', cover: 'c', poster: 'p'),
            fileName: 'SAME-044.srt',
          ),
        },
        providerScope: {'stub'},
      );
      final filmGroups =
          wall.groups.where((g) => g.id != panMediaWallOtherGroupId);
      final filmKeys =
          filmGroups.expand((g) => g.entries).map((e) => e.itemKey);
      expect(filmKeys, contains('stub|v1'));
      expect(filmKeys, isNot(contains('stub|s1')));
    });
  });
}
