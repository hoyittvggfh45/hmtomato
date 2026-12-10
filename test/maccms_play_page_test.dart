import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/maccms_play_page.dart';

String b64(String s) => base64Encode(utf8.encode(s));

/// JS escape() 形态：非 ASCII 转 %uXXXX，保留字符原样。
String jsEscape(String s) {
  final out = StringBuffer();
  for (final unit in s.codeUnits) {
    if (unit < 128 &&
        RegExp(r'[A-Za-z0-9@*_+\-./]').hasMatch(String.fromCharCode(unit))) {
      out.writeCharCode(unit);
    } else if (unit < 256) {
      out.write('%${unit.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    } else {
      out.write('%u${unit.toRadixString(16).toUpperCase().padLeft(4, '0')}');
    }
  }
  return out.toString();
}

void main() {
  group('isMacCmsPlayUrl', () {
    test('只认苹果CMS播放页', () {
      expect(
        isMacCmsPlayUrl(
          'https://a.com/index.php/vod/play/id/123/sid/1/nid/2.html',
        ),
        isTrue,
      );
      expect(
        isMacCmsPlayUrl(
          'https://a.com/index.php/vod/play/id/123/sid/1/nid/2.html?x=1',
        ),
        isTrue,
      );
      expect(
        isMacCmsPlayUrl('https://a.com/index.php/vod/detail/id/1.html'),
        isFalse,
      );
      expect(
        isMacCmsPlayUrl('https://a.com/vod/play/id/1/sid/1/nid/1.html'),
        isFalse,
      );
      expect(isMacCmsPlayUrl('https://a.com/x/index.m3u8'), isFalse);
    });
  });

  group('extractPlayerAaaa', () {
    test('括号配平，字符串里的 {} 不带偏', () {
      const html =
          '<script>var player_aaaa={"flag":"play","encrypt":0,'
          '"url":"https://cdn/a{b}.m3u8","note":"}x{"};</script>';
      final config = extractPlayerAaaa(html);
      expect(config, contains('"url"'));
      expect(parsePlayerAaaaUrl(config), 'https://cdn/a{b}.m3u8');
    });

    test('无配置回空', () {
      expect(extractPlayerAaaa('<html>VIP</html>'), '');
      expect(parsePlayerAaaaUrl(''), '');
    });
  });

  group('三种加密', () {
    test('encrypt=0 明文', () {
      expect(
        decodeMacCmsUrl('https://cdn/x/index.m3u8', 0),
        'https://cdn/x/index.m3u8',
      );
    });

    test('encrypt=1 base64+unescape', () {
      const plain = 'https://cdn/中文目录/index.m3u8';
      expect(decodeMacCmsUrl(b64(jsEscape(plain)), 1), plain);
    });

    test('encrypt=2 base64 UTF-8 明文自动判断', () {
      const plain = 'https://cdn/中文目录/index.m3u8';
      expect(decodeMacCmsUrl(b64(plain), 2), plain);
    });

    test('encrypt=2 base64 转义串自动判断', () {
      const plain = 'https://cdn/中文目录/index.m3u8';
      expect(decodeMacCmsUrl(b64(jsEscape(plain)), 2), plain);
    });

    test('encrypt=2 base64+JSON 取内层 url', () {
      final payload = b64(jsonEncode({'url': 'https://cdn/y/index.m3u8'}));
      expect(decodeMacCmsUrl(payload, 2), 'https://cdn/y/index.m3u8');
    });

    test('整页配置解析', () {
      final html =
          'var player_aaaa=${jsonEncode({'encrypt': 1, 'url': b64(jsEscape('https://cdn/z/index.m3u8'))})};';
      expect(
        parsePlayerAaaaUrl(extractPlayerAaaa(html)),
        'https://cdn/z/index.m3u8',
      );
    });
  });

  group('封面反推探测', () {
    test('候选目录+常见命名', () {
      final candidates = macCmsProbeCandidates(
        'https://cdn.com/vod/2024/abc/cover.jpg',
      );
      expect(candidates.first, 'https://cdn.com/vod/2024/abc/index.m3u8');
      expect(
        candidates,
        contains('https://cdn.com/vod/2024/abc/hls/index.m3u8'),
      );
      expect(
        candidates,
        contains('https://cdn.com/vod/2024/abc/1000kb/hls/index.m3u8'),
      );
      expect(candidates, contains('https://cdn.com/vod/2024/abc/0.m3u8'));
      expect(candidates, contains('https://cdn.com/vod/2024/index.mp4'));
      expect(macCmsProbeCandidates('not-a-url'), isEmpty);
    });

    test('探测判定', () {
      expect(
        isPlayableProbeResponse(
          statusCode: 200,
          contentType: 'text/html',
          bodyStart: '#EXTM3U\n',
        ),
        isTrue,
      );
      expect(
        isPlayableProbeResponse(
          statusCode: 206,
          contentType: 'video/mp4',
          bodyStart: '',
        ),
        isTrue,
      );
      expect(
        isPlayableProbeResponse(
          statusCode: 404,
          contentType: 'video/mp4',
          bodyStart: '#EXTM3U',
        ),
        isFalse,
      );
      expect(
        isPlayableProbeResponse(
          statusCode: 200,
          contentType: 'text/html',
          bodyStart: '<html>',
        ),
        isFalse,
      );
    });

    test('VIP页无配置走封面探测', () async {
      final url = await resolveMacCmsPlayPage(
        'https://a.com/index.php/vod/play/id/1/sid/1/nid/1.html',
        pageFetcher: (_) async => '<meta property="og:image" content="https://cdn.com/v/abc/cover.jpg">VIP',
        prober: (candidate) async =>
            candidate.endsWith('/hls/index.m3u8') && candidate.contains('/abc/')
            ? const MacCmsProbeResponse(statusCode: 200, bodyStart: '#EXTM3U')
            : const MacCmsProbeResponse(statusCode: 404),
      );
      expect(url, 'https://cdn.com/v/abc/hls/index.m3u8');
    });

    test('非播放页不动', () async {
      var fetched = false;
      final url = await resolveMacCmsPlayPage(
        'https://a.com/index.php/vod/detail/id/1.html',
        pageFetcher: (_) async {
          fetched = true;
          return '';
        },
      );
      expect(url, '');
      expect(fetched, isFalse);
    });
  });

  // C-B9：默认探测器复用单例 client，不再每次新建不关闭。
  group('默认探测器共用 client', () {
    test('本地站：默认探测器连续两次都探到可播地址，且共用同一 client', () async {
      // flutter_test 绑定把 HttpClient 全局 mock 成 400：本测试在
      // 真实现 override 的 zone 里跑（基类 createHttpClient 直
      // 建真 client），跑完 zone 即失效，不影响其它测试。
      await HttpOverrides.runWithHttpOverrides(() async {
        await _probeTwiceAgainstLocalServer();
      }, _RealHttpOverrides());
    });
  });
}

/// 真 HttpClient 直通（绕过 flutter_test 的 400 mock），仅上面
/// 的本地站测试用：基类 createHttpClient 直建真 client。
class _RealHttpOverrides extends HttpOverrides {}

Future<void> _probeTwiceAgainstLocalServer() async {
  var probeHits = 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    probeHits++;
    if (request.uri.path.endsWith('.m3u8')) {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('application', 'x-mpegURL')
        ..write('#EXTM3U\n#EXT-X-VERSION:3\n');
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  });
  final port = server.port;
  final pageUrl =
      'http://127.0.0.1:$port/index.php/vod/play/id/1/sid/1/nid/1.html';
  final coverUrl = 'http://127.0.0.1:$port/v/abc/cover.jpg';
  final html = '<meta property="og:image" content="$coverUrl">VIP';
  final first = await resolveMacCmsPlayPage(
    pageUrl,
    pageFetcher: (_) async => html,
  );
  final second = await resolveMacCmsPlayPage(
    pageUrl,
    pageFetcher: (_) async => html,
  );
  expect(first, 'http://127.0.0.1:$port/v/abc/index.m3u8');
  // 第二次仍走同一个 client 且能复用连接：若探测器在第一次
  // 后被关掉/丢弃，第二次会探不到而回空串。
  expect(second, 'http://127.0.0.1:$port/v/abc/index.m3u8');
  expect(probeHits, greaterThan(0));
  expect(identical(probeClientForTest, probeClientForTest), isTrue);
}
