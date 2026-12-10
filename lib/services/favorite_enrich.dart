import '../actress/actress_adapter_http.dart' show ContentHttp;
import '../actress/actress_javdb_api.dart'
    show JavdbApiClient, actressJavdbSupplement;
import '../actress/actress_models.dart' show avCodeKeysOverlap;
import '../actress/actress_onewk_web.dart' show OnewkFetch;
import '../actress/javdb_api.dart' show javdbHtmlUnescape;
import 'request_budget.dart';

/// 收藏条目缺字段补全（2026-12-09 Momomo79 新学批3，只取
/// 行为逻辑自写）：公开资料四源顺序 JavBus → DTI 官方
/// （10musume / 1pondo / pacopacomama / caribbeancom 系）
/// → JavDB（复用既有补全链 actressJavdbSupplement，不重写）
/// → JAV Database。逐源只填空位、字段补齐即停，省请求。
///
/// 口径：
/// - 識別碼校验防串片：每源详情页的識別碼/番号字段须与目
///   标等价键有交集才认，对不上整源丢弃（DTI 日期码按字
///   母数字归一比对，下划线/连字符互认）。
/// - JavBus 跳过不收录的业余系列（FC2 / SIRO / LUXU / GANA
///   / MIUM 等素人厂牌与 DTI 日期码），不白发请求。
/// - 营销标签清洗：高清/中文字幕/独家/首发等渠道营销词不
///   进标签，只留题材类标签。
/// - 请求预算照 [RequestBudget]：JavBus 单次 8s（带年龄
///   Cookie 直连），其余单次 4.5s；失败留空不抛错。
/// - 沙箱出口不通，四站版式未真网核对：解析器 + 单测样本
///   交付，真网命中率待真机验。拿不到不编造。

/// 收藏补全结果：只带各源真返回的值，补不到留空。
class FavoriteFill {
  const FavoriteFill({
    this.code = '',
    this.title = '',
    this.cover = '',
    this.cast = const [],
    this.tags = const [],
    this.maker = '',
    this.series = '',
    this.releaseDate = '',
    this.durationText = '',
    this.score = '',
    this.synopsis = '',
    this.sourceTrail = const [],
  });

  final String code;
  final String title;
  final String cover;
  final List<String> cast;
  final List<String> tags;
  final String maker;
  final String series;
  final String releaseDate;
  final String durationText;
  final String score;
  final String synopsis;

  /// 实际贡献了字段的来源顺序（如 ['JavBus', 'JavDB']），
  /// 诊断/报告用，不进界面。
  final List<String> sourceTrail;

  bool get isEmpty =>
      title.isEmpty &&
      cover.isEmpty &&
      cast.isEmpty &&
      tags.isEmpty &&
      maker.isEmpty &&
      series.isEmpty &&
      releaseDate.isEmpty &&
      durationText.isEmpty &&
      score.isEmpty &&
      synopsis.isEmpty;

  /// 收藏卡面需要的字段是否已齐（标题/封面/演员）：齐了
  /// 就不再往下一源发请求。
  bool get cardComplete =>
      title.isNotEmpty && cover.isNotEmpty && cast.isNotEmpty;

  /// 只填空位合并：已有值不被后源覆盖。
  FavoriteFill fillEmptyFrom(FavoriteFill other, String sourceName) {
    final contributed =
        (title.isEmpty && other.title.isNotEmpty) ||
        (cover.isEmpty && other.cover.isNotEmpty) ||
        (cast.isEmpty && other.cast.isNotEmpty) ||
        (tags.isEmpty && other.tags.isNotEmpty) ||
        (maker.isEmpty && other.maker.isNotEmpty) ||
        (series.isEmpty && other.series.isNotEmpty) ||
        (releaseDate.isEmpty && other.releaseDate.isNotEmpty) ||
        (durationText.isEmpty && other.durationText.isNotEmpty) ||
        (score.isEmpty && other.score.isNotEmpty) ||
        (synopsis.isEmpty && other.synopsis.isNotEmpty);
    return FavoriteFill(
      code: code.isNotEmpty ? code : other.code,
      title: title.isNotEmpty ? title : other.title,
      cover: cover.isNotEmpty ? cover : other.cover,
      cast: cast.isNotEmpty ? cast : other.cast,
      tags: tags.isNotEmpty ? tags : cleanMarketingTags(other.tags),
      maker: maker.isNotEmpty ? maker : other.maker,
      series: series.isNotEmpty ? series : other.series,
      releaseDate: releaseDate.isNotEmpty ? releaseDate : other.releaseDate,
      durationText: durationText.isNotEmpty ? durationText : other.durationText,
      score: score.isNotEmpty ? score : other.score,
      synopsis: synopsis.isNotEmpty ? synopsis : other.synopsis,
      sourceTrail: contributed ? [...sourceTrail, sourceName] : sourceTrail,
    );
  }
}

/// 营销/渠道标签清洗（纯函数）：剔除画质、字幕、渠道、
/// 促销类词与番号本身，只留题材标签；去重保序。
List<String> cleanMarketingTags(Iterable<String> tags, {String code = ''}) {
  const marketing = [
    '高清',
    '超清',
    '蓝光',
    '中文字幕',
    '字幕',
    '中文',
    '独家',
    '首发',
    '限时',
    '免费',
    '会员',
    'vip',
    '最新',
    '热门',
    '推荐',
    '破解',
    '流出',
    '福利',
    '无码破解',
    '有码破解',
    'hd',
    '4k',
    '1080p',
    '720p',
    'fhd',
    'uhd',
    ' uncensored',
    'censored',
  ];
  final codeKey = code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  final seen = <String>{};
  final out = <String>[];
  for (final raw in tags) {
    final tag = raw.trim();
    if (tag.isEmpty || tag.length > 24) continue;
    final lower = tag.toLowerCase();
    if (marketing.any((word) => lower.contains(word.trim()))) continue;
    final tagKey = tag.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (codeKey.isNotEmpty && tagKey == codeKey) continue;
    if (seen.add(lower)) out.add(tag);
  }
  return out;
}

/// JavBus 不收录的业余/素人系列前缀：命中直接跳过 JavBus
/// 一源省请求（DTI 日期码同理，JavBus 无此形态）。
const javbusSkippedPrefixes = <String>[
  'FC2',
  'SIRO',
  'LUXU',
  'GANA',
  'MIUM',
  'NTK',
  'ARA',
  'MAAN',
  'ORE',
  'DCV',
  'JAC',
  'HMDN',
];

/// 该番号是否应跳过 JavBus（业余系列 / DTI 日期码）。
bool javbusSkipsCode(String code) {
  final cleaned = code.trim().toUpperCase();
  if (isDtiDateCode(cleaned)) return true;
  final alnum = cleaned.replaceAll(RegExp(r'[^A-Z0-9]'), '');
  final bare = alnum.replaceFirst(RegExp(r'^\d+'), '');
  return javbusSkippedPrefixes.any(
    (prefix) => alnum.startsWith(prefix) || bare.startsWith(prefix),
  );
}

/// DTI 系日期码形态：6 位日期 + 2–3 位序号（010123_001 /
/// 010123-001 / 010123001）。
bool isDtiDateCode(String code) =>
    RegExp(r'^\d{6}[-_]\d{2,3}$').hasMatch(code.trim());

/// DTI 日期码归一（下划线形，官方站 URL 形态）。
String dtiCodeForm(String code) {
  final match = RegExp(r'^(\d{6})[-_](\d{2,3})$').firstMatch(code.trim());
  if (match == null) return code.trim();
  return '${match.group(1)}_${match.group(2)}';
}

/// 識別碼校验：页面标识与目标番号是否同片。标准番号走等
/// 价键交集；DTI 日期码走字母数字归一全等（下划线/连字
/// 符互认，日期序号差一位即串片不认）。
bool identifierMatches(String pageIdentifier, String code) {
  final page = pageIdentifier.trim();
  final target = code.trim();
  if (page.isEmpty || target.isEmpty) return false;
  if (isDtiDateCode(target) || isDtiDateCode(page)) {
    String alnum(String s) =>
        s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return alnum(page) == alnum(target);
  }
  return avCodeKeysOverlap(page, target);
}

String _textOf(String html) =>
    javdbHtmlUnescape(html.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

String _absUrl(String raw, String base) {
  var url = javdbHtmlUnescape(raw.trim());
  if (url.startsWith('//')) url = 'https:$url';
  if (url.startsWith('/')) url = '$base$url';
  return url.startsWith('http') ? url : '';
}

List<String> _linkTexts(String html, RegExp pattern) {
  final out = <String>[];
  for (final match in pattern.allMatches(html)) {
    final name = _textOf(match.group(1) ?? '');
    if (name.isNotEmpty && !out.contains(name)) out.add(name);
  }
  return out;
}

/// JavBus 详情页解析（纯函数）。識別碼字段与目标对不上回
/// 空（防串片）；年龄验证页（无識別碼）自然回空。
FavoriteFill javbusDetailOf(String html, {required String code}) {
  final idMatch = RegExp(
    r'(?:識別碼|识别码|番號|番号)\s*[:：]?\s*</[^>]+>\s*([A-Za-z0-9\-_]+)',
  ).firstMatch(html);
  final pageId = idMatch?.group(1)?.trim() ?? '';
  if (!identifierMatches(pageId, code)) return const FavoriteFill();
  String field(String label) {
    final match = RegExp('(?:$label)\\s*[:：]?\\s*</[^>]+>\\s*([^<]+)')
        .firstMatch(html);
    return _textOf(match?.group(1) ?? '');
  }

  final titleMatch = RegExp(r'<h3[^>]*>([\s\S]*?)</h3>').firstMatch(html);
  var title = _textOf(titleMatch?.group(1) ?? '');
  if (title.toUpperCase().startsWith(pageId.toUpperCase())) {
    title = title.substring(pageId.length).trim();
  }
  final coverMatch =
      RegExp(r'class="bigImage"[^>]+href="([^"]+)"').firstMatch(html) ??
      RegExp(r'property="og:image"[^>]+content="([^"]+)"').firstMatch(html);
  final makerMatch = RegExp(
    r'(?:製作商|制作商|發行商|发行商)\s*[:：]?\s*</[^>]+>\s*<a[^>]*>([\s\S]*?)</a>',
  ).firstMatch(html);
  final seriesMatch = RegExp(
    r'(?:系列)\s*[:：]?\s*</[^>]+>\s*<a[^>]*>([\s\S]*?)</a>',
  ).firstMatch(html);
  final duration = field('長度|长度');
  final minutes = RegExp(r'(\d+)').firstMatch(duration)?.group(1) ?? '';
  return FavoriteFill(
    code: pageId,
    title: title,
    cover: _absUrl(coverMatch?.group(1) ?? '', 'https://www.javbus.com'),
    cast: _linkTexts(
      html,
      RegExp(r'class="star-name"[^>]*>\s*<a[^>]*>([\s\S]*?)</a>'),
    ),
    tags: cleanMarketingTags(
      _linkTexts(html, RegExp(r'href="[^"]*/genre/[^"]*"[^>]*>([\s\S]*?)</a>')),
      code: code,
    ),
    maker: _textOf(makerMatch?.group(1) ?? ''),
    series: _textOf(seriesMatch?.group(1) ?? ''),
    releaseDate: field('發行日期|发行日期'),
    durationText: minutes.isEmpty ? '' : '$minutes 分钟',
  );
}

/// DTI 官方四站候选（站名 → 详情 URL 模板，{code} 为下划
/// 线日期码）。逐站试，識別碼认亲才收。
const dtiOfficialSites = <(String, String)>[
  ('1pondo', 'https://www.1pondo.tv/movies/{code}/'),
  ('caribbeancom', 'https://www.caribbeancom.com/moviepages/{code}/index.html'),
  ('10musume', 'https://www.10musume.com/movies/{code}/'),
  ('pacopacomama', 'https://www.pacopacomama.com/movies/{code}/'),
];

/// DTI 官方详情页解析（纯函数，四站同构保守口径）：页面
/// 须出现与目标同片的日期码（URL 回显/正文标识），标题取
/// og:title/h1，封面 og:image，演员取出演链接，标签取
/// ジャンル/genre 链接。
FavoriteFill dtiDetailOf(
  String html, {
  required String code,
  required String base,
}) {
  final target = dtiCodeForm(code);
  final mentioned = RegExp(r'\d{6}[-_]\d{2,3}')
      .allMatches(html)
      .any((m) => identifierMatches(m.group(0)!, target));
  if (!mentioned) return const FavoriteFill();
  final ogTitle = RegExp(r'property="og:title"[^>]+content="([^"]+)"')
      .firstMatch(html);
  final h1 = RegExp(r'<h1[^>]*>([\s\S]*?)</h1>').firstMatch(html);
  var title = _textOf(ogTitle?.group(1) ?? h1?.group(1) ?? '');
  title = title
      .replaceAll(RegExp(r'\s*[-|].*$'), '')
      .replaceAll(target, '')
      .trim();
  final ogImage = RegExp(r'property="og:image"[^>]+content="([^"]+)"')
      .firstMatch(html);
  final cast = _linkTexts(
    html,
    RegExp(r'href="[^"]*(?:actress|actor|star)[^"]*"[^>]*>([\s\S]*?)</a>'),
  );
  final dateMatch = RegExp(
    r'(?:配信日|発売日|リリース日|Release)[^0-9]{0,40}(\d{4}[-/]\d{1,2}[-/]\d{1,2})',
  ).firstMatch(html);
  return FavoriteFill(
    code: target,
    title: title,
    cover: _absUrl(ogImage?.group(1) ?? '', base),
    cast: cast,
    tags: cleanMarketingTags(
      _linkTexts(
        html,
        RegExp(r'href="[^"]*(?:genre|category)[^"]*"[^>]*>([\s\S]*?)</a>'),
      ),
      code: code,
    ),
    releaseDate: dateMatch?.group(1) ?? '',
  );
}

/// JAV Database 详情页解析（纯函数）。ID 字段与目标对不
/// 上回空；字段认 ID/Studio/Release Date/Genres/Actress
/// 标签行保守口径。
FavoriteFill javdatabaseDetailOf(String html, {required String code}) {
  final idMatch = RegExp(r'(?:ID|Code)\s*[:：]?\s*</[^>]+>\s*([A-Za-z0-9\-_]+)')
      .firstMatch(html);
  final pageId = idMatch?.group(1)?.trim() ?? '';
  if (!identifierMatches(pageId, code)) return const FavoriteFill();
  String field(String label) {
    final match = RegExp('(?:$label)\\s*[:：]?\\s*</[^>]+>\\s*(?:<a[^>]*>)?([^<]+)')
        .firstMatch(html);
    return _textOf(match?.group(1) ?? '');
  }

  final titleMatch =
      RegExp(r'property="og:title"[^>]+content="([^"]+)"').firstMatch(html) ??
      RegExp(r'<h1[^>]*>([\s\S]*?)</h1>').firstMatch(html);
  var title = _textOf(titleMatch?.group(1) ?? '');
  if (title.toUpperCase().startsWith(pageId.toUpperCase())) {
    title = title.substring(pageId.length).trim();
  }
  title = title.replaceAll(RegExp(r'\s*[-|].*$'), '').trim();
  final coverMatch = RegExp(r'property="og:image"[^>]+content="([^"]+)"')
      .firstMatch(html);
  return FavoriteFill(
    code: pageId,
    title: title,
    cover: _absUrl(coverMatch?.group(1) ?? '', 'https://www.javdatabase.com'),
    cast: _linkTexts(
      html,
      RegExp(r'href="[^"]*/idols?/[^"]*"[^>]*>([\s\S]*?)</a>'),
    ),
    tags: cleanMarketingTags(
      _linkTexts(
        html,
        RegExp(r'href="[^"]*/genres?/[^"]*"[^>]*>([\s\S]*?)</a>'),
      ),
      code: code,
    ),
    maker: field('Studio'),
    series: field('Series'),
    releaseDate: field('Release Date'),
    durationText: () {
      final minutes = RegExp(r'(\d+)')
          .firstMatch(field('Runtime|Duration'))
          ?.group(1);
      return minutes == null ? '' : '$minutes 分钟';
    }(),
  );
}

/// JavBus 默认取数：桌面 UA + 年龄 Cookie（existmag）直连，
/// 与预算口径的 JavBus 8s 例外配套。
Future<String> javbusDefaultFetch(String url) {
  return ContentHttp().get(
    url,
    headers: const {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/126.0 Safari/537.36',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
      'Cookie': 'existmag=mag; age=verified',
    },
  );
}

/// 其余三源默认取数（桌面 UA 直连）。
Future<String> favoriteWebDefaultFetch(String url) {
  return ContentHttp().get(
    url,
    headers: const {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/126.0 Safari/537.36',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'ja,zh-TW;q=0.9,en;q=0.8',
    },
  );
}

/// 收藏补全服务：四源顺序逐源填空位，卡面字段齐即停。
/// 各源取数可注入（单测样本），JavDB 路可注入假补充。
class FavoriteEnricher {
  FavoriteEnricher({
    OnewkFetch? javbusFetch,
    OnewkFetch? webFetch,
    this._javdbFill,
    this._budgetFactory,
  }) : _javbusFetch = javbusFetch ?? javbusDefaultFetch,
       _webFetch = webFetch ?? favoriteWebDefaultFetch;

  final OnewkFetch _javbusFetch;
  final OnewkFetch _webFetch;
  final Future<FavoriteFill> Function(String code)? _javdbFill;
  final RequestBudget Function()? _budgetFactory;

  /// 会话级已查结缓存（番号大写键 → 源头取回的字段，C-B4）：
  /// 含空结果——同番号跨页重进不再重走四源。只缓存源头取回
  /// 的字段，不含调用方 seed，避免一家的已有字段污染另一家。
  final Map<String, FavoriteFill> _resolvedByCode = {};

  /// 在途请求去重（番号大写键 → 进行中的取数）。
  final Map<String, Future<FavoriteFill>> _inFlightByCode = {};

  /// 按番号补全。[seed] 为条目已有字段（只补空位，齐了
  /// 直接回、不发任何请求）。
  Future<FavoriteFill> enrich(
    String code, {
    FavoriteFill seed = const FavoriteFill(),
  }) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return seed;
    final seeded = seed.code.isEmpty
        ? FavoriteFill(
            code: trimmed,
            title: seed.title,
            cover: seed.cover,
            cast: seed.cast,
            tags: seed.tags,
            maker: seed.maker,
            series: seed.series,
            releaseDate: seed.releaseDate,
            durationText: seed.durationText,
            score: seed.score,
            synopsis: seed.synopsis,
          )
        : seed;
    if (seeded.cardComplete) return seeded;
    final key = trimmed.toUpperCase();
    final cached = _resolvedByCode[key];
    if (cached != null) return _retrail(seeded.fillEmptyFrom(cached, 'cache'), cached);
    final inFlight = _inFlightByCode[key];
    if (inFlight != null) {
      final fetched = await inFlight;
      return _retrail(seeded.fillEmptyFrom(fetched, 'cache'), fetched);
    }
    final future = _enrichFetched(trimmed, seeded);
    _inFlightByCode[key] = future;
    try {
      final fetched = await future;
      _resolvedByCode[key] = fetched;
      return _retrail(seeded.fillEmptyFrom(fetched, 'cache'), fetched);
    } finally {
      if (_inFlightByCode[key] == future) _inFlightByCode.remove(key);
    }
  }

  /// 合并结果沿用取数来源轨迹（诊断用）：fillEmptyFrom 只会
  /// 追加 'cache'，这里把源头轨迹换回来。
  static FavoriteFill _retrail(FavoriteFill merged, FavoriteFill fetched) {
    if (fetched.sourceTrail.isEmpty) return merged;
    return FavoriteFill(
      code: merged.code,
      title: merged.title,
      cover: merged.cover,
      cast: merged.cast,
      tags: merged.tags,
      maker: merged.maker,
      series: merged.series,
      releaseDate: merged.releaseDate,
      durationText: merged.durationText,
      score: merged.score,
      synopsis: merged.synopsis,
      sourceTrail: fetched.sourceTrail,
    );
  }

  /// 四源顺序取数，只返回源头取回的字段（不含 seed），供
  /// 会话缓存；调用方用 seed.fillEmptyFrom 取回值合并。
  /// [seed] 已由 enrich 拼好 code 且确认卡面未齐。
  Future<FavoriteFill> _enrichFetched(
    String trimmed,
    FavoriteFill seed,
  ) async {
    var result = seed;
    var fetched = FavoriteFill(code: trimmed);
    if (result.cardComplete) return fetched;
    // 顺序四源：总预算放宽到 30s（6s 总预算是短评并行轮
    // 的口径），单次上限不变（JavBus 8s / 其余 4.5s）。
    final budget =
        _budgetFactory?.call() ??
        RequestBudget(total: const Duration(seconds: 30));

    // 1) JavBus（业余系列跳过省请求；单次 8s 例外）。
    if (!javbusSkipsCode(trimmed)) {
      final fill = await budget.run(
        () async {
          final html = await _javbusFetch(
            'https://www.javbus.com/${Uri.encodeComponent(trimmed.toUpperCase())}',
          );
          return javbusDetailOf(html, code: trimmed);
        },
        fallback: const FavoriteFill(),
        javbus: true,
      );
      result = result.fillEmptyFrom(fill, 'JavBus');
      fetched = fetched.fillEmptyFrom(fill, 'JavBus');
      if (result.cardComplete) return fetched;
    }

    // 2) DTI 官方四站（仅日期码形态才查，非 DTI 番号不白发）。
    if (isDtiDateCode(trimmed)) {
      for (final (name, template) in dtiOfficialSites) {
        final url = template.replaceAll('{code}', dtiCodeForm(trimmed));
        final base = Uri.parse(url).origin;
        final fill = await budget.run(
          () async =>
              dtiDetailOf(await _webFetch(url), code: trimmed, base: base),
          fallback: const FavoriteFill(),
        );
        result = result.fillEmptyFrom(fill, 'DTI/$name');
        fetched = fetched.fillEmptyFrom(fill, 'DTI/$name');
        if (result.cardComplete) return fetched;
        if (!fill.isEmpty) break; // 本站认亲成功，不再试其余 DTI 站。
      }
    }

    // 3) JavDB（复用既有补全链，番号精确相等才认）。
    final javdb = await budget.run(
      () => (_javdbFill ?? _javdbFillViaSupplement)(trimmed),
      fallback: const FavoriteFill(),
    );
    result = result.fillEmptyFrom(javdb, 'JavDB');
    fetched = fetched.fillEmptyFrom(javdb, 'JavDB');
    if (result.cardComplete) return fetched;

    // 4) JAV Database 兜底。
    final slug = trimmed.toLowerCase().replaceAll('_', '-');
    final database = await budget.run(() async {
      final html = await _webFetch(
        'https://www.javdatabase.com/movies/${Uri.encodeComponent(slug)}/',
      );
      return javdatabaseDetailOf(html, code: trimmed);
    }, fallback: const FavoriteFill());
    result = result.fillEmptyFrom(database, 'JAV Database');
    fetched = fetched.fillEmptyFrom(database, 'JAV Database');
    return fetched;
  }

  Future<FavoriteFill> _javdbFillViaSupplement(String code) async {
    final supplement = await actressJavdbSupplement(
      code: code,
      client: JavdbApiClient(),
    );
    if (supplement == null) return const FavoriteFill();
    final movie = supplement.movie;
    final extra = supplement.extra;
    var maker = '';
    var series = '';
    for (final (label, value) in extra.extraInfo) {
      if (label == '制作商' && maker.isEmpty) maker = value;
      if (label == '系列' && series.isEmpty) series = value;
    }
    return FavoriteFill(
      code: movie.number,
      title: extra.originTitle.isNotEmpty ? extra.originTitle : movie.title,
      cover: extra.poster.isNotEmpty ? extra.poster : movie.poster,
      cast: [
        for (final actor in extra.actors)
          if (actor.name.isNotEmpty) actor.name,
      ],
      tags: cleanMarketingTags(extra.tags, code: code),
      maker: maker,
      series: series,
      releaseDate: movie.releaseDate,
      durationText: movie.durationMinutes > 0
          ? '${movie.durationMinutes} 分钟'
          : '',
      score: extra.score.isNotEmpty ? extra.score : movie.score,
      synopsis: extra.synopsis,
    );
  }
}

/// 全局共享一份。
final favoriteEnricher = FavoriteEnricher();
