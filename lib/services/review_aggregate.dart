import 'package:flutter/foundation.dart';

import '../actress/actress_javlibrary_web.dart'
    show javlibraryBases, javlibraryChallengePage;
import '../actress/actress_models.dart' show avCodeKeysOverlap;
import '../actress/actress_onewk_web.dart' show OnewkFetch, onewkDefaultFetch;
import '../actress/javdb_api.dart' show javdbHtmlUnescape;
import 'request_budget.dart';

/// 详情页短评聚合（2026-12-09 Momomo79 新学批3，只取
/// 行为逻辑自写、不搬成品）：JavLibrary 评论 + 站内评论
/// （站详情原字段里的评论/短评文本），去重合并后给详情页
/// 短评区。拿不到整区隐藏、绝不编造。
///
/// 口径：
/// - C-B2：JavDB 评论不在此聚合——同页 JavDB 详情页签已
///   有一份（API 路），聚合再拉网页版会让同一条评论出现
///   两次；`javdbWebReviewsOf` 纯解析器保留（单测覆盖），
///   联网取数函数已删。
/// - 两源并行取数，整轮走 [RequestBudget]（总 6s / 单次
///   4.5s）；单源失败/超时只让该源缺席。
/// - 每源先认亲：页面番号与目标番号等价键无交集 = 串片，
///   整源回空（与既有补全链同一口径）。
/// - 去重按正文归一键（去空白/标点、全半角折叠）：跨源同
///   一条短评只留一份，评分/点赞取各源最大值补齐。
/// - C-B3：非空结果会话缓存；空结果短时缓存 5 分钟（同番
///   号重进不重发请求，到期再试）；同番号在途请求去重，
///   并发进页只发一份。
/// - 沙箱出口不通，两站网页版式未真网核对：解析取保守口
///   径（认区块标记才收行），样本单测交付，真网待验。

/// 短评来源。
enum ShortReviewSource {
  javdbWeb('JavDB'),
  javlibrary('JavLibrary'),
  site('站内');

  const ShortReviewSource(this.label);

  /// 界面来源角标文案。
  final String label;
}

/// 一条短评：只带来源真给的字段，缺失留空/0，不编造。
class ShortReview {
  const ShortReview({
    required this.source,
    required this.content,
    this.author = '',
    this.score = 0,
    this.likes = 0,
    this.dateLabel = '',
  });

  final ShortReviewSource source;
  final String content;
  final String author;

  /// 评分（0–5，0 = 来源没给）。
  final double score;
  final int likes;
  final String dateLabel;

  ShortReview mergedWith(ShortReview other) => ShortReview(
    source: source,
    content: content,
    author: author.isNotEmpty ? author : other.author,
    score: score > 0 ? score : other.score,
    likes: likes > other.likes ? likes : other.likes,
    dateLabel: dateLabel.isNotEmpty ? dateLabel : other.dateLabel,
  );
}

/// 正文归一去重键：全角转半角、去空白与标点、转小写。
/// 同一条短评在不同站的排版差异（空格/标点/全半角）折叠
/// 后同键；正文不同则不同键。
String shortReviewDedupKey(String content) {
  final buffer = StringBuffer();
  for (final rune in content.runes) {
    var code = rune;
    if (code >= 0xFF01 && code <= 0xFF5E) code -= 0xFEE0;
    if (code == 0x3000) continue;
    final char = String.fromCharCode(code).toLowerCase();
    if (RegExp(r'[\s\p{P}\p{S}]', unicode: true).hasMatch(char)) continue;
    buffer.write(char);
  }
  return buffer.toString();
}

/// 三源短评去重合并（纯函数）：按入参顺序保序（调用方把
/// 优先源排前面），同键只留第一份并吸收后续同条的评分/
/// 点赞/作者/日期空位；空正文行剔除；上限 [cap] 条。
List<ShortReview> mergeShortReviews(
  Iterable<ShortReview> reviews, {
  int cap = 30,
}) {
  final byKey = <String, ShortReview>{};
  final order = <String>[];
  for (final review in reviews) {
    final content = review.content.trim();
    if (content.isEmpty) continue;
    final key = shortReviewDedupKey(content);
    if (key.isEmpty) continue;
    final kept = byKey[key];
    if (kept == null) {
      byKey[key] = ShortReview(
        source: review.source,
        content: content,
        author: review.author.trim(),
        score: review.score,
        likes: review.likes,
        dateLabel: review.dateLabel.trim(),
      );
      order.add(key);
    } else {
      byKey[key] = kept.mergedWith(review);
    }
  }
  return [for (final key in order.take(cap)) byKey[key]!];
}

String _textOf(String html) =>
    javdbHtmlUnescape(html.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

/// 星级文本 → 分数：数实心星（★ / fa-star 非空心），
/// 或「x.x 分」形态；都认不到回 0。
double _scoreOf(String block) {
  final stars = '★'.allMatches(block).length;
  if (stars > 0 && stars <= 5) return stars.toDouble();
  final faStars = RegExp(r'fa-star(?!-o)').allMatches(block).length;
  if (faStars > 0 && faStars <= 5) return faStars.toDouble();
  final numeric = RegExp(r'(\d(?:\.\d)?)\s*(?:分|/ ?5)').firstMatch(block);
  final value = double.tryParse(numeric?.group(1) ?? '');
  return value != null && value > 0 && value <= 5 ? value : 0;
}

/// JavDB 网页详情页短评解析（纯函数）。认亲：页面须带与
/// 目标等价的番号（信息区 strong / 标题），对不上回空。
/// 短评行认 `review-item` / `comment-item` 区块标记；行内
/// 作者取首个 strong/a 文本，正文取 p 或 content 区文本，
/// 日期取 time/datetime 或日期形态文本。
List<ShortReview> javdbWebReviewsOf(String html, {required String code}) {
  if (html.length < 200) return const [];
  if (!_pageMentionsCode(html, code)) return const [];
  final reviews = <ShortReview>[];
  final rowPattern = RegExp(
    r'class="[^"]*(?:review-item|comment-item)[^"]*"[^>]*>([\s\S]*?)(?=class="[^"]*(?:review-item|comment-item)|</section>|id="reviews-end"|$)',
  );
  for (final row in rowPattern.allMatches(html)) {
    final block = row.group(1)!;
    final bodyMatch =
        RegExp(
          r'class="[^"]*(?:review-content|comment-content|content)[^"]*"[^>]*>([\s\S]*?)</(?:div|p)>',
        ).firstMatch(block) ??
        RegExp(r'<p[^>]*>([\s\S]*?)</p>').firstMatch(block);
    final content = _textOf(bodyMatch?.group(1) ?? '');
    if (content.isEmpty) continue;
    final authorMatch =
        RegExp(
          r'class="[^"]*(?:username|author|nickname)[^"]*"[^>]*>([\s\S]*?)</(?:a|span|strong|div)>',
        ).firstMatch(block) ??
        RegExp(r'<strong[^>]*>([\s\S]*?)</strong>').firstMatch(block);
    final dateMatch =
        RegExp(r'datetime="([^"]+)"').firstMatch(block) ??
        RegExp(r'(\d{4}[-/]\d{1,2}[-/]\d{1,2})').firstMatch(block);
    final likesMatch = RegExp(r'(?:fa-thumbs-up|点赞|讚)[^0-9]{0,24}(\d+)')
        .firstMatch(block);
    reviews.add(
      ShortReview(
        source: ShortReviewSource.javdbWeb,
        content: content,
        author: _textOf(authorMatch?.group(1) ?? ''),
        score: _scoreOf(block),
        likes: int.tryParse(likesMatch?.group(1) ?? '') ?? 0,
        dateLabel: (dateMatch?.group(1) ?? '').trim(),
      ),
    );
    if (reviews.length >= 30) break;
  }
  return reviews;
}

/// JavLibrary 详情页评论解析（纯函数）。认亲照既有补全路：
/// video_id 区块番号等价才认；评论区认 `video_comments`
/// 区块内的 comment 行，区块不存在回空（本站多数片无评论
/// 区，空是常态不编造）。
List<ShortReview> javlibraryReviewsOf(String html, {required String code}) {
  if (javlibraryChallengePage(html)) return const [];
  final idBlock = RegExp(
    r'id="video_id"[^>]*>([\s\S]*?)(?=id="video_|</div>\s*</div>)',
  ).firstMatch(html);
  final idText = RegExp(
    r'class="text"[^>]*>([\s\S]*?)</(?:td|div|span)>',
  ).firstMatch(idBlock?.group(1) ?? '');
  final pageCode = _textOf(idText?.group(1) ?? idBlock?.group(1) ?? '');
  if (pageCode.isEmpty || !avCodeKeysOverlap(pageCode, code)) {
    return const [];
  }
  final sectionAt = html.indexOf('video_comments');
  if (sectionAt < 0) return const [];
  final section = html.substring(sectionAt);
  final reviews = <ShortReview>[];
  for (final row in RegExp(
    r'class="comment(?:\s[^"]*)?"[^>]*>([\s\S]*?)(?=class="comment(?:\s|")|</table>|id="video_|$)',
  ).allMatches(section)) {
    final block = row.group(1)!;
    final bodyMatch =
        RegExp(
          r'class="[^"]*(?:comment-text|text|content)[^"]*"[^>]*>([\s\S]*?)</(?:td|div|p|span)>',
        ).firstMatch(block) ??
        RegExp(r'<p[^>]*>([\s\S]*?)</p>').firstMatch(block);
    final content = _textOf(bodyMatch?.group(1) ?? '');
    if (content.isEmpty) continue;
    final authorMatch = RegExp(
      r'class="[^"]*(?:user|author|name)[^"]*"[^>]*>([\s\S]*?)</(?:a|span|td|div)>',
    ).firstMatch(block);
    final dateMatch = RegExp(r'(\d{4}[-/]\d{1,2}[-/]\d{1,2})')
        .firstMatch(block);
    reviews.add(
      ShortReview(
        source: ShortReviewSource.javlibrary,
        content: content,
        author: _textOf(authorMatch?.group(1) ?? ''),
        score: _scoreOf(block),
        dateLabel: dateMatch?.group(1) ?? '',
      ),
    );
    if (reviews.length >= 30) break;
  }
  return reviews;
}

/// 站内评论：站详情原字段（extra）里键名含评论/短评/review/
/// comment 的文本，按行拆条；「作者：正文」形态拆作者，
/// 纯正文行作者留空。字段没有就是空，不编造。
List<ShortReview> siteReviewsOf(Map<String, String> extra) {
  final reviews = <ShortReview>[];
  for (final entry in extra.entries) {
    final key = entry.key.toLowerCase();
    if (!key.contains('评论') &&
        !key.contains('短评') &&
        !key.contains('review') &&
        !key.contains('comment')) {
      continue;
    }
    for (final line in entry.value.split(RegExp(r'[\r\n]+'))) {
      final text = line.trim();
      if (text.length < 2) continue;
      final split = RegExp(r'^([^：:]{1,24})[：:]\s*(.+)$').firstMatch(text);
      reviews.add(
        ShortReview(
          source: ShortReviewSource.site,
          author: split?.group(1)?.trim() ?? '',
          content: (split?.group(2) ?? text).trim(),
        ),
      );
      if (reviews.length >= 30) return reviews;
    }
  }
  return reviews;
}

/// 页面是否提到与目标等价的番号（信息区/标题/strong 任一
/// 处出现番号形态且等价键有交集）。防串片：搜错片、跳错
/// 页时整源回空。
bool _pageMentionsCode(String html, String code) {
  for (final match in RegExp(r'[A-Za-z]{2,10}[-_ ]?\d{2,8}').allMatches(html)) {
    if (avCodeKeysOverlap(match.group(0)!, code)) return true;
  }
  return false;
}

/// JavLibrary 评论全程：逐镜像搜索，详情页解析评论区。
/// 与既有补全路同搜索形态，撞挑战回空。
Future<List<ShortReview>> javlibraryReviewsForCode(
  OnewkFetch fetch,
  String code, {
  List<String> bases = javlibraryBases,
}) async {
  for (final base in bases) {
    try {
      final searchUrl =
          '$base/cn/vl_searchbyid.php?keyword=${Uri.encodeQueryComponent(code)}';
      final html = await fetch(searchUrl);
      if (javlibraryChallengePage(html)) continue;
      final direct = javlibraryReviewsOf(html, code: code);
      if (direct.isNotEmpty) return direct;
      // 列表页认亲后拉详情（卡片 id 段带番号）。
      String? path;
      for (final card in RegExp(
        r'class="video"[^>]*>([\s\S]*?)(?=class="video"|</div>\s*</div>)',
      ).allMatches(html)) {
        final body = card.group(1)!;
        final idText = RegExp(r'class="id"[^>]*>([^<]+)<')
            .firstMatch(body)
            ?.group(1)
            ?.trim();
        if (idText == null || !avCodeKeysOverlap(idText, code)) continue;
        final href = RegExp(r'href="([^"]*\?v=[^"]+)"').firstMatch(body);
        if (href != null) path = javdbHtmlUnescape(href.group(1)!);
        break;
      }
      if (path == null) continue;
      final detailUrl = path.startsWith('http')
          ? path
          : '$base/cn/${path.replaceFirst(RegExp(r'^/'), '')}';
      final detailHtml = await fetch(detailUrl);
      if (javlibraryChallengePage(detailHtml)) continue;
      final reviews = javlibraryReviewsOf(detailHtml, code: code);
      if (reviews.isNotEmpty) return reviews;
    } catch (_) {
      // 本镜像落空试下一镜像。
    }
  }
  return const [];
}

/// 短评聚合服务：双源并行 + 预算 + 去重 + 会话缓存。
/// 取数函数可注入（单测样本/假时钟），生产走桌面 UA 直连。
class ShortReviewAggregator {
  ShortReviewAggregator({
    OnewkFetch? javlibraryFetch,
    RequestBudget Function()? budgetFactory,
    DateTime Function()? clock,
  }) : _javlibraryFetch = javlibraryFetch ?? onewkDefaultFetch,
       _budgetFactory = budgetFactory ?? RequestBudget.new,
       _clock = clock ?? DateTime.now;

  final OnewkFetch _javlibraryFetch;
  final RequestBudget Function() _budgetFactory;
  final DateTime Function() _clock;

  /// 会话内缓存（番号归一键 → 非空结果）。
  final Map<String, List<ShortReview>> _cache = {};

  /// 空结果短时缓存（番号归一键 → 空结果记时，C-B3）：
  /// 5 分钟内重进不重发请求，到期再试。
  static const Duration emptyCacheTtl = Duration(minutes: 5);
  final Map<String, DateTime> _emptyAt = {};

  /// 在途请求去重（番号归一键 → 进行中的聚合，C-B3）。
  final Map<String, Future<List<ShortReview>>> _inFlight = {};

  bool cacheHas(String code) => _cache.containsKey(_cacheKey(code));

  /// 空结果是否还在短时缓存内（单测用）。
  @visibleForTesting
  bool emptyCached(String code) {
    final at = _emptyAt[_cacheKey(code)];
    if (at == null) return false;
    return _clock().difference(at) < emptyCacheTtl;
  }

  String _cacheKey(String code) =>
      code.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// 按番号聚合短评。[siteExtra] 是站详情原字段（站内评论
  /// 来源），无站内数据传空表。结果为空 = 两源都没拿到，
  /// 调用方整区隐藏；空结果只短时缓存 5 分钟。
  Future<List<ShortReview>> reviewsForCode(
    String code, {
    Map<String, String> siteExtra = const {},
  }) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return const [];
    final key = _cacheKey(trimmed);
    final cached = _cache[key];
    if (cached != null) return cached;
    final emptyAt = _emptyAt[key];
    if (emptyAt != null) {
      if (_clock().difference(emptyAt) < emptyCacheTtl) return const [];
      _emptyAt.remove(key);
    }
    final inFlight = _inFlight[key];
    if (inFlight != null) return inFlight;
    final future = _fetchReviews(trimmed, key, siteExtra);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (_inFlight[key] == future) _inFlight.remove(key);
    }
  }

  Future<List<ShortReview>> _fetchReviews(
    String trimmed,
    String key,
    Map<String, String> siteExtra,
  ) async {
    final budget = _budgetFactory();
    final site = siteReviewsOf(siteExtra);
    final results = await Future.wait([
      budget.run(
        () => javlibraryReviewsForCode(_javlibraryFetch, trimmed),
        fallback: const <ShortReview>[],
      ),
    ]);
    final merged = mergeShortReviews([...results[0], ...site]);
    if (merged.isNotEmpty) {
      _cache[key] = merged;
      _emptyAt.remove(key);
    } else {
      _emptyAt[key] = _clock();
    }
    return merged;
  }
}

/// 全局共享一份（会话缓存跨详情页复用）。
final shortReviewAggregator = ShortReviewAggregator();
