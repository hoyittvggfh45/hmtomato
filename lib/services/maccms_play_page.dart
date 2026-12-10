import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// 苹果CMS（MacCMS）播放页解析（学油猴脚本逻辑，代码自写、不注入）：
/// 只认 `/index.php/vod/play/id/*/sid/*/nid/*.html` 播放页，其它页面
/// 一律不动、不误伤。页面里抠 `player_aaaa` 配置（括号配平扫描，
/// 字符串里的 {} 不带偏），三种加密约定都吃：
/// encrypt=0 明文、1 base64+unescape、2 base64(+JSON)，自动判断
/// base64 解出的是转义串还是 UTF-8 明文。
/// VIP 页被门挡住拿不到配置时，从封面图 URL 反推同一 CDN 目录，
/// 按常见命名逐个探测，拿到 #EXTM3U 或 video/mp4 即播。

final RegExp _playUrlRe = RegExp(
  r'/index\.php/vod/play/id/[^/?#]+/sid/[^/?#]+/nid/[^/?#]+\.html(?:[?#].*)?$',
  caseSensitive: false,
);

/// 是不是苹果CMS 风格播放页地址。
bool isMacCmsPlayUrl(String url) {
  if (!url.startsWith('http')) return false;
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  return _playUrlRe.hasMatch(uri.path);
}

/// 从页面 HTML 抠 `player_aaaa` 配置对象原文（括号配平扫描，
/// 跳过单/双/反引号字符串与转义，字符串里的 {} 不计数）。
/// 抠不到回空串。
String extractPlayerAaaa(String html) {
  final at = html.indexOf('player_aaaa');
  if (at < 0) return '';
  final start = html.indexOf('{', at);
  if (start < 0) return '';
  var depth = 0;
  String? quote;
  var escaped = false;
  for (var i = start; i < html.length; i++) {
    final ch = html[i];
    if (quote != null) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == quote) {
        quote = null;
      }
      continue;
    }
    if (ch == '"' || ch == "'" || ch == '`') {
      quote = ch;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return html.substring(start, i + 1);
    }
  }
  return '';
}

/// JS unescape：`%uXXXX` 与 `%XX`（按字节拼 UTF-8）都解，
/// 其余原样。解坏的片段原样保留不抛。
String jsUnescape(String input) {
  final bytes = <int>[];
  final out = StringBuffer();
  void flushBytes() {
    if (bytes.isEmpty) return;
    out.write(utf8.decode(bytes, allowMalformed: true));
    bytes.clear();
  }

  var i = 0;
  while (i < input.length) {
    if (input[i] == '%' && i + 1 < input.length) {
      if ((input[i + 1] == 'u' || input[i + 1] == 'U') &&
          i + 5 < input.length + 1 &&
          i + 6 <= input.length) {
        final hex = input.substring(i + 2, i + 6);
        final code = int.tryParse(hex, radix: 16);
        if (code != null) {
          flushBytes();
          out.writeCharCode(code);
          i += 6;
          continue;
        }
      }
      if (i + 2 < input.length + 1 && i + 3 <= input.length) {
        final hex = input.substring(i + 1, i + 3);
        final byte = int.tryParse(hex, radix: 16);
        if (byte != null) {
          bytes.add(byte);
          i += 3;
          continue;
        }
      }
    }
    flushBytes();
    out.write(input[i]);
    i++;
  }
  flushBytes();
  return out.toString();
}

bool _looksEscaped(String text) =>
    RegExp(r'%u[0-9a-fA-F]{4}|%[0-9a-fA-F]{2}').hasMatch(text);

String _b64DecodeText(String input) {
  var s = input.trim().replaceAll('-', '+').replaceAll('_', '/');
  final pad = s.length % 4;
  if (pad != 0) s = s.padRight(s.length + (4 - pad), '=');
  return utf8.decode(base64Decode(s), allowMalformed: true);
}

/// 解 player_aaaa 的 url 字段：按 encrypt 约定解，解出 JSON 时
/// 再取其中 url。自动判断 base64 里是转义串还是 UTF-8 明文，
/// encrypt 标错也不至于全灭。解不出回空串。
String decodeMacCmsUrl(String rawUrl, Object? encrypt) {
  var url = rawUrl.trim();
  if (url.isEmpty) return '';
  final mode = int.tryParse('${encrypt ?? 0}') ?? 0;
  try {
    if (mode == 1 || mode == 2) {
      url = _b64DecodeText(url).trim();
      if (_looksEscaped(url)) url = jsUnescape(url).trim();
    } else if (_looksEscaped(url) && !url.startsWith('http')) {
      url = jsUnescape(url).trim();
    }
  } catch (_) {
    return '';
  }
  if (url.startsWith('{')) {
    try {
      final decoded = jsonDecode(url);
      if (decoded is Map) {
        final inner = '${decoded['url'] ?? ''}'.trim();
        if (inner.isNotEmpty) return decodeMacCmsUrl(inner, decoded['encrypt']);
      }
    } catch (_) {
      return '';
    }
  }
  return url.startsWith('http') ? url : '';
}

/// 解析 player_aaaa 配置原文 → 播放直链。配置不是 JSON/无 url 回空串。
String parsePlayerAaaaUrl(String configText) {
  if (configText.isEmpty) return '';
  try {
    final decoded = jsonDecode(configText);
    if (decoded is! Map) return '';
    return decodeMacCmsUrl('${decoded['url'] ?? ''}', decoded['encrypt']);
  } catch (_) {
    return '';
  }
}

/// 从播放页 HTML 抠封面图地址（og:image 优先，其次 poster/首图）。
String extractCoverUrl(String html, String pageUrl) {
  String? pick(RegExp re) {
    final m = re.firstMatch(html);
    final v = m?.group(1)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  final raw =
      pick(
        RegExp(
          r'''<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']''',
          caseSensitive: false,
        ),
      ) ??
      pick(
        RegExp(
          r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']''',
          caseSensitive: false,
        ),
      ) ??
      pick(RegExp(r'''poster=["']([^"']+)["']''', caseSensitive: false)) ??
      pick(RegExp(r'''<img[^>]+src=["']([^"']+)["']''', caseSensitive: false));
  if (raw == null) return '';
  final uri = Uri.tryParse(pageUrl);
  if (uri == null) return raw;
  return uri.resolve(raw.replaceAll('&amp;', '&')).toString();
}

/// VIP 页回退探测的常见命名（顺序即探测顺序）。
const List<String> kMacCmsProbeNames = [
  'index.m3u8',
  'hls/index.m3u8',
  '1000kb/hls/index.m3u8',
  '0.m3u8',
  'index.mp4',
];

/// 封面 URL 反推候选播放地址：封面所在目录 + 上一级目录，
/// 各拼常见命名，去重保序。封面不是 http 回空表。
List<String> macCmsProbeCandidates(String coverUrl) {
  final uri = Uri.tryParse(coverUrl);
  if (uri == null || !coverUrl.startsWith('http')) return const [];
  final segments = uri.pathSegments;
  if (segments.isEmpty) return const [];
  final dirs = <String>[];
  final dirSegs = segments.sublist(0, segments.length - 1);
  dirs.add(dirSegs.isEmpty ? '/' : '/${dirSegs.join('/')}/');
  if (dirSegs.isNotEmpty) {
    final parent = dirSegs.sublist(0, dirSegs.length - 1);
    dirs.add(parent.isEmpty ? '/' : '/${parent.join('/')}/');
  }
  final seen = <String>{};
  final out = <String>[];
  for (final dir in dirs) {
    for (final name in kMacCmsProbeNames) {
      final candidate = uri
          .replace(path: '$dir$name', query: null, fragment: null)
          .toString();
      if (seen.add(candidate)) out.add(candidate);
    }
  }
  return out;
}

/// 探测响应判定：正文含 #EXTM3U 或 content-type 是 video/mp4
/// （含 mpegurl）即认。状态码非 2xx/3xx 不认。
bool isPlayableProbeResponse({
  required int statusCode,
  required String contentType,
  required String bodyStart,
}) {
  if (statusCode < 200 || statusCode >= 400) return false;
  if (bodyStart.contains('#EXTM3U')) return true;
  final type = contentType.toLowerCase();
  return type.contains('video/mp4') ||
      type.contains('mpegurl') ||
      type.contains('application/vnd.apple.mpegurl');
}

class MacCmsProbeResponse {
  const MacCmsProbeResponse({
    required this.statusCode,
    this.contentType = '',
    this.bodyStart = '',
  });

  final int statusCode;
  final String contentType;
  final String bodyStart;
}

typedef MacCmsPageFetcher = Future<String> Function(String url);
typedef MacCmsProber = Future<MacCmsProbeResponse> Function(String url);

const _ua =
    'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36';

Future<String> _defaultPageFetcher(String url) async {
  final response = await http.get(
    Uri.parse(url),
    headers: const {'User-Agent': _ua},
  );
  if (response.statusCode < 200 || response.statusCode >= 400) {
    throw StateError('播放页回 ${response.statusCode}');
  }
  return utf8.decode(response.bodyBytes, allowMalformed: true);
}

/// 封面反推探测共用的 client：每次探测新建 `http.Client()` 且不
/// 关闭会泄漏连接，多候选逐个探测时尤其明显；进程内单例复用
/// 连接池，生命周期跟随进程。
http.Client? _sharedProbeClient;
http.Client get _probeClient => _sharedProbeClient ??= http.Client();

@visibleForTesting
http.Client get probeClientForTest => _probeClient;

Future<MacCmsProbeResponse> _defaultProber(String url) async {
  final request = http.Request('GET', Uri.parse(url))
    ..headers['User-Agent'] = _ua
    ..headers['Range'] = 'bytes=0-1023';
  final streamed = await _probeClient.send(request);
  final bytes = <int>[];
  await for (final chunk in streamed.stream) {
    bytes.addAll(chunk);
    if (bytes.length >= 1024) break;
  }
  return MacCmsProbeResponse(
    statusCode: streamed.statusCode,
    contentType: streamed.headers['content-type'] ?? '',
    bodyStart: utf8.decode(bytes, allowMalformed: true),
  );
}

/// 解析苹果CMS 播放页 → 直链。非播放页直接回空串（不动其它页面）；
/// 配置抠不到/解不出时走封面反推探测（[coverUrl] 给了优先用，
/// 否则从页面抠）。全失败回空串，调用方回原路。
Future<String> resolveMacCmsPlayPage(
  String pageUrl, {
  String coverUrl = '',
  MacCmsPageFetcher? pageFetcher,
  MacCmsProber? prober,
  Duration timeout = const Duration(seconds: 8),
}) async {
  if (!isMacCmsPlayUrl(pageUrl)) return '';
  var html = '';
  try {
    html = await (pageFetcher ?? _defaultPageFetcher)(pageUrl).timeout(timeout);
  } catch (_) {
    html = '';
  }
  if (html.isNotEmpty) {
    final url = parsePlayerAaaaUrl(extractPlayerAaaa(html));
    if (url.isNotEmpty) return url;
  }
  final cover = coverUrl.startsWith('http')
      ? coverUrl
      : extractCoverUrl(html, pageUrl);
  if (cover.isEmpty) return '';
  final probe = prober ?? _defaultProber;
  for (final candidate in macCmsProbeCandidates(cover)) {
    try {
      final response = await probe(candidate).timeout(timeout);
      if (isPlayableProbeResponse(
        statusCode: response.statusCode,
        contentType: response.contentType,
        bodyStart: response.bodyStart,
      )) {
        return candidate;
      }
    } catch (_) {
      // 逐个探测，坏一个切下一个。
    }
  }
  return '';
}
