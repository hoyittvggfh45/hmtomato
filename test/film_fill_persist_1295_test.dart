// 详情信息卡落盘秒显（2026-12-12 用户令）：补全数据落
// 本地覆盖层（带来源与时间），下次打开直接读本地、核心
// 齐全不重新联网；残份先秒显、后台补缺；旧平铺格式兼容。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/film_detail_fill.dart';

const _complete = FilmDetailFill(
  code: 'RCTD-505',
  cast: [FilmFillCast(name: '素人')],
  director: 'スケアクロウ',
  maker: 'ROCKET',
  publisher: 'ROCKET',
  series: '系列甲',
  releaseDate: '2023-02-09',
  durationText: '152 分钟',
  tags: ['剧情'],
  magnets: ['magnet:?xt=urn:btih:abc'],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('落盘带来源与时间，读回字段齐全', () async {
    await writeFilmFillOverlay(_complete, source: 'fill_chain');
    final entry = await readFilmFillOverlay('RCTD-505');
    expect(entry, isNotNull);
    expect(entry!.source, 'fill_chain');
    expect(entry.savedAt, isNotEmpty);
    expect(entry.fill.director, 'スケアクロウ');
    expect(entry.fill.maker, 'ROCKET');
    expect(entry.fill.releaseDate, '2023-02-09');
    expect(filmFillCoreComplete(entry.fill), isTrue);
  });

  test('二次打开核心齐全直接读落盘，不触发取数', () async {
    await writeFilmFillOverlay(_complete, source: 'fill_chain');
    // 不注入任何假路 = 生产真链路：核心命中应在联网/查库
    // 前直接回落盘资料（测试环境无网，真跑链必回空/残）。
    final fill = await fillFilmDetailByCode(code: 'RCTD-505');
    expect(fill.director, 'スケアクロウ');
    expect(fill.cast.single.name, '素人');
    expect(fill.magnets, ['magnet:?xt=urn:btih:abc']);
  });

  test('番号写法不同落同一格', () async {
    await writeFilmFillOverlay(_complete, source: 'fill_chain');
    expect(await readFilmFillOverlay('rctd_505'), isNotNull);
    expect(await readFilmFillOverlay('RCTD 505'), isNotNull);
  });

  test('残份可秒显但核心不齐（后台补缺判定）', () async {
    await writeFilmFillOverlay(
      const FilmDetailFill(code: 'NIMA-083', maker: '制作商甲'),
      source: 'scrape',
    );
    final entry = await readFilmFillOverlay('NIMA-083');
    expect(entry!.fill.maker, '制作商甲');
    expect(filmFillCoreComplete(entry.fill), isFalse);
  });

  test('后台补缺合并落盘不洗旧资料', () async {
    await writeFilmFillOverlay(
      const FilmDetailFill(code: 'NIMA-083', maker: '制作商甲', tags: ['剧情']),
      source: 'scrape',
    );
    await writeFilmFillOverlay(
      const FilmDetailFill(
        code: 'NIMA-083',
        director: '导演甲',
        releaseDate: '2025-06-13',
        cast: [FilmFillCast(name: '演员甲')],
      ),
      source: 'fill_chain',
    );
    final entry = await readFilmFillOverlay('NIMA-083');
    expect(entry!.fill.maker, '制作商甲');
    expect(entry.fill.tags, ['剧情']);
    expect(entry.fill.director, '导演甲');
    expect(filmFillCoreComplete(entry.fill), isTrue);
  });

  test('旧平铺格式兼容读（来源 legacy）', () async {
    SharedPreferences.setMockInitialValues({
      filmFillOverlayKey('RCTD-505'): jsonEncode(_complete.toJson()),
    });
    final entry = await readFilmFillOverlay('RCTD-505');
    expect(entry!.source, 'legacy');
    expect(entry.fill.maker, 'ROCKET');
  });

  test('外文判定：英文/日文要译，中文不译', () {
    expect(
      needsZhTranslation(
        'A married woman is seduced by her husband friend in this story.',
      ),
      isTrue,
    );
    expect(needsZhTranslation('人妻が夫の友人に誘惑される物語です。'), isTrue);
    expect(needsZhTranslation('这是一部中文简介，讲述人妻的故事。'), isFalse);
    expect(needsZhTranslation('RCTD-505'), isFalse);
  });

  test('翻译成功回中文、失败回空不报错', () async {
    final zh = await translateTextToZh(
      'A married woman is seduced by her husband friend in this story.',
      fetch: (url) async =>
          '[[["人妻被丈夫的朋友诱惑。","A married woman",null,null,3]],null,"en"]',
    );
    expect(zh, '人妻被丈夫的朋友诱惑。');
    final failed = await translateTextToZh(
      'A married woman is seduced by her husband friend in this story.',
      fetch: (url) async => throw Exception('offline'),
    );
    expect(failed, '');
  });

  test('译文落盘后核心齐全、二次打开不重译', () async {
    final withZh = FilmDetailFill(
      code: _complete.code,
      cast: _complete.cast,
      director: _complete.director,
      maker: _complete.maker,
      publisher: _complete.publisher,
      releaseDate: _complete.releaseDate,
      synopsis:
          'A married woman is seduced by her husband friend in this story.',
      synopsisZh: '人妻被丈夫的朋友诱惑。',
    );
    expect(filmFillCoreComplete(withZh), isTrue);
    await writeFilmFillOverlay(withZh, source: 'fill_chain');
    final fill = await fillFilmDetailByCode(code: 'RCTD-505');
    expect(fill.synopsisZh, '人妻被丈夫的朋友诱惑。');
  });

  test('空资料不落盘、无落盘读回 null', () async {
    await writeFilmFillOverlay(
      const FilmDetailFill(code: 'XXXX-000'),
      source: 'fill_chain',
    );
    expect(await readFilmFillOverlay('XXXX-000'), isNull);
    expect(await readFilmFillOverlay(''), isNull);
  });
}
