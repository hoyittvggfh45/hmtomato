import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/egress_http.dart';
import 'package:http/http.dart' as http;

/// 本地代理桩：一个只认代理请求的假 HTTP 代理 + 一个目标站。
///
/// 目标站绑在 127.0.0.1 随机端口；代理收到绝对地址请求后，记一笔
/// 命中，再把请求转给目标站（不论原域名是什么）。直连路径打不到
/// `spike.test` 这个假域名，所以「经代理才拿得到」可以实证。
class _StubServers {
  HttpServer? _target;
  HttpServer? _proxy;
  int targetPort = 0;
  int proxyPort = 0;
  int proxyHits = 0;
  final List<String> proxySeenHosts = <String>[];

  Future<void> start() async {
    _target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    targetPort = _target!.port;
    unawaited(
      _target!.listen((request) {
        request.response
          ..statusCode = HttpStatus.ok
          ..write('TARGET-OK')
          ..close();
      }).asFuture<void>(),
    );

    _proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxyPort = _proxy!.port;
    unawaited(
      _proxy!.listen((request) async {
        proxyHits++;
        proxySeenHosts.add(request.uri.host);
        final upstream = HttpClient();
        try {
          final upstreamRequest = await upstream.get(
            '127.0.0.1',
            targetPort,
            request.uri.path,
          );
          final upstreamResponse = await upstreamRequest.close();
          final body = await upstreamResponse.transform(utf8.decoder).join();
          request.response
            ..statusCode = upstreamResponse.statusCode
            ..write(body);
        } catch (_) {
          request.response.statusCode = HttpStatus.badGateway;
        } finally {
          upstream.close();
          await request.response.close();
        }
      }).asFuture<void>(),
    );
  }

  Future<void> stop() async {
    await _target?.close(force: true);
    await _proxy?.close(force: true);
  }
}

Future<String> _getWith(HttpClient client, String url) async {
  final request = await client.getUrl(Uri.parse(url));
  final response = await request.close();
  return response.transform(utf8.decoder).join();
}

void main() {
  // 注意：这里故意不用 TestWidgetsFlutterBinding——它会把
  // HttpClient 全局换成恒回 400 的假实现，本文件的本地代理桩
  // 实证需要真网络（全是 127.0.0.1 环回，不出本机）。
  final stub = _StubServers();

  setUpAll(() async {
    await stub.start();
  });

  tearDownAll(() async {
    await stub.stop();
  });

  setUp(() {
    EgressHttp.resetForTest();
    stub.proxyHits = 0;
    stub.proxySeenHosts.clear();
  });

  test('开代理经代理取页、关代理直连，两态走向不同', () async {
    // 开：出口指向本地代理桩，假域名只有经代理才解析得到。
    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:${stub.proxyPort}',
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    final proxiedClient = EgressHttp.createHttpClient();
    final viaProxy = await _getWith(
      proxiedClient,
      'http://spike.test:${stub.targetPort}/hello',
    );
    proxiedClient.close();
    expect(viaProxy, 'TARGET-OK');
    expect(stub.proxyHits, 1);
    expect(stub.proxySeenHosts, ['spike.test']);

    // 关：清出口后直连真地址，代理桩不再命中。
    EgressHttp.configure(
      proxyUrl: null,
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    final directClient = EgressHttp.createHttpClient();
    final direct = await _getWith(
      directClient,
      'http://127.0.0.1:${stub.targetPort}/hello',
    );
    directClient.close();
    expect(direct, 'TARGET-OK');
    expect(stub.proxyHits, 1, reason: '关代理后不应再经代理');
  });

  test('档位与协议面：仅取页不覆盖漏斗、全局覆盖、SOCKS 走不了 Dart', () {
    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:${stub.proxyPort}',
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    expect(EgressHttp.dartProxyUrlFor(EgressScope.fetch), isNotNull);
    expect(
      EgressHttp.dartProxyUrlFor(EgressScope.playbackFunnel),
      isNull,
      reason: '仅代理取页档下播放漏斗不走代理',
    );

    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:${stub.proxyPort}',
      tier: ProxyTier.global,
      fallbackDirect: true,
    );
    expect(
      EgressHttp.dartProxyUrlFor(EgressScope.playbackFunnel),
      isNotNull,
      reason: '全局档下播放漏斗也走代理',
    );

    EgressHttp.configure(
      proxyUrl: 'socks5h://127.0.0.1:1080',
      tier: ProxyTier.global,
      fallbackDirect: true,
    );
    expect(
      EgressHttp.dartProxyUrlFor(EgressScope.fetch),
      isNull,
      reason: 'dart:io 不支持 SOCKS，Dart 链只能直连',
    );

    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:${stub.proxyPort}',
      tier: ProxyTier.off,
      fallbackDirect: true,
    );
    expect(EgressHttp.dartProxyUrlFor(EgressScope.fetch), isNull);
  });

  test('package:http 客户端：代理死了按设置回落直连，关回落则报错', () async {
    // 代理指向无人监听的 1 号端口：连接必失败。
    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:1',
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    final fallbackClient = EgressHttp.createClient();
    final response = await fallbackClient.get(
      Uri.parse('http://127.0.0.1:${stub.targetPort}/hello'),
    );
    fallbackClient.close();
    expect(response.statusCode, HttpStatus.ok);
    expect(response.body, 'TARGET-OK');

    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:1',
      tier: ProxyTier.fetchOnly,
      fallbackDirect: false,
    );
    final strictClient = EgressHttp.createClient();
    await expectLater(
      strictClient.get(Uri.parse('http://127.0.0.1:${stub.targetPort}/hello')),
      throwsA(anything),
    );
    strictClient.close();
  });

  test('liveClient 按代换内层：出口变更后新请求走新出口', () async {
    EgressHttp.configure(
      proxyUrl: 'http://127.0.0.1:${stub.proxyPort}',
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    final live = EgressHttp.liveClient();
    final first = await http.Response.fromStream(
      await live.send(
        http.Request(
          'GET',
          Uri.parse('http://spike.test:${stub.targetPort}/hello'),
        ),
      ),
    );
    expect(first.body, 'TARGET-OK');
    expect(stub.proxyHits, 1);

    // 同一 liveClient 对象，出口清掉后应直连、不再命中代理。
    EgressHttp.configure(
      proxyUrl: null,
      tier: ProxyTier.fetchOnly,
      fallbackDirect: true,
    );
    final second = await live.get(
      Uri.parse('http://127.0.0.1:${stub.targetPort}/hello'),
    );
    expect(second.body, 'TARGET-OK');
    expect(stub.proxyHits, 1);
    live.close();
  });
}
