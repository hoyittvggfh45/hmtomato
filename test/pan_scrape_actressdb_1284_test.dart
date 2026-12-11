// 刮削接导入的演员库 db 与导入的 sql（2026-12-11 用户令：
// 「演员库 db 和导入的 sql 也要接刮削，哪些关联的和女优」）。
//
// 定根（见 REPORT_CLOUD_SCRAPE_ACTRESSDB_1284.md）：
// - .sql 导入与 .db 直接导入都是同路径改名顶替（现库→.bak、
//   临时库→工作库 documents/actress/女优库.db），路径不变；
// - 导入的 closeDatabase 只关 SqfliteActressDatabase.instance
//   主连接，不关刮削侧 FilmLibraryService 自己开的那条只读连接
//   （女优名匹配器、本地番号适配器、封面刮削各懒持一份）；
// - FilmLibraryService._ensureFilmOpen 只比路径——路径不变就
//   认“已开”，旧连接指着已改名成 .bak 的旧文件继续读数，新导
//   入的作品与女优全看不见，刮削于是报未识别。
// 修法：路径之外再比文件指纹（字节数＋修改时间＋-wal 大小，
// 与 SqfliteActressDatabase._signatureOf 同口径），指纹变了
// 就关旧连接重开。
//
// 本文件钉死三层：
// 1. 指纹函数 filmDbFileSignature（真实临时文件）；
// 2. 换库判定 filmDbNeedsReopen（纯函数）；
// 3. 服务层女优分支的匹配源口径：本地库（即导入的 db／sql 落
//    成的工作库）命中优先于 JavDB、命中带头像、都落空进未识别。
//    （.db 导入与 .sql 导入落的是同一个工作库文件，换库场景由
//    第 1、2 层覆盖——两种导入形式不用各写一份假库。）
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_film_library.dart';
import 'package:fqapp/cloud_drive/pan_scrape_actress.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

void main() {
  group('工作库文件指纹 filmDbFileSignature', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('actressdb_1284_');
    });

    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    test('不存在的文件回 null', () {
      expect(
        filmDbFileSignature(File('${tmp.path}/nope.db')),
        isNull,
      );
    });

    test('存在的文件：字节数对、-wal 缺省为 0', () async {
      final file = File('${tmp.path}/a.db');
      await file.writeAsBytes([1, 2, 3, 4]);
      final sig = filmDbFileSignature(file);
      expect(sig, isNotNull);
      expect(sig!.length, 4);
      expect(sig.walLength, 0);
      expect(sig.modifiedMs, greaterThan(0));
    });

    test('同名 -wal 文件计入指纹', () async {
      final file = File('${tmp.path}/a.db');
      await file.writeAsBytes([1, 2, 3]);
      await File('${tmp.path}/a.db-wal').writeAsBytes([9, 9]);
      expect(filmDbFileSignature(file)!.walLength, 2);
    });

    test('没动过的文件两次指纹相同', () async {
      final file = File('${tmp.path}/a.db');
      await file.writeAsBytes([1, 2, 3]);
      expect(
        filmDbFileSignature(file),
        filmDbFileSignature(file),
      );
    });

    test('同长改写（改时间戳）指纹变', () async {
      final file = File('${tmp.path}/a.db');
      await file.writeAsBytes([1, 2, 3, 4]);
      final before = filmDbFileSignature(file)!;
      await file.setLastModified(
        DateTime.fromMillisecondsSinceEpoch(before.modifiedMs + 60000),
      );
      expect(filmDbFileSignature(file), isNot(before));
    });

    test('导入式改名顶替（旧→.bak、新→原位）指纹变', () async {
      final live = File('${tmp.path}/女优库.db');
      await live.writeAsBytes(List.filled(100, 1));
      final before = filmDbFileSignature(live)!;
      final incoming = File('${tmp.path}/女优库.db.importing');
      await incoming.writeAsBytes(List.filled(200, 2));
      await live.rename('${tmp.path}/女优库.db.bak');
      await incoming.rename(live.path);
      final after = filmDbFileSignature(live)!;
      expect(after, isNot(before));
      expect(after.length, 200);
    });

    test('删掉文件后回 null', () async {
      final file = File('${tmp.path}/a.db');
      await file.writeAsBytes([1]);
      expect(filmDbFileSignature(file), isNotNull);
      await file.delete();
      expect(filmDbFileSignature(file), isNull);
    });
  });

  group('换库判定 filmDbNeedsReopen', () {
    const sigA = (length: 100, modifiedMs: 1000, walLength: 0);
    const sigB = (length: 200, modifiedMs: 1000, walLength: 0);

    test('没开过 → 重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: false,
          openedPath: null,
          openedSignature: null,
          effectivePath: '/x/女优库.db',
          currentSignature: sigA,
        ),
        isTrue,
      );
    });

    test('已开、路径与指纹都对得上 → 不重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: true,
          openedPath: '/x/女优库.db',
          openedSignature: sigA,
          effectivePath: '/x/女优库.db',
          currentSignature: sigA,
        ),
        isFalse,
      );
    });

    test('已开、同路径、指纹变了（导入换库）→ 重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: true,
          openedPath: '/x/女优库.db',
          openedSignature: sigA,
          effectivePath: '/x/女优库.db',
          currentSignature: sigB,
        ),
        isTrue,
      );
    });

    test('已开、路径变了 → 重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: true,
          openedPath: '/x/女优库.db',
          openedSignature: sigA,
          effectivePath: '/y/女优库.db',
          currentSignature: sigA,
        ),
        isTrue,
      );
    });

    test('当前文件不在（指纹 null）→ 重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: true,
          openedPath: '/x/女优库.db',
          openedSignature: sigA,
          effectivePath: '/x/女优库.db',
          currentSignature: null,
        ),
        isTrue,
      );
    });

    test('已开但没记下指纹 → 重开', () {
      expect(
        filmDbNeedsReopen(
          isOpen: true,
          openedPath: '/x/女优库.db',
          openedSignature: null,
          effectivePath: '/x/女优库.db',
          currentSignature: sigA,
        ),
        isTrue,
      );
    });
  });

  group('服务层女优分支：导入库命中口径', () {
    const fixedNow = 1000000;
    late PanScrapeMemoryCache cache;

    setUp(() {
      cache = PanScrapeMemoryCache(nowMs: () => fixedNow);
    });

    PanScrapeService service(PanActressNameMatcher matcher) {
      return PanScrapeService(
        settings: PanScrapeDefaults.settings,
        adapters: const <String, PanScrapeAdapter>{},
        cache: cache,
        actressMatcher: matcher,
        sleeper: (_) async {},
        nowMs: () => fixedNow,
      );
    }

    test('导入库命中女优：归女优作品、带头像，不问 JavDB', () async {
      var javdbCalls = 0;
      final matcher = PanActressNameMatcher(
        localLookup: (_) async => const PanActressMatch(
          canonicalName: '麻美ゆま',
          cover: 'https://example.invalid/cover.jpg',
          avatar: 'https://example.invalid/avatar.jpg',
          sourceSite: 'actress-db',
        ),
        javdbLookup: (_, _) async {
          javdbCalls++;
          return const PanActressMatch(
            canonicalName: '麻美ゆま',
            cover: 'https://example.invalid/javdb.jpg',
            sourceSite: 'javdb',
          );
        },
      );
      final outcome = await service(
        matcher,
      ).scrape(panIdentify('麻美ゆま'), itemKey: 'pan|1');
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.actresses, ['麻美ゆま']);
      expect(outcome.meta!.sourceSite, 'actress-db');
      expect(
        outcome.meta!.actressAvatars['麻美ゆま'],
        'https://example.invalid/avatar.jpg',
      );
      expect(outcome.categoryId, 'actress');
      expect(javdbCalls, 0);
    });

    test('导入库与 JavDB 都命中：导入库优先', () async {
      final matcher = PanActressNameMatcher(
        localLookup: (_) async => const PanActressMatch(
          canonicalName: '麻美ゆま',
          cover: 'https://example.invalid/local.jpg',
          sourceSite: 'actress-db',
        ),
        javdbLookup: (_, _) async => const PanActressMatch(
          canonicalName: '麻美ゆま',
          cover: 'https://example.invalid/javdb.jpg',
          sourceSite: 'javdb',
        ),
      );
      final outcome = await service(
        matcher,
      ).scrape(panIdentify('麻美ゆま'), itemKey: 'pan|1');
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.sourceSite, 'actress-db');
      expect(outcome.meta!.cover, 'https://example.invalid/local.jpg');
    });

    test('导入库没头像：头像留空、封面作卡面图，不编造', () async {
      final matcher = PanActressNameMatcher(
        localLookup: (_) async => const PanActressMatch(
          canonicalName: '麻美ゆま',
          cover: 'https://example.invalid/cover.jpg',
          sourceSite: 'actress-db',
        ),
        javdbLookup: (_, _) async => null,
      );
      final outcome = await service(
        matcher,
      ).scrape(panIdentify('麻美ゆま'), itemKey: 'pan|1');
      expect(outcome.meta, isNotNull);
      expect(outcome.meta!.actressAvatars, isEmpty);
      expect(outcome.meta!.poster, 'https://example.invalid/cover.jpg');
    });

    test('导入库查不到、JavDB 也没搜到：进未识别、不编造', () async {
      final matcher = PanActressNameMatcher(
        localLookup: (_) async => null,
        javdbLookup: (_, _) async => null,
      );
      final outcome = await service(
        matcher,
      ).scrape(panIdentify('查不到这个人'), itemKey: 'pan|1');
      expect(outcome.meta, isNull);
      expect(outcome.categoryId, 'unidentified');
    });
  });
}
