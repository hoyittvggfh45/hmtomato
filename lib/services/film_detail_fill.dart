import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_crosssite_probe.dart' show extractAvId;
import '../actress/actress_javdb_api.dart';
import '../actress/actress_library_db.dart';
import '../actress/actress_javbus_web.dart';
import '../actress/actress_javlibrary_web.dart';
import '../actress/actress_models.dart' show actressNameKey;
import '../actress/actress_onewk_web.dart';
import '../actress/actress_stills_web_sources.dart';
import '../actress/jav_code_meta.dart';
import '../cloud_drive/pan_scrape_models.dart' show PanScrapedMeta;

/// 片库详情页自动补全（JAV 路）：一名演员条目（名字 + 头像，
/// 头像没有就是空，页面回落首字占位，不编造）。
class FilmFillCast {
  const FilmFillCast({required this.name, this.avatar = ''});

  final String name;
  final String avatar;
}

/// 片库详情页自动补全结果：三路（JavDB 接口 / 本地库同番号 /
/// 本地库按番号反查详情）+ 番号元数据兜底合成的一份数据。
/// 只带各路真返回的值，补不到就是空——页面负责与自身字段
/// 判空合并，本服务不编造任何内容。
class FilmDetailFill {
  const FilmDetailFill({
    this.code = '',
    this.cover = '',
    this.synopsis = '',
    this.cast = const <FilmFillCast>[],
    this.director = '',
    this.maker = '',
    this.publisher = '',
    this.series = '',
    this.releaseDate = '',
    this.durationText = '',
    this.score = '',
    this.scoreCount = 0,
    this.originTitle = '',
    this.tags = const <String>[],
    this.stills = const <String>[],
    this.onewkStills = const <String>[],
    this.ltxlibStills = const <String>[],
    this.javbusStills = const <String>[],
    this.javlibraryStills = const <String>[],
    this.magnets = const <String>[],
    this.synopsisZh = '',
    this.originTitleZh = '',
  });

  /// 番号（调用方传入的原样回填）。
  final String code;

  /// 封面地址。
  final String cover;

  /// 简介。
  final String synopsis;

  /// 演员（名字 + 头像）。
  final List<FilmFillCast> cast;

  /// 导演。
  final String director;

  /// 制作商。
  final String maker;

  /// 发行商（与制作商分开，TG 帖格式两字段；JavDB
  /// publisher_name，旧实现整字段丢弃，12.92 补）。
  final String publisher;

  /// 系列。
  final String series;

  /// 发行日期（或仅年份，来自番号元数据兜底时形如 `2023`）。
  final String releaseDate;

  /// 时长文本（如 `120 分钟`）。
  final String durationText;

  /// 评分原值（接口没给就是空，不编）。
  final String score;

  /// 评分人数（0 = 没给）。
  final int scoreCount;

  /// 原标题（页面负责与自身标题比对，不同才展示）。
  final String originTitle;

  /// 标签名列表。
  final List<String> tags;

  /// 剧照地址列表（JavDB 按番号，去重，上限 24）。
  final List<String> stills;

  /// 1wk 按番号剧照（JavDB 无剧照时才查的补位路，
  /// 2026-12-09 剧照定版：站点→JavDB→1wk）。
  final List<String> onewkStills;

  /// ltxlib 按番号剧照（1wk 也空时的备用兜底）。
  final List<String> ltxlibStills;

  /// JavBus 按番号剧照（ltxlib 也空时的备用兜底）。
  final List<String> javbusStills;

  /// JavLibrary 样本图（JavDB/1wk 都无剧照时才查的兜底路）。
  final List<String> javlibraryStills;

  /// 库内磁力链接（本地库按番号反查的 detail 自带 magnetUrls
  /// 全量）：片库详情页磁力区的唯一来源——库里这个番号挂有
  /// 磁力才有，补不到就是空，不许从别处编（2026-11-28 验收
  /// 线：磁力是补全项之一，不许只补封面演员不补磁力）。
  final List<String> magnets;

  /// 简介中文译文（外文简介自动翻译落盘，下次打开直接
  /// 中文秒显不重译；翻译失败留空、页面回原文）。
  final String synopsisZh;

  /// 原标题中文译文（同上）。
  final String originTitleZh;

  Map<String, dynamic> toJson() => {
    'code': code,
    'cover': cover,
    'synopsis': synopsis,
    'cast': [
      for (final c in cast) {'name': c.name, 'avatar': c.avatar},
    ],
    'director': director,
    'maker': maker,
    'publisher': publisher,
    'series': series,
    'releaseDate': releaseDate,
    'durationText': durationText,
    'score': score,
    'scoreCount': scoreCount,
    'originTitle': originTitle,
    'tags': tags,
    'stills': stills,
    'onewkStills': onewkStills,
    'ltxlibStills': ltxlibStills,
    'javbusStills': javbusStills,
    'javlibraryStills': javlibraryStills,
    'magnets': magnets,
    'synopsisZh': synopsisZh,
    'originTitleZh': originTitleZh,
  };

  factory FilmDetailFill.fromJson(Map<String, dynamic> json) {
    String str(String k) => (json[k] ?? '').toString();
    List<String> list(String k) => [
      for (final v in (json[k] as List? ?? const []))
        if (v.toString().isNotEmpty) v.toString(),
    ];
    return FilmDetailFill(
      code: str('code'),
      cover: str('cover'),
      synopsis: str('synopsis'),
      cast: [
        for (final row in (json['cast'] as List? ?? const []))
          if (row is Map)
            FilmFillCast(
              name: (row['name'] ?? '').toString(),
              avatar: (row['avatar'] ?? '').toString(),
            ),
      ],
      director: str('director'),
      maker: str('maker'),
      publisher: str('publisher'),
      series: str('series'),
      releaseDate: str('releaseDate'),
      durationText: str('durationText'),
      score: str('score'),
      scoreCount: (json['scoreCount'] as num?)?.toInt() ?? 0,
      originTitle: str('originTitle'),
      tags: list('tags'),
      stills: list('stills'),
      onewkStills: list('onewkStills'),
      ltxlibStills: list('ltxlibStills'),
      javbusStills: list('javbusStills'),
      javlibraryStills: list('javlibraryStills'),
      magnets: list('magnets'),
      synopsisZh: str('synopsisZh'),
      originTitleZh: str('originTitleZh'),
    );
  }

  /// 补来的数据字段全空 = 三路都没补到东西（code 是入参番号、
  /// 不是补来的数据，不计在内，否则回填番号的 fill 永不为空）。
  bool get isEmpty =>
      cover.isEmpty &&
      synopsis.isEmpty &&
      cast.isEmpty &&
      director.isEmpty &&
      maker.isEmpty &&
      publisher.isEmpty &&
      series.isEmpty &&
      releaseDate.isEmpty &&
      durationText.isEmpty &&
      score.isEmpty &&
      scoreCount == 0 &&
      originTitle.isEmpty &&
      tags.isEmpty &&
      stills.isEmpty &&
      onewkStills.isEmpty &&
      ltxlibStills.isEmpty &&
      javbusStills.isEmpty &&
      javlibraryStills.isEmpty &&
      magnets.isEmpty &&
      synopsisZh.isEmpty &&
      originTitleZh.isEmpty;
}

/// 从页面已有信息里抠番号：先 id+title 走 [JavCodeMeta.resolveCode]，
/// 空了再拿 remark 当标题走一遍，再空对 remark 用 [extractAvId]
/// 兜底提取。都抠不到回空字符串。
String resolveFilmCode({
  required String id,
  required String title,
  String remark = '',
  Iterable<String> extraTexts = const [],
}) {
  var code = JavCodeMeta.resolveCode(id: id, title: title);
  if (code.isNotEmpty) return code;
  // 网盘刮削作品标题是中文名、番号只在集文件名里（12.89
  // 定根：MIDA-817 详情没补到就是番号没提出来）：remark 与
  // extraTexts（集标题、详情 extra 值）逐条同法提。
  for (final text in [remark, ...extraTexts]) {
    if (text.trim().isEmpty) continue;
    code = JavCodeMeta.resolveCode(id: '', title: text);
    if (code.isNotEmpty) return code;
    code = extractAvId(title: text, id: '', sourceId: '') ?? '';
    if (code.isNotEmpty) return code;
  }
  return '';
}

/// 有码/无码判定（2026-12-12 用户令信息卡加此行）：按番号
/// 形态与补全数据判，判不出回空串、整行隐藏不编造。
/// - 无码：日期番号（6 位日期-3 位序号，含加勒比/一本道/
///   Paco 厂商全名形）、FC2、HEYZO 等无码厂商形；
/// - 有码：标准字母-数字番号且补全资料在场（制作商/发行商/
///   演员/发行日期任一）——只有番号没资料时不硬判。
String censorVerdictOf(String code, {FilmDetailFill? fill}) {
  final normalized = code.trim().toUpperCase();
  if (normalized.isEmpty) return '';
  if (RegExp(r'^(CARIBBEANCOM|1PONDO|PACOPACOMAMA)[-_]').hasMatch(normalized)) {
    return '无码';
  }
  if (RegExp(r'^\d{6}[-_]\d{3}$').hasMatch(normalized)) return '无码';
  if (RegExp(r'^FC2[-_ ]?PPV[-_ ]?\d+$').hasMatch(normalized)) return '无码';
  if (RegExp(r'^HEYZO[-_ ]?\d+$').hasMatch(normalized)) return '无码';
  if (RegExp(r'^[A-Z]{2,6}[-_ ]?\d{2,5}$').hasMatch(normalized)) {
    final hasMeta =
        fill != null &&
        (fill.maker.isNotEmpty ||
            fill.publisher.isNotEmpty ||
            fill.cast.isNotEmpty ||
            fill.releaseDate.isNotEmpty);
    if (hasMeta) return '有码';
  }
  return '';
}

/// 本地覆盖层键（12.89；12.92 升 v2）：补到的资料按番号
/// 存本地，下次进详情直接显示、不重复查站。v2 因新增
/// 发行商/类别/磁力字段——v1 旧覆盖层缺这些字段且核心
/// 命中会永久挡住重查，升版后旧层忽略、重跑真链路一
/// 次补齐（刮削种入的也写 v2）。键内番号归一（大写、
/// 空格/下划线转连字符、连字符折叠），同一番号不同写法
/// （RCTD505 / RCTD_505 / RCTD-505）落同一格，不重复查。
String filmFillOverlayKey(String code) {
  final normalized = code
      .trim()
      .toUpperCase()
      .replaceAll(RegExp(r'[\s_]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-');
  return 'film_fill_overlay_v2:$normalized';
}

/// 信息卡核心字段是否齐全（演员+制作商+发行日期齐、且
/// 导演/发行商至少一在场）：齐全才算落盘命中，下次打开
/// 直接读本地、不再联网；不齐先秒显已落盘的残份，再
/// 后台补缺更新落盘（2026-12-12 用户令落盘秒显）。
bool filmFillCoreComplete(FilmDetailFill fill) =>
    fill.cast.isNotEmpty &&
    fill.maker.isNotEmpty &&
    fill.releaseDate.isNotEmpty &&
    (fill.director.isNotEmpty || fill.publisher.isNotEmpty) &&
    // 外文简介/原标题没译文不算齐：先秒显原文，后台翻译
    // 落盘，下次打开直接中文（2026-12-12 用户令）。
    !(needsZhTranslation(fill.synopsis) && fill.synopsisZh.isEmpty) &&
    !(needsZhTranslation(fill.originTitle) && fill.originTitleZh.isEmpty);

/// 文本是否外文需译中文：假名/谚文在场，或拉丁字母占
/// 主导且汉字很少；中文/纯符号/短文本不译。
bool needsZhTranslation(String text) {
  final trimmed = text.trim();
  if (trimmed.length < 8) return false;
  var cjk = 0;
  var latin = 0;
  for (final rune in trimmed.runes) {
    if (rune >= 0x3040 && rune <= 0x30FF) return true; // 假名
    if (rune >= 0xAC00 && rune <= 0xD7AF) return true; // 谚文
    if (rune >= 0x4E00 && rune <= 0x9FFF) cjk++;
    if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
      latin++;
    }
  }
  return latin >= 20 && cjk * 5 < latin;
}

/// 外文译中文：Google gtx 免费端点优先、MyMemory 兜底，
/// 长文本分段；任一成功回译文，全失败回空串（页面回
/// 原文不报错）。[fetch] 可注入供单测。
Future<String> translateTextToZh(String text, {OnewkFetch? fetch}) async {
  final trimmed = text.trim();
  if (!needsZhTranslation(trimmed)) return '';
  final doFetch = fetch ?? stillsWebDefaultFetch;
  // 分段：按句界切到 1200 字内逐段译再拼。
  final chunks = <String>[];
  var rest = trimmed;
  while (rest.length > 1200) {
    var cut = rest.lastIndexOf(RegExp(r'[.!?。！？\n]'), 1200);
    if (cut < 400) cut = 1200;
    chunks.add(rest.substring(0, cut + 1));
    rest = rest.substring(cut + 1);
  }
  if (rest.trim().isNotEmpty) chunks.add(rest);
  final out = StringBuffer();
  for (final chunk in chunks) {
    final translated = await _translateChunkToZh(chunk, doFetch);
    if (translated.isEmpty) return '';
    out.write(translated);
  }
  final result = out.toString().trim();
  return result == trimmed ? '' : result;
}

Future<String> _translateChunkToZh(String chunk, OnewkFetch fetch) async {
  try {
    final body = await fetch(
      'https://translate.googleapis.com/translate_a/single'
      '?client=gtx&sl=auto&tl=zh-CN&dt=t&q=${Uri.encodeQueryComponent(chunk)}',
    ).timeout(const Duration(seconds: 12));
    final decoded = jsonDecode(body);
    if (decoded is List && decoded.isNotEmpty && decoded.first is List) {
      final buf = StringBuffer();
      for (final seg in decoded.first as List) {
        if (seg is List && seg.isNotEmpty) buf.write(seg.first.toString());
      }
      final text = buf.toString().trim();
      if (text.isNotEmpty) return text;
    }
  } catch (_) {
    // gtx 失败走 MyMemory 兜底。
  }
  try {
    final body = await fetch(
      'https://api.mymemory.translated.net/get'
      '?q=${Uri.encodeQueryComponent(chunk)}&langpair=autodetect|zh-CN',
    ).timeout(const Duration(seconds: 12));
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final data = decoded['responseData'];
      if (data is Map) {
        final text = (data['translatedText'] ?? '').toString().trim();
        if (text.isNotEmpty &&
            !text.toUpperCase().contains('INVALID') &&
            !text.toUpperCase().contains('QUERY LENGTH LIMIT')) {
          return text;
        }
      }
    }
  } catch (_) {
    // 两路都失败回空，页面回原文。
  }
  return '';
}

/// 覆盖层落盘条目：资料本体 + 来源 + 落盘时间。来源
/// 区分补全链（fill_chain）/刮削种入（scrape）/演员库
/// 详情（actress_detail）；旧版平铺 JSON 无信封，读时
/// 来源记 legacy、时间空，兼容不丢。
class FilmFillOverlayEntry {
  const FilmFillOverlayEntry({
    required this.fill,
    this.source = '',
    this.savedAt = '',
  });

  final FilmDetailFill fill;
  final String source;
  final String savedAt;
}

String _encodeFilmFillOverlay(FilmDetailFill fill, String source) =>
    jsonEncode({
      'v': 2,
      'source': source,
      'savedAt': DateTime.now().toUtc().toIso8601String(),
      'fill': fill.toJson(),
    });

FilmFillOverlayEntry? _decodeFilmFillOverlay(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final decoded = jsonDecode(raw);
  if (decoded is! Map) return null;
  final map = decoded.cast<String, dynamic>();
  final inner = map['fill'];
  if (inner is Map) {
    return FilmFillOverlayEntry(
      fill: FilmDetailFill.fromJson(inner.cast<String, dynamic>()),
      source: (map['source'] ?? '').toString(),
      savedAt: (map['savedAt'] ?? '').toString(),
    );
  }
  return FilmFillOverlayEntry(
    fill: FilmDetailFill.fromJson(map),
    source: 'legacy',
  );
}

/// 读本地覆盖层（按番号）：有资料回条目、无/空/坏回
/// null。详情页开页先读它秒显，核心齐全不再联网。
Future<FilmFillOverlayEntry?> readFilmFillOverlay(String code) async {
  if (code.trim().isEmpty) return null;
  try {
    final prefs = await SharedPreferences.getInstance();
    final entry = _decodeFilmFillOverlay(
      prefs.getString(filmFillOverlayKey(code)),
    );
    if (entry == null || entry.fill.isEmpty) return null;
    return entry;
  } catch (_) {
    return null;
  }
}

/// 写本地覆盖层（带来源与时间）：空资料不落盘，失败
/// 吞错不挡显示。已有条目只填空位合并、不洗掉旧资料
/// （失效字段按需替换：新值非空才覆盖同名字段）。
Future<void> writeFilmFillOverlay(
  FilmDetailFill fill, {
  required String source,
}) async {
  if (fill.code.trim().isEmpty || fill.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final key = filmFillOverlayKey(fill.code);
    final existing = _decodeFilmFillOverlay(prefs.getString(key))?.fill;
    final merged = existing == null || existing.isEmpty
        ? fill
        : _mergeFilmFill(existing, fill);
    await prefs.setString(key, _encodeFilmFillOverlay(merged, source));
  } catch (_) {
    // 落盘失败不影响本次显示。
  }
}

/// 两份补全合并：[fresh] 非空字段覆盖 [base] 同名字段，
/// fresh 空位保留 base（后台补缺更新落盘、刮削种入共用）。
FilmDetailFill _mergeFilmFill(FilmDetailFill base, FilmDetailFill fresh) {
  String pick(String freshValue, String baseValue) =>
      freshValue.isNotEmpty ? freshValue : baseValue;
  List<T> pickList<T>(List<T> freshValue, List<T> baseValue) =>
      freshValue.isNotEmpty ? freshValue : baseValue;
  return FilmDetailFill(
    code: pick(fresh.code, base.code),
    cover: pick(fresh.cover, base.cover),
    synopsis: pick(fresh.synopsis, base.synopsis),
    cast: pickList(fresh.cast, base.cast),
    director: pick(fresh.director, base.director),
    maker: pick(fresh.maker, base.maker),
    publisher: pick(fresh.publisher, base.publisher),
    series: pick(fresh.series, base.series),
    releaseDate: pick(fresh.releaseDate, base.releaseDate),
    durationText: pick(fresh.durationText, base.durationText),
    score: pick(fresh.score, base.score),
    scoreCount: fresh.scoreCount > 0 ? fresh.scoreCount : base.scoreCount,
    originTitle: pick(fresh.originTitle, base.originTitle),
    tags: pickList(fresh.tags, base.tags),
    stills: pickList(fresh.stills, base.stills),
    onewkStills: pickList(fresh.onewkStills, base.onewkStills),
    ltxlibStills: pickList(fresh.ltxlibStills, base.ltxlibStills),
    javbusStills: pickList(fresh.javbusStills, base.javbusStills),
    javlibraryStills: pickList(fresh.javlibraryStills, base.javlibraryStills),
    magnets: pickList(fresh.magnets, base.magnets),
    synopsisZh: pick(fresh.synopsisZh, base.synopsisZh),
    originTitleZh: pick(fresh.originTitleZh, base.originTitleZh),
  );
}

/// 刮削资料种入详情覆盖层（12.92 用户令「刮削那边能
/// 获取也一起刮了」）：网盘墙点开刮削作品时把已刮好的
/// TG 套字段（番号/发行日期/长度/导演/制作商/发行商/
/// 类别/演员/磁力/封面/剧照）种进覆盖层，详情页直接
/// 读、不每次现查。已有覆盖层只填空位不覆盖；刮不到
/// 的字段留空，详情页整行隐藏不编造。
Future<void> seedFilmFillOverlayFromScrape(PanScrapedMeta meta) async {
  final code = meta.code.trim();
  if (code.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final key = filmFillOverlayKey(code);
    final existing = _decodeFilmFillOverlay(prefs.getString(key))?.fill;
    String pick(String current, String scraped) =>
        current.isNotEmpty ? current : scraped;
    final seeded = FilmDetailFill(
      code: code,
      cover: pick(existing?.cover ?? '', meta.displayCover()),
      synopsis: pick(existing?.synopsis ?? '', meta.overview),
      cast: (existing?.cast.isNotEmpty ?? false)
          ? existing!.cast
          : [
              for (final name in meta.actresses)
                FilmFillCast(
                  name: name,
                  avatar: meta.actressAvatars[name] ?? '',
                ),
            ],
      director: pick(existing?.director ?? '', meta.director),
      maker: pick(existing?.maker ?? '', meta.maker),
      publisher: pick(existing?.publisher ?? '', meta.publisher),
      series: pick(existing?.series ?? '', meta.series),
      releaseDate: pick(existing?.releaseDate ?? '', meta.releaseDate),
      durationText: pick(
        existing?.durationText ?? '',
        meta.durationMinutes > 0 ? '${meta.durationMinutes} 分钟' : '',
      ),
      score: pick(existing?.score ?? '', meta.rating),
      scoreCount: existing?.scoreCount ?? 0,
      originTitle: pick(existing?.originTitle ?? '', meta.originalTitle),
      tags: (existing?.tags.isNotEmpty ?? false) ? existing!.tags : meta.tags,
      stills: (existing?.stills.isNotEmpty ?? false)
          ? existing!.stills
          : meta.stills.take(24).toList(growable: false),
      onewkStills: existing?.onewkStills ?? const [],
      ltxlibStills: existing?.ltxlibStills ?? const [],
      javbusStills: existing?.javbusStills ?? const [],
      javlibraryStills: existing?.javlibraryStills ?? const [],
      magnets: (existing?.magnets.isNotEmpty ?? false)
          ? existing!.magnets
          : meta.magnets,
      synopsisZh: existing?.synopsisZh ?? '',
      originTitleZh: existing?.originTitleZh ?? '',
    );
    if (seeded.isEmpty) return;
    await prefs.setString(key, _encodeFilmFillOverlay(seeded, 'scrape'));
  } catch (_) {
    // 种覆盖层失败不挡打开详情（详情走真链路补全）。
  }
}

/// 按番号三路并行补全详情数据，合成一份 [FilmDetailFill]：
///
/// - (a) JavDB 接口补充（评分/封面/日期/时长/原标题/标签/
///   剧照/演员/系列/制作商/导演）；
/// - (b) 本地库同番号（sameCode）：简介候选 + 演员头像表；
/// - (c) 本地库按番号反查（search 精确命中 → detail）：简介
///   候选（与 (b) 取更长者）、封面/标签/日期兜底候选。
///
/// [codeMeta] 只作导演/制作商空位与年份兜底、演员追加。
/// 单路失败吞错留空、永不抛错：补数永远不挡开页。
Future<FilmDetailFill> fillFilmDetailByCode({
  required String code,
  JavdbApiClient? javdbClient,
  OnewkFetch? onewkFetch,
  OnewkFetch? stillsWebFetch,
  Future<Map<String, dynamic>> Function(Map<String, dynamic> request)? dbHandle,
  JavlibraryFetch? javlibraryFetch,
  CodeMeta? codeMeta,
}) async {
  final trimmedCode = code.trim();
  if (trimmedCode.isEmpty) return const FilmDetailFill();
  // 本地覆盖层优先（只在生产真链路：测试注入任一假路时不
  // 读不写，免跨用例污染）。命中直接回、不重复查站。
  final useOverlay =
      javdbClient == null &&
      onewkFetch == null &&
      stillsWebFetch == null &&
      dbHandle == null &&
      javlibraryFetch == null;
  FilmDetailFill? overlayPartial;
  if (useOverlay) {
    // 核心字段齐全才算命中直接回、不联网（2026-12-12
    // 用户令落盘秒显）；残份由页面先秒显、本链后台补缺，
    // 合成时作兜底合并、补完更新落盘。
    final cached = (await readFilmFillOverlay(trimmedCode))?.fill;
    if (cached != null) {
      if (filmFillCoreComplete(cached)) return cached;
      overlayPartial = cached;
    }
  }
  final handle = dbHandle ?? ActressLibraryDbFallback.shared.handle;

  // (a) JavDB 路：补充函数本身失败回 null，这里再兜一层。
  final javdbFuture = () async {
    try {
      return await actressJavdbSupplement(
        code: trimmedCode,
        client: javdbClient ?? JavdbApiClient(),
      );
    } catch (_) {
      return null;
    }
  }();

  // (b) 本地库同番号路：简介候选 + 归一化名→头像表。
  final sameCodeFuture = () async {
    var content = '';
    final avatarByKey = <String, String>{};
    try {
      final res = await handle({
        'op': 'sameCode',
        'vodId': '',
        'code': trimmedCode,
      });
      if (res['ok'] == true) {
        content = (res['content'] ?? '').toString().trim();
        final avatars = res['avatars'];
        if (avatars is List) {
          for (final row in avatars) {
            if (row is! Map) continue;
            final name = (row['name'] ?? '').toString().trim();
            final avatar = (row['avatar'] ?? '').toString().trim();
            if (name.isEmpty || avatar.isEmpty) continue;
            avatarByKey.putIfAbsent(actressNameKey(name), () => avatar);
          }
        }
      }
    } catch (_) {
      // 本路失败留空，不拖垮其余两路。
    }
    return (content: content, avatarByKey: avatarByKey);
  }();

  // (c) 本地库反查路：search 里番号全等命中一行，再取 detail。
  final dbDetailFuture = () async {
    var content = '';
    var pic = '';
    var date = '';
    var tags = const <String>[];
    var magnets = const <String>[];
    var dbCast = const <FilmFillCast>[];
    var dbStills = const <String>[];
    try {
      final search = await handle({
        'op': 'search',
        'q': trimmedCode,
        'page': 1,
      });
      if (search['ok'] == true) {
        final items = search['items'];
        String? hitId;
        if (items is List) {
          for (final row in items) {
            if (row is! Map) continue;
            final vodId = (row['vodId'] ?? '').toString().trim();
            if (vodId.toLowerCase() == trimmedCode.toLowerCase()) {
              hitId = vodId;
              break;
            }
          }
        }
        if (hitId != null) {
          final detail = await handle({'op': 'detail', 'vodId': hitId});
          if (detail['ok'] == true) {
            final item = detail['item'];
            if (item is Map) {
              content = (item['content'] ?? '').toString().trim();
              pic = (item['pic'] ?? '').toString().trim();
              date = (item['date'] ?? '').toString().trim();
              final rawTags = item['tags'];
              if (rawTags is List) {
                tags = [
                  for (final tag in rawTags)
                    if (tag.toString().trim().isNotEmpty) tag.toString().trim(),
                ];
              }
              // 磁力是补全项之一：detail 自带的 magnetUrls 全
              // 量原样带走（去重保序），页面磁力区只认这一份。
              // 演员表（名字+头像）与库内剧照一并带走：此前
              // 反查路只取简介/封面/标签/磁力，库里明明有
              // 演员与剧照却没进补全（12.90 详情资料缺口）。
              final rawCast = item['actressInfo'];
              if (rawCast is List) {
                dbCast = [
                  for (final row in rawCast)
                    if (row is Map &&
                        (row['name'] ?? '').toString().trim().isNotEmpty)
                      FilmFillCast(
                        name: (row['name'] ?? '').toString().trim(),
                        avatar: (row['avatar'] ?? '').toString().trim(),
                      ),
                ];
              }
              final rawStills = item['stills'];
              if (rawStills is List) {
                dbStills = [
                  for (final url in rawStills)
                    if (url.toString().trim().isNotEmpty) url.toString().trim(),
                ];
              }
              final rawMagnets = item['magnetUrls'];
              if (rawMagnets is List) {
                final seen = <String>{};
                magnets = [
                  for (final url in rawMagnets)
                    if (url.toString().trim().isNotEmpty &&
                        seen.add(url.toString().trim()))
                      url.toString().trim(),
                ];
              }
            }
          }
        }
      }
    } catch (_) {
      // 本路失败留空，不拖垮其余两路。
    }
    return (
      content: content,
      pic: pic,
      date: date,
      tags: tags,
      magnets: magnets,
      cast: dbCast,
      stills: dbStills,
    );
  }();

  final javdb = await javdbFuture;
  final sameCode = await sameCodeFuture;
  final dbDetail = await dbDetailFuture;

  // ---- (a) JavDB 字段（优先级最高的一路） ----
  var score = '';
  var scoreCount = 0;
  var cover = '';
  var releaseDate = '';
  var durationText = '';
  var originTitle = '';
  var tags = const <String>[];
  var stills = const <String>[];
  var series = '';
  var maker = '';
  var publisher = '';
  var director = '';
  var javdbSynopsis = '';
  final javdbCast = <FilmFillCast>[];
  final movie = javdb?.movie;
  final extra = javdb?.extra;
  if (extra != null) {
    score = extra.score;
    scoreCount = extra.scoreCount;
    // JavDB 详情自带简介此前整字段丢弃（12.90 缺口）：收进
    // 简介候选，本地库简介更长时仍取本地。
    javdbSynopsis = extra.synopsis.trim();
    cover = extra.poster;
    originTitle = extra.originTitle;
    tags = extra.tags;
    for (final (label, value) in extra.extraInfo) {
      if (label == '系列' && series.isEmpty) series = value;
      if (label == '制作商' && maker.isEmpty) maker = value;
      if (label == '发行商' && publisher.isEmpty) publisher = value;
      if (label == '导演' && director.isEmpty) director = value;
    }
    for (final actor in extra.actors) {
      if (actor.name.isEmpty) continue;
      javdbCast.add(FilmFillCast(name: actor.name, avatar: actor.avatarUrl));
    }
  }
  if (movie != null) {
    if (score.isEmpty) score = movie.score;
    if (cover.isEmpty) cover = movie.poster;
    releaseDate = movie.releaseDate;
    if (movie.durationMinutes > 0) {
      durationText = '${movie.durationMinutes} 分钟';
    }
  }
  {
    final seen = <String>{};
    final merged = <String>[];
    for (final url in [...?extra?.stills, ...?movie?.previewImages]) {
      final text = url.trim();
      if (text.isEmpty || !seen.add(text)) continue;
      merged.add(text);
      if (merged.length >= 24) break;
    }
    stills = merged;
  }

  // ---- (d) 1wk 剧照补位：JavDB 无剧照才查，失败留空 ----
  var onewkStills = const <String>[];
  if (stills.isEmpty) {
    try {
      onewkStills = await onewkStillsForCode(
        onewkFetch ?? onewkDefaultFetch,
        trimmedCode,
        cover: cover,
      ).timeout(const Duration(seconds: 12));
    } catch (_) {
      onewkStills = const [];
    }
  }

  // ---- (e) 备用兜底：1wk 也空才依次试 ltxlib → JavBus ----
  var ltxlibStills = const <String>[];
  var javbusStills = const <String>[];
  if (stills.isEmpty && onewkStills.isEmpty) {
    try {
      ltxlibStills = await ltxlibStillsForCode(
        stillsWebFetch ?? stillsWebDefaultFetch,
        trimmedCode,
        cover: cover,
      ).timeout(const Duration(seconds: 12));
    } catch (_) {
      ltxlibStills = const [];
    }
  }
  if (stills.isEmpty && onewkStills.isEmpty && ltxlibStills.isEmpty) {
    try {
      javbusStills = await javbusStillsForCode(
        stillsWebFetch ?? stillsWebDefaultFetch,
        trimmedCode,
        cover: cover,
      ).timeout(const Duration(seconds: 12));
    } catch (_) {
      javbusStills = const [];
    }
  }
  // ---- (f) JavLibrary 兜底：JavDB 没补到关键字段才查
  // （演员/标签/日期/制作商/系列/评分/剧照任一缺且 JavDB
  // 无命中或剧照空），只填空位不覆盖，失败留空不拖慢：
  // 与 1wk 同封顶 12 秒。简介本站没有，不编。
  var javlibraryStills = const <String>[];
  final needJavlibrary =
      movie == null ||
      (stills.isEmpty && onewkStills.isEmpty) ||
      javdbCast.isEmpty ||
      tags.isEmpty;
  if (needJavlibrary) {
    try {
      final info = await javlibraryInfoForCode(
        javlibraryFetch ?? javlibraryDefaultFetch(),
        trimmedCode,
      ).timeout(const Duration(seconds: 12));
      if (!info.isEmpty) {
        if (cover.isEmpty) cover = info.cover;
        if (releaseDate.isEmpty) releaseDate = info.releaseDate;
        if (durationText.isEmpty) durationText = info.durationText;
        if (director.isEmpty) director = info.director;
        if (maker.isEmpty) maker = info.maker;
        if (series.isEmpty) series = info.series;
        if (score.isEmpty) score = info.score;
        if (originTitle.isEmpty) originTitle = info.title;
        if (tags.isEmpty) tags = info.genres;
        if (javdbCast.isEmpty) {
          for (final name in info.cast) {
            javdbCast.add(FilmFillCast(name: name));
          }
        }
        if (stills.isEmpty && onewkStills.isEmpty) {
          javlibraryStills = info.stills;
        }
      }
    } catch (_) {
      javlibraryStills = const [];
    }
  }

  // ---- (g) JavBus 网页资料兜底（2026-12-12 定根补）：
  // JavDB 接口账号已封、本地库未收、JavLibrary 盾挡时，
  // 元数据全空信息卡只剩番号；JavBus 按番号直达信息块
  // 齐全，只填空位。核心字段（演员/制作商/发行日期）
  // 任一缺才查，12 秒封顶，失败留空。
  if (javdbCast.isEmpty ||
      maker.isEmpty ||
      publisher.isEmpty ||
      director.isEmpty ||
      releaseDate.isEmpty) {
    try {
      final info = await javbusInfoForCode(
        stillsWebFetch ?? stillsWebDefaultFetch,
        trimmedCode,
        cover: cover,
      ).timeout(const Duration(seconds: 12));
      if (!info.isEmpty) {
        if (cover.isEmpty) cover = info.cover;
        if (releaseDate.isEmpty) releaseDate = info.releaseDate;
        if (durationText.isEmpty) durationText = info.durationText;
        if (director.isEmpty) director = info.director;
        if (maker.isEmpty) maker = info.maker;
        if (publisher.isEmpty) publisher = info.publisher;
        if (series.isEmpty) series = info.series;
        if (tags.isEmpty) tags = info.genres;
        if (javdbCast.isEmpty) {
          for (final name in info.cast) {
            javdbCast.add(FilmFillCast(name: name));
          }
        }
        if (stills.isEmpty &&
            onewkStills.isEmpty &&
            ltxlibStills.isEmpty &&
            javbusStills.isEmpty &&
            javlibraryStills.isEmpty) {
          javbusStills = info.stills;
        }
      }
    } catch (_) {
      // JavBus 路失败留空，不拖垮其余路。
    }
  }

  // ---- (h) R18.dev（DMM 系 JSON）+ DMM 图床 + AVSOX
  // 补位（2026-12-12 用户令「这些网站」全加上）：逐字段
  // 取最全、缺的下一站补。R18.dev 字段全（演员/导演/
  // 制作商/日期/时长/系列/简介/封面）；DMM 只给官方
  // 封面；AVSOX 无码专站只在无码判定下查演员/封面。
  // 核心仍缺才查，12 秒封顶，失败留空如实不假装通。
  final stillMissingCore =
      javdbCast.isEmpty ||
      maker.isEmpty ||
      publisher.isEmpty ||
      director.isEmpty ||
      releaseDate.isEmpty;
  if (stillMissingCore) {
    try {
      final body = await (stillsWebFetch ?? stillsWebDefaultFetch)(
        'https://r18.dev/videos/vod/movies/detail/-/dvd_id='
        '${Uri.encodeComponent(trimmedCode)}/json',
      ).timeout(const Duration(seconds: 12));
      final decoded = jsonDecode(body);
      // 真网实测回包是扁平结构（2026-12-12 NIMA-083：
      // actresses/categories/director 字符串/label/maker
      // {name}/release_date/runtime_minutes/images
      // .jacket_image.large2）；旧 data 包裹形一并兼容。
      final data = decoded is Map
          ? (decoded['data'] is Map ? decoded['data'] as Map : decoded)
          : null;
      if (data != null) {
        String str(Object? v) => (v ?? '').toString().trim();
        String nested(Object? v) => v is Map ? str(v['name']) : str(v);
        final images = data['images'];
        if (cover.isEmpty && images is Map) {
          final jacket = images['jacket_image'];
          if (jacket is Map) {
            cover = str(jacket['large2']);
            if (cover.isEmpty) cover = str(jacket['large']);
          }
          if (cover.isEmpty) cover = str(images['jacket_image_url']);
          if (cover.isEmpty) cover = str(images['poster_url']);
        }
        if (javdbSynopsis.isEmpty) javdbSynopsis = str(data['comment']);
        if (releaseDate.isEmpty) releaseDate = str(data['release_date']);
        if (durationText.isEmpty) {
          final mins =
              int.tryParse(
                str(data['runtime_minutes'] ?? data['runtime_mins']),
              ) ??
              0;
          if (mins > 0) durationText = '$mins 分钟';
        }
        if (director.isEmpty) director = nested(data['director']);
        if (maker.isEmpty) maker = nested(data['maker'] ?? data['studio']);
        if (publisher.isEmpty) publisher = nested(data['label']);
        if (series.isEmpty) series = nested(data['series']);
        if (originTitle.isEmpty) originTitle = str(data['title']);
        if (javdbCast.isEmpty && data['actresses'] is List) {
          for (final raw in data['actresses'] as List) {
            if (raw is Map && str(raw['name']).isNotEmpty) {
              javdbCast.add(
                FilmFillCast(
                  name: str(raw['name']),
                  avatar: str(raw['image_url']),
                ),
              );
            }
          }
        }
        if (tags.isEmpty && data['categories'] is List) {
          tags = [
            for (final raw in data['categories'] as List)
              if (raw is Map && str(raw['name']).isNotEmpty) str(raw['name']),
          ];
        }
      }
    } catch (_) {
      // R18.dev 路失败留空。
    }
  }
  // DMM 图床直链不验图不填（拼 URL 猜图存在违「补不到
  // 不编造」；R18.dev 回的封面本就是 DMM 图床真地址）。
  if ((javdbCast.isEmpty || cover.isEmpty) &&
      censorVerdictOf(trimmedCode) == '无码') {
    try {
      final fetch = stillsWebFetch ?? stillsWebDefaultFetch;
      final search = await fetch(
        'https://avsox.click/cn/search/${Uri.encodeComponent(trimmedCode)}',
      ).timeout(const Duration(seconds: 12));
      final detailUrl = RegExp(
        r'href="(https://avsox\.click/cn/movie/[a-z0-9]+)"',
      ).firstMatch(search)?.group(1);
      if (detailUrl != null) {
        final html = await fetch(
          detailUrl,
        ).timeout(const Duration(seconds: 12));
        if (javdbCast.isEmpty) {
          for (final m in RegExp(
            r'/cn/star/[a-z0-9]+"[^>]*>([^<]+)</a>',
          ).allMatches(html)) {
            final name = m.group(1)!.trim();
            if (name.isNotEmpty && !javdbCast.any((c) => c.name == name)) {
              javdbCast.add(FilmFillCast(name: name));
            }
          }
        }
        if (cover.isEmpty) {
          cover =
              RegExp(
                r'<img[^>]*src="([^"]+)"[^>]*title="[^"]*"',
              ).firstMatch(html)?.group(1) ??
              '';
        }
      }
    } catch (_) {
      // AVSOX 路失败留空（镜像常超时，如实不假装通）。
    }
  }

  // ---- (c) 本地库反查兜底（封面/日期/标签只填空位） ----
  if (cover.isEmpty) cover = dbDetail.pic;
  if (releaseDate.isEmpty) releaseDate = dbDetail.date;
  if (tags.isEmpty) tags = dbDetail.tags;

  // ---- 简介：本地两路与 JavDB 三份取最长的一份 ----
  var synopsis = dbDetail.content.length > sameCode.content.length
      ? dbDetail.content
      : sameCode.content;
  if (javdbSynopsis.length > synopsis.length) synopsis = javdbSynopsis;

  // ---- 番号元数据兜底：导演/制作商空位、年份、演员追加 ----
  if (codeMeta != null) {
    if (director.isEmpty) director = codeMeta.director;
    if (maker.isEmpty) maker = codeMeta.maker;
    if (releaseDate.isEmpty && codeMeta.year != null) {
      releaseDate = '${codeMeta.year}';
    }
  }

  // ---- 演员合成：JavDB 为主，空头像用 (b) 头像表补；
  // 番号元数据里有而 JavDB 没有的人追加在后；按归一名去重 ----
  final cast = <FilmFillCast>[];
  final castKeys = <String>{};
  for (final person in javdbCast) {
    final key = actressNameKey(person.name);
    if (key.isEmpty || !castKeys.add(key)) continue;
    var avatar = person.avatar;
    if (avatar.isEmpty) avatar = sameCode.avatarByKey[key] ?? '';
    cast.add(FilmFillCast(name: person.name, avatar: avatar));
  }
  if (codeMeta != null) {
    for (final person in codeMeta.castWithAvatars) {
      final key = actressNameKey(person.name);
      if (key.isEmpty || !castKeys.add(key)) continue;
      var avatar = person.avatarUrl;
      if (avatar.isEmpty) avatar = sameCode.avatarByKey[key] ?? '';
      cast.add(FilmFillCast(name: person.name, avatar: avatar));
    }
  }

  // 本地库演员兜底：JavDB/元数据都没给演员时用库内演员表。
  if (cast.isEmpty && dbDetail.cast.isNotEmpty) {
    for (final person in dbDetail.cast) {
      final key = actressNameKey(person.name);
      if (key.isEmpty || !castKeys.add(key)) continue;
      var avatar = person.avatar;
      if (avatar.isEmpty) avatar = sameCode.avatarByKey[key] ?? '';
      cast.add(FilmFillCast(name: person.name, avatar: avatar));
    }
  }
  // 本地库剧照兜底：各在线路都无剧照时用库内剧照。
  if (stills.isEmpty &&
      onewkStills.isEmpty &&
      ltxlibStills.isEmpty &&
      javbusStills.isEmpty &&
      javlibraryStills.isEmpty &&
      dbDetail.stills.isNotEmpty) {
    stills = dbDetail.stills.take(24).toList(growable: false);
  }
  // 覆盖层残份兜底合并：真链路这次没补到的字段用残份填，
  // 不让重跑把已有资料洗掉。
  final partial = overlayPartial;
  if (partial != null) {
    if (cover.isEmpty) cover = partial.cover;
    if (synopsis.isEmpty) synopsis = partial.synopsis;
    if (director.isEmpty) director = partial.director;
    if (maker.isEmpty) maker = partial.maker;
    if (publisher.isEmpty) publisher = partial.publisher;
    if (series.isEmpty) series = partial.series;
    if (releaseDate.isEmpty) releaseDate = partial.releaseDate;
    if (durationText.isEmpty) durationText = partial.durationText;
    if (score.isEmpty) score = partial.score;
    if (originTitle.isEmpty) originTitle = partial.originTitle;
    if (tags.isEmpty) tags = partial.tags;
    if (cast.isEmpty) cast.addAll(partial.cast);
    if (stills.isEmpty) stills = partial.stills;
  }

  var result = FilmDetailFill(
    code: trimmedCode,
    cover: cover,
    synopsis: synopsis,
    cast: cast,
    director: director,
    maker: maker,
    publisher: publisher,
    series: series,
    releaseDate: releaseDate,
    durationText: durationText,
    score: score,
    scoreCount: scoreCount,
    originTitle: originTitle,
    tags: tags,
    stills: stills,
    onewkStills: onewkStills,
    ltxlibStills: ltxlibStills,
    javbusStills: javbusStills,
    javlibraryStills: javlibraryStills,
    // 磁力：本地库优先，JavDB 磁力接口补位（旧实现
    // supplement 带回的磁力整份丢弃），再兜覆盖层残份。
    magnets: dbDetail.magnets.isNotEmpty
        ? dbDetail.magnets
        : (javdb?.magnets.isNotEmpty ?? false)
        ? [
            for (final m in javdb!.magnets)
              if (m.url.trim().isNotEmpty) m.url.trim(),
          ]
        : (partial?.magnets ?? const []),
    synopsisZh: partial?.synopsisZh ?? '',
    originTitleZh: partial?.originTitleZh ?? '',
  );
  // 外文简介/原标题自动翻译中文（2026-12-12 用户令）：
  // 译文随信息卡落盘，下次打开直接中文秒显不重译；
  // 翻译失败留空、页面回原文不报错。
  if ((needsZhTranslation(result.synopsis) && result.synopsisZh.isEmpty) ||
      (needsZhTranslation(result.originTitle) &&
          result.originTitleZh.isEmpty)) {
    final fetch = stillsWebFetch ?? stillsWebDefaultFetch;
    var synopsisZh = result.synopsisZh;
    var originTitleZh = result.originTitleZh;
    if (synopsisZh.isEmpty && needsZhTranslation(result.synopsis)) {
      synopsisZh = await translateTextToZh(result.synopsis, fetch: fetch);
    }
    if (originTitleZh.isEmpty && needsZhTranslation(result.originTitle)) {
      originTitleZh = await translateTextToZh(result.originTitle, fetch: fetch);
    }
    if (synopsisZh.isNotEmpty || originTitleZh.isNotEmpty) {
      result = _mergeFilmFill(
        result,
        FilmDetailFill(
          code: trimmedCode,
          synopsisZh: synopsisZh,
          originTitleZh: originTitleZh,
        ),
      );
    }
  }
  if (useOverlay && !result.isEmpty) {
    await writeFilmFillOverlay(result, source: 'fill_chain');
  }
  return result;
}
