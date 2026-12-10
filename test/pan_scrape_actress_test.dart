// 网盘刮削女优名识别（2026-12-10 用户报障：麻美ゆま／七ツ森りり／
// 桜空もも／君島みお／ひなたまりん／鳳華りん等日文文件夹名落在未识别）：
// 归一（剥后缀／假名折叠／罗马音）、匹配器（本地库→JavDB）、服务
// 层女优分支（命中归女优作品、落空带原因记负缓存）、墙上原因透传。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_actress.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_archive.dart';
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

void main() {
  group('女优名归一', () {
    test('剥后缀：编号／合集／括号段／扩展名', () {
      expect(panStripActressName('桜空もも 001'), '桜空もも');
      expect(panStripActressName('麻美ゆま-01'), '麻美ゆま');
      expect(panStripActressName('君島みお (1)'), '君島みお');
      expect(panStripActressName('麻美ゆま合集'), '麻美ゆま');
      expect(panStripActressName('麻美ゆま Vol.2'), '麻美ゆま');
      expect(panStripActressName('麻美ゆま.mp4'), '麻美ゆま');
      expect(panStripActressName('[hhd800.com] 麻美ゆま 1080p'), '麻美ゆま');
    });

    test('点分隔的罗马音名不断尾', () {
      expect(panStripActressName('Asami.Yuma'), 'Asami Yuma');
    });

    test('假名折叠：片假名→平假名、去空格符号、全角转半角', () {
      final keys = panActressNameKeys('七ツ森りり');
      expect(keys, contains('七つ森りり'));
      expect(panActressNameKeys('麻美ゆま'), contains('麻美ゆま'));
      expect(
        panActressNameKeys('Ａｓａｍｉ　Ｙｕｍａ'),
        contains('asamiyuma'),
      );
    });

    test('罗马音：平假名→Hepburn、促音双写、拗音', () {
      expect(panKanaToRomaji('ひなたまりん'), 'hinatamarin');
      expect(panKanaToRomaji('さくらもも'), 'sakuramomo');
      expect(panKanaToRomaji('がっこう'), 'gakkou');
      expect(panKanaToRomaji('きゃ'), 'kya');
      expect(panKanaToRomaji('りり'), 'riri');
      // 汉字原样保留，只转假名段。
      expect(panKanaToRomaji('麻美ゆま'), '麻美yuma');
      expect(panActressNameKeys('ひなたまりん'), contains('hinatamarin'));
    });

    test('候选名按优先序：原名→折叠→罗马音', () {
      expect(panActressNameCandidates('七ツ森りり'), [
        '七ツ森りり',
        '七つ森りり',
        '七tsu森riri',
      ]);
      expect(panActressNameCandidates('麻美ゆま'), ['麻美ゆま', '麻美yuma']);
    });

    test('裸人名判定：人名认、片名不认', () {
      bool looks(String name) =>
          panLooksLikeBarePersonName(name, panIdentify(name).parsed);
      expect(looks('麻美ゆま'), isTrue);
      expect(looks('桜空もも 001'), isTrue);
      expect(looks('Asami Yuma'), isTrue);
      expect(looks('刘亦菲'), isTrue);
      expect(looks('Avatar'), isFalse);
      expect(looks('流浪地球2.2023.2160p.WEB-DL.x265.mkv'), isFalse);
      expect(looks('庆余年 第二季 第05集.mp4'), isFalse);
    });
  });

  group('JavDB 演员确认', () {
    test('同名认：日文名与折叠形都撞上', () {
      final keys = panActressNameKeys('七ツ森りり');
      final actor = panJavdbActorForName(
        [const JavdbActor(id: '1', name: '七つ森りり')],
        keys,
      );
      expect(actor, isNotNull);
      expect(actor!.name, '七つ森りり');
    });

    test('罗马音文件夹撞上罗马音演员名', () {
      final keys = panActressNameKeys('Asami Yuma');
      final actor = panJavdbActorForName(
        [const JavdbActor(id: '1', name: 'Asami Yuma')],
        keys,
      );
      expect(actor, isNotNull);
    });

    test('同名擦边不认：演员名单里没同名回 null', () {
      final keys = panActressNameKeys('桜空もも');
      expect(
        panJavdbActorForName(
          [const JavdbActor(id: '1', name: '麻美ゆま')],
          keys,
        ),
        isNull,
      );
    });
  });

  group('匹配器（本地库→JavDB）', () {
    PanActressNameMatcher fakeMatcher({
      Map<String, PanActressMatch> local = const {},
      Map<String, PanActressMatch> javdb = const {},
      List<String>? seenCandidates,
      List<String>? seenJavdbNames,
    }) {
      return PanActressNameMatcher(
        localLookup: (candidates) async {
          seenCandidates?.addAll(candidates);
          for (final c in candidates) {
            final hit = local[c];
            if (hit != null) return hit;
          }
          return null;
        },
        javdbLookup: (name, keys) async {
          seenJavdbNames?.add(name);
          return javdb[name];
        },
      );
    }

    const localHit = PanActressMatch(
      canonicalName: '麻美ゆま',
      cover: 'https://example.invalid/cover.jpg',
      avatar: 'https://example.invalid/avatar.jpg',
      sourceSite: 'actress-db',
    );

    test('本地库原名命中', () async {
      final matcher = fakeMatcher(local: {'麻美ゆま': localHit});
      final hit = await matcher.match('麻美ゆま');
      expect(hit, isNotNull);
      expect(hit!.canonicalName, '麻美ゆま');
      expect(hit.sourceSite, 'actress-db');
      expect(hit.displayCover, 'https://example.invalid/avatar.jpg');
    });

    test('本地库经折叠候选命中（七ツ森りり→七つ森りり）', () async {
      final seen = <String>[];
      final matcher = fakeMatcher(
        local: {'七つ森りり': localHit},
        seenCandidates: seen,
      );
      final hit = await matcher.match('七ツ森りり');
      expect(hit, isNotNull);
      expect(seen, contains('七つ森りり'));
    });

    test('本地库经罗马音候选命中', () async {
      final matcher = fakeMatcher(
        local: {
          'hinatamarin': const PanActressMatch(
            canonicalName: 'ひなたまりん',
            cover: 'c',
            sourceSite: 'actress-db',
          ),
        },
      );
      final hit = await matcher.match('ひなたまりん');
      expect(hit, isNotNull);
      expect(hit!.canonicalName, 'ひなたまりん');
    });

    test('本地查不到走 JavDB', () async {
      final seen = <String>[];
      final matcher = fakeMatcher(
        javdb: {
          '桜空もも': const PanActressMatch(
            canonicalName: '桜空もも',
            cover: 'c',
            sourceSite: 'javdb',
          ),
        },
        seenJavdbNames: seen,
      );
      final hit = await matcher.match('桜空もも');
      expect(hit, isNotNull);
      expect(hit!.sourceSite, 'javdb');
      expect(seen, ['桜空もも']);
    });

    test('两边都查不到回 null（不抛错）', () async {
      final matcher = fakeMatcher();
      expect(await matcher.match('查不到这个人'), isNull);
    });
  });

  group('服务层女优分支', () {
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

    PanActressNameMatcher hitMatcher() {
      return PanActressNameMatcher(
        localLookup: (_) async {
          matcherCalls++;
          return const PanActressMatch(
            canonicalName: '麻美ゆま',
            cover: 'https://example.invalid/cover.jpg',
            avatar: 'https://example.invalid/avatar.jpg',
            sourceSite: 'actress-db',
          );
        },
      );
    }

    PanActressNameMatcher missMatcher() {
      return PanActressNameMatcher(
        localLookup: (_) async {
          matcherCalls++;
          return null;
        },
        javdbLookup: (_, _) async => null,
      );
    }

    setUp(() {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
      matcherCalls = 0;
    });

    test('命中：归女优作品、标题取库里规范名', () async {
      final svc = service(adapters: {}, matcher: hitMatcher());
      final outcome = await svc.scrape(
        panIdentify('麻美ゆま'),
        itemKey: 'pan115|f1',
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.title, '麻美ゆま');
      expect(outcome.meta!.actresses, ['麻美ゆま']);
      expect(outcome.categoryId, 'actress');
      expect(outcome.visitedSites, ['actress:actress-db']);
      final record = await cache.byItem('pan115|f1');
      expect(record, isNotNull);
      expect(record!.isNegative, isFalse);
      expect(panClassify(panIdentify('麻美ゆま'), outcome.meta), 'actress');
    });

    test('落空：影视链也查不到，负缓存带原因', () async {
      final tmdb = _FakeAdapter('tmdb', (_) async => null);
      final svc = service(
        adapters: {'tmdb': tmdb},
        matcher: missMatcher(),
      );
      final outcome = await svc.scrape(
        panIdentify('查不到这个人'),
        itemKey: 'pan115|f1',
      );
      expect(outcome.meta, isNull);
      expect(outcome.categoryId, 'unidentified');
      expect(tmdb.calls, 1);
      final record = await cache.byItem('pan115|f1');
      expect(record, isNotNull);
      expect(record!.isNegative, isTrue);
      expect(record.reason, contains('查不到这个人'));
      expect(record.reason, contains('演员库'));
      expect(record.reason, contains('影视库'));
    });

    test('落空：影视链没配站，原因讲清没法按片名查', () async {
      final svc = service(adapters: {}, matcher: missMatcher());
      final outcome = await svc.scrape(
        panIdentify('查不到这个人'),
        itemKey: 'pan115|f1',
      );
      expect(outcome.meta, isNull);
      final record = await cache.byItem('pan115|f1');
      expect(record!.reason, contains('影视链没配站'));
    });

    test('同名换条目不再重复打匹配（film 负缓存认住）', () async {
      final tmdb = _FakeAdapter('tmdb', (_) async => null);
      final svc = service(
        adapters: {'tmdb': tmdb},
        matcher: missMatcher(),
      );
      final first = await svc.scrape(
        panIdentify('查不到这个人'),
        itemKey: 'pan115|f1',
      );
      expect(first.fromCache, isFalse);
      expect(matcherCalls, 1);
      final second = await svc.scrape(
        panIdentify('查不到这个人'),
        itemKey: 'pan115|f2',
      );
      expect(second.fromCache, isTrue);
      expect(second.meta, isNull);
      expect(matcherCalls, 1);
      expect(tmdb.calls, 1);
    });
  });

  group('墙上未识别原因透传', () {
    test('负记录的原因进卡面 note 与副标题', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|cloud:pan115:f1': const PanScrapeCacheRecord(
            atMs: 100,
            identityKey: 'film:查不到这个人||',
            fileName: '查不到这个人',
            reason: '「查不到这个人」在演员库查不到，JavDB 也没搜到同名女优；按片名查影视库也没结果',
          ),
        },
        providerScope: {'pan115'},
      );
      expect(data.unidentified, hasLength(1));
      final entry = data.unidentified.first;
      expect(entry.note, contains('演员库'));
      expect(panWallSubtitle(entry), contains('演员库'));
    });

    test('认出的女优文件夹进「女优作品」组', () {
      final meta = PanScrapedMeta(
        title: '麻美ゆま',
        cover: 'https://example.invalid/cover.jpg',
        poster: 'https://example.invalid/avatar.jpg',
        actresses: const ['麻美ゆま'],
        sourceSite: 'actress-db',
      );
      final data = buildPanMediaWall(
        records: {
          'pan115|cloud:pan115:folder:f1': PanScrapeCacheRecord(
            atMs: 100,
            identityKey: 'actress:麻美ゆま',
            meta: meta,
            fileName: '麻美ゆま',
          ),
        },
        providerScope: {'pan115'},
      );
      expect(data.unidentified, isEmpty);
      final group = data.groups.where((g) => g.id == 'actress');
      expect(group, hasLength(1));
      expect(group.first.label, '女优作品');
      expect(group.first.entries.first.title, '麻美ゆま');
    });
  });
}
