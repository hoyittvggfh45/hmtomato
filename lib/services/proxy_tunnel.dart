import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'proxy_node.dart';

/// Trojan / VLESS 隧道客户端（自动代理二期）。
///
/// 背景：dart:io 的 HttpClient 只支持 HTTP 代理，SOCKS5/Trojan/VLESS
/// 都走不了；Rust 核心与 jar 也只认 http(s)/socks5（核心
/// `set_egress_proxy` 会直接拒收 trojan/vless 协议）。所以这两类
/// 节点由 Dart 侧直连隧道承载：先按节点协议建一条到目标的 TCP
/// 隧道，再在隧道里发 HTTP/HTTPS（HTTPS 在隧道内再做一次 TLS）。
/// 取页链（[EgressHttp.createClient]）在隧道节点生效时返回
/// [TunneledHttpClient]；核心/jar 侧对这类节点传空串清代理，
/// 不让旧出口滞留。
///
/// 不支持的范围（诚实写在报告里，不假装）：
/// - VLESS + Reality：要定制 ClientHello（uTLS 级指纹）+ X25519
///   握手，Dart 原生 TLS 做不了。Reality 节点只解析入库、测连通性，
///   不参与选优、不走流量；
/// - VLESS ws/grpc 等非 tcp 传输：只解析入库，不走流量；
/// - Trojan/VLESS 只做 CONNECT 隧道，不做 UDP。
class ProxyTunnel {
  ProxyTunnel._();

  /// 测活探针目标（与 [ProxyAutoService] 同口径）。
  static const probeHost = 'www.gstatic.com';
  static const probePort = 443;

  static const _connectTimeout = Duration(seconds: 8);

  /// 按节点协议建一条到目标地址的隧道，返回已就绪的连接。
  /// - Trojan：TCP → TLS（SNI 取节点 sni，无则取节点 host）→
  ///   发 Trojan 握手（密码 SHA224 hex + CONNECT）；
  /// - VLESS：TCP（tls 时再包一层 TLS，SNI 同上）→ 发 VLESS 请求头
  ///   并读 2 字节响应头（目标已接通才回）。
  /// Reality / 非 tcp 传输抛 [UnsupportedError]。
  ///
  /// 注意 Dart 的 Socket 流只能监听一次：握手读与后续 HTTP 回包读
  /// 必须共用同一个 [_SocketReader]，所以 connect 把读器一起带回，
  /// 调用方不许再对 socket 另起监听。
  static Future<TunnelConnection> connect(
    ProxyNode node,
    String targetHost,
    int targetPort, {
    Duration timeout = _connectTimeout,
  }) async {
    switch (node.type) {
      case ProxyNodeKind.trojan:
        return _connectTrojan(node, targetHost, targetPort, timeout);
      case ProxyNodeKind.vless:
        return _connectVless(node, targetHost, targetPort, timeout);
      default:
        throw UnsupportedError('只有 Trojan/VLESS 走隧道，${node.type.name} 不走');
    }
  }

  /// 测活：返回延迟毫秒，null＝不通。
  /// - Trojan：建隧道到探针主机，握手完 300ms 内不断连即算通
  ///   （Trojan CONNECT 成功后服务端不回包，用“不断连”判定）；
  /// - VLESS（tls/none）：建隧道到探针主机并读到响应头即算通；
  /// - VLESS Reality：只做 TCP + TLS 握手到 SNI 域名（连通性），
  ///   不发 VLESS 头（原生 TLS 过不了 Reality 认证，见类注释）。
  /// 探针目标可覆盖（单测指向本地假服务，真机用默认目标）。
  static Future<int?> probe(
    ProxyNode node, {
    String targetHost = probeHost,
    int targetPort = probePort,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      if (node.type == ProxyNodeKind.vless && node.isReality) {
        return await _probeRealityReachability(node, stopwatch);
      }
      final conn = await connect(
        node,
        targetHost,
        targetPort,
        timeout: _connectTimeout,
      );
      try {
        if (node.type == ProxyNodeKind.trojan) {
          final alive = await Future.any<bool>([
            Future.delayed(const Duration(milliseconds: 300), () => true),
            conn.socket.done.then((_) => false),
          ]);
          stopwatch.stop();
          return alive ? stopwatch.elapsedMilliseconds : null;
        }
        stopwatch.stop();
        return stopwatch.elapsedMilliseconds;
      } finally {
        await conn.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<int?> _probeRealityReachability(
    ProxyNode node,
    Stopwatch stopwatch,
  ) async {
    Socket? raw;
    try {
      raw = await Socket.connect(
        node.host,
        node.port,
        timeout: _connectTimeout,
      );
      final sni = node.sni.isNotEmpty ? node.sni : node.host;
      final secure = await SecureSocket.secure(
        raw,
        host: sni,
        onBadCertificate:
            node.skipCertVerify ? (_) => true : null,
      ).timeout(_connectTimeout);
      raw = null;
      stopwatch.stop();
      await secure.close();
      return stopwatch.elapsedMilliseconds;
    } catch (_) {
      return null;
    } finally {
      await raw?.close();
    }
  }

  static Future<TunnelConnection> _connectTrojan(
    ProxyNode node,
    String targetHost,
    int targetPort,
    Duration timeout,
  ) async {
    final raw = await Socket.connect(node.host, node.port, timeout: timeout);
    try {
      final sni = node.sni.isNotEmpty ? node.sni : node.host;
      final secure = await SecureSocket.secure(
        raw,
        host: sni,
        onBadCertificate:
            node.skipCertVerify ? (_) => true : null,
      ).timeout(timeout);
      // Trojan 握手：密码 SHA224 hex + CRLF + CONNECT 请求 + CRLF。
      final hexPassword = sha224.convert(utf8.encode(node.password)).toString();
      final header = <int>[
        ...utf8.encode(hexPassword),
        0x0D,
        0x0A,
        0x01, // CONNECT
        ..._encodeAddress(targetHost, targetPort),
        0x0D,
        0x0A,
      ];
      secure.add(header);
      await secure.flush();
      // Trojan 握手不读回包：读器由调用方在发 HTTP 请求前再建
      // （HTTPS 还要在隧道内再做一次 TLS，建读器必须在那之后）。
      return TunnelConnection._(secure, null);
    } catch (_) {
      await raw.close();
      rethrow;
    }
  }

  static Future<TunnelConnection> _connectVless(
    ProxyNode node,
    String targetHost,
    int targetPort,
    Duration timeout,
  ) async {
    if (node.isReality) {
      throw UnsupportedError('VLESS Reality 需要定制 TLS 握手，Dart 原生 TLS 不支持');
    }
    if (node.network != 'tcp') {
      throw UnsupportedError('VLESS 只支持 tcp 传输走流量，${node.network} 不支持');
    }
    final uuid = _parseUuid(node.username);
    if (uuid == null) {
      throw ArgumentError('VLESS UUID 不合法：${node.username}');
    }
    Socket socket = await Socket.connect(node.host, node.port, timeout: timeout);
    try {
      if (node.security == 'tls') {
        final sni = node.sni.isNotEmpty ? node.sni : node.host;
        socket = await SecureSocket.secure(
          socket,
          host: sni,
          onBadCertificate:
              node.skipCertVerify ? (_) => true : null,
        ).timeout(timeout);
      }
      // VLESS 请求头：版本 0 + UUID 16 字节 + 附加长度 0 +
      // 命令 CONNECT + 端口 + 地址。
      final header = <int>[
        0x00,
        ...uuid,
        0x00,
        0x01,
        targetPort >> 8,
        targetPort & 0xFF,
        ..._encodeAddress(targetHost, targetPort, includePort: false),
      ];
      socket.add(header);
      await socket.flush();
      // 服务端接通目标后回 2 字节响应头（版本 + 附加长度），
      // 有附加内容时再读掉；读不到即不通。读必须走这个读器——
      // Socket 流只能监听一次，后续 HTTP 回包继续用它读。
      final reader = _SocketReader(socket);
      final response = await reader.readExact(2).timeout(timeout);
      if (response[0] != 0x00) {
        throw const SocketException('VLESS 响应版本不对');
      }
      if (response[1] > 0) {
        await reader.readExact(response[1]).timeout(timeout);
      }
      return TunnelConnection._(socket, reader);
    } catch (_) {
      await socket.close();
      rethrow;
    }
  }

  /// VLESS UUID：去横杠后 32 位 hex → 16 字节。
  static List<int>? _parseUuid(String raw) {
    final compact = raw.replaceAll('-', '').toLowerCase();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(compact)) return null;
    final bytes = <int>[];
    for (var i = 0; i < 32; i += 2) {
      bytes.add(int.parse(compact.substring(i, i + 2), radix: 16));
    }
    return bytes;
  }

  /// 地址编码（Trojan/VLESS 共用）：IPv4/IPv6/域名三种形态。
  /// [includePort] 为 true 时末尾带 2 字节端口（Trojan 用），
  /// false 时只编地址（VLESS 的端口在前面已单独写）。
  static List<int> _encodeAddress(
    String host,
    int port, {
    bool includePort = true,
  }) {
    final parsed = InternetAddress.tryParse(host);
    final out = <int>[];
    if (parsed != null && parsed.type == InternetAddressType.IPv4) {
      out.add(0x01);
      out.addAll(parsed.rawAddress);
    } else if (parsed != null && parsed.type == InternetAddressType.IPv6) {
      out.add(0x04);
      out.addAll(parsed.rawAddress);
    } else {
      final bytes = utf8.encode(host);
      out.add(0x03);
      out.add(bytes.length);
      out.addAll(bytes);
    }
    if (includePort) {
      out.add(port >> 8);
      out.add(port & 0xFF);
    }
    return out;
  }
}

/// 从 Socket 精确读满 [count] 字节（超时／断开抛错，调用方按不通计）。
///
/// 注意：读满后必须等订阅真正取消完再完成 Future——Socket 是单订阅
/// 流，取消是异步的；不等它完成就让调用方再监听（如 VLESS 握手后
/// 接着读 HTTP 回包），会报 `Stream has already been listened to`。
Future<List<int>> proxyReadExact(
  Socket socket,
  int count,
  Duration timeout,
) {
  final completer = Completer<List<int>>();
  final buffer = <int>[];
  late final StreamSubscription<List<int>> subscription;
  Timer? timer;

  Future<void> finish() async {
    timer?.cancel();
    try {
      await subscription.cancel();
    } catch (_) {
      // 取消失败不影响本次读的结果。
    }
  }

  void complete(List<int> out) {
    if (completer.isCompleted) return;
    finish().then(
      (_) => completer.complete(out),
      onError: (_) => completer.complete(out),
    );
  }

  void completeError(Object error) {
    if (completer.isCompleted) return;
    finish().then(
      (_) => completer.completeError(error),
      onError: (_) => completer.completeError(error),
    );
  }

  timer = Timer(timeout, () {
    completeError(TimeoutException('隧道读超时'));
  });
  subscription = socket.listen(
    (data) {
      buffer.addAll(data);
      if (buffer.length >= count) {
        complete(buffer.sublist(0, count));
      }
    },
    onError: completeError,
    onDone: () {
      completeError(const SocketException('隧道连接已断开'));
    },
    cancelOnError: true,
  );
  return completer.future;
}

/// 经 Trojan/VLESS 隧道发 HTTP/HTTPS 的客户端（[EgressHttp] 在隧道
/// 节点生效时返回它，各取页链不用改）。
///
/// 只支持可重放的 [http.Request]（各取页链的实际形态：GET/POST）。
/// 每次请求新开一条隧道（节点切换即时生效）；HTTPS 在隧道内再做
/// 一次 TLS（校验证书，校到目标域名）。
/// 隧道失败且开了回落时，用直连重试一次（与 [_EgressClient] 同口径）。
class TunneledHttpClient extends http.BaseClient {
  TunneledHttpClient({
    required this.node,
    this.fallbackDirect = true,
    this.timeout = const Duration(seconds: 30),
    this.onTunnelFailure,
    this.innerBadCertificateCallback,
  });

  final ProxyNode node;
  final bool fallbackDirect;
  final Duration timeout;

  /// 隧道内到目标站的 TLS 证书校验回调（默认 null＝系统根校验；
  /// 单测用自签源站时传 `(_) => true`）。
  final bool Function(X509Certificate certificate)? innerBadCertificateCallback;

  /// 隧道失败时的回调（[EgressHttp] 接自动切换用）：回落直连前触发。
  final void Function()? onTunnelFailure;

  static const _maxRedirects = 5;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) {
      throw UnsupportedError('隧道客户端只支持 http.Request');
    }
    var current = request;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      http.StreamedResponse response;
      try {
        response = await _sendOnce(current).timeout(timeout);
      } catch (error) {
        try {
          onTunnelFailure?.call();
        } catch (_) {
          // 回调不许影响本次回落。
        }
        if (fallbackDirect) {
          return _sendDirect(current);
        }
        rethrow;
      }
      final location = response.headers['location'];
      if (location != null && _isRedirect(response.statusCode)) {
        final nextUrl = current.url.resolve(location);
        final nextMethod = _redirectMethod(current.method, response.statusCode);
        final next = http.Request(nextMethod, nextUrl)
          ..headers.addAll(current.headers)
          ..headers.remove('host')
          ..headers.remove('content-length');
        if (nextMethod == 'GET' || nextMethod == 'HEAD') {
          next.bodyBytes = Uint8List(0);
        } else {
          next.bodyBytes = current.bodyBytes;
        }
        current = next;
        continue;
      }
      return response;
    }
    throw http.ClientException('重定向过多', request.url);
  }

  Future<http.StreamedResponse> _sendDirect(http.Request request) async {
    final client = http.Client();
    try {
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects;
      return await client.send(copy).timeout(timeout);
    } finally {
      client.close();
    }
  }

  static bool _isRedirect(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  static String _redirectMethod(String method, int status) {
    if (status == 303) return 'GET';
    if ((status == 301 || status == 302) && method == 'POST') return 'GET';
    return method;
  }

  Future<http.StreamedResponse> _sendOnce(http.Request request) async {
    final uri = request.url;
    final isHttps = uri.scheme == 'https';
    final targetPort = uri.hasPort ? uri.port : (isHttps ? 443 : 80);
    final conn = await ProxyTunnel.connect(
      node,
      uri.host,
      targetPort,
      timeout: timeout,
    );
    Socket socket = conn.socket;
    // VLESS 握手读器继续用（Socket 流只能监听一次）；Trojan 没有
    // 握手读器，这里再建。HTTPS 要在隧道内再做一次 TLS：先把握手
    // 读器取消掉（握手后服务端不会再发应用层数据，缓冲为空），
    // 再包 TLS、建新读器。
    _SocketReader? reader = conn._reader;
    try {
      if (isHttps) {
        if (reader != null) await reader.close();
        socket = await SecureSocket.secure(
          socket,
          host: uri.host,
          onBadCertificate: innerBadCertificateCallback,
        ).timeout(timeout);
        reader = _SocketReader(socket);
      }
      reader ??= _SocketReader(socket);
      final path = (uri.path.isEmpty ? '/' : uri.path) +
          (uri.hasQuery ? '?${uri.query}' : '');
      final buffer = StringBuffer()
        ..write('${request.method} $path HTTP/1.1\r\n');
      final headers = Map<String, String>.of(request.headers)
        ..remove('host')
        ..remove('accept-encoding')
        ..remove('content-length');
      final hostHeader = uri.hasPort &&
              !((isHttps && uri.port == 443) || (!isHttps && uri.port == 80))
          ? '${uri.host}:${uri.port}'
          : uri.host;
      buffer.write('host: $hostHeader\r\n');
      for (final entry in headers.entries) {
        buffer.write('${entry.key}: ${entry.value}\r\n');
      }
      // 本客户端不解 gzip：不声明 accept-encoding，服务端回明文。
      if (request.bodyBytes.isNotEmpty) {
        buffer.write('content-length: ${request.bodyBytes.length}\r\n');
      }
      buffer.write('connection: close\r\n\r\n');
      socket.add(utf8.encode(buffer.toString()));
      if (request.bodyBytes.isNotEmpty) socket.add(request.bodyBytes);
      await socket.flush();

      final statusLine = await reader.readLine().timeout(timeout);
      final statusParts = statusLine.split(' ');
      if (statusParts.length < 2) {
        throw const HttpException('隧道回包状态行不合法');
      }
      final statusCode = int.tryParse(statusParts[1]);
      if (statusCode == null) {
        throw const HttpException('隧道回包状态码不合法');
      }
      final reason = statusParts.length > 2
          ? statusParts.sublist(2).join(' ')
          : '';
      final responseHeaders = <String, String>{};
      while (true) {
        final line = await reader.readLine().timeout(timeout);
        if (line.isEmpty) break;
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        final key = line.substring(0, colon).trim().toLowerCase();
        final value = line.substring(colon + 1).trim();
        responseHeaders.update(
          key,
          (existing) => '$existing, $value',
          ifAbsent: () => value,
        );
      }
      final body = await _readBody(reader, request.method, statusCode, responseHeaders);
      return http.StreamedResponse(
        Stream.value(body),
        statusCode,
        contentLength: body.length,
        headers: responseHeaders,
        request: request,
        reasonPhrase: reason,
        isRedirect: _isRedirect(statusCode),
      );
    } finally {
      await reader?.close();
      await socket.close();
    }
  }

  Future<List<int>> _readBody(
    _SocketReader reader,
    String method,
    int statusCode,
    Map<String, String> headers,
  ) async {
    if (method == 'HEAD' || statusCode == 204 || statusCode == 304) {
      return <int>[];
    }
    final transferEncoding =
        (headers['transfer-encoding'] ?? '').toLowerCase();
    if (transferEncoding.contains('chunked')) {
      final body = <int>[];
      while (true) {
        final sizeLine = await reader.readLine().timeout(timeout);
        final size = int.tryParse(sizeLine.trim().split(';').first, radix: 16);
        if (size == null) {
          throw const HttpException('chunked 长度不合法');
        }
        if (size == 0) {
          // 读掉 trailers（到空行为止）。
          while ((await reader.readLine().timeout(timeout)).isNotEmpty) {}
          return body;
        }
        body.addAll(await reader.readExact(size).timeout(timeout));
        await reader.readLine().timeout(timeout); // 块后 CRLF
      }
    }
    final contentLength = int.tryParse(headers['content-length'] ?? '');
    if (contentLength != null) {
      return reader.readExact(contentLength).timeout(timeout);
    }
    return reader.readToClose().timeout(timeout);
  }

  @override
  void close() {
    // 每次请求新开隧道，无长驻资源。
  }
}

/// 一条已建好的隧道：Socket + 它上面唯一的读器。
/// [reader] 为 null 时调用方在需要读之前再建（Trojan 握手不读回包；
/// HTTPS 还要在隧道内再做一次 TLS，读器必须建在那之后）。
class TunnelConnection {
  TunnelConnection._(this.socket, this._reader);

  final Socket socket;

  /// 握手阶段的读器（VLESS 有，Trojan 无）；同库内使用。
  final _SocketReader? _reader;

  Future<void> close() async {
    final reader = _reader;
    if (reader != null) await reader.close();
    await socket.close();
  }
}

/// Socket 上的带缓冲字节读：按行／定长／读到关。
class _SocketReader {
  _SocketReader(Socket socket) : _iterator = StreamIterator(socket);

  final StreamIterator<List<int>> _iterator;
  final _buffer = <int>[];
  bool _eof = false;

  /// 取消订阅（HTTPS 在隧道内再包 TLS 前调：读器占着监听，
  /// SecureSocket.secure 接管不了）。调用前读器缓冲里不应有
  /// 未读的应用层数据（握手阶段服务端只回握手字节，已读完）。
  Future<void> close() async {
    await _iterator.cancel();
  }

  Future<bool> _fill() async {
    if (_eof) return false;
    if (await _iterator.moveNext()) {
      _buffer.addAll(_iterator.current);
      return true;
    }
    _eof = true;
    return false;
  }

  Future<List<int>> readExact(int count) async {
    while (_buffer.length < count) {
      if (!await _fill()) {
        throw const SocketException('隧道回包中途断开');
      }
    }
    final out = _buffer.sublist(0, count);
    _buffer.removeRange(0, count);
    return out;
  }

  Future<String> readLine() async {
    while (true) {
      final newline = _buffer.indexOf(0x0A);
      if (newline >= 0) {
        final lineBytes = _buffer.sublist(0, newline);
        _buffer.removeRange(0, newline + 1);
        var line = utf8.decode(lineBytes);
        if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
        return line;
      }
      if (!await _fill()) {
        if (_buffer.isEmpty) return '';
        final line = utf8.decode(_buffer);
        _buffer.clear();
        return line;
      }
    }
  }

  Future<List<int>> readToClose() async {
    while (await _fill()) {}
    final out = List<int>.of(_buffer);
    _buffer.clear();
    return out;
  }
}
