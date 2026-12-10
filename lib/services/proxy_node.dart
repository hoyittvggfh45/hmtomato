import 'dart:convert';

import 'package:yaml/yaml.dart';

/// 代理节点类型：一期开放 HTTP 与 SOCKS5；自动二期加 Trojan 与
/// VLESS（Clash 订阅／分享链接里最常见的两种）。
///
/// 旧名 [ManualProxyType] 保留为别名，沿用处的 `ManualProxyType.http`
/// 等写法不用改。
enum ProxyNodeKind { http, socks5, trojan, vless }

typedef ManualProxyType = ProxyNodeKind;

/// 代理节点来源：用户手填 / 订阅导入。
enum ProxyNodeSource { manual, subscription }

/// 一个代理节点（自动代理二期）：HTTP / SOCKS5 / Trojan / VLESS 裸代理口。
///
/// 与一期 [ProxySettings] 的手动代理是同一口径，只是这里是一份
/// 节点清单：自动服务测活后挑最快的写进 [ProxySettings] 当手动
/// 出口用（手动＞系统＞直连的裁决不变），节点本身不直接当出口。
///
/// 字段约定：
/// - HTTP/SOCKS5：username/password 即代理账号密码；
/// - Trojan：password 即 Trojan 密码（URI 的 userInfo），sni 为 TLS 的
///   SNI（常与节点域名不同，如试用节点的 sni）；
/// - VLESS：username 即 UUID，security 为 `tls` / `reality` / `none`
///   （空＝none），sni 为 TLS/Reality 的 serverName，publicKey/shortId
///   为 Reality 的公钥与 short-id，network 目前只支持 `tcp` 走流量。
class ProxyNode {
  const ProxyNode({
    required this.type,
    required this.host,
    required this.port,
    this.username = '',
    this.password = '',
    this.remark = '',
    this.source = ProxyNodeSource.manual,
    this.sni = '',
    this.security = '',
    this.publicKey = '',
    this.shortId = '',
    this.network = 'tcp',
    this.skipCertVerify = false,
    this.latencyMs,
    this.lastCheckAt,
    this.alive,
  });

  final ProxyNodeKind type;
  final String host;
  final int port;
  final String username;
  final String password;

  /// 备注：订阅行 `#` 后缀、URI fragment，或默认 `host:port`。
  final String remark;
  final ProxyNodeSource source;

  /// Trojan/VLESS 的 TLS SNI（Reality 下是 serverName）。
  final String sni;

  /// VLESS 安全层：`tls` / `reality` / `none`（空＝none）。
  final String security;

  /// Reality 公钥（pbk）与 short-id。
  final String publicKey;
  final String shortId;

  /// 传输层：`tcp`（只支持 tcp 走流量；ws/grpc 节点只解析入库）。
  final String network;

  /// 跳过隧道 TLS 证书校验（Clash 的 skip-cert-verify / Trojan 的
  /// allowInsecure）：默认 false，只对自签证书节点开。
  final bool skipCertVerify;

  /// 最近一次测活结果：延迟毫秒（null＝未测过）、测活时间、是否存活
  /// （null＝未测过）。
  final int? latencyMs;
  final DateTime? lastCheckAt;
  final bool? alive;

  /// 去重／选活用的稳定 id：类型＋地址＋端口＋账号（密码不进 id，
  /// 同一账号换密码算同一节点，只更新密码）。
  String get id =>
      '${type.name}|${host.toLowerCase()}|$port|${username.trim()}';

  String get displayName =>
      remark.isNotEmpty ? remark : '$host:$port';

  /// 该节点能不能真的用来走流量：
  /// - HTTP/SOCKS5/Trojan：能（Trojan 走 Dart 隧道客户端）；
  /// - VLESS：只有 `tcp` + 非 Reality 能（`tls`/`none` 走隧道；
  ///   Reality 要定制 ClientHello + X25519，Dart 原生 TLS 做不了，
  ///   只能解析入库＋测连通性，不能走流量）。
  bool get canCarryTraffic {
    if (type != ProxyNodeKind.vless) return true;
    if (network != 'tcp') return false;
    return security != 'reality';
  }

  /// Reality 节点：解析入库、可测连通性，但取流暂不支持。
  bool get isReality => type == ProxyNodeKind.vless && security == 'reality';

  /// 拼成出口 URL，口径与 [ProxySettings.manualUrl] 一致
  /// （SOCKS5 按 socks5h 下发，域名代理侧解析）。
  String? get proxyUrl {
    final h = host.trim();
    if (h.isEmpty || port <= 0 || port > 65535) return null;
    final user = username.trim();
    switch (type) {
      case ProxyNodeKind.http:
      case ProxyNodeKind.socks5:
        final scheme =
            type == ProxyNodeKind.socks5 ? 'socks5h' : 'http';
        final buffer = StringBuffer('$scheme://');
        if (user.isNotEmpty) {
          buffer.write(Uri.encodeComponent(user));
          if (password.isNotEmpty) {
            buffer.write(':${Uri.encodeComponent(password)}');
          }
          buffer.write('@');
        }
        buffer.write('$h:$port');
        return buffer.toString();
      case ProxyNodeKind.trojan:
        final query = <String, String>{};
        if (sni.isNotEmpty) query['sni'] = sni;
        if (skipCertVerify) query['allowInsecure'] = '1';
        final uri = Uri(
          scheme: 'trojan',
          userInfo: password,
          host: h,
          port: port,
          queryParameters: query.isEmpty ? null : query,
          fragment: remark.isEmpty ? null : remark,
        );
        return uri.toString();
      case ProxyNodeKind.vless:
        final query = <String, String>{'encryption': 'none'};
        final sec = security.isEmpty ? 'none' : security;
        query['security'] = sec;
        if (sni.isNotEmpty) query['sni'] = sni;
        if (publicKey.isNotEmpty) query['pbk'] = publicKey;
        if (shortId.isNotEmpty) query['sid'] = shortId;
        if (skipCertVerify) query['allowInsecure'] = '1';
        query['type'] = network.isEmpty ? 'tcp' : network;
        final uri = Uri(
          scheme: 'vless',
          userInfo: user,
          host: h,
          port: port,
          queryParameters: query,
          fragment: remark.isEmpty ? null : remark,
        );
        return uri.toString();
    }
  }

  ProxyNode copyWith({
    ProxyNodeKind? type,
    String? host,
    int? port,
    String? username,
    String? password,
    String? remark,
    ProxyNodeSource? source,
    String? sni,
    String? security,
    String? publicKey,
    String? shortId,
    String? network,
    bool? skipCertVerify,
    int? latencyMs,
    DateTime? lastCheckAt,
    bool? alive,
  }) {
    return ProxyNode(
      type: type ?? this.type,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
      remark: remark ?? this.remark,
      source: source ?? this.source,
      sni: sni ?? this.sni,
      security: security ?? this.security,
      publicKey: publicKey ?? this.publicKey,
      shortId: shortId ?? this.shortId,
      network: network ?? this.network,
      skipCertVerify: skipCertVerify ?? this.skipCertVerify,
      latencyMs: latencyMs ?? this.latencyMs,
      lastCheckAt: lastCheckAt ?? this.lastCheckAt,
      alive: alive ?? this.alive,
    );
  }

  /// 测活结果清掉（下次测活前按未测过处理）。
  ProxyNode clearedCheck() => copyWith(
        latencyMs: null,
        lastCheckAt: null,
        alive: null,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type.name,
        'host': host,
        'port': port,
        'username': username,
        'password': password,
        'remark': remark,
        'source': source.name,
        'sni': sni,
        'security': security,
        'publicKey': publicKey,
        'shortId': shortId,
        'network': network,
        'skipCertVerify': skipCertVerify,
        'latencyMs': latencyMs,
        'lastCheckAt': lastCheckAt?.millisecondsSinceEpoch,
        'alive': alive,
      };

  static ProxyNode? fromJson(Map<String, dynamic> json) {
    final host = (json['host'] as String?)?.trim() ?? '';
    final port = json['port'] is num
        ? (json['port'] as num).toInt()
        : int.tryParse('${json['port'] ?? ''}');
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      return null;
    }
    final lastCheckMs = json['lastCheckAt'] is num
        ? (json['lastCheckAt'] as num).toInt()
        : null;
    return ProxyNode(
      type: _decodeKind(json['type']),
      host: host,
      port: port,
      username: (json['username'] as String?) ?? '',
      password: (json['password'] as String?) ?? '',
      remark: (json['remark'] as String?) ?? '',
      source: json['source'] == 'subscription'
          ? ProxyNodeSource.subscription
          : ProxyNodeSource.manual,
      sni: (json['sni'] as String?) ?? '',
      security: (json['security'] as String?) ?? '',
      publicKey: (json['publicKey'] as String?) ?? '',
      shortId: (json['shortId'] as String?) ?? '',
      network: (json['network'] as String?) ?? 'tcp',
      skipCertVerify: json['skipCertVerify'] as bool? ?? false,
      latencyMs:
          json['latencyMs'] is num ? (json['latencyMs'] as num).toInt() : null,
      lastCheckAt: lastCheckMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastCheckMs),
      alive: json['alive'] as bool?,
    );
  }

  static ProxyNodeKind _decodeKind(Object? raw) {
    switch ('$raw') {
      case 'socks5':
      case 'socks5h':
      case 'socks':
        return ProxyNodeKind.socks5;
      case 'trojan':
        return ProxyNodeKind.trojan;
      case 'vless':
        return ProxyNodeKind.vless;
      default:
        return ProxyNodeKind.http;
    }
  }
}

/// 解析一行节点文本（纯函数，可单测）。支持的形态：
///
/// - `socks5://[user:pass@]host:port[#备注]`、`http(s)://...`、
///   `socks5h://...`（fragment 当备注）；
/// - `trojan://password@host:port?sni=...#备注`
///   （密码在 userInfo，sni 在 query）；
/// - `vless://uuid@host:port?encryption=none&security=tls|reality|none
///   &sni=...&pbk=...&sid=...&type=tcp#备注`
///   （encryption 非 none 时返回 null）；
/// - 裸 `host:port`（默认 HTTP）、`user:pass@host:port`、
///   行尾 ` # 备注`；
/// - 单行 base64（整行解出来再按上面两种形态解析，订阅常见写法）。
///
/// 不支持的协议（ss/vmess 等）与非法行返回 null，
/// 由调用方计数为「忽略」，不抛错。
ProxyNode? parseProxyNode(String line, {ProxyNodeSource source = ProxyNodeSource.manual}) {
  var text = line.trim();
  if (text.isEmpty || text.startsWith('#')) return null;
  // 行尾备注：`... # 备注`（URI fragment 形态在下面另处理）。
  var remark = '';
  final hashIndex = text.indexOf(' #');
  if (hashIndex >= 0) {
    remark = text.substring(hashIndex + 2).trim();
    text = text.substring(0, hashIndex).trim();
  }
  // 整行 base64：解出来是节点 URI 或 host:port 就用解出来的。
  if (!text.contains('://') && !text.contains(':')) {
    final decoded = _tryBase64(text);
    if (decoded != null && decoded != text) {
      return parseProxyNode(decoded, source: source);
    }
    return null;
  }
  if (!text.contains('://') && text.contains(':')) {
    // 裸 host:port 或 user:pass@host:port：先补 http:// 再走 URI 路。
    final parsed = parseProxyNode('http://$text', source: source);
    if (parsed == null) return null;
    return remark.isEmpty ? parsed : parsed.copyWith(remark: remark);
  }
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.trim();
  final port = uri.hasPort ? uri.port : 0;
  if (host.isEmpty || port <= 0 || port > 65535) return null;
  final userInfo = uri.userInfo;
  String username = '';
  String password = '';
  if (userInfo.isNotEmpty) {
    final colon = userInfo.indexOf(':');
    if (colon >= 0) {
      username = Uri.decodeComponent(userInfo.substring(0, colon));
      password = Uri.decodeComponent(userInfo.substring(colon + 1));
    } else {
      username = Uri.decodeComponent(userInfo);
    }
  }
  final fragmentRemark = uri.fragment.trim();
  final resolvedRemark = remark.isNotEmpty
      ? remark
      : (fragmentRemark.isNotEmpty
          ? Uri.decodeComponent(fragmentRemark)
          : '');
  switch (scheme) {
    case 'http':
    case 'https':
      return ProxyNode(
        type: ProxyNodeKind.http,
        host: host,
        port: port,
        username: username,
        password: password,
        remark: resolvedRemark,
        source: source,
      );
    case 'socks5':
    case 'socks5h':
    case 'socks':
      return ProxyNode(
        type: ProxyNodeKind.socks5,
        host: host,
        port: port,
        username: username,
        password: password,
        remark: resolvedRemark,
        source: source,
      );
    case 'trojan':
      // Trojan 密码就是整段 userInfo（密码里可能含冒号，不能按
      // user:pass 切；上面切出来的 username 是冒号前的半截，
      // 这里以原始 userInfo 为准）。
      return ProxyNode(
        type: ProxyNodeKind.trojan,
        host: host,
        port: port,
        password: Uri.decodeComponent(userInfo),
        remark: resolvedRemark,
        source: source,
        sni: uri.queryParameters['sni'] ?? '',
        skipCertVerify:
            uri.queryParameters['allowInsecure'] == '1' ||
            uri.queryParameters['allowInsecure'] == 'true',
      );
    case 'vless':
      final encryption =
          (uri.queryParameters['encryption'] ?? 'none').toLowerCase();
      if (encryption != 'none') return null;
      final security =
          (uri.queryParameters['security'] ?? 'none').toLowerCase();
      if (security != 'none' && security != 'tls' && security != 'reality') {
        return null;
      }
      return ProxyNode(
        type: ProxyNodeKind.vless,
        host: host,
        port: port,
        username: username,
        remark: resolvedRemark,
        source: source,
        sni: uri.queryParameters['sni'] ??
            uri.queryParameters['servername'] ??
            '',
        security: security,
        publicKey: uri.queryParameters['pbk'] ?? '',
        shortId: uri.queryParameters['sid'] ?? '',
        network: uri.queryParameters['type'] ?? 'tcp',
        skipCertVerify:
            uri.queryParameters['allowInsecure'] == '1' ||
            uri.queryParameters['allowInsecure'] == 'true',
      );
    default:
      return null;
  }
}

String? _tryBase64(String text) {
  final compact = text.replaceAll(RegExp(r'\s'), '');
  if (compact.length < 8 || compact.length % 4 != 0) return null;
  if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) return null;
  try {
    final normalized = compact.replaceAll('-', '+').replaceAll('_', '/');
    final bytes = base64Decode(normalized);
    final decoded = utf8.decode(bytes);
    if (decoded.contains('://') || decoded.contains(':')) return decoded;
    return null;
  } catch (_) {
    return null;
  }
}

/// 解析一份订阅文本（纯函数，可单测）：Clash YAML、整份 base64、
/// 或逐行节点。返回解析出的节点（按 id 去重，保留先出现的）与忽略行数。
({List<ProxyNode> nodes, int ignored}) parseSubscriptionText(
  String text, {
  ProxyNodeSource source = ProxyNodeSource.subscription,
}) {
  var body = text.trim();
  if (body.isEmpty) return (nodes: <ProxyNode>[], ignored: 0);
  // 整份 base64：解出来是多行节点文本或 YAML 就用解出来的。
  if (!body.contains('\n') && !body.contains('://')) {
    final decoded = _tryBase64(body);
    if (decoded != null && decoded.contains('\n')) body = decoded;
  }
  if (_looksLikeClashYaml(body)) {
    return parseClashYaml(body, source: source);
  }
  final seen = <String>{};
  final nodes = <ProxyNode>[];
  var ignored = 0;
  for (final rawLine in body.split('\n')) {
    final node = parseProxyNode(rawLine, source: source);
    if (node == null) {
      if (rawLine.trim().isNotEmpty) ignored++;
      continue;
    }
    if (seen.add(node.id)) nodes.add(node);
  }
  return (nodes: nodes, ignored: ignored);
}

bool _looksLikeClashYaml(String body) {
  for (final line in body.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    return trimmed.startsWith('proxies:') ||
        trimmed.startsWith('port:') ||
        trimmed.startsWith('mixed-port:') ||
        line.startsWith('proxies:');
  }
  return false;
}

/// 解析 Clash YAML 订阅（纯函数，可单测）：只读顶层 `proxies:` 列表，
/// 流式（`- {name: ..., type: vless, ...}`）与块式写法都支持。
/// 支持的类型：http / socks5 / trojan / vless；其余（ss/vmess 等）
/// 计入忽略数。嵌套的 reality-opts（public-key/short-id）与
/// tls/servername 一并解析。
({List<ProxyNode> nodes, int ignored}) parseClashYaml(
  String text, {
  ProxyNodeSource source = ProxyNodeSource.subscription,
}) {
  final seen = <String>{};
  final nodes = <ProxyNode>[];
  var ignored = 0;
  Object? doc;
  try {
    doc = loadYaml(text);
  } catch (_) {
    return (nodes: nodes, ignored: 1);
  }
  if (doc is! YamlMap) return (nodes: nodes, ignored: 0);
  final proxies = doc['proxies'];
  if (proxies is! YamlList) return (nodes: nodes, ignored: 0);
  for (final entry in proxies) {
    final node = _clashEntryToNode(entry, source: source);
    if (node == null) {
      ignored++;
      continue;
    }
    if (seen.add(node.id)) nodes.add(node);
  }
  return (nodes: nodes, ignored: ignored);
}

ProxyNode? _clashEntryToNode(
  Object? entry, {
  required ProxyNodeSource source,
}) {
  if (entry is! YamlMap) return null;
  final type = '${entry['type'] ?? ''}'.trim().toLowerCase();
  final name = '${entry['name'] ?? ''}'.trim();
  final host = '${entry['server'] ?? ''}'.trim();
  final port = entry['port'] is num
      ? (entry['port'] as num).toInt()
      : int.tryParse('${entry['port'] ?? ''}');
  if (host.isEmpty || port == null || port <= 0 || port > 65535) return null;
  final tls = entry['tls'] == true;
  final servername =
      '${entry['servername'] ?? entry['sni'] ?? ''}'.trim();
  final network = '${entry['network'] ?? 'tcp'}'.trim().toLowerCase();
  switch (type) {
    case 'http':
      return ProxyNode(
        type: ProxyNodeKind.http,
        host: host,
        port: port,
        username: '${entry['username'] ?? ''}',
        password: '${entry['password'] ?? ''}',
        remark: name,
        source: source,
      );
    case 'socks5':
    case 'socks':
      return ProxyNode(
        type: ProxyNodeKind.socks5,
        host: host,
        port: port,
        username: '${entry['username'] ?? ''}',
        password: '${entry['password'] ?? ''}',
        remark: name,
        source: source,
      );
    case 'trojan':
      return ProxyNode(
        type: ProxyNodeKind.trojan,
        host: host,
        port: port,
        password: '${entry['password'] ?? ''}',
        remark: name,
        source: source,
        sni: servername,
        skipCertVerify: entry['skip-cert-verify'] == true,
      );
    case 'vless':
      final realityOpts = entry['reality-opts'];
      final isReality = realityOpts is YamlMap;
      String publicKey = '';
      String shortId = '';
      if (isReality) {
        publicKey = '${realityOpts['public-key'] ?? ''}';
        shortId = '${realityOpts['short-id'] ?? ''}';
      }
      final security = isReality
          ? 'reality'
          : (tls ? 'tls' : 'none');
      return ProxyNode(
        type: ProxyNodeKind.vless,
        host: host,
        port: port,
        username: '${entry['uuid'] ?? ''}',
        remark: name,
        source: source,
        sni: servername,
        security: security,
        publicKey: publicKey,
        shortId: shortId,
        network: network.isEmpty ? 'tcp' : network,
        skipCertVerify: entry['skip-cert-verify'] == true,
      );
    default:
      return null;
  }
}
