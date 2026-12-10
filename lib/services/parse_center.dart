import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 解析源聚合中心（学 AkWebMaster/付费解析引流脚本的聚合逻辑，
/// 只取协议行为、代码自写、不注入、不接引流接口）：
/// - 多解析源聚合：源是接口模板（`https://<解析站>/?url={url}` 形态），
///   与解析兜底批 ParseSource 同口径（name/template/success/fail），
///   本中心在其上加按站路由、启停、冷却与导入导出；
/// - 按站路由：源可绑域名规则（精确/`*.后缀`/`*` 通用），命中专站的
///   源排在通用源前（学脚本按站分发解析接口）；
/// - 健康轮换：成功/失败记账，活源提前；连续失败进冷却期跳过，
///   冷却过后自动重试（学脚本失效源轮换淘汰）；
/// - 自动点播嗅探：解析页常需等播放器就绪，响应嗅不到直链时
///   同源短间隔重试若干次再切下一源（学脚本轮询等 video 起播）。
/// 内置清单只预置按站路由分组骨架、不硬编码活的付费解析端点
/// （域名 churn 快且属引流接口，沿用研究定版）；用户可增删、
/// 一键导入公开清单 JSON 填充模板。

const String kParseCenterSourcesKey = 'parse_center_sources_v1';

/// 解析兜底批的源表键：中心表为空时从它迁移，用户已加的源不丢。
const String kParseFallbackSourcesKey = 'parse_fallback_sources_v1';

const Duration kParseCenterTimeout = Duration(seconds: 8);

/// 连续失败达到此数进冷却。
const int kParseCenterCooldownAfter = 3;
const Duration kParseCenterCooldown = Duration(minutes: 30);

/// 自动点播嗅探：同源最多请求次数与间隔。
const int kParseCenterSniffRetries = 3;
const Duration kParseCenterSniffInterval = Duration(seconds: 2);

class ParseCenterSource {
  const ParseCenterSource({
    required this.name,
    required this.template,
    this.sites = const ['*'],
    this.enabled = true,
    this.builtin = false,
    this.success = 0,
    this.fail = 0,
    this.consecutiveFail = 0,
    this.cooldownUntilMs = 0,
  });

  final String name;

  /// 接口模板，含 `{url}` 占位或以 `url=` 结尾待拼接；空=待填充骨架。
  final String template;

  /// 按站路由规则：精确域名、`*.后缀`、`*` 通用。
  final List<String> sites;
  final bool enabled;

  /// 内置骨架条目（可删、可改模板填充后启用）。
  final bool builtin;
  final int success;
  final int fail;
  final int consecutiveFail;
  final int cooldownUntilMs;

  int get health => success - fail;
  bool get usable => enabled && template.trim().isNotEmpty;
  bool inCooldown(int nowMs) => cooldownUntilMs > nowMs;

  /// 路由匹配分：专站精确 3、`*.后缀` 2、通用 1、不命中 0。
  int routeScore(String host) {
    var best = 0;
    for (final raw in sites) {
      final rule = raw.trim().toLowerCase();
      if (rule.isEmpty) continue;
      if (rule == '*') {
        if (best < 1) best = 1;
      } else if (rule.startsWith('*.')) {
        final suffix = rule.substring(1); // .example.com
        if (host == rule.substring(2) || host.endsWith(suffix)) {
          if (best < 2) best = 2;
        }
      } else if (host == rule || host.endsWith('.$rule')) {
        return 3;
      }
    }
    return best;
  }

  ParseCenterSource copyWith({
    String? name,
    String? template,
    List<String>? sites,
    bool? enabled,
    int? success,
    int? fail,
    int? consecutiveFail,
    int? cooldownUntilMs,
  }) => ParseCenterSource(
    name: name ?? this.name,
    template: template ?? this.template,
    sites: sites ?? this.sites,
    enabled: enabled ?? this.enabled,
    builtin: builtin,
    success: success ?? this.success,
    fail: fail ?? this.fail,
    consecutiveFail: consecutiveFail ?? this.consecutiveFail,
    cooldownUntilMs: cooldownUntilMs ?? this.cooldownUntilMs,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'template': template,
    'sites': sites,
    'enabled': enabled,
    'builtin': builtin,
    'success': success,
    'fail': fail,
    'consecutiveFail': consecutiveFail,
    'cooldownUntilMs': cooldownUntilMs,
  };

  /// 兼容兜底批 ParseSource 形态（只有 name/template/success/fail）。
  static ParseCenterSource? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = (raw['name'] ?? '').toString().trim();
    final template = (raw['template'] ?? '').toString().trim();
    if (name.isEmpty && template.isEmpty) return null;
    final sitesRaw = raw['sites'];
    return ParseCenterSource(
      name: name.isEmpty ? template : name,
      template: template,
      sites: sitesRaw is List
          ? [for (final s in sitesRaw) s.toString()]
          : const ['*'],
      enabled: raw['enabled'] != false,
      builtin: raw['builtin'] == true,
      success: int.tryParse('${raw['success'] ?? 0}') ?? 0,
      fail: int.tryParse('${raw['fail'] ?? 0}') ?? 0,
      consecutiveFail: int.tryParse('${raw['consecutiveFail'] ?? 0}') ?? 0,
      cooldownUntilMs: int.tryParse('${raw['cooldownUntilMs'] ?? 0}') ?? 0,
    );
  }
}

/// 内置按站路由骨架：分组与域名规则预置，模板待用户填充/导入。
/// 覆盖付费引流脚本常聚合的站类，路由口径与脚本按站分发一致。
const List<ParseCenterSource> kParseCenterBuiltinSkeleton = [
  ParseCenterSource(
    name: '通用解析（待填模板）',
    template: '',
    sites: ['*'],
    enabled: false,
    builtin: true,
  ),
  ParseCenterSource(
    name: '影视站解析（待填模板）',
    template: '',
    sites: ['*.iqiyi.com', '*.v.qq.com', '*.youku.com', '*.mgtv.com'],
    enabled: false,
    builtin: true,
  ),
  ParseCenterSource(
    name: '短剧付费解析（待填模板）',
    template: '',
    sites: ['*'],
    enabled: false,
    builtin: true,
  ),
  ParseCenterSource(
    name: '短视频/社区解析（待填模板）',
    template: '',
    sites: ['*.bilibili.com', '*.douyin.com'],
    enabled: false,
    builtin: true,
  ),
];

/// 模板 + 原页地址 → 解析请求地址（与兜底批 buildParseUrl 同口径）。
String buildParseCenterUrl(String template, String pageUrl) {
  final encoded = Uri.encodeComponent(pageUrl);
  if (template.contains('{url}')) {
    return template.replaceAll('{url}', encoded);
  }
  return '$template$encoded';
}

final RegExp _streamRe = RegExp(
  r'''https?://[^\s"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?''',
  caseSensitive: false,
);

/// 嗅探直链：解 `\/`/`&amp;` 转义，m3u8 优先（与兜底批同口径）。
String sniffParseCenterStream(String body) {
  if (body.isEmpty) return '';
  final text = body.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
  var firstMp4 = '';
  for (final match in _streamRe.allMatches(text)) {
    final url = match.group(0)!;
    if (url.toLowerCase().contains('.m3u8')) return url;
    if (firstMp4.isEmpty) firstMp4 = url;
  }
  return firstMp4;
}

/// 路由+健康排序：可用源中，冷却中的沉底；先按路由分降序，
/// 再按健康度降序，同分保持原序（稳定）。
List<ParseCenterSource> routeParseCenterSources(
  List<ParseCenterSource> sources,
  String pageUrl, {
  required int nowMs,
}) {
  final host = (Uri.tryParse(pageUrl)?.host ?? '').toLowerCase();
  final indexed = <(int, ParseCenterSource, int)>[
    for (var i = 0; i < sources.length; i++)
      if (sources[i].usable && sources[i].routeScore(host) > 0)
        (i, sources[i], sources[i].routeScore(host)),
  ];
  indexed.sort((a, b) {
    final aCool = a.$2.inCooldown(nowMs) ? 1 : 0;
    final bCool = b.$2.inCooldown(nowMs) ? 1 : 0;
    if (aCool != bCool) return aCool.compareTo(bCool);
    if (a.$3 != b.$3) return b.$3.compareTo(a.$3);
    final byHealth = b.$2.health.compareTo(a.$2.health);
    return byHealth != 0 ? byHealth : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 导入公开清单 JSON（数组，或 {sources:[...]} 包裹）；
/// 与现有按 template 去重，返回合并后全表。
List<ParseCenterSource> importParseCenterSources(
  List<ParseCenterSource> existing,
  String jsonText,
) {
  final decoded = jsonDecode(jsonText);
  final list = decoded is List
      ? decoded
      : (decoded is Map && decoded['sources'] is List
            ? decoded['sources'] as List
            : const []);
  final byTemplate = {for (final s in existing) s.template: s};
  final out = [...existing];
  for (final entry in list) {
    final source = ParseCenterSource.fromJson(entry);
    if (source == null || source.template.isEmpty) continue;
    if (byTemplate.containsKey(source.template)) continue;
    byTemplate[source.template] = source;
    out.add(source);
  }
  return out;
}

typedef ParseCenterFetcher = Future<String> Function(String url);

Future<String> _defaultFetcher(String url) async {
  final response = await http.get(
    Uri.parse(url),
    headers: const {
      'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
    },
  );
  if (response.statusCode < 200 || response.statusCode >= 400) {
    throw StateError('解析源回 ${response.statusCode}');
  }
  return response.body;
}

class ParseCenterStore {
  ParseCenterStore({
    Future<SharedPreferences> Function()? prefsFactory,
    ParseCenterFetcher? fetcher,
    this.timeout = kParseCenterTimeout,
    this.sniffRetries = kParseCenterSniffRetries,
    this.sniffInterval = kParseCenterSniffInterval,
    int Function()? nowMs,
  }) : _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
       _fetcher = fetcher ?? _defaultFetcher,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static final ParseCenterStore instance = ParseCenterStore();

  final Future<SharedPreferences> Function() _prefsFactory;
  final ParseCenterFetcher _fetcher;
  final int Function() _nowMs;
  final Duration timeout;
  final int sniffRetries;
  final Duration sniffInterval;

  /// 读表：中心表优先；为空时迁移兜底批源表；再为空给内置骨架。
  Future<List<ParseCenterSource>> load() async {
    final prefs = await _prefsFactory();
    final raw = prefs.getString(kParseCenterSourcesKey);
    final parsed = _parseList(raw);
    if (parsed.isNotEmpty) return parsed;
    final migrated = _parseList(prefs.getString(kParseFallbackSourcesKey));
    if (migrated.isNotEmpty) return migrated;
    return kParseCenterBuiltinSkeleton;
  }

  List<ParseCenterSource> _parseList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (ParseCenterSource.fromJson(entry) case final s?) s,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(List<ParseCenterSource> sources) async {
    final prefs = await _prefsFactory();
    await prefs.setString(
      kParseCenterSourcesKey,
      jsonEncode([for (final s in sources) s.toJson()]),
    );
  }

  String exportJson(List<ParseCenterSource> sources) =>
      const JsonEncoder.withIndent('  ')
          .convert([for (final s in sources) s.toJson()]);

  /// 聚合解析 [pageUrl]：按站路由+健康轮换逐源请求，
  /// 同源自动点播嗅探重试；嗅到直链记成功清冷却，
  /// 失败记账、连败达阈进冷却；全失败回空串（调用方回原错误）。
  Future<String> resolve(String pageUrl) async {
    // 磁力链也能当解析入参（磁力云播放兜底腿把磁力当 {url} 填进
    // 解析模板）；其余非 http 入参仍拒绝。
    final lower = pageUrl.trim().toLowerCase();
    if (!pageUrl.startsWith('http') && !lower.startsWith('magnet:')) {
      return '';
    }
    final sources = await load();
    final ordered = routeParseCenterSources(sources, pageUrl, nowMs: _nowMs());
    if (ordered.isEmpty) return '';
    final updated = {for (final s in sources) s.template: s};
    var result = '';
    for (final source in ordered) {
      if (source.inCooldown(_nowMs())) continue;
      var url = '';
      for (var attempt = 0; attempt < sniffRetries && url.isEmpty; attempt++) {
        if (attempt > 0 && sniffInterval > Duration.zero) {
          await Future<void>.delayed(sniffInterval);
        }
        try {
          final body = await _fetcher(
            buildParseCenterUrl(source.template, pageUrl),
          ).timeout(timeout);
          url = sniffParseCenterStream(body);
        } catch (_) {
          break; // 请求层失败不重试，直接切下一源
        }
      }
      if (url.isNotEmpty) {
        updated[source.template] = source.copyWith(
          success: source.success + 1,
          consecutiveFail: 0,
          cooldownUntilMs: 0,
        );
        result = url;
        break;
      }
      final consecutive = source.consecutiveFail + 1;
      updated[source.template] = source.copyWith(
        fail: source.fail + 1,
        consecutiveFail: consecutive,
        cooldownUntilMs: consecutive >= kParseCenterCooldownAfter
            ? _nowMs() + kParseCenterCooldown.inMilliseconds
            : source.cooldownUntilMs,
      );
    }
    await save([for (final s in sources) updated[s.template] ?? s]);
    return result;
  }
}
