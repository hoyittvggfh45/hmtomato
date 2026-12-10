import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'app_log.dart';
import 'proxy_node.dart';
import 'proxy_tunnel.dart';

/// 代理档位：决定当前出口应用到哪些链。
///
/// - [off]：内置代理关。核心/jar 侧明确清代理、Dart 链全部直连；
/// - [fetchOnly]：仅代理取页（默认）。接口/海阔/爬取/图片/市场下载/
///   女优库直取走出口，播放漏斗上游不走（视频流量大、默认不塞给代理）；
/// - [global]：全局。播放漏斗上游也走出口。
enum ProxyTier { off, fetchOnly, global }

/// 一次出口应用的作用面：取页链与播放漏斗分开判档位。
enum EgressScope { fetch, playbackFunnel }

/// Dart 侧统一出口工厂（内置代理一期）。
///
/// 进程级出口设置＝「一份代理 URL＋generation」，与 Rust 核心
/// `egress_proxy.rs` 同语义：[configure] 内容变了代数 +1，各取页链
/// 按代重建自己的客户端（惰性：长驻客户端经 [liveClient] 按代换内层，
/// 字段缓存客户端在取用时比对代数），切换即时生效、不重启。
///
/// 出口来源的优先级（手动＞系统＞直连）由 [ProxySettingsStore] 裁决，
/// 本类只收最终生效的那一份 URL；核心/jar 两侧的下发也归设置层，
/// 本类只管 Dart 侧链条。
///
/// 必须知道的 Dart 限制：dart:io [HttpClient] 只支持 HTTP 代理
/// （findProxy 返回 `PROXY host:port`），不支持 SOCKS5。所以出口是
/// socks5 时本类对 Dart 链返回直连（Rust 核心与 jar 链照走 socks），
/// 设置页对此有中文点名，不假装全覆盖。
class EgressHttp {
  EgressHttp._();

  static String? _proxyUrl;
  static ProxyTier _tier = ProxyTier.fetchOnly;
  static bool _fallbackDirect = true;
  static int _generation = 0;

  /// 当前代数：客户端缓存按它判重建。
  static int get generation => _generation;

  /// 代理一程失败时的回调（自动代理二期注册）：经代理取页失败、
  /// 回落直连重试前触发，自动层据此把当前节点标死并切下一个
  /// 可用节点。回调内不许抛错、不许等网络，只做轻量触发。
  static void Function()? onProxyFailure;

  /// 当前生效的出口 URL（未设/已清为 null）。
  static String? get proxyUrl => _proxyUrl;

  static ProxyTier get tier => _tier;

  /// 出口连不上时是否自动回落直连重试一次。
  static bool get fallbackDirect => _fallbackDirect;

  /// 出口形态标签（设置页状态行用）：`直连` / `系统代理` 等由设置层
  /// 给，本类只报 Dart 链视角的形态。
  static bool get dartSideProxied => dartProxyUrlFor(EgressScope.fetch) != null;

  /// 应用一份出口设置。内容（URL/档位/回落开关）任一变化代数 +1；
  /// 没变不动，避免无谓重建客户端。
  static void configure({
    required String? proxyUrl,
    required ProxyTier tier,
    required bool fallbackDirect,
  }) {
    if (_proxyUrl == proxyUrl &&
        _tier == tier &&
        _fallbackDirect == fallbackDirect) {
      return;
    }
    _proxyUrl = proxyUrl;
    _tier = tier;
    _fallbackDirect = fallbackDirect;
    _generation++;
    AppLog.i(
      'proxy',
      proxyUrl == null
          ? 'Dart 出口已清，取页链恢复直连（第 $_generation 代）'
          : 'Dart 出口已更新（第 $_generation 代）：$proxyUrl，档位 ${tier.name}',
    );
  }

  /// 某作用面下 Dart 链真正能用的代理 URL：档位不覆盖该面、没有
  /// 出口、或出口不是 HTTP 形态（SOCKS 走不了 dart:io）时返回 null，
  /// 调用方按直连处理。
  static String? dartProxyUrlFor(EgressScope scope) {
    final url = _proxyUrl;
    if (url == null || url.isEmpty) return null;
    switch (_tier) {
      case ProxyTier.off:
        return null;
      case ProxyTier.fetchOnly:
        if (scope == EgressScope.playbackFunnel) return null;
        break;
      case ProxyTier.global:
        break;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    // dart:io 只认 HTTP 代理：https 代理口同样以 http 形态下发
    // （CONNECT 隧道），socks 系一律走不了。
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.host.isEmpty || uri.port <= 0) return null;
    return url;
  }

  /// findProxy 回调：命中出口回 `PROXY host:port`，否则 `DIRECT`。
  static String Function(Uri) findProxyCallback({
    EgressScope scope = EgressScope.fetch,
  }) {
    return (uri) {
      final proxy = dartProxyUrlFor(scope);
      if (proxy == null) return 'DIRECT';
      final parsed = Uri.parse(proxy);
      return 'PROXY ${parsed.host}:${parsed.port}';
    };
  }

  /// 造一个带出口的 dart:io [HttpClient]（无出口时即普通直连客户端）。
  /// 出口带账号密码时挂 authenticateProxy 回调补凭证（findProxy 串
  /// 本身不带凭证）。
  static HttpClient createHttpClient({EgressScope scope = EgressScope.fetch}) {
    final client = HttpClient();
    // 每次都明确赋值：无出口时回 'DIRECT'，不让 dart:io 默认的
    // 环境变量代理口径在个别环境里串进来。
    client.findProxy = findProxyCallback(scope: scope);
    final proxy = dartProxyUrlFor(scope);
    if (proxy != null) {
      final parsed = Uri.parse(proxy);
      if (parsed.userInfo.isNotEmpty) {
        final parts = parsed.userInfo.split(':');
        final user = Uri.decodeComponent(parts.first);
        final pass = parts.length > 1
            ? Uri.decodeComponent(parts.sublist(1).join(':'))
            : '';
        client.authenticateProxy = (host, port, scheme, realm) async {
          client.addProxyCredentials(
            host,
            port,
            realm ?? '',
            HttpClientBasicCredentials(user, pass),
          );
          return true;
        };
      }
    }
    return client;
  }

  /// 某作用面下真正能走隧道的节点：档位不覆盖该面、没有出口、
  /// 出口不是 Trojan/VLESS、或节点不能走流量（Reality/非 tcp）
  /// 时返回 null，调用方按原有口径处理。
  static ProxyNode? tunnelNodeFor(EgressScope scope) {
    final url = _proxyUrl;
    if (url == null || url.isEmpty) return null;
    switch (_tier) {
      case ProxyTier.off:
        return null;
      case ProxyTier.fetchOnly:
        if (scope == EgressScope.playbackFunnel) return null;
        break;
      case ProxyTier.global:
        break;
    }
    final node = parseProxyNode(url);
    if (node == null) return null;
    if (node.type != ProxyNodeKind.trojan &&
        node.type != ProxyNodeKind.vless) {
      return null;
    }
    if (!node.canCarryTraffic) return null;
    return node;
  }

  /// 造一个 package:http 客户端：内层是带出口的 [IOClient]；开了
  /// 回落且本请求走了代理时，连接类失败自动用直连重试一次。
  /// 生效出口是 Trojan/VLESS 时返回隧道客户端（dart:io 的
  /// HttpClient 走不了这两类协议，见 [TunneledHttpClient]）。
  static http.Client createClient({EgressScope scope = EgressScope.fetch}) {
    final tunnel = tunnelNodeFor(scope);
    if (tunnel != null) {
      return TunneledHttpClient(
        node: tunnel,
        fallbackDirect: _fallbackDirect,
        onTunnelFailure: () => onProxyFailure?.call(),
      );
    }
    return _EgressClient(scope);
  }

  /// 长驻单例（图片缓存、播放漏斗）用的客户端：自身不换对象，
  /// 内部按代重建内层客户端，出口变更后新请求自动走新出口。
  static http.Client liveClient({EgressScope scope = EgressScope.fetch}) {
    return _LiveEgressClient(scope);
  }

  /// 测试用：把出口状态复位到出厂（直连、默认档位），避免用例间串扰。
  static void resetForTest() {
    _proxyUrl = null;
    _tier = ProxyTier.fetchOnly;
    _fallbackDirect = true;
    onProxyFailure = null;
    _generation++;
  }
}

/// 带回落的 http 客户端：代理一程连接失败时按设置回落直连重试一次。
///
/// 只对可重放的 [http.Request]（普通 GET/POST，各取页链的实际形态）
/// 做重试：先把请求要素快照下来再发，失败后用快照拼一份新请求走
/// 直连。流式/多段请求不可重放，只发一程、不回落。
class _EgressClient extends http.BaseClient {
  _EgressClient(this._scope);

  final EgressScope _scope;
  http.Client? _inner;
  http.Client? _directInner;

  http.Client get _client =>
      _inner ??= IOClient(EgressHttp.createHttpClient(scope: _scope));

  /// 回落专用直连客户端：与代理内层分开缓存，随本客户端一起关闭。
  http.Client get _directClient => _directInner ??= IOClient(HttpClient());

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final proxied = EgressHttp.dartProxyUrlFor(_scope) != null;
    if (!proxied || !EgressHttp.fallbackDirect) {
      return _client.send(request);
    }
    final snapshot = request is http.Request ? _RequestSnapshot(request) : null;
    try {
      return await _client.send(request);
    } catch (error) {
      // 先通知自动层（当前节点可能已死，触发测活切换），再回落直连。
      try {
        EgressHttp.onProxyFailure?.call();
      } catch (_) {
        // 回调不许影响本次回落。
      }
      if (snapshot == null) rethrow;
      AppLog.w('proxy', '经代理取页失败，回落直连重试一次', error: error);
      return _directClient.send(snapshot.toRequest());
    }
  }

  @override
  void close() {
    _inner?.close();
    _inner = null;
    _directInner?.close();
    _directInner = null;
  }
}

/// 可重放请求的要素快照（方法/地址/头/正文字节）。
class _RequestSnapshot {
  _RequestSnapshot(http.Request request)
    : method = request.method,
      url = request.url,
      headers = Map<String, String>.of(request.headers),
      bodyBytes = request.bodyBytes,
      followRedirects = request.followRedirects,
      maxRedirects = request.maxRedirects;

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;
  final bool followRedirects;
  final int maxRedirects;

  http.Request toRequest() {
    final request = http.Request(method, url)
      ..headers.addAll(headers)
      ..bodyBytes = bodyBytes
      ..followRedirects = followRedirects
      ..maxRedirects = maxRedirects;
    return request;
  }
}

/// 按代换内层的长驻客户端：出口变更（代数 +1）后，下一个请求自动
/// 换用新内层；旧内层关闭（在途请求走完自回收）。
class _LiveEgressClient extends http.BaseClient {
  _LiveEgressClient(this._scope);

  final EgressScope _scope;
  http.Client? _inner;
  int _innerGeneration = -1;

  http.Client get _current {
    final generation = EgressHttp.generation;
    if (_inner == null || _innerGeneration != generation) {
      _inner?.close();
      _inner = EgressHttp.createClient(scope: _scope);
      _innerGeneration = generation;
    }
    return _inner!;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _current.send(request);

  @override
  void close() {
    _inner?.close();
    _inner = null;
    _innerGeneration = -1;
  }
}
