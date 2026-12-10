/// 磁力云播放总入口（2026-12-10 用户令：播放器点磁力链接走云播放）。
///
/// 两条路，按序只走一条，不并行、不重交：
/// 1. 115 离线优先——复用 [MagnetPlayWaiter]（盘里已有直接播；
///    未离线提交 115 离线后轮询等下完播；已交过不重交）。
/// 2. 未登录 115 时走通用云播/解析兜底——复用解析源聚合中心
///    [ParseCenterStore]（磁力链当 `{url}` 参数逐源轮换嗅流，
///    健康度/冷却与聚合中心同一套账）。
/// 两条路都播不了时给明确中文原因（没配解析源 / 解析全失败
/// 分开说），不静默失败、不把异常原文糊上屏。
///
/// 进度/选集/续播不由本文件管：就绪的直链一律交回调用方原有
/// 起播路——演员详情页 `_startPlayback`（历史按作品键读，
/// 与线路无关）、列表/挂载页 `pushPlayer`（固定 Drama id，
/// 115 与兜底两腿共用同一 id），续播与选集因此与普通播放
/// 同一套链，不另起旁路。
library;

import '../services/parse_center.dart';
import 'magnet_play.dart';

/// 磁力识别：前后空白与大小写都容忍；只认带 btih 哈希的磁力
/// 形态（`magnet:?xt=urn:btih:<hash>`，哈希后可带 `&` 参数）。
bool isMagnetLink(String? url) {
  if (url == null) return false;
  final value = url.trim().toLowerCase();
  const prefix = 'magnet:?xt=urn:btih:';
  if (!value.startsWith(prefix)) return false;
  final hash = value.substring(prefix.length).split('&').first.trim();
  return hash.isNotEmpty;
}

/// 磁力归一：只去前后空白，哈希大小写原样保留（btih 本就不
/// 区分大小写，下游 [pan115InfoHashOf] 归一成小写）。
String normalizeMagnetLink(String url) => url.trim();

/// 通用云播兜底一次的结论。
class MagnetCloudFallbackResult {
  const MagnetCloudFallbackResult({
    required this.url,
    required this.hadSources,
  });

  /// 嗅到的可播直链；空 = 没解析出来。
  final String url;

  /// 轮换时有没有一条可用解析源。false = 中心表里一条可用源
  /// 都没有（调用方据此给「没配解析源」的文案）；true 但 url
  /// 为空 = 有源，全失败。
  final bool hadSources;

  bool get resolved => url.isNotEmpty;
}

/// 生产兜底：解析源聚合中心轮换解析磁力链。中心表读不到按没
/// 有源处理（不抛错，调用方给明确文案）。
Future<MagnetCloudFallbackResult> resolveMagnetViaParseCenter(
  String magnetUrl, {
  ParseCenterStore? store,
}) async {
  final center = store ?? ParseCenterStore.instance;
  List<ParseCenterSource> sources;
  try {
    sources = await center.load();
  } catch (_) {
    return const MagnetCloudFallbackResult(url: '', hadSources: false);
  }
  if (!sources.any((s) => s.usable)) {
    return const MagnetCloudFallbackResult(url: '', hadSources: false);
  }
  String url;
  try {
    url = await center.resolve(magnetUrl);
  } catch (_) {
    url = '';
  }
  return MagnetCloudFallbackResult(url: url, hadSources: true);
}

/// 未登录 115、且中心表里一条可用解析源都没有时的文案。
const String kMagnetCloudNoSourceMessage =
    '未登录 115 网盘，也没有可用的通用解析源：'
    '请先去「网盘」页登录 115，或在设置里添加解析源后再试';

/// 未登录 115、解析源全试过但没嗅到可播地址时的文案。
const String kMagnetCloudFallbackFailedMessage =
    '未登录 115 网盘，通用云播解析也没能找到可播地址：'
    '请先登录 115 走离线播放，或换一条磁力再试';

/// 磁力云播放一次的结局分类。
enum MagnetCloudPlayKind {
  /// 有可播直链（115 网盘那一份或解析兜底那一份）。
  ready,

  /// 已提交 115 离线（调用方报「下好后回来点播」，不静默）。
  submitted,

  /// 已在 115 离线中（调用方报进度/状态）。
  downloading,

  /// 等离线完成超时（调用方报超时文案）。
  timedOut,

  /// 播不了（message 是中文原因）。
  failed,

  /// 用户取消等待。
  cancelled,
}

/// 磁力云播放一次的结论。
class MagnetCloudPlayResult {
  const MagnetCloudPlayResult._(
    this.kind, {
    this.url = '',
    this.headers = const {},
    this.via115 = true,
    this.message = '',
    this.loginWouldHelp = false,
  });

  factory MagnetCloudPlayResult.ready({
    required String url,
    Map<String, String> headers = const {},
    required bool via115,
    String message = '',
  }) => MagnetCloudPlayResult._(
    MagnetCloudPlayKind.ready,
    url: url,
    headers: headers,
    via115: via115,
    message: message,
  );

  factory MagnetCloudPlayResult.submitted(String message) =>
      MagnetCloudPlayResult._(MagnetCloudPlayKind.submitted, message: message);

  factory MagnetCloudPlayResult.downloading(String message) =>
      MagnetCloudPlayResult._(
        MagnetCloudPlayKind.downloading,
        message: message,
      );

  factory MagnetCloudPlayResult.timedOut(String message) =>
      MagnetCloudPlayResult._(MagnetCloudPlayKind.timedOut, message: message);

  factory MagnetCloudPlayResult.failed(
    String message, {
    bool loginWouldHelp = false,
  }) => MagnetCloudPlayResult._(
    MagnetCloudPlayKind.failed,
    message: message,
    loginWouldHelp: loginWouldHelp,
  );

  factory MagnetCloudPlayResult.cancelled() =>
      const MagnetCloudPlayResult._(MagnetCloudPlayKind.cancelled);

  final MagnetCloudPlayKind kind;

  /// ready 时的可播直链。
  final String url;

  /// ready 时的播放请求头。
  final Map<String, String> headers;

  /// ready 时直链的来源：true = 115 网盘，false = 通用解析兜底。
  final bool via115;

  /// 给用户看的中文说明（ready 时为空）。
  final String message;

  /// failed 时登录 115 是否能解（调用方据此决定要不要弹登录引导）。
  final bool loginWouldHelp;
}

/// 115 腿的跑法：与 [MagnetPlayWaiter.run] 同形，调用方把生产
/// 等待器或假件包进来。
typedef MagnetCloudPlayRun115 =
    Future<MagnetPlayProgress> Function({
      required String code,
      required String url,
      void Function(MagnetPlayProgress progress)? onProgress,
    });

/// 通用云播兜底的跑法：生产走 [resolveMagnetViaParseCenter]。
typedef MagnetCloudPlayFallback =
    Future<MagnetCloudFallbackResult> Function(String magnetUrl);

/// 磁力云播放编排器（纯函数层，不碰界面、不碰网络实现）：
/// 115 腿先行；只有 115 腿回 notLoggedIn 时才进兜底腿；115 腿
/// 的 failed/timedOut/cancelled 原样回，不拿兜底去掩盖 115 的
/// 明确失败（提交失败/任务失败/超时各有自己的文案）。
class MagnetCloudPlayResolver {
  MagnetCloudPlayResolver({
    required this.run115,
    required this.resolveFallback,
  });

  final MagnetCloudPlayRun115 run115;
  final MagnetCloudPlayFallback resolveFallback;

  var _cancelled = false;

  /// 取消等待：115 腿由调用方另行 cancel（等待器自带）；
  /// 本标志只截兜底腿（调用方在 cancel 时同时 cancel 等待器）。
  void cancel() => _cancelled = true;

  Future<MagnetCloudPlayResult> play({
    required String code,
    required String magnetUrl,
    void Function(MagnetPlayProgress progress)? onProgress,
  }) async {
    _cancelled = false;
    final url = normalizeMagnetLink(magnetUrl);
    if (!isMagnetLink(url)) {
      return MagnetCloudPlayResult.failed(
        '这条链接不是有效的磁力链接（应以 magnet:?xt=urn:btih: 开头）',
      );
    }
    final first = await run115(code: code, url: url, onProgress: onProgress);
    switch (first.phase) {
      case MagnetPlayPhase.ready:
        final hit = first.hit;
        if (hit == null || hit.url.trim().isEmpty) {
          return MagnetCloudPlayResult.failed('网盘文件已就绪，但取到的链接暂时播不了，请稍后再试');
        }
        return MagnetCloudPlayResult.ready(
          url: hit.url,
          headers: hit.headers,
          via115: true,
          message: first.message,
        );
      case MagnetPlayPhase.failed:
        return MagnetCloudPlayResult.failed(first.message);
      case MagnetPlayPhase.timedOut:
        return MagnetCloudPlayResult.timedOut(first.message);
      case MagnetPlayPhase.cancelled:
        return MagnetCloudPlayResult.cancelled();
      case MagnetPlayPhase.notLoggedIn:
        break; // 进兜底腿。
      default:
        // looking/submitting/waiting/resolvingFallback 是过程帧，
        // run 的终局不会是它们；万一出现按失败收尾，不静默。
        return MagnetCloudPlayResult.failed('磁力播放没有拿到明确结果，请稍后再试');
    }
    if (_cancelled) return MagnetCloudPlayResult.cancelled();
    onProgress?.call(
      const MagnetPlayProgress(
        MagnetPlayPhase.resolvingFallback,
        message: '未登录 115，正在尝试通用云播解析…',
      ),
    );
    MagnetCloudFallbackResult fallback;
    try {
      fallback = await resolveFallback(url);
    } catch (_) {
      fallback = const MagnetCloudFallbackResult(url: '', hadSources: true);
    }
    if (_cancelled) return MagnetCloudPlayResult.cancelled();
    if (fallback.resolved) {
      return MagnetCloudPlayResult.ready(
        url: fallback.url,
        headers: const {},
        via115: false,
        message: '通用云播解析成功，开始播放',
      );
    }
    if (!fallback.hadSources) {
      return MagnetCloudPlayResult.failed(
        kMagnetCloudNoSourceMessage,
        loginWouldHelp: true,
      );
    }
    return MagnetCloudPlayResult.failed(
      kMagnetCloudFallbackFailedMessage,
      loginWouldHelp: true,
    );
  }
}
