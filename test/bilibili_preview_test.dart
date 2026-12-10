import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/bilibili_preview.dart';

/// 1.2.0 清单第 2 项：资源预览用 B站数据。
///
/// 搜索回包只取公开接口 `api.bilibili.com/x/web-interface/search/all/v2`
/// 的 video 组第一条；标题去 `<em>` 高亮、封面统一 https、时长文本换
/// 算秒数。查不到、接口报错、超时都回 null，不挡详情页。
void main() {
  Map<String, dynamic> fixture({
    int code = 0,
    List<Map<String, dynamic>>? videos,
  }) => {
    'code': code,
    'data': {
      'result': [
        {'result_type': 'video', 'data': videos ?? []},
      ],
    },
  };

  Map<String, dynamic> video({
    String bvid = 'BV1xx411c7mD',
    String title = '繁花<em class="keyword">繁花</em>预告',
    String pic = 'http://i0.hdslb.com/bfs/archive/cover.jpg',
    String duration = '01:32',
    String author = '番剧出品',
    int play = 123456,
    String description = '年代大剧预告片',
  }) => {
    'bvid': bvid,
    'title': title,
    'pic': pic,
    'duration': duration,
    'author': author,
    'play': play,
    'description': description,
  };

  group('parseBilibiliSearchResult', () {
    test('取 video 组第一条，标题去 em、封面转 https', () {
      final preview = parseBilibiliSearchResult(fixture(videos: [video()]));
      expect(preview, isNotNull);
      expect(preview!.bvid, 'BV1xx411c7mD');
      expect(preview.title, '繁花繁花预告');
      expect(preview.cover, 'https://i0.hdslb.com/bfs/archive/cover.jpg');
      expect(preview.durationSeconds, 92);
      expect(preview.author, '番剧出品');
      expect(preview.playCount, 123456);
      expect(preview.description, '年代大剧预告片');
      expect(preview.videoUrl, 'https://www.bilibili.com/video/BV1xx411c7mD');
    });

    test('非 video 组不取，video 组为空回 null', () {
      expect(
        parseBilibiliSearchResult({
          'code': 0,
          'data': {
            'result': [
              {
                'result_type': 'live',
                'data': [video()],
              },
            ],
          },
        }),
        isNull,
      );
      expect(parseBilibiliSearchResult(fixture(videos: [])), isNull);
    });

    test('code != 0、缺 bvid、缺 data 都回 null', () {
      expect(parseBilibiliSearchResult(fixture(code: -404)), isNull);
      expect(
        parseBilibiliSearchResult(fixture(videos: [video(bvid: '')])),
        isNull,
      );
      expect(parseBilibiliSearchResult({'code': 0}), isNull);
      expect(parseBilibiliSearchResult({}), isNull);
    });

    test('duration 支持 h:mm:ss 与数字秒', () {
      expect(
        parseBilibiliSearchResult(
          fixture(videos: [video(duration: '1:02:03')]),
        )!.durationSeconds,
        3723,
      );
      final numeric = video()..['duration'] = 45;
      expect(
        parseBilibiliSearchResult(fixture(videos: [numeric]))!.durationSeconds,
        45,
      );
    });
  });

  group('BilibiliPreview.durationFromText', () {
    test('mm:ss / h:mm:ss / 非法格式', () {
      expect(BilibiliPreview.durationFromText('01:32'), 92);
      expect(BilibiliPreview.durationFromText('1:02:03'), 3723);
      expect(BilibiliPreview.durationFromText(''), 0);
      expect(BilibiliPreview.durationFromText('abc'), 0);
      expect(BilibiliPreview.durationFromText('1:2:3:4'), 0);
    });
  });

  group('bilibiliSearchUri', () {
    test('只搜视频，keyword 进 query', () {
      final uri = bilibiliSearchUri(' 繁花 ');
      expect(uri.host, 'api.bilibili.com');
      expect(uri.path, '/x/web-interface/search/all/v2');
      expect(uri.queryParameters['keyword'], '繁花');
      expect(uri.queryParameters['search_type'], 'video');
    });
  });

  group('BilibiliPreviewService.search', () {
    // http.Response(String) 没带 charset 时按 latin1 编码 body，中文直接
    // 抛错；这里用字节体 + utf8 声明，模拟真实服务端的回包。
    http.Response jsonResponse(Object json) => http.Response.bytes(
      utf8.encode(jsonEncode(json)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    test('200 + 正常回包出预览', () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'api.bilibili.com');
        return jsonResponse(fixture(videos: [video()]));
      });
      final preview = await BilibiliPreviewService(client: client).search('繁花');
      expect(preview?.bvid, 'BV1xx411c7mD');
    });

    test('非 200、脏 JSON、空标题都回 null 不抛', () async {
      final badStatus = MockClient((_) async => http.Response('err', 500));
      expect(
        await BilibiliPreviewService(client: badStatus).search('繁花'),
        isNull,
      );
      final badJson = MockClient((_) async => http.Response('not-json', 200));
      expect(
        await BilibiliPreviewService(client: badJson).search('繁花'),
        isNull,
      );
      final ok = MockClient(
        (_) async => jsonResponse(fixture(videos: [video()])),
      );
      expect(await BilibiliPreviewService(client: ok).search('  '), isNull);
    });
  });
}
