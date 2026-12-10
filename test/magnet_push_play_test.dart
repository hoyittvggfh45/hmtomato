// 推送播放共享入口单测（2026-12-10）：
// - 分类：磁力（大小写/空白容忍、缺 btih 拒绝）、m3u8（http/https、
//   路径 .m3u8、带查询参数）、mp4/空串/非链接一律 unsupported；
// - 首条可推送：多行文本取第一条可推送的，没有返回 null；
// - 解析器磁力腿：playable/needsLogin/failed/submitted 按原样映射
//   成 ready/failed/submitted，原因文案原样带回；
// - 解析器 m3u8 腿：探针 200 + #EXTM3U → ready 直推；404 →
//   失败带「打不开」原因；探针抛错 → 失败带「请求失败」原因；
// - 非两种链接 → 失败带明确文案；无效磁力不调磁力腿；
// - pushPlayDetailFor：单集「正片」、集 id 就是直链（direct）。
// 全部注入假件，不碰真库真网真 115。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_magnet_play.dart';
import 'package:fqapp/actress/push_play.dart';

const _magnet =
    'magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=test.mp4';
const _m3u8 = 'https://example.com/video/playlist.m3u8';
const _m3u8Query = 'https://example.com/hls/index.m3u8?token=abc&e=1';

Future<FeedProbeResponse> _probeOk(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async => FeedProbeResponse(
  statusCode: 200,
  headers: {'content-type': 'application/vnd.apple.mpegurl'},
  headBytes: '#EXTM3U\n#EXT-X-VERSION:3'.codeUnits,
);

Future<FeedProbeResponse> _probeNotFound(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async => const FeedProbeResponse(
  statusCode: 404,
  headers: {},
  headBytes: [],
);

Future<FeedProbeResponse> _probeThrows(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async => throw Exception('network down');

PushPlayResolver _resolver({
  Future<MagnetPlayOutcome> Function({
    required String code,
    required List<String> magnetUrls,
  })?
  playMagnet,
  FeedProbeFetch? probeStream,
}) => PushPlayResolver(
  playMagnet:
      playMagnet ??
      ({required String code, required List<String> magnetUrls}) async =>
          MagnetPlayOutcome.failed('should not be called'),
  probeStream: probeStream,
);

void main() {
  group('classifyPushPlayLink', () {
    test('磁力：标准/大写/前后空白都认', () {
      expect(classifyPushPlayLink(_magnet), PushPlayLinkKind.magnet);
      expect(
        classifyPushPlayLink(
          '  MAGNET:?XT=URN:BTIH:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA  ',
        ),
        PushPlayLinkKind.magnet,
      );
    });

    test('磁力：缺 btih / 空哈希不认', () {
      expect(classifyPushPlayLink('magnet:?xt=urn:sha1:abc'), isNot(
        PushPlayLinkKind.magnet,
      ));
      expect(
        classifyPushPlayLink('magnet:?xt=urn:btih:'),
        PushPlayLinkKind.unsupported,
      );
    });

    test('m3u8：http/https、带查询参数都认', () {
      expect(classifyPushPlayLink(_m3u8), PushPlayLinkKind.m3u8);
      expect(classifyPushPlayLink(_m3u8Query), PushPlayLinkKind.m3u8);
      expect(
        classifyPushPlayLink('HTTPS://EXAMPLE.COM/A.M3U8'),
        PushPlayLinkKind.m3u8,
      );
    });

    test('mp4 / 空串 / 非链接一律 unsupported', () {
      expect(
        classifyPushPlayLink('https://example.com/a.mp4'),
        PushPlayLinkKind.unsupported,
      );
      expect(classifyPushPlayLink(''), PushPlayLinkKind.unsupported);
      expect(classifyPushPlayLink('   '), PushPlayLinkKind.unsupported);
      expect(
        classifyPushPlayLink('not a link'),
        PushPlayLinkKind.unsupported,
      );
    });
  });

  group('firstPushableLink', () {
    test('多行文本取第一条可推送的', () {
      expect(
        firstPushableLink('hello\n$_m3u8\n$_magnet'),
        _m3u8,
      );
      expect(
        firstPushableLink('junk\n$_magnet\n$_m3u8'),
        _magnet,
      );
    });

    test('没有可推送的返回 null', () {
      expect(firstPushableLink('hello\nhttps://example.com/a.mp4'), isNull);
      expect(firstPushableLink(''), isNull);
    });
  });

  group('PushPlayResolver 磁力腿', () {
    test('playable → ready，地址与请求头原样带回', () async {
      final resolver = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async =>
            MagnetPlayOutcome.playable(
              url: 'https://pan.example.com/file.mp4',
              headers: {'Referer': 'https://pan.example.com/'},
            ),
      );
      final outcome = await resolver.resolve(link: _magnet, code: 'IPX-811');
      expect(outcome.kind, PushPlayKind.ready);
      expect(outcome.url, 'https://pan.example.com/file.mp4');
      expect(outcome.headers['Referer'], 'https://pan.example.com/');
      expect(outcome.statusText, '播放中');
    });

    test('needsLogin / failed → failed，原因文案原样带回', () async {
      final login = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async =>
            MagnetPlayOutcome.needsLogin('115 还没登入'),
      );
      final a = await login.resolve(link: _magnet);
      expect(a.kind, PushPlayKind.failed);
      expect(a.message, '115 还没登入');
      expect(a.statusText, startsWith('播不了：'));

      final failed = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async =>
            MagnetPlayOutcome.failed('离线提交失败'),
      );
      final b = await failed.resolve(link: _magnet);
      expect(b.kind, PushPlayKind.failed);
      expect(b.message, '离线提交失败');
    });

    test('submitted → submitted，状态文案带回', () async {
      final resolver = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async =>
            MagnetPlayOutcome.submitted('已提交离线，下好后回来点播'),
      );
      final outcome = await resolver.resolve(link: _magnet);
      expect(outcome.kind, PushPlayKind.submitted);
      expect(outcome.message, '已提交离线，下好后回来点播');
    });

    test('无效磁力不调磁力腿，直接失败', () async {
      var called = false;
      final resolver = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async {
          called = true;
          return MagnetPlayOutcome.failed('x');
        },
      );
      final outcome = await resolver.resolve(link: 'https://example.com/a.mp4');
      expect(called, isFalse);
      expect(outcome.kind, PushPlayKind.failed);
      expect(outcome.message, contains('既不是磁力链接也不是 m3u8'));
    });
  });

  group('PushPlayResolver m3u8 腿', () {
    test('探针 200 + #EXTM3U → ready 直推', () async {
      final resolver = _resolver(probeStream: _probeOk);
      final outcome = await resolver.resolve(link: _m3u8);
      expect(outcome.kind, PushPlayKind.ready);
      expect(outcome.url, _m3u8);
      expect(outcome.via115, isFalse);
    });

    test('探针 404 → failed，原因写明打不开', () async {
      final resolver = _resolver(probeStream: _probeNotFound);
      final outcome = await resolver.resolve(link: _m3u8);
      expect(outcome.kind, PushPlayKind.failed);
      expect(outcome.message, contains('打不开'));
      expect(outcome.statusText, startsWith('播不了：'));
    });

    test('探针抛错 → failed，原因写明请求失败', () async {
      final resolver = _resolver(probeStream: _probeThrows);
      final outcome = await resolver.resolve(link: _m3u8);
      expect(outcome.kind, PushPlayKind.failed);
      expect(outcome.message, contains('请求失败'));
    });

    test('m3u8 不调磁力腿', () async {
      var called = false;
      final resolver = _resolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) async {
          called = true;
          return MagnetPlayOutcome.failed('x');
        },
        probeStream: _probeOk,
      );
      await resolver.resolve(link: _m3u8);
      expect(called, isFalse);
    });
  });

  test('pushPlayDetailFor：单集正片、集 id 就是直链', () {
    final outcome = PushPlayOutcome.ready(url: _m3u8, via115: false);
    final detail = pushPlayDetailFor(
      outcome: outcome,
      title: '测试片',
      dramaId: 'm3u8:$_m3u8',
      source: 'm3u8',
      tags: const ['IPX-811'],
    );
    expect(detail.drama.id, 'm3u8:$_m3u8');
    expect(detail.drama.title, '测试片');
    expect(detail.episodes, hasLength(1));
    expect(detail.episodes.first.id, _m3u8);
    expect(detail.episodes.first.title, '正片');
    expect(detail.episodes.first.raw['direct'], isTrue);
  });
}
