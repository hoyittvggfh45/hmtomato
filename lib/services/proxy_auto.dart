import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'egress_http.dart';
import 'proxy_node.dart';
import 'proxy_settings.dart';
import 'proxy_tunnel.dart';

/// 测活探针：返回节点延迟毫秒，null＝不通。默认实现见 [_defaultProbe]；
/// 单测注入假探针，不碰真网。
typedef ProxyProbe = Future<int?> Function(ProxyNode node);

/// 订阅拉取器：返回订阅文本。默认实现直连拉取（不能走代理拉订阅——
/// 订阅就是用来找代理的，鸡生蛋问题）；单测注入假拉取器。
typedef SubscriptionFetcher = Future<String> Function(Uri url);

/// 壳内自动代理（二期）：节点清单＋订阅导入＋自动测活＋自动切换，
/// 无可用节点时回落系统代理（自动检测）／直连。
///
/// 出口本身仍走一期口径：测活挑中的节点写进 [ProxySettingsStore]
/// 当手动出口（手动＞系统＞直连），取页／取流链不用改——一期已把
/// 六链收敛到 [EgressHttp]，换出口即时代数 +1 各链按代重建。
///
/// 归属规则：自动只接管自己上次应用的节点。用户在手动代理卡片里
/// 改了地址／端口后，自动不再覆盖（状态会明示「手动代理优先」），
/// 避免自动切换和用户手填打架；订阅导入／节点卡片里点选节点是
/// 明确的自动意图，会重新接管。
class ProxyAutoService extends ChangeNotifier {
  ProxyAutoService._();

  static final ProxyAutoService instance = ProxyAutoService._();

  static const _enabledKey = 'proxy_auto_enabled';
  static const _subUrlKey = 'proxy_auto_sub_url';
  static const _nodesKey = 'proxy_auto_nodes';
  static const _activeIdKey = 'proxy_auto_active_id';
  static const _lastCheckKey = 'proxy_auto_last_check';

  /// HTTP 测活目标：返回 204 的连通性探针地址。
  static const probeUri = 'https://www.gstatic.com/generate_204';

  /// SOCKS5 测活目标（TCP 握手＋CONNECT，不发应用层数据）。
  static const probeHost = 'www.gstatic.com';
  static const probePort = 443;

  /// 定期测活间隔：默认 10 分钟，只在有节点且自动开着时跑。
  static const periodicInterval = Duration(minutes: 10);

  static const _probeTimeout = Duration(seconds: 8);

  bool _loaded = false;
  bool _autoEnabled = true;
  String _subscriptionUrl = '';
  List<ProxyNode> _nodes = <ProxyNode>[];
  String? _activeNodeId;
  DateTime? _lastCheckAt;
  bool _checking = false;
  bool _switching = false;
  Timer? _timer;

  /// 当前自动状态（设置页直接读）：`自动：节点名 123ms` /
  /// `自动：无可用节点，已回落系统代理` 等。
  final ValueNotifier<String> statusLabel = ValueNotifier<String>('自动：未配置节点');

  bool get loaded => _loaded;
  bool get autoEnabled => _autoEnabled;
  String get subscriptionUrl => _subscriptionUrl;
  List<ProxyNode> get nodes => List<ProxyNode>.unmodifiable(_nodes);
  String? get activeNodeId => _activeNodeId;
  DateTime? get lastCheckAt => _lastCheckAt;
  bool get checking => _checking;

  ProxyNode? get activeNode {
    final id = _activeNodeId;
    if (id == null) return null;
    for (final node in _nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  /// 当前生效的手动出口是不是自动上次应用的节点。
  bool get autoOwnsManual {
    final active = activeNode;
    if (active == null) return false;
    final settings = ProxySettingsStore.instance.settings;
    return settings.manualEnabled && settings.manualUrl == active.proxyUrl;
  }

  @visibleForTesting
  void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _loaded = false;
    _autoEnabled = true;
    _subscriptionUrl = '';
    _nodes = <ProxyNode>[];
    _activeNodeId = null;
    _lastCheckAt = null;
    _checking = false;
    _switching = false;
    statusLabel.value = '自动：未配置节点';
    if (EgressHttp.onProxyFailure == _onEgressProxyFailure) {
      EgressHttp.onProxyFailure = null;
    }
  }

  /// 启动时读盘：恢复开关／订阅地址／节点／上次选中的节点；读失败
  /// 退化为空节点继续，不拖启动。读完若自动开着且有节点，立即
  /// 测活一次并应用最优节点（失败只记日志、不抛错）。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      _autoEnabled = sp.getBool(_enabledKey) ?? true;
      _subscriptionUrl = sp.getString(_subUrlKey) ?? '';
      final rawNodes = sp.getStringList(_nodesKey) ?? <String>[];
      final parsed = <ProxyNode>[];
      for (final raw in rawNodes) {
        try {
          final node = ProxyNode.fromJson(
            jsonDecode(raw) as Map<String, dynamic>,
          );
          if (node != null) parsed.add(node);
        } catch (_) {
          // 单条坏记录跳过，不让整个节点清单读盘失败。
        }
      }
      _nodes = parsed;
      _activeNodeId = sp.getString(_activeIdKey);
      final lastMs = sp.getInt(_lastCheckKey);
      _lastCheckAt =
          lastMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastMs);
    } catch (error, stack) {
      AppLog.w('proxy', '自动代理设置读盘失败，按空节点继续', error: error, stack: stack);
      _nodes = <ProxyNode>[];
      _activeNodeId = null;
    }
    // 出口失败触发切换：Dart 取页链经代理失败回落直连时，由本层
    // 把当前节点标死、切下一个可用节点（回调里不抛错、不等结果）。
    EgressHttp.onProxyFailure = _onEgressProxyFailure;
    _refreshStatus();
    notifyListeners();
    if (_autoEnabled && _nodes.isNotEmpty) {
      unawaited(_initialCheck());
    }
  }

  Future<void> _initialCheck() async {
    try {
      await healthCheckAll();
      await applyBest();
    } catch (error, stack) {
      AppLog.w('proxy', '自动代理启动测活失败，保持当前出口', error: error, stack: stack);
    }
  }

  void _onEgressProxyFailure() {
    unawaited(onActiveNodeFailed());
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_enabledKey, _autoEnabled);
      await sp.setString(_subUrlKey, _subscriptionUrl);
      await sp.setStringList(
        _nodesKey,
        _nodes.map((node) => jsonEncode(node.toJson())).toList(),
      );
      if (_activeNodeId == null) {
        await sp.remove(_activeIdKey);
      } else {
        await sp.setString(_activeIdKey, _activeNodeId!);
      }
      if (_lastCheckAt == null) {
        await sp.remove(_lastCheckKey);
      } else {
        await sp.setInt(_lastCheckKey, _lastCheckAt!.millisecondsSinceEpoch);
      }
    } catch (error, stack) {
      AppLog.w('proxy', '自动代理设置存盘失败，本次会话内仍生效', error: error, stack: stack);
    }
  }

  /// 开／关自动切换。关掉只停切换、不动当前出口（用户接管）；
  /// 打开立即测活并应用最优节点。
  Future<void> setAutoEnabled(bool enabled) async {
    _autoEnabled = enabled;
    await _save();
    _refreshStatus();
    notifyListeners();
    if (enabled && _nodes.isNotEmpty) {
      await healthCheckAll();
      await applyBest();
    } else if (!enabled) {
      _timer?.cancel();
      _timer = null;
    }
  }

  /// 定期测活＋切换：每 10 分钟跑一次（只在自动开着且有节点时）。
  /// 启动时由 main 调一次；单测不调，不会凭空起定时器。
  void startPeriodic({Duration interval = periodicInterval}) {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) async {
      if (!_autoEnabled || _nodes.isEmpty || _checking) return;
      try {
        await healthCheckAll();
        await applyBest();
      } catch (error, stack) {
        AppLog.w('proxy', '自动代理定期测活失败，保持当前出口', error: error, stack: stack);
      }
    });
  }

  void stopPeriodic() {
    _timer?.cancel();
    _timer = null;
  }

  /// 手填一个节点（自动页「添加节点」）：去重后入库，立即测活，
  /// 通了就参与选优（自动开着时直接应用最优的）。
  Future<({bool added, ProxyNode node})> addNode(ProxyNode node) async {
    final existing = _nodes.indexWhere((n) => n.id == node.id);
    if (existing >= 0) {
      _nodes[existing] = node.clearedCheck();
      await _save();
      notifyListeners();
      return (added: false, node: _nodes[existing]);
    }
    _nodes = [..._nodes, node.clearedCheck()];
    await _save();
    notifyListeners();
    return (added: true, node: node);
  }

  /// 删节点：删的是当前生效节点时，立即切下一个可用节点
  /// （无可用时回落系统代理／直连）。
  Future<void> removeNode(String id) async {
    final wasActive = _activeNodeId == id;
    _nodes = _nodes.where((node) => node.id != id).toList();
    if (wasActive) _activeNodeId = null;
    await _save();
    _refreshStatus();
    notifyListeners();
    if (wasActive && _autoEnabled) await applyBest();
  }

  /// 节点卡片点选：明确指定用这个节点（自动意图，重新接管）。
  /// 节点之前测活不通时也允许点选——用户明确点的，按用户的意思办。
  Future<bool> selectNode(String id) async {
    ProxyNode? target;
    for (final node in _nodes) {
      if (node.id == id) target = node;
    }
    if (target == null) return false;
    return _applyNode(target);
  }

  /// 拉订阅：直连取订阅文本（不走代理），解析后替换掉旧的订阅
  /// 节点（手填节点不动），去重，测活，应用最优。
  /// 返回新增／更新（同 id 覆盖）／忽略行数。
  Future<({int added, int replaced, int ignored, int total})> importSubscription({
    required String url,
    SubscriptionFetcher? fetcher,
    ProxyProbe? probe,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw ArgumentError('订阅地址必须是 http(s) 链接');
    }
    _subscriptionUrl = url.trim();
    final fetch = fetcher ?? _defaultFetcher;
    final text = await fetch(uri);
    final parsed = parseSubscriptionText(text);
    var added = 0;
    var replaced = 0;
    final kept = _nodes
        .where((node) => node.source != ProxyNodeSource.subscription)
        .toList();
    final keptIds = kept.map((node) => node.id).toSet();
    final merged = [...kept];
    for (final node in parsed.nodes) {
      if (keptIds.contains(node.id)) {
        // 手填里已有同一节点：手填优先，订阅这条不重复记。
        continue;
      }
      final at = merged.indexWhere((n) => n.id == node.id);
      if (at >= 0) {
        merged[at] = node.clearedCheck();
        replaced++;
      } else {
        merged.add(node.clearedCheck());
        added++;
      }
    }
    _nodes = merged;
    await _save();
    _refreshStatus();
    notifyListeners();
    if (_autoEnabled) {
      await healthCheckAll(probe: probe);
      await applyBest();
    }
    return (
      added: added,
      replaced: replaced,
      ignored: parsed.ignored,
      total: parsed.nodes.length,
    );
  }

  static Future<String> _defaultFetcher(Uri url) async {
    final client = http.Client();
    try {
      final response =
          await client.get(url).timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('订阅拉取失败：HTTP ${response.statusCode}');
      }
      return response.body;
    } finally {
      client.close();
    }
  }

  /// 全部节点测活一次（并发跑，单个超时 8 秒），结果写回节点
  /// （延迟／是否存活／测活时间）并存盘。
  Future<void> healthCheckAll({ProxyProbe? probe}) async {
    if (_nodes.isEmpty || _checking) return;
    _checking = true;
    _refreshStatus();
    notifyListeners();
    try {
      final check = probe ?? _defaultProbe;
      final results = await Future.wait(
        _nodes.map((node) async {
          final stopwatch = Stopwatch()..start();
          try {
            final latency = await check(node).timeout(_probeTimeout);
            return node.copyWith(
              latencyMs: latency,
              lastCheckAt: DateTime.now(),
              alive: latency != null,
            );
          } catch (_) {
            return node.copyWith(
              latencyMs: null,
              lastCheckAt: DateTime.now(),
              alive: false,
            );
          } finally {
            stopwatch.stop();
          }
        }),
      );
      _nodes = results;
      _lastCheckAt = DateTime.now();
      await _save();
    } finally {
      _checking = false;
      _refreshStatus();
      notifyListeners();
    }
  }

  /// 存活节点里延迟最低的；没有存活节点返回 null。
  /// Reality / 非 tcp 节点不参与选优（不能走流量，见 [ProxyNode.canCarryTraffic]）。
  ProxyNode? pickBest() {
    final alive = _nodes
        .where((node) => node.alive == true && node.canCarryTraffic)
        .toList();
    if (alive.isEmpty) return null;
    alive.sort((a, b) => (a.latencyMs ?? 1 << 30).compareTo(b.latencyMs ?? 1 << 30));
    return alive.first;
  }

  /// 应用最优节点（自动切换的核心）：
  /// - 无节点：不动出口；
  /// - 有存活节点：写进设置层当手动出口（自动接管）；
  /// - 无存活节点：若当前出口是自动的，清掉手动设置，设置层
  ///   按「手动＞系统＞直连」自动回落到系统代理（自动检测）
  ///   或直连——这就是系统代理兜底；
  /// - 用户手填了别的代理且自动没接管时：不覆盖，状态明示。
  /// 返回 true＝出口被本次调用改动过。
  Future<bool> applyBest() async {
    if (!_autoEnabled) {
      _refreshStatus();
      return false;
    }
    if (_nodes.isEmpty) {
      _refreshStatus();
      return false;
    }
    final best = pickBest();
    if (best == null) {
      if (autoOwnsManual || _activeNodeId == null) {
        // 无可用节点且出口是自动的：清手动，让设置层回落系统代理。
        final settings = ProxySettingsStore.instance.settings;
        if (settings.manualEnabled) {
          await ProxySettingsStore.instance.update(
            settings.copyWith(manualEnabled: false),
          );
        }
        _activeNodeId = null;
        await _save();
      }
      _refreshStatus();
      notifyListeners();
      return false;
    }
    final settings = ProxySettingsStore.instance.settings;
    if (settings.manualEnabled &&
        settings.manualUrl == best.proxyUrl &&
        _activeNodeId == best.id) {
      return false; // 已是这个节点，不重复写盘下发。
    }
    if (_activeNodeId != null && !autoOwnsManual && settings.manualUsable) {
      // 用户在手动卡片改了别的代理：自动让路，不覆盖。
      _refreshStatus();
      notifyListeners();
      return false;
    }
    return _applyNode(best);
  }

  /// 当前节点失败触发：出口经代理失败回落直连时由
  /// [EgressHttp.onProxyFailure] 调入——把当前节点标死，
  /// 有已知存活节点直接切，没有就重新测活再切。
  Future<void> onActiveNodeFailed() async {
    if (!_autoEnabled || _switching) return;
    final active = activeNode;
    if (active == null) return;
    // 只有失败的确实是当前出口节点时才切：用户已手动换走的不管。
    if (!autoOwnsManual) return;
    _switching = true;
    try {
      _nodes = _nodes
          .map(
            (node) => node.id == active.id
                ? node.copyWith(alive: false, latencyMs: null)
                : node,
          )
          .toList();
      await _save();
      notifyListeners();
      final knownAlive =
          _nodes.any((node) => node.alive == true && node.id != active.id);
      if (!knownAlive) {
        await healthCheckAll();
      }
      await applyBest();
    } catch (error, stack) {
      AppLog.w('proxy', '节点失败切换失败，保持当前出口', error: error, stack: stack);
    } finally {
      _switching = false;
    }
  }

  /// 把指定节点写进设置层当手动出口并记为当前节点。
  Future<bool> _applyNode(ProxyNode node) async {
    final store = ProxySettingsStore.instance;
    final settings = store.settings;
    _activeNodeId = node.id;
    await store.update(
      settings.copyWith(
        manualEnabled: true,
        manualType: node.type,
        host: node.host,
        port: node.port,
        username: node.username,
        password: node.password,
        sni: node.sni,
        security: node.security,
        publicKey: node.publicKey,
        shortId: node.shortId,
        network: node.network,
        skipCertVerify: node.skipCertVerify,
      ),
    );
    await _save();
    _refreshStatus();
    notifyListeners();
    return true;
  }

  void _refreshStatus() {
    if (!_autoEnabled) {
      statusLabel.value = '自动：已关';
      return;
    }
    if (_checking) {
      statusLabel.value = '自动：测活中…';
      return;
    }
    if (_nodes.isEmpty) {
      statusLabel.value = '自动：未配置节点';
      return;
    }
    final best = pickBest();
    final active = activeNode;
    if (best == null) {
      // 有存活节点但都不能走流量（基本是 Reality 节点）：状态明说，
      // 不假装回落是节点问题。
      if (_nodes.any(
        (node) => node.alive == true && !node.canCarryTraffic,
      )) {
        statusLabel.value = '自动：存活节点均不可走流量（Reality 需内核）';
        return;
      }
      final system = ProxySettingsStore.instance.systemProxyUrl;
      statusLabel.value = system == null
          ? '自动：无可用节点，已直连'
          : '自动：无可用节点，已回落系统代理';
      return;
    }
    if (active != null && active.id == best.id && autoOwnsManual) {
      statusLabel.value =
          '自动：${best.displayName} ${best.latencyMs ?? 0}ms';
      return;
    }
    final settings = ProxySettingsStore.instance.settings;
    if (_activeNodeId != null && !autoOwnsManual && settings.manualUsable) {
      statusLabel.value = '自动：手动代理优先，未切换';
      return;
    }
    statusLabel.value = '自动：最优 ${best.displayName} ${best.latencyMs ?? 0}ms';
  }

  // ---- 默认测活探针（真网，单测不走） ----

  static Future<int?> _defaultProbe(ProxyNode node) async {
    if (node.type == ManualProxyType.socks5) {
      return _probeSocks5(node);
    }
    if (node.type == ManualProxyType.trojan ||
        node.type == ManualProxyType.vless) {
      return ProxyTunnel.probe(node);
    }
    return _probeHttp(node);
  }

  /// HTTP 代理测活：经代理 GET 探针地址，2xx/3xx 算通。
  static Future<int?> _probeHttp(ProxyNode node) async {
    final client = HttpClient();
    client.findProxy = (_) => 'PROXY ${node.host}:${node.port}';
    final user = node.username.trim();
    if (user.isNotEmpty) {
      final pass = node.password;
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
    final stopwatch = Stopwatch()..start();
    try {
      final request = await client
          .getUrl(Uri.parse(probeUri))
          .timeout(_probeTimeout);
      final response = await request.close().timeout(_probeTimeout);
      await response.drain<void>().timeout(_probeTimeout);
      stopwatch.stop();
      if (response.statusCode < 400) return stopwatch.elapsedMilliseconds;
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// SOCKS5 测活：裸 Socket 做 SOCKS5 握手＋CONNECT 到探针主机。
  /// dart:io 的 HttpClient 不支持 SOCKS5，所以这条路不用它——
  /// 握手通即算节点存活（应用层流量仍走核心/jar 的 socks 链）。
  static Future<int?> _probeSocks5(ProxyNode node) async {
    Socket? socket;
    final stopwatch = Stopwatch()..start();
    try {
      socket = await Socket.connect(
        node.host,
        node.port,
        timeout: const Duration(seconds: 5),
      );
      // 问候：VER=5，1 种方法，无认证。
      socket.add(<int>[0x05, 0x01, 0x00]);
      await socket.flush();
      var reply = await _readExact(socket, 2, const Duration(seconds: 5));
      if (reply[0] != 0x05) return null;
      if (reply[1] == 0x02) {
        // 要求账号密码认证：用户名/密码子协商。
        final user = utf8.encode(node.username);
        final pass = utf8.encode(node.password);
        socket.add(<int>[
          0x01,
          user.length,
          ...user,
          pass.length,
          ...pass,
        ]);
        await socket.flush();
        reply = await _readExact(socket, 2, const Duration(seconds: 5));
        if (reply[0] != 0x01 || reply[1] != 0x00) return null;
      } else if (reply[1] != 0x00) {
        return null;
      }
      // CONNECT：域名形态（代理侧解析，防 DNS 污染）。
      final hostBytes = utf8.encode(probeHost);
      socket.add(<int>[
        0x05,
        0x01,
        0x00,
        0x03,
        hostBytes.length,
        ...hostBytes,
        probePort >> 8,
        probePort & 0xFF,
      ]);
      await socket.flush();
      reply = await _readExact(socket, 4, const Duration(seconds: 5));
      if (reply[0] != 0x05 || reply[1] != 0x00) return null;
      final addressType = reply[3];
      final rest = switch (addressType) {
        0x01 => 6, // IPv4 + 端口
        0x03 => -1, // 域名：先读 1 字节长度
        0x04 => 18, // IPv6 + 端口
        _ => -2,
      };
      if (rest == -2) return null;
      if (rest == -1) {
        final len = await _readExact(socket, 1, const Duration(seconds: 5));
        await _readExact(socket, len[0] + 2, const Duration(seconds: 5));
      } else {
        await _readExact(socket, rest, const Duration(seconds: 5));
      }
      stopwatch.stop();
      return stopwatch.elapsedMilliseconds;
    } catch (_) {
      return null;
    } finally {
      await socket?.close();
    }
  }

  /// 从 Socket 精确读满 [count] 字节（复用隧道层实现）。
  static Future<List<int>> _readExact(
    Socket socket,
    int count,
    Duration timeout,
  ) =>
      proxyReadExact(socket, count, timeout);
}
