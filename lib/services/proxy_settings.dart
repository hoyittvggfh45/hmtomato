import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'egress_http.dart';
import 'proxy_node.dart';
import 'system_proxy.dart';

export 'proxy_node.dart' show ManualProxyType, ProxyNodeKind;

/// 手动代理类型：见 [ProxyNodeKind]（HTTP / SOCKS5 / Trojan / VLESS）。
/// [ManualProxyType] 是它的旧名别名（proxy_node.dart 里定义）。

/// 内置代理设置（一期）：一份不可变的设置值，存取与裁决归
/// [ProxySettingsStore]。
class ProxySettings {
  const ProxySettings({
    this.tier = ProxyTier.fetchOnly,
    this.manualEnabled = false,
    this.manualType = ManualProxyType.http,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
    this.fallbackDirect = true,
    this.sni = '',
    this.security = '',
    this.publicKey = '',
    this.shortId = '',
    this.network = 'tcp',
    this.skipCertVerify = false,
  });

  /// 档位：关／仅代理取页（默认）／全局。
  final ProxyTier tier;

  /// 手动代理开关：开且地址合法时，手动出口优先于系统代理。
  final bool manualEnabled;
  final ManualProxyType manualType;
  final String host;
  final int port;
  final String username;
  final String password;

  /// 出口连不上时自动回落直连重试一次（Dart 链口径，见 [EgressHttp]）。
  final bool fallbackDirect;

  /// Trojan/VLESS 附加字段：TLS SNI、VLESS 安全层（tls/reality/none）、
  /// Reality 公钥与 short-id、传输层（只支持 tcp 走流量）。
  /// HTTP/SOCKS5 不用这些字段。
  final String sni;
  final String security;
  final String publicKey;
  final String shortId;
  final String network;
  final bool skipCertVerify;

  ProxySettings copyWith({
    ProxyTier? tier,
    bool? manualEnabled,
    ManualProxyType? manualType,
    String? host,
    int? port,
    String? username,
    String? password,
    bool? fallbackDirect,
    String? sni,
    String? security,
    String? publicKey,
    String? shortId,
    String? network,
    bool? skipCertVerify,
  }) {
    return ProxySettings(
      tier: tier ?? this.tier,
      manualEnabled: manualEnabled ?? this.manualEnabled,
      manualType: manualType ?? this.manualType,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
      fallbackDirect: fallbackDirect ?? this.fallbackDirect,
      sni: sni ?? this.sni,
      security: security ?? this.security,
      publicKey: publicKey ?? this.publicKey,
      shortId: shortId ?? this.shortId,
      network: network ?? this.network,
      skipCertVerify: skipCertVerify ?? this.skipCertVerify,
    );
  }

  /// 手动出口拼成的 URL（给核心/jar/Dart 工厂共用）：
  /// - HTTP：`http://[user:pass@]host:port`；
  /// - SOCKS5：`socks5h://[user:pass@]host:port`——按 socks5h 下发，
  ///   域名在代理侧解析，防 DNS 污染与泄漏；
  /// - Trojan：`trojan://password@host:port?sni=...`；
  /// - VLESS：`vless://uuid@host:port?encryption=none&security=...&...`。
  /// 地址或端口不合法时返回 null（按未配置处理，不拼半截 URL）。
  /// 注意：Rust 核心与 jar 只认 http(s)/socks5，Trojan/VLESS 的 URL
  /// 只给 Dart 隧道客户端解析，核心/jar 侧下发时由 [_apply] 改传空串。
  String? get manualUrl {
    return ProxyNode(
      type: manualType,
      host: host,
      port: port,
      username: username,
      password: password,
      sni: sni,
      security: security,
      publicKey: publicKey,
      shortId: shortId,
      network: network,
      skipCertVerify: skipCertVerify,
    ).proxyUrl;
  }

  /// 手动出口是否可用（开关开且地址合法）。
  bool get manualUsable => manualEnabled && manualUrl != null;
}

/// 内置代理设置的存储＋裁决＋应用（一期）。
///
/// 出口优先级写死：**手动设置 ＞ 系统代理 ＞ 直连**；二期内核模块
/// 落地后插在手动与系统之间（本期不预埋任何内核件，设置层只留
/// 这一句口径）。档位 [ProxyTier.off] 时整体关：核心/jar 明确清
/// 代理、Dart 工厂清出口，状态即「直连」。
///
/// 每次变更都「明确表态」：裁决出的最终出口经
/// [SystemProxyService.applyEgressUrl] 下发核心＋jar（空串＝清），
/// 同时 [EgressHttp.configure] 更新 Dart 工厂（代数 +1、各链按代
/// 重建），不许只改本地存储让旧出口滞留。
class ProxySettingsStore extends ChangeNotifier {
  ProxySettingsStore._();

  static final ProxySettingsStore instance = ProxySettingsStore._();

  static const _tierKey = 'proxy_tier';
  static const _manualEnabledKey = 'proxy_manual_enabled';
  static const _manualTypeKey = 'proxy_manual_type';
  static const _hostKey = 'proxy_manual_host';
  static const _portKey = 'proxy_manual_port';
  static const _usernameKey = 'proxy_manual_username';
  static const _passwordKey = 'proxy_manual_password';
  static const _fallbackKey = 'proxy_fallback_direct';
  static const _sniKey = 'proxy_manual_sni';
  static const _securityKey = 'proxy_manual_security';
  static const _publicKeyKey = 'proxy_manual_public_key';
  static const _shortIdKey = 'proxy_manual_short_id';
  static const _networkKey = 'proxy_manual_network';
  static const _skipVerifyKey = 'proxy_manual_skip_verify';

  ProxySettings _settings = const ProxySettings();
  bool _loaded = false;

  /// 当前生效出口的来源标签：`手动代理` / `系统代理` / `直连`
  /// （设置页状态行直接读；档位关时恒为直连）。
  final ValueNotifier<String> statusLabel = ValueNotifier<String>('直连');

  /// 最近一次读到的系统代理 URL（null＝无系统代理）：设置页用它
  /// 提示「系统代理与手动出口并存」与状态说明。
  String? _systemProxyUrl;
  String? get systemProxyUrl => _systemProxyUrl;

  ProxySettings get settings => _settings;

  /// 当前裁决出的最终出口 URL（null＝直连）。
  String? _effectiveUrl;
  String? get effectiveUrl => _effectiveUrl;

  @visibleForTesting
  void resetForTest() {
    _settings = const ProxySettings();
    _loaded = false;
    _systemProxyUrl = null;
    _effectiveUrl = null;
    statusLabel.value = '直连';
  }

  /// 启动时读盘并应用一次。读失败退化为默认设置继续，不拖启动。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      _settings = ProxySettings(
        tier: _decodeTier(sp.getString(_tierKey)),
        manualEnabled: sp.getBool(_manualEnabledKey) ?? false,
        manualType: _decodeKind(sp.getString(_manualTypeKey)),
        host: sp.getString(_hostKey) ?? '',
        port: sp.getInt(_portKey) ?? 0,
        username: sp.getString(_usernameKey) ?? '',
        password: sp.getString(_passwordKey) ?? '',
        fallbackDirect: sp.getBool(_fallbackKey) ?? true,
        sni: sp.getString(_sniKey) ?? '',
        security: sp.getString(_securityKey) ?? '',
        publicKey: sp.getString(_publicKeyKey) ?? '',
        shortId: sp.getString(_shortIdKey) ?? '',
        network: sp.getString(_networkKey) ?? 'tcp',
        skipCertVerify: sp.getBool(_skipVerifyKey) ?? false,
      );
    } catch (error, stack) {
      AppLog.w('proxy', '代理设置读盘失败，按默认设置继续', error: error, stack: stack);
      _settings = const ProxySettings();
    }
    notifyListeners();
    await _apply();
  }

  /// 保存新设置并立即应用（设置页每次变更走这里）。
  Future<void> update(ProxySettings next) async {
    _settings = next;
    _loaded = true;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_tierKey, next.tier.name);
      await sp.setBool(_manualEnabledKey, next.manualEnabled);
      await sp.setString(_manualTypeKey, next.manualType.name);
      await sp.setString(_hostKey, next.host);
      await sp.setInt(_portKey, next.port);
      await sp.setString(_usernameKey, next.username);
      await sp.setString(_passwordKey, next.password);
      await sp.setBool(_fallbackKey, next.fallbackDirect);
      await sp.setString(_sniKey, next.sni);
      await sp.setString(_securityKey, next.security);
      await sp.setString(_publicKeyKey, next.publicKey);
      await sp.setString(_shortIdKey, next.shortId);
      await sp.setString(_networkKey, next.network);
      await sp.setBool(_skipVerifyKey, next.skipCertVerify);
    } catch (error, stack) {
      AppLog.w('proxy', '代理设置存盘失败，本次会话内仍生效', error: error, stack: stack);
    }
    await _apply();
  }

  /// 网络变化时重裁一次：手动出口与网络无关、原样保留；手动没开时
  /// 系统代理可能已随 VPN 开关变化，必须重读再下发（沿用现行
  /// 「网络变化重新应用出口」的既有接线，只是改经本层裁决）。
  /// 还没读过盘时先读盘再裁，不许拿默认设置把用户设置冲掉。
  Future<void> reapply() async {
    if (!_loaded) {
      await load();
      return;
    }
    await _apply();
  }

  static ManualProxyType _decodeKind(String? raw) {
    switch (raw) {
      case 'socks5':
      case 'socks5h':
        return ManualProxyType.socks5;
      case 'trojan':
        return ManualProxyType.trojan;
      case 'vless':
        return ManualProxyType.vless;
      default:
        return ManualProxyType.http;
    }
  }

  static ProxyTier _decodeTier(String? raw) {
    switch (raw) {
      case 'off':
        return ProxyTier.off;
      case 'global':
        return ProxyTier.global;
      default:
        return ProxyTier.fetchOnly;
    }
  }

  /// 裁决＋下发：算出最终出口，核心/jar 与 Dart 工厂两路都表态。
  Future<void> _apply() async {
    final current = _settings;
    String? effective;
    var source = '直连';
    if (current.tier != ProxyTier.off) {
      if (current.manualUsable) {
        effective = current.manualUrl;
        source = switch (current.manualType) {
          ManualProxyType.trojan => '手动代理（Trojan）',
          ManualProxyType.vless => '手动代理（VLESS）',
          ManualProxyType.socks5 => '手动代理（SOCKS5）',
          ManualProxyType.http => '手动代理',
        };
      } else {
        // 系统代理每次应用都重读：用户开关 VPN 后地址就变了，
        // 不能吃缓存里的旧值。
        _systemProxyUrl = await SystemProxyService.getProxyUrl();
        if (_systemProxyUrl != null) {
          effective = _systemProxyUrl;
          source = '系统代理';
        }
      }
    } else {
      // 档位关也要把系统代理现状读一份，设置页要展示「系统有代理
      // 但已被档位关掉」的真实状态。
      _systemProxyUrl = await SystemProxyService.getProxyUrl();
    }
    _effectiveUrl = effective;
    statusLabel.value = source;
    EgressHttp.configure(
      proxyUrl: effective,
      tier: current.tier,
      fallbackDirect: current.fallbackDirect,
    );
    // Rust 核心与 jar 只认 http(s)/socks5：Trojan/VLESS 的 URL 下发
    // 会被核心直接拒收（set_egress_proxy 校验），还可能让核心留着
    // 旧代理。所以隧道类节点只走 Dart 隧道客户端，核心/jar 侧明确
    // 传空串清掉（不让旧出口滞留）；HTTP/SOCKS5 按原样下发。
    final coreUrl = effective == null ||
            effective.startsWith('trojan://') ||
            effective.startsWith('vless://')
        ? ''
        : effective;
    await SystemProxyService.applyEgressUrl(coreUrl);
    notifyListeners();
  }
}
