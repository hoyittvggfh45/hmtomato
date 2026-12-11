/// 网盘刮削女优名识别（2026-12-10 用户报障：文件夹名是麻美ゆま／
/// 七ツ森りり／桜空もも／君島みお／ひなたまりん／鳳華りん这种日文
/// 女优名，刮削全落在「未识别」）。
///
/// 定根：识别层（pan_scrape_identify）只认番号／cid／国产／普通影
/// 视四类钥匙，纯人名六类全不中、兜底走 film——TMDB／豆瓣按片名
/// 查「麻美ゆま」当然查不到，于是负缓存进未识别。链里从来没有
/// 「人名」这一型，也没有人名→演员库／JavDB 的匹配。
///
/// 修法（本文件只做归一与匹配，不碰识别分型之外的链）：
/// - 归一：先剥噪声与编号后缀（空格／符号／-001／(1)／Vol.2／
///   合集等），再出两套比对键——假名折叠形（片假名→平假名、去空
///   格符号、全角转半角）与罗马音形（假名→ Hepburn 罗马音）。
///   汉字本身不转写（无字典转不准），汉字↔罗马音的互通靠库里
///   存的多形态名字（本名／别名／missav 路径等）——比对时两边
///   的全部形态都展开成键再比，有一对撞上即认；
/// - 匹配：本地演员库优先（复用 [FilmLibraryService.entriesForActress]，
///   与番号封面刮削同一读法），查不到再走 JavDB（复用
///   [JavdbApiClient.searchMovies]＋[JavdbApiClient.movieExtra]，
///   详情演员名单里有同名才认，不拿搜到的任意片冒充）；
/// - 认不出不静默：匹配不到回 null，服务层按片名再走影视链，
///   两边都落空才记负缓存、并把原因写进记录（墙上未识别卡面
///   直接给原因，不再只丢一个「未识别」）。
library;

import '../actress/actress_database.dart';
import '../actress/actress_film_library.dart';
import '../actress/actress_javdb_api.dart';
import '../actress/actress_models.dart' show isLoadableAvatarUrl;
import 'cloud_filename.dart';
import 'pan_scrape_identify.dart';

/// 一次女优名匹配的结果。
class PanActressMatch {
  const PanActressMatch({
    required this.canonicalName,
    required this.cover,
    required this.sourceSite,
    this.avatar = '',
  });

  /// 库里登记的规范名（展示与 actresses 字段用它，不用文件
  /// 夹原名——原名可能带假名／罗马音变体）。
  final String canonicalName;

  /// 代表封面：本地库取首部作品图，JavDB 取搜到片的封面。
  final String cover;

  /// 命中来源：'actress-db'（本地演员库）或 'javdb'。
  final String sourceSite;

  /// 女优头像（本地库作品行自带 vodActressPic、JavDB 演员
  /// 自带 avatarUrl 时有值；没有为空，不编造）。
  final String avatar;

  /// 卡面图：头像优先（竖版人像），没有头像用作品封面。
  String get displayCover => avatar.isNotEmpty ? avatar : cover;
}

/// 本地库查名（测试注入点）：按候选名逐个问库，任一候选
/// 有作品即回匹配；都没有回 null。候选已按
/// [panActressNameCandidates] 排过（原名→假名折叠→罗马音）。
typedef PanActressLocalLookup =
    Future<PanActressMatch?> Function(List<String> candidates);

/// JavDB 查名（测试注入点）：按文件夹原名搜 JavDB，详情演员
/// 名单里有同名（比对键见 [panActressNameKeys]）才回匹配；
/// 搜不到或演员名单对不上回 null。
typedef PanActressJavdbLookup =
    Future<PanActressMatch?> Function(String name, Set<String> keys);

/// 女优头像查询（测试注入点）：按候选名取本地库
/// actresses.avatar，查不到/没头像回 ''。生产走
/// [FilmLibraryService.avatarForActress]——作品行经
/// toJsonEntry 固定回 vodActressPic ''，头像只能从这张表
/// 取；没头像不编造，[PanActressMatch.displayCover] 会落
/// 到首部作品图。
typedef PanActressAvatarLookup = Future<String> Function(String name);

/// 女优名匹配器：本地库 → JavDB。生产装配走
/// [PanActressNameMatcher.production]（懒开单例连接，与番号
/// 封面刮削同一读法）；测试注入假件。
class PanActressNameMatcher {
  PanActressNameMatcher({
    PanActressLocalLookup? localLookup,
    PanActressJavdbLookup? javdbLookup,
    PanActressAvatarLookup? avatarLookup,
  }) : _localLookup = localLookup,
       _javdbLookup = javdbLookup,
       _avatarLookup = avatarLookup;

  /// 空匹配器（测试假管线用）：本地库与 JavDB 都不问，直接
  /// 回 null——假管线下不许碰真网络，女优命中由调用方注入。
  factory PanActressNameMatcher.none() =>
      PanActressNameMatcher(localLookup: (_) async => null);

  /// 生产装配：本地库连接与 JavDB 客户端都懒开、进程内复用
  /// （只读连接，与番号封面刮削 [PanCoverScrapeService] 同款）。
  /// [throttleSite] 有值时 JavDB 的每次请求（搜索／详情各一
  /// 次）前先过它（服务层传站限速，JavDB 2 秒档）。
  factory PanActressNameMatcher.production({
    Future<void> Function(String siteId)? throttleSite,
  }) {
    FilmLibraryService? film;
    JavdbApiClient? javdb;
    FilmLibraryService filmLibrary() =>
        film ??= FilmLibraryService(database: SqfliteActressDatabase.instance);
    JavdbApiClient javdbClient() => javdb ??= JavdbApiClient();
    return PanActressNameMatcher(
      localLookup: (candidates) async {
        for (final candidate in candidates) {
          try {
            final entries = await filmLibrary().entriesForActress(candidate);
            if (entries.isEmpty) continue;
            final first = entries.first;
            final name = first.vodActor.trim();
            if (name.isEmpty) continue;
            return PanActressMatch(
              canonicalName: name,
              cover: first.vodPic,
              avatar: first.vodActressPic,
              sourceSite: 'actress-db',
            );
          } catch (_) {
            // 库没导入/打不开：静默落到下一候选/JavDB 段。
            continue;
          }
        }
        return null;
      },
      javdbLookup: (name, keys) async {
        try {
          await throttleSite?.call('javdb');
          final movies = await javdbClient().searchMovies(name);
          // 只核前 3 部：再往后基本是同名擦边，详情请求要省。
          for (final movie in movies.take(3)) {
            try {
              await throttleSite?.call('javdb');
              final extra = await javdbClient().movieExtra(movie.id);
              final actor = panJavdbActorForName(extra.actors, keys);
              if (actor == null) continue;
              return PanActressMatch(
                canonicalName: actor.name.trim(),
                cover: movie.coverUrl.isNotEmpty
                    ? movie.coverUrl
                    : movie.thumbUrl,
                avatar: actor.avatarUrl,
                sourceSite: 'javdb',
              );
            } catch (_) {
              continue;
            }
          }
        } catch (_) {
          return null;
        }
        return null;
      },
      // 头像：作品行不带头像（toJsonEntry 固定
      // vodActressPic ''），从 actresses.avatar 取——与
      // entriesForActress 同一归一比对口径，见
      // [FilmLibraryService.avatarForActress]。
      avatarLookup: (name) async {
        try {
          return await filmLibrary().avatarForActress(name);
        } catch (_) {
          return '';
        }
      },
    );
  }

  final PanActressLocalLookup? _localLookup;
  final PanActressJavdbLookup? _javdbLookup;
  final PanActressAvatarLookup? _avatarLookup;

  /// 只问本地库（换库后负缓存复核用，见服务层
  /// [_recheckLocalAfterDbChange]）：本地命中回匹配，没命中
  /// 回 null，不问 JavDB、不走在线。
  Future<PanActressMatch?> matchLocal(String name) async {
    final stripped = panStripActressName(name);
    if (stripped.isEmpty) return null;
    final keys = panActressNameKeys(name);
    if (keys.isEmpty) return null;
    final local = _localLookup;
    if (local == null) return null;
    try {
      final hit = await local(panActressNameCandidates(name));
      if (hit == null) return null;
      // 本地库命中但头像是空的：作品行不带头像，从
      // actresses.avatar 补一道；补不到留空（displayCover
      // 落首部作品图），不编造。
      if (hit.sourceSite == 'actress-db' &&
          !isLoadableAvatarUrl(hit.avatar)) {
        try {
          final avatar = await _avatarLookup?.call(stripped) ?? '';
          if (isLoadableAvatarUrl(avatar)) {
            return PanActressMatch(
              canonicalName: hit.canonicalName,
              cover: hit.cover,
              avatar: avatar,
              sourceSite: hit.sourceSite,
            );
          }
        } catch (_) {}
      }
      return hit;
    } catch (_) {
      return null;
    }
  }

  /// 文件夹/文件名 → 女优匹配：本地库先，JavDB 后；都查不
  /// 到回 null（不抛错，调用方按片名继续走影视链）。
  Future<PanActressMatch?> match(String name) async {
    final localHit = await matchLocal(name);
    if (localHit != null) return localHit;
    final stripped = panStripActressName(name);
    if (stripped.isEmpty) return null;
    final keys = panActressNameKeys(name);
    if (keys.isEmpty) return null;
    final javdb = _javdbLookup;
    if (javdb != null) {
      try {
        final hit = await javdb(stripped, keys);
        if (hit != null) return hit;
      } catch (_) {}
    }
    return null;
  }
}

/// 从 JavDB 一部片的演员名单里认同名女优：任一演员的比对
/// 键与文件夹名的比对键相交即认（假名／汉字／罗马音互通都
/// 在键里），规范名取演员原名；没有同名回 null——搜到的片
/// 是同名擦边时不拿来冒充。
JavdbActor? panJavdbActorForName(List<JavdbActor> actors, Set<String> keys) {
  for (final actor in actors) {
    if (panActressNameKeys(actor.name).intersection(keys).isNotEmpty) {
      return actor;
    }
  }
  return null;
}

/// 剥名字噪声：扩展名／方括号段／广告域名／噪声词先剥（复用
/// [panStripNoise]，与识别层同一套），再剥尾巴的编号后缀
/// （-001／(1)／Vol.2／CD1／第 1 集／合集等——人名本身不带
/// 数字，尾巴数字只可能是编号）。
///
/// 注意：panStripNoise 会在最后一个 '.' 处截断——罗马音名
/// "Asami.Yuma"（文件夹、无扩展名）会被截成 "Asami"。所以
/// 先判扩展名：尾巴是已知媒体扩展名才让它正常截，否则先把
/// '.' 换成空格再剥（域名段因此剥不掉是已知小代价：文件夹
/// 名里带裸域名极少，剥剩的域名段只会让匹配不到、走影视链，
/// 不会误认）。
String panStripActressName(String name) {
  var text = name.trim();
  const mediaExts = {
    'mkv',
    'mp4',
    'avi',
    'wmv',
    'mov',
    'rmvb',
    'ts',
    'm2ts',
    'iso',
    'mpg',
    'mpeg',
    'flv',
    'webm',
  };
  final dot = text.lastIndexOf('.');
  var hasMediaExt = false;
  if (dot > 0 && dot < text.length - 1) {
    final tail = text.substring(dot + 1).toLowerCase();
    hasMediaExt = mediaExts.contains(tail) && !tail.contains(' ');
  }
  if (!hasMediaExt) text = text.replaceAll('.', ' ');
  text = panStripNoise(text);
  // 尾巴编号后缀：可带分隔符，可重复出现（"麻美ゆま - 001 (1)"）。
  var previous = '';
  while (previous != text) {
    previous = text;
    text = text
        .replaceAll(
          RegExp(
            r'[\s._\-－—]*[\(\[（]?\d{1,4}[\)\]）]?$',
          ),
          '',
        )
        .trim();
    text = text
        .replaceAll(
          RegExp(
            r'[\s._\-－—]*(vol\.?|part|cd|disc|dvd|第\d+[集话話期]?|合集|全集)$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
  }
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 名字是不是裸人名（识别层在番号／cid／国产都不中时调）：
/// - 解析里带年份 → 是影视，不是人名；
/// - 季号（第X季／S01）→ 是剧集，不是人名；
/// - 集号只认带标记的（第X集／第X话／S01E01／E01）：裸尾数
///   （"桜空もも 001"）是编号后缀，剥掉再匹配，不是集号——
///   解析器会把裸尾数也算成集号，这里不认它；
/// - 标题 2–12 字（去空格后），含 CJK／假名任一即认；纯 ASCII
///   只认两个词以上的（罗马音全名，如 Asami Yuma），单个英
///   文词更可能是片名，走影视链。
bool panLooksLikeBarePersonName(String stripped, ParsedCloudFileName? parsed) {
  final title = parsed != null && parsed.seriesTitle.isNotEmpty
      ? parsed.seriesTitle
      : stripped;
  if (parsed != null && parsed.year != null) return false;
  if (parsed != null && parsed.season != null) return false;
  if (RegExp(
    r'第\s*[零〇一二两三四五六七八九十百\d]+\s*[集话]',
  ).hasMatch(stripped)) {
    return false;
  }
  if (RegExp(
    r'\bS\d{1,3}\s*E\d{1,4}\b',
    caseSensitive: false,
  ).hasMatch(stripped)) {
    return false;
  }
  if (RegExp(r'\bE\d{1,4}\b', caseSensitive: false).hasMatch(stripped)) {
    return false;
  }
  final compact = title.replaceAll(RegExp(r'\s+'), '');
  if (compact.runes.length < 2 || compact.runes.length > 12) return false;
  if (RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF\u3040-\u30FF]').hasMatch(compact)) {
    return true;
  }
  if (!RegExp(r'^[A-Za-z ]+$').hasMatch(title)) return false;
  return title.trim().split(RegExp(r'\s+')).length >= 2;
}

/// 名字的比对键集合：假名折叠形＋罗马音形（有一对撞上即认）。
/// 折叠形去空格／符号、全角转半角、片假名转平假名；罗马音形
/// 是折叠形再转 Hepburn。空名回空集。
Set<String> panActressNameKeys(String name) {
  final stripped = panStripActressName(name);
  if (stripped.isEmpty) return const {};
  final folded = _foldActressName(stripped);
  final keys = <String>{};
  if (folded.isNotEmpty) keys.add(folded);
  final romaji = panKanaToRomaji(folded);
  if (romaji.isNotEmpty) keys.add(romaji);
  return keys;
}

/// 本地库问询用的候选名（按优先序）：原名（剥噪声后）→ 假名
/// 折叠形 → 罗马音形。库里 cate_id 是哪种写法，命中哪种。
List<String> panActressNameCandidates(String name) {
  final stripped = panStripActressName(name);
  if (stripped.isEmpty) return const [];
  final folded = _foldActressName(stripped);
  final romaji = panKanaToRomaji(folded);
  final out = <String>[stripped];
  if (folded.isNotEmpty && folded != stripped) out.add(folded);
  if (romaji.isNotEmpty && romaji != folded && romaji != stripped) {
    out.add(romaji);
  }
  return out;
}

/// 折叠：片假名→平假名，全角 ASCII／数字→半角，去空格与符号，
/// 小写化。只留字母／数字／CJK／假名／々（佐々木这类叠字姓）。
String _foldActressName(String name) {
  final buffer = StringBuffer();
  for (final rune in name.runes) {
    var r = rune;
    // 全角 ASCII／数字 → 半角。
    if (r >= 0xFF01 && r <= 0xFF5E) r -= 0xFEE0;
    if (r == 0x3000) continue; // 全角空格不要。
    // 片假名 → 平假名（ァ–ン段整体平移；ヵヶヮ特殊处理）。
    if (r == 0x30F5) {
      r = 0x304B; // ヵ → か
    } else if (r == 0x30F6) {
      r = 0x3051; // ヶ → け
    } else if (r == 0x30EE) {
      r = 0x308F; // ヮ → わ
    } else if (r >= 0x30A1 && r <= 0x30F3) {
      r -= 0x60;
    }
    final ch = String.fromCharCode(r);
    if (RegExp(r'[a-z0-9]').hasMatch(ch)) {
      buffer.write(ch);
    } else if (r >= 0x4E00 && r <= 0x9FFF ||
        r >= 0x3400 && r <= 0x4DBF ||
        r >= 0x3040 && r <= 0x309F ||
        r == 0x3005) {
      buffer.write(ch);
    } else if (r >= 0x41 && r <= 0x5A) {
      buffer.write(ch.toLowerCase());
    }
    // 其余符号（空格／-／・／() 等）一律丢掉。
  }
  return buffer.toString();
}

/// 假名 → Hepburn 罗马音（折叠形专用：输入里只有平假名／
/// 汉字／ASCII；汉字原样保留，只转假名段）。
String panKanaToRomaji(String folded) {
  if (folded.isEmpty) return '';
  final buffer = StringBuffer();
  final runes = folded.runes.toList();
  var i = 0;
  while (i < runes.length) {
    final r = runes[i];
    final ch = String.fromCharCode(r);
    // 促音 っ／ッ：双写下一个假名的首辅音。
    if (r == 0x3063 || r == 0x30C3) {
      if (i + 1 < runes.length) {
        final next = _romajiOf(runes[i + 1], i + 1 < runes.length - 1
            ? runes[i + 2]
            : null);
        if (next != null && next.$1.isNotEmpty) buffer.write(next.$1[0]);
      }
      i++;
      continue;
    }
    // 长音 ー：重复上一个罗马音的末元音。
    if (r == 0x30FC) {
      final soFar = buffer.toString();
      final vowel = soFar.isEmpty
          ? ''
          : 'aiueo'.contains(soFar[soFar.length - 1])
              ? soFar[soFar.length - 1]
              : '';
      if (vowel.isNotEmpty) buffer.write(vowel);
      i++;
      continue;
    }
    final roma = _romajiOf(r, i + 1 < runes.length ? runes[i + 1] : null);
    if (roma != null) {
      buffer.write(roma.$1);
      i += roma.$2;
      continue;
    }
    buffer.write(ch);
    i++;
  }
  return buffer.toString();
}

/// 单个假名（＋后一个假名看拗音）→（罗马音，消耗字符数）。
/// 非假名回 null（调用方原样保留）。
(String, int)? _romajiOf(int r, int? next) {
  // 拗音：きゃ行等（第二字是小ゃゅょ）。
  if (next != null) {
    const combos = {
      0x304D: 'ky', // き
      0x3057: 'sh', // し
      0x3061: 'ch', // ち
      0x306B: 'ny', // に
      0x3072: 'hy', // ひ
      0x307F: 'my', // み
      0x308A: 'ry', // り
      0x304E: 'gy', // ぎ
      0x3058: 'j', // じ
      0x3062: 'j', // ぢ
      0x3073: 'by', // び
      0x3074: 'py', // ぴ
    };
    final head = combos[r];
    if (head != null) {
      const tails = {0x3083: 'a', 0x3085: 'u', 0x3087: 'o'};
      final tail = tails[next];
      if (tail != null) return ('$head$tail', 2);
    }
  }
  const base = {
    0x3042: 'a',
    0x3044: 'i',
    0x3046: 'u',
    0x3048: 'e',
    0x304A: 'o',
    0x304B: 'ka',
    0x304D: 'ki',
    0x304F: 'ku',
    0x3051: 'ke',
    0x3053: 'ko',
    0x304C: 'ga',
    0x304E: 'gi',
    0x3050: 'gu',
    0x3052: 'ge',
    0x3054: 'go',
    0x3055: 'sa',
    0x3057: 'shi',
    0x3059: 'su',
    0x305B: 'se',
    0x305D: 'so',
    0x3056: 'za',
    0x3058: 'ji',
    0x305A: 'zu',
    0x305C: 'ze',
    0x305E: 'zo',
    0x305F: 'ta',
    0x3061: 'chi',
    0x3064: 'tsu',
    0x3066: 'te',
    0x3068: 'to',
    0x3060: 'da',
    0x3062: 'ji',
    0x3065: 'zu',
    0x3067: 'de',
    0x3069: 'do',
    0x306A: 'na',
    0x306B: 'ni',
    0x306C: 'nu',
    0x306D: 'ne',
    0x306E: 'no',
    0x306F: 'ha',
    0x3072: 'hi',
    0x3075: 'fu',
    0x3078: 'he',
    0x307B: 'ho',
    0x3070: 'ba',
    0x3073: 'bi',
    0x3076: 'bu',
    0x3079: 'be',
    0x307C: 'bo',
    0x3071: 'pa',
    0x3074: 'pi',
    0x3077: 'pu',
    0x307A: 'pe',
    0x307D: 'po',
    0x307E: 'ma',
    0x307F: 'mi',
    0x3080: 'mu',
    0x3081: 'me',
    0x3082: 'mo',
    0x3084: 'ya',
    0x3086: 'yu',
    0x3088: 'yo',
    0x3089: 'ra',
    0x308A: 'ri',
    0x308B: 'ru',
    0x308C: 're',
    0x308D: 'ro',
    0x308F: 'wa',
    0x3092: 'wo',
    0x3093: 'n',
    0x3090: 'wi',
    0x3091: 'we',
    0x3094: 'vu',
  };
  final roma = base[r];
  if (roma == null) return null;
  return (roma, 1);
}
