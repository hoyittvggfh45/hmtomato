// TG 帖格式字段（2026-12-12 用户令）：详情补全与刮削
// 一起获取番号/发行日期/长度/导演/制作商/发行商/类别/
// 演员/磁力。验：JavDB 发行商+磁力不再丢弃、刮削模型
// 新字段落盘合并、本地完整不断链走到 JavDB、老记录
// （metaVersion 0）补刮一次、刮削种详情覆盖层。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';
import 'package:fqapp/services/film_detail_fill.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this._id, this._meta);
  final String _id;
  final PanScrapedMeta? _meta;
  int calls = 0;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs[_id]!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) async {
    calls++;
    return _meta;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('详情补全：发行商与 JavDB 磁力不再丢弃', () async {
    String envelope(Object? data) => jsonEncode({'success': 1, 'data': data});
    final client = JavdbApiClient(
      fetch: (url) async {
        if (url.contains('/magnets')) {
          return envelope({
            'magnets': [
              {
                'name': 'MXGS-1443',
                'hash': '0123456789abcdef0123456789abcdef01234567',
              },
            ],
          });
        }
        if (url.contains('api/v4/movies/')) {
          return envelope({
            'movie': {
              'director_name': '导演甲',
              'maker_name': '制作商甲',
              'publisher_name': '发行商甲',
              'tags': [
                {'name': '剧情'},
                {'name': '人妻'},
              ],
              'actors': [
                {'name': '演员甲', 'avatar_url': ''},
              ],
            },
          });
        }
        return envelope({
          'movies': [
            {
              'id': 'm1',
              'number': 'MXGS-1443',
              'title': '标题',
              'release_date': '2026-01-02',
              'duration': 135,
              'cover_url': 'https://img.example/c.jpg',
            },
          ],
        });
      },
    );
    final fill = await fillFilmDetailByCode(
      code: 'MXGS-1443',
      javdbClient: client,
      dbHandle: (_) async => {'ok': false},
    );
    expect(fill.publisher, '发行商甲');
    expect(fill.maker, '制作商甲');
    expect(fill.director, '导演甲');
    expect(fill.releaseDate, '2026-01-02');
    expect(fill.durationText, '135 分钟');
    expect(fill.tags, ['剧情', '人妻']);
    expect(fill.cast.map((c) => c.name), ['演员甲']);
    expect(
      fill.magnets.single,
      contains('0123456789abcdef0123456789abcdef01234567'),
    );
  });

  test('刮削模型：新字段 JSON 往返 + 合并择优盖戳', () {
    const meta = PanScrapedMeta(
      title: '标题',
      cover: 'https://img.example/c.jpg',
      publisher: '发行商甲',
      tags: ['剧情'],
      magnets: ['magnet:?xt=urn:btih:abc'],
      metaVersion: 1,
      code: 'MXGS-1443',
    );
    final back = PanScrapedMeta.fromJson(meta.toJson());
    expect(back.publisher, '发行商甲');
    expect(back.tags, ['剧情']);
    expect(back.magnets, ['magnet:?xt=urn:btih:abc']);
    expect(back.metaVersion, 1);
    // 老 JSON 无新字段读回空/0，不炸。
    final old = PanScrapedMeta.fromJson({'title': '旧'});
    expect(old.publisher, isEmpty);
    expect(old.metaVersion, 0);

    final merged = PanScrapeMerger.merge({
      'local': const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        code: 'MXGS-1443',
      ),
      'javdb': meta,
    }, PanScrapeDefaults.settings);
    expect(merged.publisher, '发行商甲');
    expect(merged.tags, ['剧情']);
    expect(merged.magnets, ['magnet:?xt=urn:btih:abc']);
    expect(merged.metaVersion, 1);
  });

  test('刮削链：本地完整不断链，走到 JavDB 补发行商/类别/磁力', () async {
    final local = _FakeAdapter(
      'local',
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        code: 'MXGS-1443',
      ),
    );
    final javdb = _FakeAdapter(
      'javdb',
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        publisher: '发行商甲',
        tags: ['剧情'],
        magnets: ['magnet:?xt=urn:btih:abc'],
        code: 'MXGS-1443',
      ),
    );
    final service = PanScrapeService(
      settings: PanScrapeDefaults.settings,
      adapters: {'local': local, 'javdb': javdb},
      cache: PanScrapeMemoryCache(),
      sleeper: (_) async {},
    );
    final outcome = await service.scrape(
      panIdentify('MXGS-1443.mp4'),
      itemKey: 'pan115|f1',
    );
    expect(javdb.calls, 1);
    expect(outcome.meta?.publisher, '发行商甲');
    expect(outcome.meta?.tags, ['剧情']);
    expect(outcome.meta?.magnets, ['magnet:?xt=urn:btih:abc']);
    expect(outcome.meta?.metaVersion, 1);
  });

  test('老正记录（metaVersion 0）补刮一次，新记录认缓存', () async {
    final cache = PanScrapeMemoryCache();
    final identity = panIdentify('MXGS-1443.mp4');
    await cache.put(
      'pan115|f1',
      identity.stableKey,
      const PanScrapedMeta(
        title: '旧标题',
        cover: 'https://img.example/old.jpg',
        code: 'MXGS-1443',
      ),
      fileName: 'MXGS-1443.mp4',
    );
    final javdb = _FakeAdapter(
      'javdb',
      const PanScrapedMeta(
        title: '新标题',
        cover: 'https://img.example/c.jpg',
        publisher: '发行商甲',
        tags: ['剧情'],
        code: 'MXGS-1443',
      ),
    );
    final service = PanScrapeService(
      settings: PanScrapeDefaults.settings,
      adapters: {'javdb': javdb},
      cache: cache,
      sleeper: (_) async {},
    );
    final first = await service.scrape(identity, itemKey: 'pan115|f1');
    expect(first.fromCache, isFalse);
    expect(first.meta?.publisher, '发行商甲');
    final second = await service.scrape(identity, itemKey: 'pan115|f1');
    expect(second.fromCache, isTrue);
    expect(javdb.calls, 1);
  });

  test('刮削种详情覆盖层：详情直接读刮好的字段', () async {
    SharedPreferences.setMockInitialValues({});
    await seedFilmFillOverlayFromScrape(
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        actresses: ['演员甲'],
        releaseDate: '2026-01-02',
        maker: '制作商甲',
        publisher: '发行商甲',
        director: '导演甲',
        durationMinutes: 135,
        tags: ['剧情'],
        magnets: ['magnet:?xt=urn:btih:abc'],
        code: 'MXGS-1443',
        metaVersion: 1,
      ),
    );
    final entry = await readFilmFillOverlay('MXGS-1443');
    expect(entry, isNotNull);
    expect(entry!.source, 'scrape');
    expect(entry.savedAt, isNotEmpty);
    final fill = entry.fill;
    expect(fill.publisher, '发行商甲');
    expect(fill.maker, '制作商甲');
    expect(fill.durationText, '135 分钟');
    expect(fill.tags, ['剧情']);
    expect(fill.magnets, ['magnet:?xt=urn:btih:abc']);
    expect(fill.cast.single.name, '演员甲');
  });
}
