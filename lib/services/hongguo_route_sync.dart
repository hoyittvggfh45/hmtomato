import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'hongguo_wire.dart';

/// 红果线路/协议双通道同步服务（2026-12-05 用户定版「用他的线路」）。
///
/// 线路通道：消费唐三果公开的 routes.json，回落链五级——GitHub 加速1
/// →加速2→直连→自有仓静态镜像→包内基线。协议通道：拉 N3urda 源码
/// 抠 field21/flags/版本画像，逐项白名单校验（见 hongguo_wire.dart）。
///
/// 纪律：正常播放零联网；仅播放失败后补拉，双通道各 10 分钟节流；
/// 同步全程吞异常、只留中文短日志，同步失败不许变成新的播放失败。
class HongguoRouteSync {
  HongguoRouteSync({
    http.Client? client,
    DateTime Function()? now,
    Future<SharedPreferences> Function()? prefsLoader,
  })  : _client = client ?? http.Client(),
        _now = now ?? DateTime.now,
        _prefsLoader = prefsLoader ?? SharedPreferences.getInstance;

  static HongguoRouteSync shared = HongguoRouteSync();

  /// 唐三果自建服务器上的 routes.json（其仓 UpstreamRouteSync 实读）。
  static const routesJsonUrl = 'http://193.123.86.190:14888/TV/ck/routes.json';

  /// 自有仓静态镜像（二级保险）：内容是本批实拉校验通过的快照，
  /// 文件在本仓 mirror/hongguo_routes.json，合并推送后生效；在此
  /// 之前拉不到会自动落到包内基线，无副作用。
  static const mirrorRawUrl =
      'https://raw.githubusercontent.com/hoyittvggfh45/wanyuan-tongguan/main/mirror/hongguo_routes.json';

  static const _proxyPrefixes = ['https://gh-proxy.com/', 'https://gh-proxy.org/'];

  /// 协议通道源：N3urda 仓三份源码（与唐三果 protocolPaths 同款）。
  static const protocolPaths = [
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/V5Constants.kt',
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/VendorConstants.kt',
    'kotlin-tv/core/src/main/kotlin/com/hongguotv/core/Signer.kt',
  ];
  static const _protocolBase =
      'https://raw.githubusercontent.com/N3urda/hongguoTV/main/';

  static const _throttle = Duration(minutes: 10);
  static const _tag = '红果线路同步';

  static const _kRoutes = 'hongguo_routes_v1';
  static const _kWire = 'hongguo_wire_v1';
  static const _kRoutesAttemptAt = 'hongguo_routes_attempt_at';
  static const _kWireAttemptAt = 'hongguo_wire_attempt_at';
  static const _kRoutesSource = 'hongguo_routes_source';
  static const _kRoutesSyncedAt = 'hongguo_routes_synced_at';
  static const _kWireChecked = 'hongguo_wire_checked';
  static const _kWireRemote = 'hongguo_wire_remote';
  static const _kWireSyncedAt = 'hongguo_wire_synced_at';
  static const _kWireResult = 'hongguo_wire_result';

  final http.Client _client;
  final DateTime Function() _now;
  final Future<SharedPreferences> Function() _prefsLoader;

  bool _refreshingRoutes = false;
  bool _refreshingWire = false;

  /// 线路拉取地址（按回落顺序）与来源名，前四级对外、第五级是基线。
  static List<({String url, String label})> get routeFetchPlan => [
        (url: '${_proxyPrefixes[0]}$routesJsonUrl', label: 'GitHub 加速1'),
        (url: '${_proxyPrefixes[1]}$routesJsonUrl', label: 'GitHub 加速2'),
        (url: routesJsonUrl, label: '直连'),
        (url: '${_proxyPrefixes[0]}$mirrorRawUrl', label: '自有镜像'),
        (url: '${_proxyPrefixes[1]}$mirrorRawUrl', label: '自有镜像'),
        (url: mirrorRawUrl, label: '自有镜像'),
      ];

  static List<String> get protocolFetchUrls => [
        for (final prefix in [..._proxyPrefixes, ''])
          for (final path in protocolPaths) '$prefix$_protocolBase$path',
      ];

  /// 启动装载：只读缓存装上当前值；线路缓存为空才补拉一次。
  /// 全程吞异常，装不上就用基线。
  Future<void> ensureInitialized() async {
    try {
      final prefs = await _prefsLoader();
      final wire = HongguoWireConfig.tryRestore(prefs.getString(_kWire));
      if (wire != null) HongguoWire.current = wire;
      final rawRoutes = prefs.getString(_kRoutes);
      if (rawRoutes != null) {
        final parsed = parseHongguoRoutes(rawRoutes);
        if (parsed.isNotEmpty) {
          HongguoRoutes.current = mergeHongguoRoutes(parsed);
        }
      } else {
        unawaited(refresh());
      }
    } catch (error) {
      AppLog.w(_tag, '启动装载失败，继续用内置基线', error: error);
    }
  }

  /// 播放失败回调：触发双通道补拉（各自 10 分钟节流），不阻塞调用方。
  void onPlaybackFailure() {
    unawaited(refresh());
  }

  /// 双通道各刷一次（节流内自动跳过；force 跳过节流，供设置页手动）。
  Future<void> refresh({bool force = false}) async {
    await Future.wait([
      _refreshRoutes(force: force),
      _refreshProtocol(force: force),
    ]);
  }

  Future<void> _refreshRoutes({required bool force}) async {
    if (_refreshingRoutes) return;
    _refreshingRoutes = true;
    try {
      final prefs = await _prefsLoader();
      if (!force && !_throttlePassed(prefs.getInt(_kRoutesAttemptAt))) {
        return;
      }
      await prefs.setInt(
          _kRoutesAttemptAt, _now().millisecondsSinceEpoch);
      for (final step in routeFetchPlan) {
        final body = await _fetchText(step.url);
        if (body == null) continue;
        final parsed = parseHongguoRoutes(body);
        if (parsed.isEmpty) continue;
        final merged = mergeHongguoRoutes(parsed);
        HongguoRoutes.current = merged;
        await prefs.setString(_kRoutes, encodeHongguoRoutes(merged));
        await prefs.setString(_kRoutesSource, step.label);
        await prefs.setInt(
            _kRoutesSyncedAt, _now().millisecondsSinceEpoch);
        AppLog.i(_tag, '线路已同步（来源：${step.label}，共 ${merged.length} 条）');
        return;
      }
      AppLog.w(_tag, '线路同步未成功，继续用当前线路');
    } catch (error) {
      AppLog.w(_tag, '线路同步异常，继续用当前线路', error: error);
    } finally {
      _refreshingRoutes = false;
    }
  }

  Future<void> _refreshProtocol({required bool force}) async {
    if (_refreshingWire) return;
    _refreshingWire = true;
    try {
      final prefs = await _prefsLoader();
      if (!force && !_throttlePassed(prefs.getInt(_kWireAttemptAt))) {
        return;
      }
      final nowMs = _now().millisecondsSinceEpoch;
      await prefs.setInt(_kWireAttemptAt, nowMs);
      final texts = await Future.wait(
        protocolFetchUrls.map(_fetchText),
      );
      final sources = [
        for (final text in texts)
          if (text != null && text.isNotEmpty) text,
      ];
      if (sources.isEmpty) {
        await prefs.setString(_kWireResult, '未拉到远程源码，继续用当前参数');
        await prefs.setInt(_kWireSyncedAt, nowMs);
        AppLog.w(_tag, '协议同步未拉到远程源码，继续用当前参数');
        return;
      }
      await prefs.setBool(_kWireChecked, true);
      await prefs.setInt(_kWireSyncedAt, nowMs);
      final result = HongguoWire.current.updateFromSources(sources);
      if (result.changed) {
        HongguoWire.current = result.config;
        await prefs.setString(_kWire, result.config.encode());
        await prefs.setBool(_kWireRemote, true);
        await prefs.setString(_kWireResult, '已应用远程参数');
        AppLog.i(_tag, '协议参数已应用远程值');
      } else if (result.validSeen > 0) {
        await prefs.setString(_kWireResult, '远程与当前一致');
        AppLog.i(_tag, '协议参数与远程一致');
      } else {
        // 远程源整体过旧/不合规（如现行 N3urda 常量比基线还旧）：
        // 校验通道是通的，只是没有可应用项，基线保持不动——这正是
        // 白名单地板防降级的设计目的，状态面如实区分。
        await prefs.setString(_kWireResult, '远程无可应用的新参数，继续用当前参数');
        AppLog.i(_tag, '协议远程源无可应用项，保持当前参数');
      }
    } catch (error) {
      AppLog.w(_tag, '协议同步异常，继续用当前参数', error: error);
    } finally {
      _refreshingWire = false;
    }
  }

  bool _throttlePassed(int? lastAttemptMs) {
    if (lastAttemptMs == null) return true;
    return _now().millisecondsSinceEpoch - lastAttemptMs >=
        _throttle.inMilliseconds;
  }

  Future<String?> _fetchText(String url) async {
    try {
      final response = await _client.get(
        Uri.parse(url),
        headers: {'User-Agent': 'fqapp-route-sync/1.0'},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final body = utf8.decode(response.bodyBytes);
      // 异常大文件不吃（routes/源码都是小文件）。
      if (body.length > 512 * 1024) return null;
      return body;
    } catch (_) {
      return null;
    }
  }

  /// 设置页状态面数据（照唐三果「线路与协议」形态）。
  Future<HongguoSyncStatus> status() async {
    var routesSource = '内置基线';
    var wireSource = '内置基线（尚未校验）';
    DateTime? routesSyncedAt;
    DateTime? wireSyncedAt;
    var wireResult = '';
    try {
      final prefs = await _prefsLoader();
      final source = prefs.getString(_kRoutesSource);
      if (source != null && source.isNotEmpty) routesSource = source;
      final rAt = prefs.getInt(_kRoutesSyncedAt);
      if (rAt != null) routesSyncedAt = DateTime.fromMillisecondsSinceEpoch(rAt);
      final wAt = prefs.getInt(_kWireSyncedAt);
      if (wAt != null) wireSyncedAt = DateTime.fromMillisecondsSinceEpoch(wAt);
      wireResult = prefs.getString(_kWireResult) ?? '';
      if (prefs.getBool(_kWireRemote) ?? false) {
        wireSource = '远程同步（N3urda）';
      } else if (prefs.getBool(_kWireChecked) ?? false) {
        wireSource = '内置基线（已与远程校验）';
      }
    } catch (_) {
      // 状态读不到就按基线展示，不让设置页崩。
    }
    return HongguoSyncStatus(
      routesSource: routesSource,
      routesSyncedAt: routesSyncedAt,
      hosts: [for (final r in HongguoRoutes.current) r.host],
      wireSource: wireSource,
      wireSyncedAt: wireSyncedAt,
      wireResult: wireResult,
      wire: HongguoWire.current,
    );
  }
}

/// 设置页「线路与协议」状态面数据。
class HongguoSyncStatus {
  const HongguoSyncStatus({
    required this.routesSource,
    required this.routesSyncedAt,
    required this.hosts,
    required this.wireSource,
    required this.wireSyncedAt,
    required this.wireResult,
    required this.wire,
  });

  /// 线路来源：GitHub 加速1/加速2/直连/自有镜像/内置基线。
  final String routesSource;
  final DateTime? routesSyncedAt;

  /// 当前线路 host 列表（远程在前、基线恒在内）。
  final List<String> hosts;

  /// 协议来源三态：远程同步（N3urda）／内置基线（已与远程校验）／
  /// 内置基线（尚未校验）。
  final String wireSource;
  final DateTime? wireSyncedAt;

  /// 上次协议同步结果短文（已应用远程参数／远程与当前一致／未拉到…）。
  final String wireResult;
  final HongguoWireConfig wire;
}
