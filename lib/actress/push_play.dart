/// 推送播放共享入口（2026-12-10 用户令：磁力推送到播放器
/// 播放功能没有、不知道能不能播；后补：详情页推送同时支持
/// 磁力与 m3u8 两种链接）。
///
/// 两种链接一种入口、一种状态口径：
/// - 磁力：走现有磁力云播链（115 离线优先，未登录走通用解
///   析兜底），播不了回明确中文原因，不静默；
/// - m3u8：先用既有验播探针（`probeStreamHead` +
///   `feedProbePlayable`，与女优库死链判定同一把尺）验活，
///   验活才直推播放器；验不活 / 请求失败都给明确原因，不
///   是把死链推给播放器再黑屏；
/// - 既不是磁力也不是 m3u8：直接回失败文案，不进播放器。
///
/// 本文件只做分类 + 解析 + 结论，不碰界面：调用方（详情页
/// 磁力区、磁力入库弹层）按 [PushPlayOutcome] 显示状态
/// （正在解析 / 正在离线 / 播放中 / 播不了 + 原因），就绪
/// 后用 [pushPlayDetailFor] 拼 DramaDetail 走原有
/// [pushPlayer] 起播，续播/选集与普通播放同一套链。
/// 磁力云播链路本身（`MagnetOfflinePlayFlow` /
/// `MagnetCloudPlayResolver`）一律复用、不动。
library;

import 'actress_adapter_http.dart'
    show FeedProbeFetch, feedProbePlayable, probeStreamHead;
import 'actress_adapter_models.dart' show Drama, DramaDetail, Episode;
import 'actress_magnet_play.dart' show MagnetPlayOutcome, MagnetPlayOutcomeKind;
import '../cloud_drive/magnet_cloud_play.dart' show isMagnetLink;

/// 推送链接的种类。
enum PushPlayLinkKind {
  /// 磁力链接（`magnet:?xt=urn:btih:`）。
  magnet,

  /// m3u8 视频链接（http/https，路径以 `.m3u8` 结尾）。
  m3u8,

  /// 两种都不是，没法推送播放。
  unsupported,
}

/// 链接分类：磁力认 `isMagnetLink`；m3u8 认 http(s) 且路径
/// 以 `.m3u8` 结尾（`?` 后参数不影响判定，与仓内直链判定
/// 同口径）；其余一律 unsupported。
PushPlayLinkKind classifyPushPlayLink(String link) {
  final value = link.trim();
  if (value.isEmpty) return PushPlayLinkKind.unsupported;
  if (isMagnetLink(value)) return PushPlayLinkKind.magnet;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return PushPlayLinkKind.unsupported;
  }
  final path = uri.path.toLowerCase();
  if (path.endsWith('.m3u8')) return PushPlayLinkKind.m3u8;
  return PushPlayLinkKind.unsupported;
}

/// 是否 m3u8 视频链接。
bool isM3u8Link(String link) =>
    classifyPushPlayLink(link) == PushPlayLinkKind.m3u8;

/// 从一段文本（可多行）里取第一条可推送的链接（磁力或
/// m3u8）；没有返回 null。入库弹层粘贴多条时推第一条。
String? firstPushableLink(String text) {
  for (final line in text.split(RegExp(r'[\r\n,;]+'))) {
    final value = line.trim();
    if (value.isEmpty) continue;
    if (classifyPushPlayLink(value) != PushPlayLinkKind.unsupported) {
      return value;
    }
  }
  return null;
}

/// 推送一次的结局。
enum PushPlayKind {
  /// 有可播直链，调用方直接推播放器。
  ready,

  /// 115 已提交离线，等下好（调用方报状态，不静默）。
  submitted,

  /// 已在 115 离线中（调用方报状态）。
  downloading,

  /// 播不了，[PushPlayOutcome.message] 是中文原因。
  failed,

  /// 用户取消。
  cancelled,
}

/// 推送一次的结论。
class PushPlayOutcome {
  const PushPlayOutcome._(
    this.kind, {
    this.url = '',
    this.headers = const {},
    this.message = '',
    this.via115 = true,
  });

  factory PushPlayOutcome.ready({
    required String url,
    Map<String, String> headers = const {},
    required bool via115,
  }) => PushPlayOutcome._(
    PushPlayKind.ready,
    url: url,
    headers: headers,
    via115: via115,
  );

  factory PushPlayOutcome.submitted(String message) =>
      PushPlayOutcome._(PushPlayKind.submitted, message: message);

  factory PushPlayOutcome.downloading(String message) =>
      PushPlayOutcome._(PushPlayKind.downloading, message: message);

  factory PushPlayOutcome.failed(String message) =>
      PushPlayOutcome._(PushPlayKind.failed, message: message);

  factory PushPlayOutcome.cancelled() =>
      const PushPlayOutcome._(PushPlayKind.cancelled);

  final PushPlayKind kind;

  /// ready 时的可播直链。
  final String url;

  /// ready 时的播放请求头。
  final Map<String, String> headers;

  /// ready 时直链来源：true = 115 网盘，false = 通用解析
  /// 兜底 / m3u8 直链。
  final bool via115;

  /// 给用户看的中文说明（ready 时为空）。
  final String message;

  /// 行内状态实显文案：播放中 / 已提交离线… /
  /// 播不了：原因。ready 时调用方起播前先置「播放中」。
  String get statusText => switch (kind) {
    PushPlayKind.ready => '播放中',
    PushPlayKind.submitted => message,
    PushPlayKind.downloading => message,
    PushPlayKind.failed => '播不了：$message',
    PushPlayKind.cancelled => '已取消',
  };
}

/// m3u8 验播失败时的文案：探针没返回可播流（链接失效、被
/// 防盗链挡住、或服务器根本没给 #EXTM3U 清单）。
const String kPushPlayM3u8UnplayableMessage =
    '这个 m3u8 链接打不开：服务器没有返回可播的视频流'
    '（可能是链接失效或被防盗链挡住），请换一条链接再试';

/// m3u8 验播请求本身失败时的文案（网络不通 / 超时 / 地址无效）。
const String kPushPlayM3u8RequestFailedMessage =
    'm3u8 链接请求失败：网络不通或服务器无响应，请检查网络后重试';

/// 既不是磁力也不是 m3u8 时的文案。
const String kPushPlayUnsupportedMessage =
    '这条链接既不是磁力链接也不是 m3u8 视频链接，没法推送播放';

/// 磁力腿的跑法：生产走 [MagnetOfflinePlayFlow]（115 离线
/// 优先 + 通用解析兜底）；调用方把生产流或假件包进来。
typedef PushPlayMagnetPlay =
    Future<MagnetPlayOutcome> Function({
      required String code,
      required List<String> magnetUrls,
    });

/// 推送解析器（纯解析层，不碰界面、不直接推播放器）：
/// 分类 → 磁力走磁力腿、m3u8 先验播再直推、其他直接失败。
class PushPlayResolver {
  PushPlayResolver({required this.playMagnet, this.probeStream});

  final PushPlayMagnetPlay playMagnet;

  /// m3u8 验播探针（测试注入假件；为空走生产
  /// [probeStreamHead]）。
  final FeedProbeFetch? probeStream;

  Future<PushPlayOutcome> resolve({
    required String link,
    String code = '',
  }) async {
    final value = link.trim();
    switch (classifyPushPlayLink(value)) {
      case PushPlayLinkKind.magnet:
        final outcome = await playMagnet(
          code: code,
          magnetUrls: [value],
        );
        return switch (outcome.kind) {
          MagnetPlayOutcomeKind.playable => PushPlayOutcome.ready(
            url: outcome.url,
            headers: outcome.headers,
            via115: true,
          ),
          MagnetPlayOutcomeKind.submitted =>
            PushPlayOutcome.submitted(outcome.message),
          MagnetPlayOutcomeKind.downloading =>
            PushPlayOutcome.downloading(outcome.message),
          MagnetPlayOutcomeKind.needsLogin =>
            PushPlayOutcome.failed(outcome.message),
          MagnetPlayOutcomeKind.failed =>
            PushPlayOutcome.failed(outcome.message),
        };
      case PushPlayLinkKind.m3u8:
        return _resolveM3u8(value);
      case PushPlayLinkKind.unsupported:
        return PushPlayOutcome.failed(kPushPlayUnsupportedMessage);
    }
  }

  Future<PushPlayOutcome> _resolveM3u8(String url) async {
    final probe = probeStream ?? probeStreamHead;
    try {
      final uri = Uri.parse(url);
      final response = await probe(
        url,
        const {},
        const Duration(seconds: 8),
      );
      if (!feedProbePlayable(uri, response)) {
        return PushPlayOutcome.failed(kPushPlayM3u8UnplayableMessage);
      }
      return PushPlayOutcome.ready(url: url, via115: false);
    } catch (_) {
      return PushPlayOutcome.failed(kPushPlayM3u8RequestFailedMessage);
    }
  }
}

/// 就绪结论拼成 [pushPlayer] 要的 DramaDetail：单集「正片」，
/// 集 id 就是直链（direct），与详情页既有磁力起播同形。
/// [dramaId] 调用方按链接定（磁力 `magnet:<番号/哈希>`、
/// m3u8 `m3u8:<链接>`），两腿/两种链接各用各的 id，续播
/// 互不串。
DramaDetail pushPlayDetailFor({
  required PushPlayOutcome outcome,
  required String title,
  required String dramaId,
  required String source,
  List<String> tags = const [],
}) {
  return DramaDetail(
    Drama(
      id: dramaId,
      source: source,
      title: title,
      tags: tags,
    ),
    [
      Episode({
        'id': outcome.url,
        'title': '正片',
        'direct': true,
        'headers': outcome.headers,
      }, 1),
    ],
  );
}
