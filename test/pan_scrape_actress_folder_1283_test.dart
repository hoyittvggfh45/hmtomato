// 网盘刮削「女优名文件夹进未识别」批（2026-12-11 用户截图：
// 女优作品分类下选「未识别」筛子，里面还是 大橋未久／涼森れむ／
// 新ありな／田中レモン／トニー大木／鮫島 六个文件夹，全是单字占位封面）。
//
// 定根（核实结果，见本文件各组断言的注释）：
// - 文件夹名确实拿去比对了女优库——前台 _scrapeOne 与后台
//   _runJob 都走 panIdentify → actress 型 →
//   PanActressNameMatcher（本地库→JavDB），分型本身没错；
// - 6 个名字在库里的实况（两处真数据源头对过）：
//   * 本地库样例 test/fixtures/actress_sample.sql 的
//     index_categories（25,987 行）：大橋未久 206 部、
//     涼森れむ 190 部、新ありな 57 部、田中レモン 8 部，
//     写法与文件夹名一字不差；トニー大木 0 行；鮫島只
//     有鮫島のぞみ／鮫島るい（全名），裸姓 0 行；
//   * JavDB 后端真库（3,848 位女优）：大橋未久 id 1031、
//     涼森れむ id 2543、新ありな id 1646、田中レモン id 2714，
//     四人都有头像；新有菜（旧名）／トニー大木／鮫島（裸姓）
//     均 0 行——トニー大木是男优，不在女优库；鮫島只是姓氏。
// - 所以 4 个该命中、2 个该落空；截图里 6 个全在未识别，
//   是下面两个洞：
//   1) film 负记录否决：女优分型落地前（2026-12-10 前）裸
//      人名全走 film 刮过、留了 film 钥匙的负记录；服务层
//      顶层与女优分支都认这条负记录、匹配器一次都没跑，夹
//      名永远钉在未识别（本批修：film 负不否决女优匹配，
//      落空改记 actress 钥匙）；
//   2) 头像取不到：entriesForActress 经 toJsonEntry 固定回
//      vodActressPic ''，actresses.avatar 从没人读，本地
//      库命中也拿不到头像，封面只能落首部作品图（本批修：
//      匹配器经 FilmLibraryService.avatarForActress 补头像）。
// - 假本地库的键位与头像地址取 example.invalid（确定性替身）；
//   真实头像宿主是 c0.jdbstatic.com 与 v.hersav.me/actress/
//   avatar（JavDB 后端真库实测），见上面定根注释。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_actress.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this._id, this._handler);
  final String _id;
  final Future<PanScrapedMeta?> Function(PanScrapeContext ctx) _handler;
  int calls = 0;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs[_id]!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) {
    calls++;
    return _handler(ctx);
  }
}

/// 截图里的 6 个文件夹名。
const _folderNames = [
  '大橋未久',
  '涼森れむ',
  '新ありな',
  '田中レモン',
  'トニー大木',
  '鮫島',
];

/// 库里实有的 4 个（写法与文件夹名一字不差，见文件头定根）。
const _inLibrary = ['大橋未久', '涼森れむ', '新ありな', '田中レモン'];

/// 库里没有的 2 个：トニー大木（男优）、鮫島（裸姓）。
const _notInLibrary = ['トニー大木', '鮫島'];

void main() {
  group('文件夹名 → 女优分型（6 个逐个）', () {
    test('6 个文件夹名都判 actress 型，不进 film', () {
      for (final name in _folderNames) {
        final identity = panIdentify(name);
        expect(
          identity.kind,
          PanScrapeKind.actress,
          reason: '文件夹 $name 应判 actress 型',
        );
        expect(identity.actressName, isNotEmpty);
        expect(identity.stableKey, startsWith('actress:'));
      }
    });

    test('命中名的稳定钥匙：折叠形（田中レモン→田中れもん）', () {
      expect(panIdentify('大橋未久').stableKey, 'actress:大橋未久');
      expect(panIdentify('涼森れむ').stableKey, 'actress:涼森れむ');
      expect(panIdentify('新ありな').stableKey, 'actress:新ありな');
      expect(panIdentify('田中レモン').stableKey, 'actress:田中れもん');
    });
  });

  group('归一化（全半角／大小写／空白）', () {
    test('空格全半角不影响比对键', () {
      final plain = panActressNameKeys('大橋未久');
      expect(panActressNameKeys('大橋 未久'), plain);
      expect(panActressNameKeys('大橋　未久'), plain);
      expect(panActressNameKeys('涼森 れむ'), panActressNameKeys('涼森れむ'));
    });

    test('假名折叠：片假名与平假名撞同一键', () {
      final kata = panActressNameKeys('田中レモン');
      final hira = panActressNameKeys('田中れもん');
      expect(kata.intersection(hira), contains('田中れもん'));
      expect(
        panActressNameKeys('トニー大木'),
        contains('とに大木'),
      );
    });

    test('罗马音全半角／大小写撞同一键', () {
      final half = panActressNameKeys('Asami Yuma');
      expect(panActressNameKeys('ASAMI YUMA'), half);
      expect(panActressNameKeys('Ａｓａｍｉ　Ｙｕｍａ'), half);
      expect(half, contains('asamiyuma'));
    });
  });

  group('匹配器：头像补缺（作品行不带头像 → actresses.avatar）', () {
    // 假本地库：按候选名精确命中（与生产 entriesForActress
    // 同一口径：归一化后逐候选精确比对）。作品行头像故意回
    // 空——真实 toJsonEntry 固定 vodActressPic ''，测的就
    // 是 avatarLookup 这条补缺路。
    PanActressNameMatcher matcherWithDbAvatar({
      Map<String, String> avatars = const {},
    }) {
      const covers = {
        '大橋未久': 'https://example.invalid/cover/ohashi.jpg',
        '涼森れむ': 'https://example.invalid/cover/suzumori.jpg',
        '新ありな': 'https://example.invalid/cover/arata.jpg',
        '田中レモン': 'https://example.invalid/cover/tanaka.jpg',
      };
      return PanActressNameMatcher(
        localLookup: (candidates) async {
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

    test('4 个命中名：头像补上，displayCover 取头像不取作品图', () async {
      const avatars = {
        '大橋未久': 'https://example.invalid/avatar/ohashi.jpg',
        '涼森れむ': 'https://example.invalid/avatar/suzumori.jpg',
        '新ありな': 'https://example.invalid/avatar/arata.jpg',
        '田中レモン': 'https://example.invalid/avatar/tanaka.jpg',
      };
      final matcher = matcherWithDbAvatar(avatars: avatars);
      for (final name in _inLibrary) {
        final hit = await matcher.match(name);
        expect(hit, isNotNull, reason: '$name 应在本地库命中');
        expect(hit!.canonicalName, name);
        expect(hit.sourceSite, 'actress-db');
        expect(hit.avatar, avatars[name], reason: '$name 头像应从库里补上');
        expect(hit.displayCover, avatars[name]);
      }
    });

    test('库里没头像：留空不编造，displayCover 落作品图', () async {
      final matcher = matcherWithDbAvatar();
      final hit = await matcher.match('大橋未久');
      expect(hit, isNotNull);
      expect(hit!.avatar, isEmpty);
      expect(hit.displayCover, 'https://example.invalid/cover/ohashi.jpg');
    });

    test('2 个没命中名：本地＋JavDB 都落空回 null', () async {
      final matcher = matcherWithDbAvatar(
        avatars: const {
          '大橋未久': 'https://example.invalid/avatar/ohashi.jpg',
        },
      );
      for (final name in _notInLibrary) {
        expect(
          await matcher.match(name),
          isNull,
          reason: '$name 库里没有，不许编造命中',
        );
      }
    });
  });

  group('服务层：女优文件夹分类与封面（6 个逐个）', () {
    const fixedNow = 1000000;
    late PanScrapeMemoryCache cache;
    var matcherCalls = 0;

    PanScrapeService service({
      required Map<String, PanScrapeAdapter> adapters,
      required PanActressNameMatcher matcher,
    }) {
      return PanScrapeService(
        settings: PanScrapeDefaults.settings,
        adapters: adapters,
        cache: cache,
        actressMatcher: matcher,
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
    }

    PanActressNameMatcher folderMatcher() {
      const covers = {
        '大橋未久': 'https://example.invalid/cover/ohashi.jpg',
        '涼森れむ': 'https://example.invalid/cover/suzumori.jpg',
        '新ありな': 'https://example.invalid/cover/arata.jpg',
        '田中レモン': 'https://example.invalid/cover/tanaka.jpg',
      };
      const avatars = {
        '大橋未久': 'https://example.invalid/avatar/ohashi.jpg',
        '涼森れむ': 'https://example.invalid/avatar/suzumori.jpg',
        '新ありな': 'https://example.invalid/avatar/arata.jpg',
        '田中レモン': 'https://example.invalid/avatar/tanaka.jpg',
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

    setUp(() {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
      matcherCalls = 0;
    });

    test('4 个命中名：分类 actress、标题取库名、封面取女优头像', () async {
      final tmdb = _FakeAdapter('tmdb', (_) async => null);
      final svc = service(adapters: {'tmdb': tmdb}, matcher: folderMatcher());
      const avatars = {
        '大橋未久': 'https://example.invalid/avatar/ohashi.jpg',
        '涼森れむ': 'https://example.invalid/avatar/suzumori.jpg',
        '新ありな': 'https://example.invalid/avatar/arata.jpg',
        '田中レモン': 'https://example.invalid/avatar/tanaka.jpg',
      };
      for (var i = 0; i < _inLibrary.length; i++) {
        final name = _inLibrary[i];
        final outcome = await svc.scrape(
          panIdentify(name),
          // 文件夹条目键（folder: 前缀，与墙上 isFolder 同口径）。
          itemKey: 'pan115|folder:f$i',
        );
        expect(outcome.meta, isNotNull, reason: '$name 应刮成');
        expect(outcome.meta!.title, name);
        expect(outcome.meta!.actresses, [name]);
        expect(outcome.meta!.actressAvatars[name], avatars[name]);
        expect(outcome.meta!.displayCover(), avatars[name]);
        expect(outcome.categoryId, 'actress', reason: '$name 应进女优作品');
        expect(outcome.visitedSites, ['actress:actress-db']);
        expect(tmdb.calls, 0, reason: '$name 命中不该再走影视链');
        final record = await cache.byItem('pan115|folder:f$i');
        expect(record, isNotNull);
        expect(record!.isNegative, isFalse);
        expect(record.identityKey, panIdentify(name).stableKey);
      }
    });

    test('2 个没命中名：如实落空、不进 actress、不编造头像', () async {
      final tmdb = _FakeAdapter('tmdb', (_) async => null);
      final svc = service(adapters: {'tmdb': tmdb}, matcher: folderMatcher());
      for (var i = 0; i < _notInLibrary.length; i++) {
        final name = _notInLibrary[i];
        final outcome = await svc.scrape(
          panIdentify(name),
          itemKey: 'pan115|folder:m$i',
        );
        expect(outcome.meta, isNull, reason: '$name 查不到，不许编造');
        expect(outcome.categoryId, 'unidentified');
        expect(tmdb.calls, i + 1, reason: '$name 没命中后应走影视链回落');
        final record = await cache.byItem('pan115|folder:m$i');
        expect(record, isNotNull);
        expect(record!.isNegative, isTrue);
        // 落空记 actress 钥匙（本批口径），不是 film 钥匙。
        expect(record.identityKey, panIdentify(name).stableKey);
        expect(record.reason, contains('演员库'));
      }
    });

    test('落空后同名换条目不再重复打匹配（actress 钥匙负缓存认住）', () async {
      final tmdb = _FakeAdapter('tmdb', (_) async => null);
      final svc = service(adapters: {'tmdb': tmdb}, matcher: folderMatcher());
      final first = await svc.scrape(
        panIdentify('トニー大木'),
        itemKey: 'pan115|folder:m1',
      );
      expect(first.fromCache, isFalse);
      expect(first.meta, isNull);
      expect(matcherCalls, 1);
      final second = await svc.scrape(
        panIdentify('トニー大木'),
        itemKey: 'pan115|folder:m2',
      );
      expect(second.fromCache, isTrue);
      expect(second.meta, isNull);
      expect(matcherCalls, 1, reason: 'actress 负缓存应认住，不重打匹配');
      expect(tmdb.calls, 1, reason: '影视链也不重跑');
    });
  });

  group('旧 film 负记录不再否决女优匹配（截图定根回归）', () {
    const fixedNow = 1000000;
    late PanScrapeMemoryCache cache;
    var matcherCalls = 0;

    PanScrapeService service({required PanActressNameMatcher matcher}) {
      return PanScrapeService(
        settings: PanScrapeDefaults.settings,
        adapters: {},
        cache: cache,
        actressMatcher: matcher,
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
    }

    PanActressNameMatcher hitMatcher() {
      return PanActressNameMatcher(
        localLookup: (_) async {
          matcherCalls++;
          return const PanActressMatch(
            canonicalName: '大橋未久',
            cover: 'https://example.invalid/cover/ohashi.jpg',
            avatar: 'https://example.invalid/avatar/ohashi.jpg',
            sourceSite: 'actress-db',
          );
        },
      );
    }

    setUp(() {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
      matcherCalls = 0;
    });

    test('同条目：女优分型落地前留下的 film 负记录不挡本次匹配', () async {
      // 女优分型落地前，裸人名全走 film：同一条目留下的就是
      // 这条 film 钥匙负记录（与当时写盘的钥匙、原因同形）。
      final filmKey = PanScrapeIdentity(
        kind: PanScrapeKind.film,
        rawName: '大橋未久',
        parsed: panIdentify('大橋未久').parsed,
      ).stableKey;
      await cache.put(
        'pan115|folder:legacy',
        filmKey,
        null,
        fileName: '大橋未久',
        reason: '片名在影视库查不到：大橋未久',
      );
      final svc = service(matcher: hitMatcher());
      final outcome = await svc.scrape(
        panIdentify('大橋未久'),
        itemKey: 'pan115|folder:legacy',
      );
      expect(matcherCalls, 1, reason: 'film 负记录不许否决女优匹配');
      expect(outcome.meta, isNotNull);
      expect(outcome.categoryId, 'actress');
      expect(outcome.meta!.displayCover(), contains('avatar'));
      final record = await cache.byItem('pan115|folder:legacy');
      expect(record!.isNegative, isFalse);
      expect(record.identityKey, 'actress:大橋未久');
    });

    test('跨条目：别处留下的 film 负记录也不挡本次匹配', () async {
      final filmKey = PanScrapeIdentity(
        kind: PanScrapeKind.film,
        rawName: '大橋未久',
        parsed: panIdentify('大橋未久').parsed,
      ).stableKey;
      await cache.put(
        'pan115|folder:elsewhere',
        filmKey,
        null,
        fileName: '大橋未久',
        reason: '片名在影视库查不到：大橋未久',
      );
      final svc = service(matcher: hitMatcher());
      final outcome = await svc.scrape(
        panIdentify('大橋未久'),
        itemKey: 'pan115|folder:legacy',
      );
      expect(matcherCalls, 1);
      expect(outcome.categoryId, 'actress');
    });
  });

  group('墙分组：女优文件夹进女优作品组、封面是头像', () {
    test('命中文件夹进「女优作品」组，卡面取头像', () {
      final meta = PanScrapedMeta(
        title: '大橋未久',
        cover: 'https://example.invalid/cover/ohashi.jpg',
        poster: 'https://example.invalid/avatar/ohashi.jpg',
        actresses: const ['大橋未久'],
        actressAvatars: const {
          '大橋未久': 'https://example.invalid/avatar/ohashi.jpg',
        },
        sourceSite: 'actress-db',
      );
      final data = buildPanMediaWall(
        records: {
          'pan115|folder:f1': PanScrapeCacheRecord(
            atMs: 100,
            identityKey: 'actress:大橋未久',
            meta: meta,
            fileName: '大橋未久',
          ),
        },
        providerScope: {'pan115'},
      );
      expect(data.unidentified, isEmpty);
      final group = data.groups.where((g) => g.id == 'actress');
      expect(group, hasLength(1));
      expect(group.first.label, '女优作品');
      final entry = group.first.entries.first;
      expect(entry.title, '大橋未久');
      expect(entry.isFolder, isTrue);
      expect(entry.cover, 'https://example.invalid/avatar/ohashi.jpg');
    });

    test('没命中的文件夹仍在未识别，不编造进女优作品', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|folder:m1': const PanScrapeCacheRecord(
            atMs: 100,
            identityKey: 'actress:とに大木',
            fileName: 'トニー大木',
            reason: '「トニー大木」在演员库查不到，JavDB 也没搜到同名女优；按片名查影视库也没结果',
          ),
        },
        providerScope: {'pan115'},
      );
      expect(data.unidentified, hasLength(1));
      expect(data.unidentified.first.title, 'トニー大木');
      expect(data.groups.where((g) => g.id == 'actress'), isEmpty);
    });
  });
}
