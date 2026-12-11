import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/local_media_proxy.dart';

/// 115 播放 403 定根（2026-12-11 用户实报 SSIS-419）：
/// 磁力点播链现取的是一条新鲜直链（t=1797377569，2026-12-15
/// 才过期），403 不是过期，是头丢了——f=3 直链要求播放请求
/// UA 与取链时一致（空）+ 带下载会话 Cookie，但直链分支
/// 从没把头带给播放器：contentLoader 只回 video_url/key_hex，
/// resolve 直链分支不走 _proxyIfNeeded，NativePlayer.create
/// 通道里根本没有 headers 参数，原生 EXO 拿自己的默认 UA、
/// 不带 Cookie 去拉流，CDN 按 f=3 校验直接回 403；重试
/// refreshSource 只重跑 contentLoader，同一条链撞三次。
///
/// 修法：直链分支带头时走本地代理（与站内路 drama_site_play
/// 同款口径），代理拿空 UA + Cookie 取上游、流给播放器；
/// contentLoader 把 plan.headers 一并带上（弹窗展示 +
/// MPV/MDK 核直发头）。本文件钉死 resolve 这一跳：头真到
/// 上游、无头不走代理、fromResponse 的头解析。
void main() {
  HttpOverrides? savedOverrides;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 全局 testExecutable 初始化了 TestWidgetsFlutterBinding，
    // 它装的假 HttpClient 会把真回环请求拦成 400；本文件要测
    // 真回环（代理→上游），按 cached_dramas_page_test 同款口径
    // 摘掉 mock，跑完恢复。
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() async {
    HttpOverrides.global = savedOverrides;
    LocalMediaProxy.instance.debugResetForTest();
  });

  const downloadCookie =
      'abcdef0123456789abcdef0123456789=0123456789abcdef0123456789abcdef';

  Future<HttpServer> startOrigin({
    required List<(String method, String? ua, String? cookie)> seen,
  }) async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin.listen((request) async {
      seen.add((
        request.method,
        request.headers.value('user-agent'),
        request.headers.value('cookie'),
      ));
      if (request.method == 'HEAD') {
        request.response.headers.contentType = ContentType('video', 'mp4');
        request.response.headers.contentLength = 8;
        await request.response.close();
        return;
      }
      final bytes = [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70];
      request.response.headers.contentType = ContentType('video', 'mp4');
      request.response.headers.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });
    return origin;
  }

  test('直链带 115 f=3 头：resolve 走本地代理，上游收到空 UA + 下载 Cookie', () async {
    final seen = <(String, String?, String?)>[];
    final origin = await startOrigin(seen: seen);
    addTearDown(() => origin.close(force: true));
    final target =
        'http://127.0.0.1:${origin.port}/SSIS-419-UC.mp4?t=1797377569&f=3';

    final repo = XiuxianAppRepository();
    final plan = await repo.resolve(
      Drama(id: 'magnet:SSIS-419', source: 'magnet', title: 'SSIS-419'),
      Episode({
        'id': target,
        'title': '正片',
        'direct': true,
        'headers': {'User-Agent': '', 'Cookie': downloadCookie},
      }, 1),
    );

    // 走代理：播放器只看到回环代理地址，不再直连 CDN。
    expect(plan.url.startsWith('http://127.0.0.1:'), isTrue);
    expect(plan.url, contains('/r/'));
    expect(plan.url, isNot(contains('SSIS-419')));
    // plan.headers 保留（弹窗展示用），不丢。
    expect(plan.headers['User-Agent'], '');
    expect(plan.headers['Cookie'], downloadCookie);

    // 经代理拉流：上游收到的必须是契约头——空 UA + 下载 Cookie。
    final res = await http.get(
      Uri.parse(plan.url),
      headers: {HttpHeaders.rangeHeader: 'bytes=0-7'},
    );
    expect(res.statusCode, anyOf(200, 206));
    expect(res.bodyBytes, [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]);
    final gets = seen.where((e) => e.$1 == 'GET').toList();
    expect(gets, isNotEmpty);
    expect(gets.any((e) => e.$2 == ''), isTrue, reason: '上游应收到空 UA');
    expect(
      gets.any((e) => e.$3 == downloadCookie),
      isTrue,
      reason: '上游应收到下载会话 Cookie',
    );
  });

  test('直链无头：resolve 不走代理，原地址原样回', () async {
    const target = 'https://example.test/video/SSIS-419.mp4';
    final repo = XiuxianAppRepository();
    final plan = await repo.resolve(
      Drama(id: 'magnet:SSIS-419', source: 'magnet', title: 'SSIS-419'),
      Episode({'id': target, 'title': '正片', 'direct': true}, 1),
    );
    expect(plan.url, target);
    expect(plan.headers, isEmpty);
  });

  test('contentLoader 回包形状：fromResponse 解析出 headers', () {
    const target = 'https://cdnfhnfile.115.com/x/SSIS-419-UC.mp4?t=1&f=3';
    final source = EpisodeSource.fromResponse({
      'video_url': target,
      'key_hex': '',
      'headers': {'User-Agent': '', 'Cookie': downloadCookie},
    });
    expect(source.url, target);
    expect(source.headers['User-Agent'], '');
    expect(source.headers['Cookie'], downloadCookie);
  });
}
