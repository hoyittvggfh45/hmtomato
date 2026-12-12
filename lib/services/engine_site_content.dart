import 'dart:convert';

import 'drama_playback.dart';
import 'local_media_proxy.dart';
import 'maccms_play_page.dart';
import 'player_tracks.dart';
import 'drama_site_content.dart';
import 'drama_sites.dart';
import 'jar_bridge.dart';
import 'js_bridge.dart';
import 'js_catvod_runtime.dart';
import 'js_spider_package.dart';
import 'js_xptv_runtime.dart';
import 'py_bridge.dart';
import 'shell_proxy_url.dart';

String _text(Object? value) => '${value ?? ''}'.trim();

int _pageInt(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(_text(value)) ?? 0;
}

List<Map<String, dynamic>> _rows(Object? value) {
  if (value is! List) return const [];
  return [
    for (final row in value)
      if (row is Map) Map<String, dynamic>.from(row),
  ];
}

List<DramaSiteCategory> parseTvboxCategories(Map<String, dynamic> home) {
  final categories = <DramaSiteCategory>[];
  for (final row in _rows(home['class'])) {
    final id = _text(row['type_id']);
    final name = _text(row['type_name']);
    if (id.isEmpty || name.isEmpty) continue;
    categories.add(DramaSiteCategory(id, name));
  }
  if (categories.isEmpty) {
    return const [DramaSiteCategory('all', '全部')];
  }
  return categories;
}

/// TVBox/py/Java 列表项映射。分类标签字段优先级：
/// `type_name` > `category` > `vod_class` > `vod_type_name`/`typeName`
/// （蜘蛛写任一即可，推荐写 `type_name`，与 class 表同名）。
/// folder 目录卡认 `kind=folder` 或 `vod_tag=folder`，下钻 id 认
/// `folder_id`/`drill_id`/`folderId`，缺失回落 vod_id 本身。
/// 封面老式头后缀（`@Referer=` 等）拆进 picHeaders、地址剥干净，
/// 不再把后缀原样当 URL 请求（女优封面大面积占位根因之一）。
List<DramaSiteItem> parseTvboxItems(Map<String, dynamic> json) {
  final items = <DramaSiteItem>[];
  for (final row in _rows(json['list'])) {
    final id = _text(row['vod_id']);
    if (id.isEmpty) continue;
    final pic = splitHikerPicSuffix(_text(row['vod_pic']));
    final rawKind = _text(row['kind']).isNotEmpty
        ? _text(row['kind'])
        : _text(row['vod_tag']);
    final kind = rawKind == 'folder' ? 'folder' : '';
    var folderId = _text(row['folder_id']);
    if (folderId.isEmpty) folderId = _text(row['drill_id']);
    if (folderId.isEmpty) folderId = _text(row['folderId']);
    if (folderId.isEmpty && kind == 'folder') folderId = id;
    var category = _text(row['type_name']);
    if (category.isEmpty) category = _text(row['category']);
    if (category.isEmpty) category = _text(row['vod_class']);
    if (category.isEmpty) category = _text(row['vod_type_name']);
    if (category.isEmpty) category = _text(row['typeName']);
    items.add(
      DramaSiteItem(
        id: id,
        title: _text(row['vod_name']),
        cover: pic.url,
        remark: _text(row['vod_remarks']),
        picHeaders: pic.headers,
        kind: kind,
        folderId: folderId,
        category: category,
      ),
    );
  }
  return items;
}

DramaSiteCatalogPage parseTvboxCatalog(Map<String, dynamic> json) {
  final items = parseTvboxItems(json);
  final page = _pageInt(json['page']);
  final pageCount = _pageInt(json['pagecount']);
  // pagecount 缺失/为 0 = 总页数未知（AV研究院等 py 源回 0）：本页有货
  // 就允许翻下一页，空页自然停，与 XPTV 口径一致；有真实总页数才按
  // page<pagecount 收口。
  final hasMore =
      items.isNotEmpty && (pageCount <= 0 || page < pageCount);
  return DramaSiteCatalogPage(items: items, hasMore: hasMore);
}

/// 详情扩展字段键名归一：TVBox/MacCMS 回包用 vod_ 前缀长键，页面只读
/// 短键（actor/category/tags/year/area/remarks 等），不归一则分类标签、
/// 演员恒空、推荐同分类匹配失效。这里只改名不造值：原 vod_ 键保留，
/// 已有短键优先不覆盖；vod_class 与 vod_tag 同映射 tags，先到者占位。
Map<String, String> normalizeTvboxDetailExtra(Map<String, String> extra) {
  const aliases = <String, String>{
    'vod_actor': 'actor',
    'vod_actress': 'actress',
    'vod_director': 'director',
    'vod_year': 'year',
    'vod_area': 'area',
    'vod_remarks': 'remarks',
    'vod_lang': 'lang',
    'vod_score': 'score',
    'vod_play_from': 'play_from',
    'vod_type_name': 'category',
    'vod_class': 'tags',
    'vod_tag': 'tags',
  };
  final result = Map<String, String>.from(extra);
  for (final entry in extra.entries) {
    final shortKey = aliases[entry.key];
    if (shortKey == null || entry.value.isEmpty) continue;
    result.putIfAbsent(shortKey, () => entry.value);
  }
  return result;
}

DramaSiteDetail parseTvboxDetail(Map<String, dynamic> json) {
  final rows = _rows(json['list']);
  if (rows.isEmpty) {
    throw StateError('详情为空');
  }
  final row = rows.first;
  final vodId = _text(row['vod_id']);
  final title = _text(row['vod_name']);
  final cover = _text(row['vod_pic']);
  final flags = _text(row['vod_play_from']).split('\$\$\$');
  final groups = _text(row['vod_play_url']).split('\$\$\$');
  final episodes = <DramaSiteEpisode>[];
  for (var g = 0; g < groups.length; g++) {
    final group = groups[g].trim();
    if (group.isEmpty) continue;
    final flag = g < flags.length ? flags[g].trim() : '';
    for (final part in group.split('#')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      final dollar = trimmed.indexOf('\$');
      final name = dollar < 0 ? trimmed : trimmed.substring(0, dollar);
      final playId = dollar < 0 ? trimmed : trimmed.substring(dollar + 1);
      if (playId.isEmpty) continue;
      episodes.add(
        DramaSiteEpisode(
          videoId: '$flag\u0001$playId',
          title: groups.length > 1 && flag.isNotEmpty
              ? '$flag-$name'
              : name,
          seriesId: vodId,
        ),
      );
    }
  }
  final extra = <String, String>{};
  for (final entry in row.entries) {
    final key = entry.key.toString();
    if (const {
      'vod_id',
      'vod_name',
      'vod_pic',
      'vod_content',
      'vod_play_url',
      'stills',
      'vod_stills',
      'vod_pic_screenshot',
    }.contains(key)) {
      continue;
    }
    final value = _text(entry.value);
    if (value.isNotEmpty) extra[key] = value;
  }
  return DramaSiteDetail(
    id: vodId,
    title: title,
    cover: cover,
    synopsis: _text(row['vod_content']),
    extra: normalizeTvboxDetailExtra(extra),
    stills: parseDetailStills(
      row['stills'] ?? row['vod_stills'] ?? row['vod_pic_screenshot'],
    ),
    episodes: episodes,
  );
}

/// 蜘蛛本地代理回包（py host 的 proxy 动作与 jar 的 jarProxy 共用此形）：
/// {status, mime, bodyBase64, headers?}。base64 解不开时如实抛错。
LocalProxyResponse parseLocalProxyResponse(Map<String, dynamic> json) {
  final encoded = _text(json['bodyBase64']);
  List<int> body;
  try {
    body = base64Decode(encoded);
  } catch (_) {
    throw StateError('本地代理回包的 bodyBase64 解不开');
  }
  final headers = <String, String>{};
  final headerRaw = json['headers'];
  if (headerRaw is Map) {
    for (final entry in headerRaw.entries) {
      headers[entry.key.toString()] = entry.value.toString();
    }
  }
  return LocalProxyResponse(
    status: int.tryParse(_text(json['status'])) ?? 200,
    mime: _text(json['mime']),
    body: body,
    headers: headers,
  );
}

/// 播放地址多候选（同步批 A2 核查补缺）：playerContent 的 url 除
/// 字符串外，TVBox 约定里还有数组形态——[名, 址, 名, 址…] 成对、
/// 纯地址列表、或 [{name, url}…] 对象列表。此前 _text 会把数组
/// 拼成 "[名, 址, …]" 的垃圾串直接播不了，这里归一成候选列表：
/// 第一条作主址，其余作 variants（与换变体/回退链的候选同路）。
List<({String name, String url})> playUrlCandidates(Object? raw) {
  if (raw is! List) return const [];
  final objects = <({String name, String url})>[];
  final strings = <String>[];
  for (final entry in raw) {
    if (entry is Map) {
      final url = _text(
        entry['url'] ?? entry['v'] ?? entry['src'] ?? entry['address'],
      );
      if (url.isEmpty) continue;
      final name = _text(entry['name'] ?? entry['n'] ?? entry['title']);
      objects.add((name: name, url: url));
    } else {
      final text = _text(entry);
      if (text.isNotEmpty) strings.add(text);
    }
  }
  if (objects.isNotEmpty) {
    return <({String name, String url})>[
      for (var i = 0; i < objects.length; i++)
        (
          name: objects[i].name.isEmpty ? '线路${i + 1}' : objects[i].name,
          url: objects[i].url,
        ),
    ];
  }
  if (strings.isEmpty) return const [];
  bool looksLikeUrl(String text) => text.contains('://');
  final urlsOnly = strings.every(looksLikeUrl);
  final paired = strings.length >= 2 &&
      strings.length.isEven &&
      <int>[for (var i = 1; i < strings.length; i += 2) i].every(
        (i) => looksLikeUrl(strings[i]),
      );
  if (urlsOnly) {
    return <({String name, String url})>[
      for (var i = 0; i < strings.length; i++)
        (name: '线路${i + 1}', url: strings[i]),
    ];
  }
  if (paired) {
    return <({String name, String url})>[
      for (var i = 0; i < strings.length; i += 2)
        (name: strings[i], url: strings[i + 1]),
    ];
  }
  // 形状不明时只取像地址的串，宁少勿错。
  final urls = strings.where(looksLikeUrl).toList();
  return <({String name, String url})>[
    for (var i = 0; i < urls.length; i++) (name: '线路${i + 1}', url: urls[i]),
  ];
}

DramaPlaySource parseTvboxPlay(Map<String, dynamic> json) {
  final parse = _text(json['parse']);
  if (parse == '1') {
    throw StateError('该集需要壳解析，当前播放合同只支持直链');
  }
  final headers = <String, String>{};
  final headerRaw = json['header'];
  if (headerRaw is Map) {
    for (final entry in headerRaw.entries) {
      headers[entry.key.toString()] = entry.value.toString();
    }
  }
  final rawUrl = json['url'];
  var url = '';
  var variants = const <DramaPlayVariant>[];
  if (rawUrl is List) {
    final candidates = playUrlCandidates(rawUrl);
    if (candidates.isNotEmpty) {
      url = candidates.first.url;
      variants = <DramaPlayVariant>[
        for (var i = 1; i < candidates.length; i++)
          DramaPlayVariant(name: candidates[i].name, url: candidates[i].url),
      ];
    }
  } else {
    url = _text(rawUrl);
  }
  if (url.isEmpty) {
    throw StateError('该集没有可播地址');
  }
  return DramaPlaySource(
    url: url,
    headers: headers,
    variants: variants,
    // 外挂字幕（A8）：playerContent 的 subs 在此归一，全引擎站共用。
    subs: parseExternalSubtitles(json['subs']),
  );
}

/// parseTvboxPlay + 解析兜底：parse=1/空址且有原播放页地址时，
/// 苹果CMS 播放页先走 player_aaaa 直解（VIP 页封面反推探测），
/// 再按用户自加解析源轮换嗅探直链；全失败回原错误。
/// 蜘蛛回的地址本身是苹果CMS 播放页时同样直解，解不出保留原址。
Future<DramaPlaySource> parseTvboxPlayResolved(
  Map<String, dynamic> json, {
  String pageUrl = '',
}) async {
  final cover = _text(json['pic']);
  try {
    final source = parseTvboxPlay(json);
    if (isMacCmsPlayUrl(source.url)) {
      final url = await resolveMacCmsPlayPage(source.url, coverUrl: cover);
      if (url.isNotEmpty) {
        return DramaPlaySource(
          url: url,
          headers: source.headers,
          variants: source.variants,
          subs: source.subs,
        );
      }
    }
    return source;
  } on StateError {
    final candidate = pageUrl.startsWith('http')
        ? pageUrl
        : _text(json['url']).startsWith('http')
        ? _text(json['url'])
        : '';
    if (candidate.isEmpty) rethrow;
    if (isMacCmsPlayUrl(candidate)) {
      final url = await resolveMacCmsPlayPage(candidate, coverUrl: cover);
      if (url.isNotEmpty) return DramaPlaySource(url: url);
    }
    rethrow;
  }
}

class PySiteContentClient extends DramaSiteContentClient
    implements LocalProxyCapable {
  PySiteContentClient(this.pyPath, {this.ext = ''});

  final String pyPath;
  final String ext;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> request) =>
      PyBridge.call(pyPath, {...request, 'extend': ext});

  /// 首页分类/列表缓存（12.95 py 加载失败韧性）：catalog 连接被
  /// 远端断开时先重试一轮，仍失败回退首页缓存列表不整页报错；
  /// 分类取不到回退上次分类。真死的站由源检测判死口径处理，
  /// 这里只兜瞬时抖动。
  static final Map<String, List<DramaSiteCategory>> _categoryCache = {};
  static final Map<String, List<DramaSiteItem>> _homeItemCache = {};

  @override
  Future<List<DramaSiteCategory>> categories() async {
    try {
      final home = await _call({'action': 'categories'});
      final categories = parseTvboxCategories(home);
      _categoryCache[pyPath] = categories;
      final items = parseTvboxItems(home);
      if (items.isNotEmpty) _homeItemCache[pyPath] = items;
      return categories;
    } catch (_) {
      final cached = _categoryCache[pyPath];
      if (cached != null && cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final json = await _call({
          'action': 'catalog',
          'category': categoryId == 'all' ? '' : categoryId,
          'page': page,
        });
        final result = parseTvboxCatalog(json);
        if (page == 1 && result.items.isNotEmpty) {
          _homeItemCache[pyPath] = result.items;
        }
        return result;
      } catch (error) {
        lastError = error;
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 600));
        }
      }
    }
    final cached = _homeItemCache[pyPath];
    if (page == 1 && cached != null && cached.isNotEmpty) {
      return DramaSiteCatalogPage(items: cached, hasMore: false);
    }
    throw lastError ?? StateError('列表加载失败');
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    final json = await _call({'action': 'detail', 'vodId': seriesId});
    return parseTvboxDetail(json);
  }

  @override
  Future<List<DramaSiteItem>> search(String query) async {
    final json = await _call({'action': 'search', 'query': query, 'page': 1});
    return parseTvboxItems(json);
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final parts = episode.videoId.split('\u0001');
    if (parts.length < 2) {
      throw StateError('选集缺少播放线路信息');
    }
    final playId = parts.sublist(1).join('\u0001');
    final json = await _call({
      'action': 'resolve',
      'flag': parts[0],
      'playId': playId,
    });
    return parseTvboxPlayResolved(json, pageUrl: playId);
  }

  @override
  Future<LocalProxyResponse?> localProxy(Uri uri) async {
    final json = await _call({'action': 'proxy', 'param': uri.queryParameters});
    return parseLocalProxyResponse(json);
  }
}

class JsSiteContentClient extends DramaSiteContentClient
    implements LocalProxyCapable {
  JsSiteContentClient(
    this.script, {
    this.siteKey = '',
    this.form = JsSpiderForm.classic,
  });

  final String script;

  /// 路由型接口里挑哪个站（`meta.key`）。经典蜘蛛为空串。
  final String siteKey;

  final JsSpiderForm form;

  bool get _serverForm => form == JsSpiderForm.catvodServer;

  bool get _xptvForm => form == JsSpiderForm.xptv;

  // ---- XPTV 单站蜘蛛映射 ----
  // getConfig.tabs 即分类，tab.ext 须原样回传 getCards：ext 编进
  // categoryId（base64url JSON），无状态跨页。卡片 ext 同理编进
  // vod_id 回传 getTracks，track ext 编进 playId 回传 getPlayinfo。
  static String _xptvEncode(Object? value) =>
      'xptv:${base64Url.encode(utf8.encode(jsonEncode(value ?? const {})))}';

  static Map<String, dynamic> _xptvDecode(String text) {
    if (!text.startsWith('xptv:')) return const {};
    try {
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(text.substring(5))),
      );
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return const {};
  }

  Future<Map<String, dynamic>> _xptv(
    String action, [
    Map<String, dynamic> ext = const {},
  ]) => callXptvSpider(script: script, action: action, ext: ext);

  /// getCards/search 的卡片表归一：vod_id 换成 ext 编码（详情回传用），
  /// 其余字段与 TVBox 列表同名直接走 parseTvboxItems。
  Map<String, dynamic> _xptvCardsJson(Map<String, dynamic> json) {
    final rows = _rows(json['list']);
    return {
      'list': [
        for (final row in rows)
          {
            ...row,
            'vod_id': _xptvEncode({
              'vod_id': _text(row['vod_id']),
              'vod_name': _text(row['vod_name']),
              'vod_pic': _text(row['vod_pic']),
              'ext': row['ext'],
            }),
          },
      ],
    };
  }

  bool _inited = false;

  /// 路由型接口按 TVBox 协议先打一次 `/init`（不少包在里面做鉴权/预热），
  /// 失败不算致命——直接往下走，真取不到数再报。
  Future<void> _ensureInit() async {
    if (!_serverForm || _inited) return;
    _inited = true;
    try {
      await _route('/init', const {});
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _route(
    String path,
    Map<String, dynamic> body,
  ) async {
    return callCatVodRoute(
      script: script,
      siteKey: siteKey,
      route: path,
      body: body,
    );
  }

  @override
  Future<List<DramaSiteCategory>> categories() async {
    if (_xptvForm) {
      final config = await _xptv('getConfig');
      final cats = [
        for (final tab in xptvCategories(config))
          if (_text(tab['name']).isNotEmpty)
            DramaSiteCategory(_xptvEncode(tab['ext']), _text(tab['name'])),
      ];
      return cats.isEmpty ? const [DramaSiteCategory('all', '全部')] : cats;
    }
    if (_serverForm) {
      await _ensureInit();
      return parseTvboxCategories(await _route('/home', const {}));
    }
    final home = await JsBridge.run(script: script, operation: 'home');
    return parseTvboxCategories(home);
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    if (_xptvForm) {
      final ext = _xptvDecode(categoryId);
      final json = await _xptv('getCards', {...ext, 'page': page});
      final items = parseTvboxItems(_xptvCardsJson(json));
      // XPTV 不回 pagecount：本页有货就允许翻下一页，空页自然停。
      return DramaSiteCatalogPage(items: items, hasMore: items.isNotEmpty);
    }
    if (_serverForm) {
      await _ensureInit();
      return parseTvboxCatalog(
        await _route('/category', {
          'id': categoryId == 'all' ? '' : categoryId,
          'page': '$page',
          'filters': const <String, String>{},
        }),
      );
    }
    final json = await JsBridge.run(
      script: script,
      operation: 'category',
      tid: categoryId == 'all' ? '' : categoryId,
      page: page,
    );
    return parseTvboxCatalog(json);
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    if (_xptvForm) {
      final card = _xptvDecode(seriesId);
      final ext = card['ext'];
      final json = await _xptv(
        'getTracks',
        ext is Map ? Map<String, dynamic>.from(ext) : const {},
      );
      final flags = <String>[];
      final groups = <String>[];
      for (final group in _rows(json['list'])) {
        final tracks = _rows(group['tracks']);
        if (tracks.isEmpty) continue;
        flags.add(_text(group['title']).isEmpty ? '播放' : _text(group['title']));
        groups.add(
          [
            for (final track in tracks)
              '${_text(track['name']).isEmpty ? '播放' : _text(track['name'])}\$'
                  '${_xptvEncode({'ext': track['ext'], 'pan': _text(track['pan'])})}',
          ].join('#'),
        );
      }
      if (groups.isEmpty) {
        throw StateError('XPTV 蜘蛛详情没有线路（getTracks 回空）');
      }
      return parseTvboxDetail({
        'list': [
          {
            'vod_id': seriesId,
            'vod_name': _text(card['vod_name']),
            'vod_pic': _text(card['vod_pic']),
            'vod_play_from': flags.join('\$\$\$'),
            'vod_play_url': groups.join('\$\$\$'),
          },
        ],
      });
    }
    if (_serverForm) {
      await _ensureInit();
      try {
        return parseTvboxDetail(
          await _route('/detail', {
            'id': [seriesId],
          }),
        );
      } catch (_) {
        // 打包型猫源（XPTV bundle 的 jable 等）detail 入参认字符串 id，
        // 数组形态直接抛错：换字符串再试一次，两次都失败抛第二次的诊断。
        return parseTvboxDetail(await _route('/detail', {'id': seriesId}));
      }
    }
    final json = await JsBridge.run(
      script: script,
      operation: 'detail',
      vodId: seriesId,
    );
    return parseTvboxDetail(json);
  }

  @override
  Future<List<DramaSiteItem>> search(String query) async {
    if (_xptvForm) {
      final json = await _xptv('search', {'text': query, 'page': 1});
      return parseTvboxItems(_xptvCardsJson(json));
    }
    if (_serverForm) {
      await _ensureInit();
      return parseTvboxItems(
        await _route('/search', {'wd': query, 'page': '1'}),
      );
    }
    final json = await JsBridge.run(
      script: script,
      operation: 'search',
      query: query,
      page: 1,
    );
    return parseTvboxItems(json);
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final parts = episode.videoId.split('\u0001');
    if (parts.length < 2) {
      throw StateError('选集缺少播放线路信息');
    }
    final playId = parts.sublist(1).join('\u0001');
    if (_xptvForm) {
      final track = _xptvDecode(playId);
      final pan = _text(track['pan']);
      if (pan.isNotEmpty) {
        throw StateError('该集是网盘分享链接，不走直链播放：$pan');
      }
      final ext = track['ext'];
      final json = await _xptv(
        'getPlayinfo',
        ext is Map ? Map<String, dynamic>.from(ext) : const {},
      );
      final urls = json['urls'];
      final headersRaw = json['headers'];
      return parseTvboxPlay({
        'url': urls is List ? urls : _text(urls),
        'header': headersRaw is List && headersRaw.isNotEmpty
            ? headersRaw.first
            : headersRaw,
      });
    }
    if (_serverForm) {
      await _ensureInit();
      return parseTvboxPlay(
        await _route('/play', {'flag': parts[0], 'id': playId}),
      );
    }
    final json = await JsBridge.run(
      script: script,
      operation: 'player',
      flag: parts[0],
      playId: playId,
    );
    return parseTvboxPlayResolved(json, pageUrl: playId);
  }

  @override
  Future<LocalProxyResponse?> localProxy(Uri uri) async {
    // 路由型接口的本地代理是 `app.get('/proxy/:a/:b/…')` 那种路径参数
    // 形态，壳这边还没有对应的转接口径：如实回「未实现」，不拿空包糊弄。
    if (_serverForm || _xptvForm) return null;
    Map<String, dynamic> json;
    try {
      json = await JsBridge.run(
        script: script,
        operation: 'proxy',
        params: uri.queryParameters,
      );
    } on StateError catch (error) {
      // 脚本根本没定义 localProxy：按“未实现”回空，让调用方
      // （drama_site_play 的会话转接）报统一的未实现错误，
      // 而不是把引擎的缺函数报错当成代理执行失败。
      if (error.message.contains('does not provide localProxy')) {
        return null;
      }
      rethrow;
    }
    return parseLocalProxyResponse(json);
  }
}

class JarSiteContentClient extends DramaSiteContentClient
    implements LocalProxyCapable {
  JarSiteContentClient(this.spec);

  final JarSiteSpec spec;

  @override
  Future<List<DramaSiteCategory>> categories() async {
    final home = await JarBridge.callJson(spec, 'homeContent', {
      'filter': true,
    });
    return parseTvboxCategories(home);
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    if (categoryId == 'all') {
      final json = await JarBridge.callJson(spec, 'homeVideoContent');
      return DramaSiteCatalogPage(items: parseTvboxItems(json), hasMore: false);
    }
    final json = await JarBridge.callJson(spec, 'categoryContent', {
      'tid': categoryId,
      'pg': '$page',
      'filter': true,
      'extend': <String, dynamic>{},
    });
    return parseTvboxCatalog(json);
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    final json = await JarBridge.callJson(spec, 'detailContent', {
      'ids': [seriesId],
    });
    return parseTvboxDetail(json);
  }

  @override
  Future<List<DramaSiteItem>> search(String query) async {
    final json = await JarBridge.callJson(spec, 'searchContent', {
      'key': query,
      'quick': false,
      'pg': '1',
    });
    return parseTvboxItems(json);
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    final parts = episode.videoId.split('\u0001');
    if (parts.length < 2) {
      throw StateError('选集缺少播放线路信息');
    }
    final playId = parts.sublist(1).join('\u0001');
    final json = await JarBridge.callJson(spec, 'playerContent', {
      'flag': parts[0],
      'id': playId,
      'vipFlags': <String>[],
    });
    return parseTvboxPlayResolved(json, pageUrl: playId);
  }

  @override
  Future<LocalProxyResponse?> localProxy(Uri uri) async {
    final json = await JarBridge.jarProxy(spec, uri.queryParameters);
    return parseLocalProxyResponse(json);
  }
}
