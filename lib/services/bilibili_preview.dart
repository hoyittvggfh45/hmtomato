import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// B站搜索给详情页的资源预览：一部作品在 B站最相关的一条视频。
///
/// 只取公开搜索接口（`api.bilibili.com/x/web-interface/search/all/v2`），
/// 不带任何账号 Cookie、不走需要登录的接口；查不到、超时、接口报错都
/// 回 null，调用方按「没补到」处理，不挡详情页。成人与番号内容调用方
/// 在查之前先排除，不进这个服务。
class BilibiliPreview {
  const BilibiliPreview({
    required this.bvid,
    required this.title,
    required this.cover,
    required this.durationSeconds,
    required this.author,
    required this.playCount,
    required this.description,
  });

  /// BV 号，如 `BV1xx411c7mD`。
  final String bvid;

  /// 视频标题（已去 `<em>` 高亮标签）。
  final String title;

  /// 封面地址（`http:` 已统一成 `https:`）。
  final String cover;

  /// 时长（秒）；搜索接口只给 `mm:ss` 文本时由它换算。
  final int durationSeconds;

  final String author;

  /// 播放量；接口没给时为 0。
  final int playCount;

  final String description;

  /// B站视频页（预告入口打开它）。
  String get videoUrl => 'https://www.bilibili.com/video/$bvid';

  /// `mm:ss` / `h:mm:ss` 文本换算秒数；格式不对回 0。
  static int durationFromText(String raw) {
    final parts = raw.trim().split(':');
    if (parts.isEmpty || parts.length > 3) return 0;
    var total = 0;
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null || value < 0) return 0;
      total = total * 60 + value;
    }
    return total;
  }
}

/// B站综合搜索地址：只搜视频（`search_type=video`），`__refresh__`
/// 与 `order` 沿用网页端默认值，不拼任何登录态参数。
Uri bilibiliSearchUri(String keyword) => Uri.https(
  'api.bilibili.com',
  '/x/web-interface/search/all/v2',
  {'keyword': keyword.trim(), 'search_type': 'video'},
);

/// 搜索回包解析：`data.result` 是按 `result_type` 分组的列表，取
/// `result_type == 'video'` 的第一组、组内第一条。任一环缺字段都
/// 回 null（不拿半条数据凑数）；`title` 里的 `<em>` 高亮标签去掉。
BilibiliPreview? parseBilibiliSearchResult(Map<String, dynamic> json) {
  if (json['code'] != 0) return null;
  final data = json['data'];
  if (data is! Map<String, dynamic>) return null;
  final groups = data['result'];
  if (groups is! List) return null;
  Map<String, dynamic>? videoGroup;
  for (final group in groups) {
    if (group is Map<String, dynamic> && group['result_type'] == 'video') {
      videoGroup = group;
      break;
    }
  }
  final items = videoGroup?['data'];
  if (items is! List || items.isEmpty) return null;
  final first = items.first;
  if (first is! Map<String, dynamic>) return null;
  final bvid = _string(first['bvid']);
  if (bvid.isEmpty) return null;
  final title = _stripEmTags(_string(first['title']));
  final pic = _string(first['pic']);
  final cover = pic.startsWith('http://')
      ? pic.replaceFirst('http://', 'https://')
      : pic;
  final durationRaw = first['duration'];
  final duration = durationRaw is int
      ? durationRaw
      : BilibiliPreview.durationFromText(
          durationRaw is String ? durationRaw : '',
        );
  return BilibiliPreview(
    bvid: bvid,
    title: title,
    cover: cover,
    durationSeconds: duration,
    author: _string(first['author']),
    playCount: _number(first['play']),
    description: _string(first['description']),
  );
}

String _string(Object? value) => value is String ? value : '';

int _number(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value is String ? value : '') ?? 0;
}

String _stripEmTags(String value) =>
    value.replaceAll(RegExp(r'</?em[^>]*>'), '');

/// B站预览搜索客户端：可注入 [http.Client] 做单测；默认 15 秒超时。
class BilibiliPreviewService {
  BilibiliPreviewService({http.Client? client})
    : _client = client ?? http.Client();

  static final BilibiliPreviewService instance = BilibiliPreviewService();

  static const Duration requestTimeout = Duration(seconds: 15);

  final http.Client _client;

  Future<BilibiliPreview?> search(String title) async {
    final keyword = title.trim();
    if (keyword.isEmpty) return null;
    try {
      final response = await _client
          .get(bilibiliSearchUri(keyword))
          .timeout(requestTimeout);
      if (response.statusCode != 200) return null;
      // 不走 response.body：没带 charset 的回包会被按 latin1 解，
      // 中文标题直接变乱码、jsonDecode 失败；bodyBytes 按 utf8 解。
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) return null;
      return parseBilibiliSearchResult(decoded);
    } catch (_) {
      // 超时、断网、脏数据都只是“没补到”，不挡详情页。
      return null;
    }
  }
}
