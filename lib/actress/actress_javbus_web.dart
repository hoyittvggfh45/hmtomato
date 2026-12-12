/// JavBus 网页资料路（2026-12-12 详情信息卡定根补）：
/// 详情补全的元数据此前只有 JavDB 接口（内置账号已封）/
/// 本地库/JavLibrary（盾挡）三路，全空时信息卡只剩番号
/// 一行。JavBus 详情页按番号直达、信息块齐全（发行日期/
/// 长度/导演/制作商/发行商/系列/类别/演员），补作网页
/// 兜底路，只填空位。解析纯函数，繁简标签都认；取不到
/// 回空不编造。真网版式待真机验。
library;

import 'actress_onewk_web.dart' show OnewkFetch;
import 'actress_stills_web_sources.dart' show javbusBaseUrl, javbusStillsOf;
import 'javdb_api.dart' show javdbHtmlUnescape;

class JavbusInfo {
  const JavbusInfo({
    this.cover = '',
    this.releaseDate = '',
    this.durationText = '',
    this.director = '',
    this.maker = '',
    this.publisher = '',
    this.series = '',
    this.genres = const <String>[],
    this.cast = const <String>[],
    this.stills = const <String>[],
  });

  final String cover;
  final String releaseDate;
  final String durationText;
  final String director;
  final String maker;
  final String publisher;
  final String series;
  final List<String> genres;
  final List<String> cast;
  final List<String> stills;

  bool get isEmpty =>
      cover.isEmpty &&
      releaseDate.isEmpty &&
      durationText.isEmpty &&
      director.isEmpty &&
      maker.isEmpty &&
      publisher.isEmpty &&
      series.isEmpty &&
      genres.isEmpty &&
      cast.isEmpty &&
      stills.isEmpty;
}

String _stripTags(String html) => javdbHtmlUnescape(
      html.replaceAll(RegExp(r'<[^>]+>'), ' '),
    ).replaceAll(RegExp(r'\s+'), ' ').trim();

/// 信息块单字段：`<span class="header">發行日期:</span> 值`
/// 形态，值取到下一个标签/段落结束；值里有链接时取链接文。
String _fieldOf(String html, List<String> labels) {
  for (final label in labels) {
    final pattern = RegExp(
      '${RegExp.escape(label)}\\s*[:：]\\s*(?:</span>)?\\s*([^<]+)',
      caseSensitive: false,
    );
    final match = pattern.firstMatch(html);
    if (match != null) {
      final value = _stripTags(match.group(1)!);
      if (value.isNotEmpty) return value;
    }
    // 值是链接形态：标签后第一个 <a>…</a> 的文案。
    final linkPattern = RegExp(
      '${RegExp.escape(label)}\\s*[:：]\\s*(?:</span>)?\\s*<a[^>]*>([^<]+)</a>',
      caseSensitive: false,
    );
    final linkMatch = linkPattern.firstMatch(html);
    if (linkMatch != null) {
      final value = _stripTags(linkMatch.group(1)!);
      if (value.isNotEmpty) return value;
    }
  }
  return '';
}

/// 链接组字段（类别/演员）：标签后到段落结束之间的全部
/// 链接文案，去重保序。
List<String> _linkGroupOf(String html, List<String> labels) {
  for (final label in labels) {
    final at = html.indexOf(label);
    if (at < 0) continue;
    var section = html.substring(at + label.length);
    final end = section.indexOf('</p>');
    if (end > 0) section = section.substring(0, end);
    final values = <String>[];
    final seen = <String>{};
    for (final m in RegExp(r'<a[^>]*>([^<]+)</a>').allMatches(section)) {
      final value = _stripTags(m.group(1)!);
      if (value.isNotEmpty && seen.add(value)) values.add(value);
    }
    if (values.isNotEmpty) return values;
  }
  return const [];
}

/// 演员：JavBus 版式演员链接在「演員」标签的下一段
/// （/star/ 链接），取标签后一段范围内的 star 链接文案。
List<String> _castOf(String html) {
  for (final label in const ['演員', '演员', '出演者']) {
    final at = html.indexOf(label);
    if (at < 0) continue;
    var section = html.substring(at + label.length);
    if (section.length > 3000) section = section.substring(0, 3000);
    final values = <String>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'<a[^>]+href="[^"]*/star/[^"]*"[^>]*>([^<]+)</a>',
    ).allMatches(section)) {
      final value = _stripTags(m.group(1)!);
      if (value.isNotEmpty && seen.add(value)) values.add(value);
    }
    if (values.isNotEmpty) return values;
  }
  return const [];
}

/// JavBus 详情页资料解析（纯函数）。
JavbusInfo javbusInfoOf(String html, {String cover = ''}) {
  var coverUrl = '';
  final big = RegExp(
    r'''<a[^>]+class="[^"]*bigImage[^"]*"[^>]+href\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  ).firstMatch(html);
  if (big != null) {
    final raw = javdbHtmlUnescape(big.group(1)!.trim());
    coverUrl = raw.startsWith('http')
        ? raw
        : '$javbusBaseUrl${raw.startsWith('/') ? '' : '/'}$raw';
  }
  final durationRaw = _fieldOf(html, const ['長度', '长度']);
  final minutes = RegExp(r'(\d+)').firstMatch(durationRaw)?.group(1);
  return JavbusInfo(
    cover: coverUrl,
    releaseDate: _fieldOf(html, const ['發行日期', '发行日期', '発売日']),
    durationText: minutes == null ? '' : '$minutes 分钟',
    director: _fieldOf(html, const ['導演', '导演']),
    maker: _fieldOf(html, const ['製作商', '制作商', 'メーカー']),
    publisher: _fieldOf(html, const ['發行商', '发行商', 'レーベル']),
    series: _fieldOf(html, const ['系列', 'シリーズ']),
    genres: _linkGroupOf(html, const ['類別', '类别', 'ジャンル']),
    cast: _castOf(html),
    stills: javbusStillsOf(html, cover: cover.isNotEmpty ? cover : coverUrl),
  );
}

Future<JavbusInfo> javbusInfoForCode(
  OnewkFetch fetch,
  String code, {
  String cover = '',
}) async {
  final html = await fetch(
    '$javbusBaseUrl/${Uri.encodeComponent(code.trim().toUpperCase())}',
  );
  if (html.isEmpty) return const JavbusInfo();
  return javbusInfoOf(html, cover: cover);
}
