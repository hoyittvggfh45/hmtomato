import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/egress_http.dart';
import 'package:fqapp/services/proxy_node.dart';
import 'package:fqapp/services/proxy_tunnel.dart';

// 本地假服务全套：Trojan（TLS）／VLESS（明文＋TLS）假服务端＋
// 明文 HTTP 源站。证书是 test/fixtures 下的自签证书（SAN 含
// 127.0.0.1），客户端用 skipCertVerify 走通；真节点用合法证书，
// 默认校验不动。
const _trojanPassword = 'test-password';
const _vlessUuid = '550e8400-e29b-41d4-a716-446655440000';

String _trojanHexPassword() =>
    sha224.convert(utf8.encode(_trojanPassword)).toString();

List<int> _uuidBytes() {
  final compact = _vlessUuid.replaceAll('-', '');
  final bytes = <int>[];
  for (var i = 0; i < 32; i += 2) {
    bytes.add(int.parse(compact.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

Future<List<int>> _readUpTo(
  StreamIterator<List<int>> it,
  List<int> buf,
  int count,
) async {
  while (buf.length < count) {
    if (!await it.moveNext()) throw const SocketException('假服务连接断开');
    buf.addAll(it.current);
  }
  final out = buf.sublist(0, count);
  buf.removeRange(0, count);
  return out;
}

Future<String> _readLine(StreamIterator<List<int>> it, List<int> buf) async {
  while (true) {
    final newline = buf.indexOf(0x0A);
    if (newline >= 0) {
      final line = utf8.decode(buf.sublist(0, newline));
      buf.removeRange(0, newline + 1);
      return line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
    }
    if (!await it.moveNext()) throw const SocketException('假服务连接断开');
    buf.addAll(it.current);
  }
}

Future<(String, int)> _readAddress(
  StreamIterator<List<int>> it,
  List<int> buf,
) async {
  final atyp = (await _readUpTo(it, buf, 1))[0];
  if (atyp == 0x01) {
    final bytes = await _readUpTo(it, buf, 4);
    return (
      InternetAddress.fromRawAddress(Uint8List.fromList(bytes)).address,
      4,
    );
  }
  if (atyp == 0x03) {
    final length = (await _readUpTo(it, buf, 1))[0];
    final bytes = await _readUpTo(it, buf, length);
    return (utf8.decode(bytes), length);
  }
  if (atyp == 0x04) {
    final bytes = await _readUpTo(it, buf, 16);
    return (
      InternetAddress.fromRawAddress(Uint8List.fromList(bytes)).address,
      16,
    );
  }
  throw const SocketException('假服务：未知地址类型');
}

/// 读完握手头后把剩余字节与后续流双向转发到源站。
Future<void> _relay(
  StreamIterator<List<int>> it,
  List<int> buf,
  Socket downstream,
  Socket upstream,
) async {
  if (buf.isNotEmpty) upstream.add(List<int>.of(buf));
  buf.clear();
  upstream.listen(
    (data) => downstream.add(data),
    onError: (_) => downstream.close(),
    onDone: () => downstream.close(),
  );
  try {
    while (await it.moveNext()) {
      upstream.add(it.current);
    }
  } catch (_) {
    // 客户端断开即结束。
  } finally {
    await upstream.close();
  }
}

Future<void> _handleTrojan(Socket socket) async {
  final it = StreamIterator<List<int>>(socket);
  final buf = <int>[];
  try {
    final line = await _readLine(it, buf);
    if (line != _trojanHexPassword()) {
      await socket.close();
      return;
    }
    final cmd = (await _readUpTo(it, buf, 1))[0];
    if (cmd != 0x01) {
      await socket.close();
      return;
    }
    final (host, _) = await _readAddress(it, buf);
    final portBytes = await _readUpTo(it, buf, 2);
    final port = (portBytes[0] << 8) | portBytes[1];
    await _readUpTo(it, buf, 2); // 末尾 CRLF
    final upstream = await Socket.connect(host, port);
    await _relay(it, buf, socket, upstream);
  } catch (_) {
    await socket.close();
  }
}

Future<void> _handleVless(Socket socket) async {
  final it = StreamIterator<List<int>>(socket);
  final buf = <int>[];
  try {
    final version = (await _readUpTo(it, buf, 1))[0];
    final uuid = await _readUpTo(it, buf, 16);
    final addonLength = (await _readUpTo(it, buf, 1))[0];
    final cmd = (await _readUpTo(it, buf, 1))[0];
    final portBytes = await _readUpTo(it, buf, 2);
    final port = (portBytes[0] << 8) | portBytes[1];
    if (addonLength > 0) await _readUpTo(it, buf, addonLength);
    if (version != 0x00 || cmd != 0x01 || uuid.toString() != _uuidBytes().toString()) {
      await socket.close();
      return;
    }
    final (host, _) = await _readAddress(it, buf);
    final upstream = await Socket.connect(host, port);
    socket.add(<int>[0x00, 0x00]); // VLESS 响应头：版本 0＋附加长度 0
    await socket.flush();
    await _relay(it, buf, socket, upstream);
  } catch (_) {
    await socket.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer origin;
  late HttpServer originHttps;
  late SecureServerSocket trojanServer;
  late ServerSocket vlessServer;
  late SecureServerSocket vlessTlsServer;

  setUpAll(() async {
    origin = await HttpServer.bind('127.0.0.1', 0);
    origin.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/hello') {
        response.write('hello-tunnel');
        await response.close();
      } else if (request.uri.path == '/chunked') {
        response.write('chunk-1-');
        response.write('chunk-2');
        await response.close();
      } else if (request.uri.path == '/redirect') {
        await response.redirect(Uri.parse('/hello'));
      } else if (request.uri.path == '/echo') {
        final body = await utf8.decodeStream(request);
        response.write('echo:$body');
        await response.close();
      } else {
        response.statusCode = HttpStatus.notFound;
        await response.close();
      }
    });

    final context = SecurityContext()
      ..useCertificateChain('test/fixtures/tunnel_test_cert.pem')
      ..usePrivateKey('test/fixtures/tunnel_test_key.pem');
    originHttps = await HttpServer.bindSecure('127.0.0.1', 0, context);
    originHttps.listen((request) async {
      request.response.write('hello-tunnel');
      await request.response.close();
    });
    trojanServer = await SecureServerSocket.bind('127.0.0.1', 0, context);
    trojanServer.listen(_handleTrojan);
    vlessServer = await ServerSocket.bind('127.0.0.1', 0);
    vlessServer.listen(_handleVless);
    vlessTlsServer = await SecureServerSocket.bind('127.0.0.1', 0, context);
    vlessTlsServer.listen(_handleVless);
  });

  tearDownAll(() async {
    await origin.close(force: true);
    await originHttps.close(force: true);
    await trojanServer.close();
    await vlessServer.close();
    await vlessTlsServer.close();
  });

  tearDown(() {
    EgressHttp.resetForTest();
  });

  ProxyNode trojanNode() => ProxyNode(
        type: ProxyNodeKind.trojan,
        host: '127.0.0.1',
        port: trojanServer.port,
        password: _trojanPassword,
        sni: '127.0.0.1',
        skipCertVerify: true,
      );

  ProxyNode vlessNode() => const ProxyNode(
        type: ProxyNodeKind.vless,
        host: '127.0.0.1',
        port: 0, // 每个用例里 copyWith 填端口
        username: _vlessUuid,
        security: 'none',
      );

  Uri originUri(String path) =>
      Uri.parse('http://127.0.0.1:${origin.port}$path');

  group('Trojan 隧道端到端', () {
    test('GET 走隧道拿到源站回包', () async {
      final client = TunneledHttpClient(
        node: trojanNode(),
        fallbackDirect: false,
      );
      final response = await client.get(originUri('/hello'));
      expect(response.statusCode, 200);
      expect(response.body, 'hello-tunnel');
      client.close();
    });

    test('HTTPS 在隧道内再做一次 TLS（TLS 套 TLS）', () async {
      final client = TunneledHttpClient(
        node: trojanNode(),
        fallbackDirect: false,
        innerBadCertificateCallback: (_) => true,
      );
      final response = await client.get(
        Uri.parse('https://127.0.0.1:${originHttps.port}/hello'),
      );
      expect(response.statusCode, 200);
      expect(response.body, 'hello-tunnel');
      client.close();
    });

    test('chunked 回包能拼对', () async {
      final client = TunneledHttpClient(
        node: trojanNode(),
        fallbackDirect: false,
      );
      final response = await client.get(originUri('/chunked'));
      expect(response.statusCode, 200);
      expect(response.body, 'chunk-1-chunk-2');
      client.close();
    });

    test('302 跟随到目标页，POST 带 body 回显', () async {
      final client = TunneledHttpClient(
        node: trojanNode(),
        fallbackDirect: false,
      );
      final redirected = await client.get(originUri('/redirect'));
      expect(redirected.statusCode, 200);
      expect(redirected.body, 'hello-tunnel');
      final echoed = await client.post(
        originUri('/echo'),
        body: 'abc',
      );
      expect(echoed.statusCode, 200);
      expect(echoed.body, 'echo:abc');
      client.close();
    });

    test('密码错时建隧道失败（不开回落则抛错）', () async {
      final client = TunneledHttpClient(
        node: trojanNode().copyWith(password: 'wrong-password'),
        fallbackDirect: false,
      );
      await expectLater(client.get(originUri('/hello')), throwsA(anything));
      client.close();
    });

    test('Trojan 测活：本地隧道通即返回延迟', () async {
      final latency = await ProxyTunnel.probe(
        trojanNode(),
        targetHost: '127.0.0.1',
        targetPort: origin.port,
      );
      expect(latency, isNotNull);
      expect(latency!, greaterThanOrEqualTo(0));
    });
  });

  group('VLESS 隧道端到端', () {
    test('明文 VLESS GET 走通', () async {
      final client = TunneledHttpClient(
        node: vlessNode().copyWith(port: vlessServer.port),
        fallbackDirect: false,
      );
      final response = await client.get(originUri('/hello'));
      expect(response.statusCode, 200);
      expect(response.body, 'hello-tunnel');
      client.close();
    });

    test('VLESS + TLS GET 走通', () async {
      final client = TunneledHttpClient(
        node: vlessNode().copyWith(
          port: vlessTlsServer.port,
          security: 'tls',
          sni: '127.0.0.1',
          skipCertVerify: true,
        ),
        fallbackDirect: false,
      );
      final response = await client.get(originUri('/hello'));
      expect(response.statusCode, 200);
      expect(response.body, 'hello-tunnel');
      client.close();
    });

    test('UUID 错时服务端拒绝，客户端抛错', () async {
      final client = TunneledHttpClient(
        node: vlessNode().copyWith(
          port: vlessServer.port,
          username: '11111111-1111-1111-1111-111111111111',
        ),
        fallbackDirect: false,
      );
      await expectLater(client.get(originUri('/hello')), throwsA(anything));
      client.close();
    });

    test('VLESS 测活：本地隧道通即返回延迟', () async {
      final latency = await ProxyTunnel.probe(
        vlessNode().copyWith(port: vlessServer.port),
        targetHost: '127.0.0.1',
        targetPort: origin.port,
      );
      expect(latency, isNotNull);
    });

    test('Reality 测活只做 TLS 连通性（不发 VLESS 头）', () async {
      final latency = await ProxyTunnel.probe(
        const ProxyNode(
          type: ProxyNodeKind.vless,
          host: '127.0.0.1',
          port: 0,
          username: _vlessUuid,
          security: 'reality',
          sni: '127.0.0.1',
          skipCertVerify: true,
        ).copyWith(port: vlessTlsServer.port),
        targetHost: '127.0.0.1',
        targetPort: origin.port,
      );
      expect(latency, isNotNull);
    });
  });

  group('出口工厂的隧道选择', () {
    test('Trojan 出口返回隧道客户端，HTTP 出口不走隧道', () {
      EgressHttp.configure(
        proxyUrl: 'trojan://pw@127.0.0.1:1080?sni=sni.example.com',
        tier: ProxyTier.fetchOnly,
        fallbackDirect: true,
      );
      expect(
        EgressHttp.tunnelNodeFor(EgressScope.fetch)?.type,
        ProxyNodeKind.trojan,
      );
      expect(EgressHttp.createClient(), isA<TunneledHttpClient>());
      expect(EgressHttp.dartProxyUrlFor(EgressScope.fetch), isNull);

      EgressHttp.configure(
        proxyUrl: 'http://127.0.0.1:8080',
        tier: ProxyTier.fetchOnly,
        fallbackDirect: true,
      );
      expect(EgressHttp.tunnelNodeFor(EgressScope.fetch), isNull);
      expect(EgressHttp.createClient(), isNot(isA<TunneledHttpClient>()));
    });

    test('VLESS Reality 不进隧道（返回 null），仅代理取页档不覆盖播放漏斗', () {
      EgressHttp.configure(
        proxyUrl:
            'vless://550e8400-e29b-41d4-a716-446655440000@127.0.0.1:443?encryption=none&security=reality&sni=www.example.com',
        tier: ProxyTier.fetchOnly,
        fallbackDirect: true,
      );
      expect(EgressHttp.tunnelNodeFor(EgressScope.fetch), isNull);
      expect(EgressHttp.tunnelNodeFor(EgressScope.playbackFunnel), isNull);

      EgressHttp.configure(
        proxyUrl: 'trojan://pw@127.0.0.1:1080',
        tier: ProxyTier.fetchOnly,
        fallbackDirect: true,
      );
      expect(EgressHttp.tunnelNodeFor(EgressScope.fetch), isNotNull);
      expect(EgressHttp.tunnelNodeFor(EgressScope.playbackFunnel), isNull);
    });

    test('隧道失败触发 onProxyFailure（自动切换用）', () async {
      var notified = false;
      EgressHttp.onProxyFailure = () => notified = true;
      EgressHttp.configure(
        proxyUrl: 'trojan://pw@127.0.0.1:1',
        tier: ProxyTier.fetchOnly,
        fallbackDirect: false,
      );
      final client = EgressHttp.createClient();
      await expectLater(
        client.get(Uri.parse('http://127.0.0.1:9/nope')),
        throwsA(anything),
      );
      expect(notified, isTrue);
      client.close();
    });
  });
}
