import '../shell_only.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import '../../hiker/haikuo_store.dart';
import '../builtin_core_mode.dart';
import '../builtin_site_modules.dart';
import '../egress_http.dart';
import '../enc_plugin_store.dart';
import '../idj_plugin_store.dart';
import '../jar_bridge.dart';
import '../site_library.dart';
import '../source_registry.dart';
import 'fxp_package.dart';

/// 市场下载统一走 Dart 出口工厂（内置代理一期）：索引与包下载都
/// 经当前出口（手动＞系统＞直连），每次新建、用完即关。
Future<http.Response> _marketGet(Uri url, {required Duration timeout}) async {
  final client = EgressHttp.createClient();
  try {
    return await client.get(url).timeout(timeout);
  } finally {
    client.close();
  }
}

/// 插件市场（鸿蒙口径的市场界面 + 凡人自己的落地方式）。
///
/// 市场索引只有一个来源：凡人/火蚁共用的 apk 插件仓库
/// `fanren-apk-plugins`，条目是 FXPK（fxp1）包或 `.idjplugin` 文本包。
/// 安装不另起运行时——把包里的载荷翻译成本树已有的东西：
///
/// - py 载荷（`assets/stations/py/*.py`）→ [SourceRegistry.addPyImport]，
///   装完即进站点列表，直接能选源、能播放（Python 桥在本包内已具备）。
/// - jar 载荷（`assets/stations/jars/*.jar`）→ 落盘到包目录后经
///   [SourceRegistry.addJarImportFromFile] 登记成本地 jar 站，装完
///   同样进站点列表（JarBridge 吃本地路径，内置 jar 同口径）。
/// - `.idjplugin`（JSON 脚本包）→ idj 插件仓库，装完由 idj 运行时接管。
/// - 直播/模块载荷：本树没有对应消费端，条目级判定就给中文原因，
///   不让用户下载完才撞墙，更不装完假活。
///
/// 索引缓存落 SharedPreferences，断网时用上一次的；下载按条目 sha256
/// 校验，哈希不符拒装（损坏包不落盘）。

/// 市场索引地址（单一来源，与插件仓库同仓）。
const String kPluginMarketIndexUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

/// GitHub 加速前缀候选：直连失败按顺序重试（与市场同口径）。
const List<String> kPluginMarketProxies = <String>[
  'https://gh-proxy.com/',
  'https://gh-proxy.playdreamer.cn/',
  'https://gh-proxy.org/',
];

/// 索引镜像候选：直连 raw → jsDelivr CDN → 加速前缀，失败自动换源。
const List<String> kPluginMarketIndexMirrors = <String>[
  kPluginMarketIndexUrl,
  'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fanren-apk-plugins@main/index.json',
];

/// FXPK 条目的载荷形态（pluginId 结构段）：一站一包口径
/// `com.fanren.plugin.<形态>.<canon>`，形态段就是包内站行 kind
/// 的条目级投影（py/jar/live/module/hiker/idj/data…）。结构
/// 对不上（无 plugin 锚点或锚后无段）返回空串。市场判定据此
/// 看形态，不再只看仓库类目猜——与兄弟线 market_compat 同一
/// 取法，判定与分发同源。
String fxpKindOfPluginId(String pluginId) {
  final segments = pluginId.split('.');
  final anchor = segments.indexOf('plugin');
  if (anchor < 0 || anchor + 1 >= segments.length) return '';
  return segments[anchor + 1].trim();
}

/// 市场里的一个插件条目。
class MarketPluginEntry {
  const MarketPluginEntry({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.url,
    required this.format,
    required this.sha256,
    required this.size,
    required this.stations,
    required this.category,
    required this.updatedAt,
  });

  final String pluginId;
  final String name;
  final String version;
  final String url;
  final String format;
  final String sha256;
  final int size;
  final int stations;

  /// 仓库分类（影视 / 直播 / 听书 / 短剧 / 模块 / idj / app / env …）。
  final String category;
  final String updatedAt;

  /// FXPK 二进制包（市场里的 `.exe` 分发名）。
  bool get isFxp => format == 'fxp1' || url.endsWith('.exe');

  /// 站点合集包（sitemod，2026-12-08 影视站点剥离批）：一个 zip，里面是
  /// `sites.json`（内置站点模块包，形如 `{formatVersion, sites:[…]}`）＋
  /// `site_library.sql.gz`（站点库转储，带原签名）。装完影视区站点直接回来。
  /// 内置核心包（内核类条目，2026-12-09 定版）：sitemod 形态
  /// （sites.json 全量内置模块＋站点库），装上内置站全开、
  /// 卸载回空壳（只番茄红果）。认类目「内核」或 pluginId
  /// 尾段 core。
  bool get isCorePackage =>
      category == '内核' ||
      pluginId.split('.').last == 'core' ||
      format == 'core';

  bool get isSiteModule =>
      !isFxp &&
      (isCorePackage ||
          format == 'sitemod' ||
          url.endsWith('.sitemod.zip') ||
          fxpKindOfPluginId(pluginId) == 'sitemod');

  /// 文本插件包（`.idjplugin`）。
  bool get isIdj => !isFxp && !isSiteModule && !isEnc;

  /// enc 插件包（`.webox.enc`，2026-12-09 用户令新增 enc 区）。
  bool get isEnc =>
      format == 'enc' ||
      category == 'enc' ||
      url.toLowerCase().endsWith('.webox.enc') ||
      url.toLowerCase().endsWith('.enc');

  /// 市场分区（2026-12-09 用户令）：删 app/env 分类，新增 idj/enc
  /// 插件区，条目按类型归位——idj 文本包进 idj 区、enc 包进 enc
  /// 区，其余按仓库分类。订阅导入的 idj 插件同进 idj 区。
  String get zone {
    if (isEnc) return 'enc';
    if (isIdj || category == 'idj' || url.endsWith('.idjplugin')) {
      return 'idj';
    }
    return category;
  }

  /// app/env 是运行时组件不是插件，市场不再列出（分类已删）。
  bool get isRemovedCategory => category == 'app' || category == 'env';

  /// FXPK 包的载荷形态（见 [fxpKindOfPluginId]）；idj 文本包
  /// 不是 FXPK、返回空串。
  String get fxpKind => isFxp ? fxpKindOfPluginId(pluginId) : '';

  /// 本树能不能真的用上：判定看包内形态——py 站点包与 jar 站点
  /// 包都有完整分发路（py 登记、jar 落盘＋登记），idj 文本包由
  /// idj 运行时接管；其余形态没有消费端，条目级就判不可装并给
  /// 原因，不许类目对得上就假绿放行、让用户下载完才撞墙。
  bool get installable {
    if (isRemovedCategory) return false;
    if (isSiteModule) return true;
    if (isEnc) return true;
    if (isIdj) return true;
    return switch (fxpKind) {
      'py' => const {'影视', '听书', '短剧', '小说', '漫画'}.contains(category),
      'jar' => true,
      // 海阔规则包：载荷进海阔仓库，站表零回落同路。
      'hiker' => true,
      // 空壳版演员库走市场模块包安装。
      'module' => kShellOnly,
      _ => false,
    };
  }

  /// 给人看的不支持原因（可装的条目返回空串）。
  String get unsupportedReason {
    if (installable) return '';
    return switch (fxpKind) {
      'live' => '直播包需要在「直播源管理」里导入 m3u，市场这里不代装',
      'module' => '这是模块包（演员库/海阔），本版没有对应页面',
      'idj' => '包里是 JS 载荷，本版暂不支持随包 JS 插件',
      _ => switch (category) {
        '直播' => '直播包需要在「直播源管理」里导入 m3u，市场这里不代装',
        '模块' => '这是模块包（演员库/海阔），本版没有对应页面',
        _ => '这类插件本版没有对应的运行入口',
      },
    };
  }

  static MarketPluginEntry? fromJson(Map<String, dynamic> raw) {
    final id = '${raw['pluginId'] ?? raw['id'] ?? ''}'.trim();
    final url = '${raw['url'] ?? ''}'.trim();
    if (id.isEmpty || url.isEmpty) return null;
    return MarketPluginEntry(
      pluginId: id,
      name: '${raw['name'] ?? id}'.trim(),
      version: '${raw['version'] ?? ''}'.trim(),
      url: url,
      format: '${raw['format'] ?? ''}'.trim(),
      sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
      size: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      stations: raw['stations'] is num ? (raw['stations'] as num).toInt() : 0,
      category: '${raw['category'] ?? ''}'.trim(),
      updatedAt: '${raw['updatedAt'] ?? ''}'.trim(),
    );
  }
}

/// 「新」标签的近期窗口：updatedAt 在最近这么多天内算新上架/新更新
/// （游戏商城口径，2026-12-09 用户令）。
const int kMarketNewWindowDays = 14;

/// 解析条目 updatedAt（`2026-12-09` 或完整 ISO 时间）；解析不了返回
/// null，排序时沉底、不打「新」标签，不拿坏日期冒充新。
DateTime? marketUpdatedAtOf(MarketPluginEntry entry) {
  final raw = entry.updatedAt.trim();
  if (raw.isEmpty) return null;
  return DateTime.tryParse(raw.replaceFirst(' ', 'T'));
}

/// 版本号比较：按点分段逐段比数字（`1.0.34` > `1.0.9`），段内
/// 非数字后缀忽略；比不出的段按 0。返回正数表示 [a] 更新。
int compareMarketVersions(String a, String b) {
  List<int> parts(String v) => v
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('.')
      .map(
        (s) => int.tryParse(RegExp(r'^\d+').firstMatch(s)?.group(0) ?? '') ?? 0,
      )
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 已装且市场有更新版（可更新）。[installedVersion] 为空（未装）
/// 或与市场版相同/更新都不算。
bool marketHasUpdate(MarketPluginEntry entry, String? installedVersion) {
  final installed = (installedVersion ?? '').trim();
  if (installed.isEmpty || entry.version.trim().isEmpty) return false;
  return compareMarketVersions(entry.version, installed) > 0;
}

/// 是否打绿色「新」标签：已装可更新，或 updatedAt 在近期窗口内
/// （含今天；未来日期按新算，索引时钟偏差不惩罚条目）。
bool marketIsNew(
  MarketPluginEntry entry, {
  String? installedVersion,
  DateTime? now,
}) {
  if (marketHasUpdate(entry, installedVersion)) return true;
  final updated = marketUpdatedAtOf(entry);
  if (updated == null) return false;
  final today = now ?? DateTime.now();
  final cutoff = DateTime(
    today.year,
    today.month,
    today.day,
  ).subtract(const Duration(days: kMarketNewWindowDays));
  return !updated.isBefore(cutoff);
}

/// 市场列表排序（置顶口径）：已装可更新的置顶，其余按 updatedAt
/// 最近更新在前；无日期沉底，同日按名称稳定排。分类筛选/搜索
/// 之后再排，分类内同口径。索引没有置顶字段，靠客户端排。
List<MarketPluginEntry> sortMarketEntries(
  Iterable<MarketPluginEntry> entries, {
  Map<String, String> installed = const {},
}) {
  final list = entries.toList();
  list.sort((a, b) {
    final ua = marketHasUpdate(a, installed[a.pluginId]);
    final ub = marketHasUpdate(b, installed[b.pluginId]);
    if (ua != ub) return ua ? -1 : 1;
    final da = marketUpdatedAtOf(a);
    final db = marketUpdatedAtOf(b);
    if (da == null && db == null) return a.name.compareTo(b.name);
    if (da == null) return 1;
    if (db == null) return -1;
    final byDate = db.compareTo(da);
    return byDate != 0 ? byDate : a.name.compareTo(b.name);
  });
  return list;
}

/// 安装结果（界面据此给中文文案，不露技术原文）。
class MarketInstallOutcome {
  const MarketInstallOutcome({
    required this.ok,
    required this.message,
    this.addedSites = 0,
  });

  final bool ok;
  final String message;
  final int addedSites;
}

/// 安装进度回调：0..1 + 阶段文案。
typedef MarketProgress = void Function(double value, String label);

/// 市场数据层。
class PluginMarketStore {
  PluginMarketStore._();

  static final PluginMarketStore instance = PluginMarketStore._();

  static const String _cacheKey = 'fxp_market_cache_v1';
  static const String _installedKey = 'fxp_market_installed_v1';

  /// 合集/核心包装进来的模块 id 账：pluginId → [模块 id]，
  /// 卸载时按账删模块（随包内置模块只关模式不删文件）。
  static const String _siteModuleIdsKey = 'fxp_market_sitemod_ids_v1';

  /// 海阔包装进来的规则 id 账：pluginId → [规则 id]。
  static const String _hikerIdsKey = 'fxp_market_hiker_ids_v1';

  Future<Map<String, List<String>>> _readIdLedger(String key) async {
    try {
      final raw = (await _prefs).getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry('$k', [
            if (v is List)
              for (final item in v) '$item',
          ]),
        );
      }
    } catch (_) {}
    return {};
  }

  Future<void> _writeIdLedger(
    String key,
    Map<String, List<String>> value,
  ) async {
    try {
      await (await _prefs).setString(key, jsonEncode(value));
    } catch (_) {}
  }

  /// 测试注入：非空时下载走它代替真实 HTTP。
  @visibleForTesting
  static Future<List<int>?> Function(MarketPluginEntry entry)?
  downloadBytesForTest;

  List<MarketPluginEntry> _entries = const <MarketPluginEntry>[];
  String _indexName = '';
  bool _loading = false;

  List<MarketPluginEntry> get entries => _entries;
  String get indexName => _indexName;
  bool get loading => _loading;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 已装记录：pluginId → 装上的版本。
  Future<Map<String, String>> installedVersions() async {
    final prefs = await _prefs;
    final raw = prefs.getString(_installedKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', '$v'));
      }
    } catch (_) {
      // 记录损坏当没装过：界面会重新给「安装」，不会卡在假已装。
    }
    return <String, String>{};
  }

  Future<void> _writeInstalled(Map<String, String> value) async {
    final prefs = await _prefs;
    await prefs.setString(_installedKey, jsonEncode(value));
  }

  /// 读索引：优先缓存，[refresh] 时走网络；网络失败回退缓存。
  Future<List<MarketPluginEntry>> load({bool refresh = false}) async {
    if (_loading) return _entries;
    _loading = true;
    try {
      final prefs = await _prefs;
      if (!refresh) {
        final cached = prefs.getString(_cacheKey);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseIndexText(cached);
          if (parsed != null) {
            _entries = parsed.plugins;
            _indexName = parsed.name;
            return _entries;
          }
        }
      }
      final text = await _fetchIndexText();
      if (text != null) {
        final parsed = _parseIndexText(text);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          await prefs.setString(_cacheKey, text);
          return _entries;
        }
      }
      final cached = prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        final parsed = _parseIndexText(cached);
        if (parsed != null) {
          _entries = parsed.plugins;
          _indexName = parsed.name;
          return _entries;
        }
        // 坏缓存自清：解析不了就删，下次走网络重拉，不反复撞坏数据。
        await prefs.remove(_cacheKey);
      }
      return _entries;
    } finally {
      _loading = false;
    }
  }

  ({String name, List<MarketPluginEntry> plugins})? _parseIndexText(
    String text,
  ) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final rows = decoded['plugins'];
      if (rows is! List) return null;
      final plugins = <MarketPluginEntry>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final entry = MarketPluginEntry.fromJson(
          Map<String, dynamic>.from(row),
        );
        if (entry != null) plugins.add(entry);
      }
      return (name: '${decoded['name'] ?? '插件市场'}', plugins: plugins);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchIndexText() async {
    for (final url in <String>[
      ...kPluginMarketIndexMirrors,
      for (final proxy in kPluginMarketProxies) '$proxy$kPluginMarketIndexUrl',
    ]) {
      try {
        final res = await _marketGet(
          Uri.parse(url),
          timeout: const Duration(seconds: 20),
        );
        if (res.statusCode == 200 && res.body.length > 64) return res.body;
      } catch (_) {
        // 换下一个前缀，直连失败才用加速。
      }
    }
    return null;
  }

  /// 安装一个条目：下载 → 校验 → 解包 → 按载荷类型落进本树。
  Future<MarketInstallOutcome> install(
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final reason = entry.unsupportedReason;
    if (reason.isNotEmpty) {
      return MarketInstallOutcome(ok: false, message: reason);
    }
    onProgress?.call(0.02, '正在连接插件源…');
    final bytes = await _download(entry, onProgress: onProgress);
    if (bytes == null) {
      return const MarketInstallOutcome(ok: false, message: '下载失败，检查网络后重试');
    }
    if (entry.sha256.isNotEmpty) {
      onProgress?.call(0.55, '正在校验文件…');
      final digest = sha256.convert(bytes).toString();
      if (digest != entry.sha256) {
        return const MarketInstallOutcome(ok: false, message: '文件校验没通过，已放弃安装');
      }
    }

    if (entry.isSiteModule) {
      onProgress?.call(0.62, '正在装站点合集…');
      return _installSiteModuleBytes(bytes, entry, onProgress: onProgress);
    }

    if (entry.isEnc) {
      onProgress?.call(0.65, '正在安装 enc 插件…');
      try {
        final info = await EncPluginStore.instance.installBytes(
          bytes,
          name: entry.name,
        );
        final installed = await installedVersions();
        installed[entry.pluginId] = entry.version;
        await _writeInstalled(installed);
        return MarketInstallOutcome(
          ok: true,
          message: '已安装 enc 插件「${info.name}」',
        );
      } catch (e) {
        return MarketInstallOutcome(
          ok: false,
          message: e is FormatException ? e.message : 'enc 插件安装失败',
        );
      }
    }

    if (entry.isIdj) {
      onProgress?.call(0.65, '正在安装插件…');
      return _installIdjBytes(bytes, entry);
    }

    onProgress?.call(0.6, '正在解包…');
    final parsed = () {
      try {
        return parseFxpPackage(bytes);
      } catch (_) {
        return null;
      }
    }();
    if (parsed == null) {
      return const MarketInstallOutcome(ok: false, message: '这个包不是本机能识别的插件格式');
    }
    onProgress?.call(0.75, '正在释放文件…');
    return _installFxpPackage(
      parsed.manifest,
      parsed.files,
      entry,
      onProgress: onProgress,
    );
  }

  Future<List<int>?> _download(
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final injected = downloadBytesForTest;
    if (injected != null) return injected(entry);
    final base = Uri.parse(kPluginMarketIndexUrl);
    final target = base.resolve(entry.url).toString();
    for (final url in <String>[
      target,
      if (!entry.url.startsWith('http'))
        'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fanren-apk-plugins@main/${entry.url}',
      for (final proxy in kPluginMarketProxies) '$proxy$target',
    ]) {
      try {
        onProgress?.call(0.1, '正在下载…');
        final res = await _marketGet(
          Uri.parse(url),
          timeout: const Duration(seconds: 45),
        );
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          onProgress?.call(0.5, '下载完成');
          return res.bodyBytes;
        }
      } catch (_) {
        // 换下一个前缀。
      }
    }
    return null;
  }

  /// 站点合集包（sitemod）：装站点库 + 装内置站点模块。
  ///
  /// 影视区站点剥离出版本后，随包既没有站点库、也没有影视站模块；用户从
  /// 市场点一次安装，这里把两样都放回去：
  /// * `site_library.sql.gz` → `<应用支持目录>/site_library/plugin_site_library.sql.gz`
  ///   （库装载链优先读它，库本身的签名与哈希原样保留）；
  /// * `sites.json` → [BuiltinSiteModules.installFromText]（同 id 覆盖更新）。
  Future<MarketInstallOutcome> _installSiteModuleBytes(
    List<int> bytes,
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '这个站点包打不开，文件可能没下全');
    }
    List<int>? libraryBytes;
    String? sitesJson;
    for (final file in archive) {
      if (!file.isFile) continue;
      final name = file.name.split('/').last;
      if (name == 'site_library.sql.gz' || name == 'site_library.sql') {
        libraryBytes = file.content as List<int>;
      } else if (name == 'sites.json') {
        sitesJson = utf8.decode(
          file.content as List<int>,
          allowMalformed: true,
        );
      }
    }
    if (libraryBytes == null && sitesJson == null) {
      return const MarketInstallOutcome(ok: false, message: '这个站点包里没有站点数据');
    }
    var added = 0;
    if (libraryBytes != null) {
      try {
        onProgress?.call(0.72, '正在写入站点库…');
        final support = await getApplicationSupportDirectory();
        final dir = Directory('${support.path}/site_library');
        await dir.create(recursive: true);
        final gzipped =
            libraryBytes.length > 2 &&
            libraryBytes[0] == 0x1f &&
            libraryBytes[1] == 0x8b;
        final target = File(
          '${dir.path}/plugin_site_library'
          '${gzipped ? '.sql.gz' : '.sql'}',
        );
        await target.writeAsBytes(libraryBytes, flush: true);
      } catch (_) {
        return const MarketInstallOutcome(
          ok: false,
          message: '站点库写入失败，检查存储空间后重试',
        );
      }
    }
    if (sitesJson != null) {
      onProgress?.call(0.85, '正在登记站点…');
      final imported = await BuiltinSiteModules.installFromText(sitesJson);
      added += imported.installed + imported.replaced;
      // 记账：卸载时按这份名单删模块，不误删用户自装站。
      try {
        final decoded = jsonDecode(sitesJson);
        final rows = decoded is Map ? decoded['sites'] : decoded;
        if (rows is List) {
          final ledger = await _readIdLedger(_siteModuleIdsKey);
          ledger[entry.pluginId] = [
            for (final row in rows)
              if (row is Map && '${row['id'] ?? ''}'.trim().isNotEmpty)
                '${row['id']}'.trim(),
          ];
          await _writeIdLedger(_siteModuleIdsKey, ledger);
        }
      } catch (_) {}
    }
    // 影视区站点解锁：站点库里 `type=video` 的影视站对账时才登记进站表，
    // 置位后立刻对账一次，用户不用重启就能在影视区看到站点。
    onProgress?.call(0.9, '正在放开影视站点…');
    try {
      await SourceRegistry.instance.setFilmSitesUnlocked(true);
    } catch (_) {}
    // 装好之后把「老库已清」的标记与装载戳清掉，下次启动走新库重新装。
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('site_library_stripped_purge_v1');
      await prefs.remove('site_library_bundled_asset_sha256_v1');
      await prefs.remove('site_library_bundled_direct_sha256_v1');
    } catch (_) {}
    onProgress?.call(0.95, '正在装载站点…');
    try {
      await SiteLibraryService.instance.ensureLoadedForRead();
    } catch (_) {}
    // 内置核心包：装上即内置站全开，站表当场重建。
    if (entry.isCorePackage) {
      await BuiltinCoreMode.setInstalled(true);
      try {
        await SourceRegistry.instance.refreshAfterCoreModeChange();
      } catch (_) {}
    }
    final installed = await installedVersions();
    installed[entry.pluginId] = entry.version;
    await _writeInstalled(installed);
    return MarketInstallOutcome(
      ok: true,
      message: entry.isCorePackage
          ? '已装好内置核心，内置站全开'
          : added > 0
          ? '已装好影视站点合集（$added 个内置站＋站点库）'
          : '已装好影视站点合集（站点库）',
      addedSites: added,
    );
  }

  /// 文本插件包（.idjplugin）：交 idj 仓库装，装完进插件区。
  Future<MarketInstallOutcome> _installIdjBytes(
    List<int> bytes,
    MarketPluginEntry entry,
  ) async {
    try {
      final text = utf8.decode(bytes, allowMalformed: true);
      final registry = SourceRegistry.instance;
      await registry.load();
      final plugin = await registry.idjStore.installBundleText(text);
      final installed = await installedVersions();
      installed[entry.pluginId] = entry.version;
      await _writeInstalled(installed);
      return MarketInstallOutcome(
        ok: true,
        message: '${plugin.entry.name} 已安装',
        addedSites: 1,
      );
    } catch (error) {
      return MarketInstallOutcome(
        ok: false,
        message: '安装失败：${idjPluginUserErrorText(error, '插件包不完整')}',
      );
    }
  }

  /// FXPK 包分发：py 行 → py 站点；jar 行 → jar 载荷落盘＋
  /// jarImport 站行；其余行本版没有消费端，按不支持跳过并
  /// 如实计数。任一行落地即算装上，全落空才整单失败。
  Future<MarketInstallOutcome> _installFxpPackage(
    FxpManifest manifest,
    Map<String, List<int>> files,
    MarketPluginEntry entry, {
    MarketProgress? onProgress,
  }) async {
    final registry = SourceRegistry.instance;
    await registry.load();
    var added = 0;
    final skipped = <String>[];
    // 海阔规则载荷：进海阔仓库（同名替换口径），站表走
    // hiker: 零回落同路；规则 id 记账供卸载摘除。
    if (manifest.hikerFile.isNotEmpty) {
      final payload = files['$fxpHikerDir/${manifest.hikerFile}'];
      if (payload != null) {
        try {
          final store = HaikuoStore();
          final result = await store.importBytes(
            payload,
            origin: '插件市场：${entry.name}',
          );
          final ledger = await _readIdLedger(_hikerIdsKey);
          ledger[entry.pluginId] = [
            for (final p in [...result.added, ...result.updated]) p.id,
          ];
          await _writeIdLedger(_hikerIdsKey, ledger);
          added += result.added.length + result.updated.length;
        } catch (_) {
          skipped.add(entry.name);
        }
      }
    }
    if (manifest.moduleId == 'actress') {
      await ActressModuleGate.setInstalled(true);
      added++;
    }
    for (final row in manifest.stations) {
      if (row.kind == 'jarImport') {
        if (await _installFxpJarRow(manifest, files, row)) {
          added++;
        } else {
          skipped.add(row.name);
        }
        continue;
      }
      // 格式层里 py 站点行的 kind 值就是 pyImport（不是 py）；
      // 直播等其余行本版没有消费端，按不支持跳过并如实计数。
      if (row.kind != 'pyImport' || row.file.isEmpty) {
        skipped.add(row.name);
        continue;
      }
      final payload = files['$fxpPyDir/${row.file}'];
      if (payload == null) {
        skipped.add(row.name);
        continue;
      }
      final source = utf8.decode(payload, allowMalformed: true);
      try {
        await registry.addPyImport(
          row.name,
          source,
          contentType: _contentTypeOf(row.zone),
          fileBaseName: '${manifest.pluginId}_${row.id}',
        );
        added++;
      } catch (_) {
        skipped.add(row.name);
      }
    }
    if (added == 0) {
      return MarketInstallOutcome(
        ok: false,
        message: skipped.isEmpty
            ? '包里没有能用的站点'
            : '包里的内容本机装不上（${skipped.length} 项未导入）',
      );
    }
    onProgress?.call(0.95, '正在登记站点…');
    final installed = await installedVersions();
    installed[entry.pluginId] = entry.version;
    await _writeInstalled(installed);
    return MarketInstallOutcome(
      ok: true,
      message: skipped.isEmpty
          ? '已装好 $added 个站点'
          : '已装好 $added 个站点，${skipped.length} 个跳过',
      addedSites: added,
    );
  }

  /// FXPK jar 行分发：jar 载荷落盘到包目录 jars/（与模块同根
  /// `fxp_plugins/<pluginId>/`）→ jarMd5 声明了就验 → 登记
  /// jarImport 站行（运行时 JarBridge 吃本地路径，内置 jar
  /// 同口径）。失败返回 false（调用方计数跳过）。
  Future<bool> _installFxpJarRow(
    FxpManifest manifest,
    Map<String, List<int>> files,
    FxpStationRow row,
  ) async {
    final payload = files['$fxpJarDir/${row.jarFile}'];
    if (payload == null) return false;
    if (row.jarMd5.isNotEmpty &&
        JarBridge.md5Hex(payload) != row.jarMd5.toLowerCase()) {
      return false;
    }
    try {
      final support = await getApplicationSupportDirectory();
      final jarFile = File(
        '${support.path}/fxp_plugins/${manifest.pluginId}/jars/${row.jarFile}',
      );
      await jarFile.parent.create(recursive: true);
      await jarFile.writeAsBytes(payload, flush: true);
      final configId =
          'fxp_${manifest.pluginId.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')}';
      await SourceRegistry.instance.addJarImportFromFile(
        row.name,
        jarFile.path,
        row.className,
        row.jarMd5,
        row.ext,
        configId: configId,
        contentType: _contentTypeOf(row.zone),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  ContentType _contentTypeOf(String zone) => switch (zone) {
    'novel' => ContentType.novel,
    'comic' => ContentType.comic,
    'audio' => ContentType.audio,
    'drama' => ContentType.video,
    _ => ContentType.video,
  };

  /// 从链接/文本装插件（市场右上角「+」）：
  /// - http(s) 链接先当插件源（订阅列表）加；不是源再按远程插件包下载安装
  /// - 其它文本按 `.idjplugin` 包直接装
  Future<MarketInstallOutcome> installFromText(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) {
      return const MarketInstallOutcome(ok: false, message: '内容为空');
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    final store = registry.idjStore;
    if (text.startsWith('http://') || text.startsWith('https://')) {
      try {
        final subscription = await store.addSubscription(text);
        return MarketInstallOutcome(
          ok: true,
          message: '已添加插件源「${subscription.displayName}」',
        );
      } catch (_) {
        // 不是订阅列表：按远程插件包再试一次。
      }
      try {
        final body = await store.downloadText(
          Uri.parse(text),
          maxBytes: 8 * 1024 * 1024,
        );
        final plugin = await store.installBundleText(body);
        return MarketInstallOutcome(
          ok: true,
          message: '已安装插件「${plugin.entry.name}」',
          addedSites: 1,
        );
      } catch (error) {
        return MarketInstallOutcome(
          ok: false,
          message: idjPluginUserErrorText(error, '这个链接装不上，检查后再试'),
        );
      }
    }
    try {
      final plugin = await store.installBundleText(text);
      return MarketInstallOutcome(
        ok: true,
        message: '已安装插件「${plugin.entry.name}」',
        addedSites: 1,
      );
    } catch (error) {
      return MarketInstallOutcome(
        ok: false,
        message: idjPluginUserErrorText(error, '这段内容不是插件包'),
      );
    }
  }

  /// 卸载：把装进来的站点从站点表里摘掉（站点按插件前缀登记）。
  Future<MarketInstallOutcome> uninstall(MarketPluginEntry entry) async {
    if (entry.fxpKind == 'module') {
      await ActressModuleGate.setInstalled(false);
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    // 合集/核心包卸载真消失：按账删市场装的模块（随包内置
    // 模块不删文件，只关核心模式回空壳）、摘站点库文件、
    // 关影视解锁，站表当场对账。已装其它市场包不动。
    if (entry.isSiteModule) {
      var removedModules = 0;
      final ledger = await _readIdLedger(_siteModuleIdsKey);
      for (final id in ledger[entry.pluginId] ?? const <String>[]) {
        if (BuiltinSiteModules.isInstalledBundled(id)) continue;
        try {
          await BuiltinSiteModules.uninstallExternal(id);
          removedModules++;
        } catch (_) {}
      }
      ledger.remove(entry.pluginId);
      await _writeIdLedger(_siteModuleIdsKey, ledger);
      try {
        final support = await getApplicationSupportDirectory();
        for (final name in [
          'plugin_site_library.sql.gz',
          'plugin_site_library.sql',
        ]) {
          final file = File('${support.path}/site_library/$name');
          if (await file.exists()) await file.delete();
        }
      } catch (_) {}
      if (entry.isCorePackage) {
        await BuiltinCoreMode.setInstalled(false);
      }
      try {
        await registry.setFilmSitesUnlocked(false);
        await registry.refreshAfterCoreModeChange();
      } catch (_) {}
      final installed = await installedVersions();
      installed.remove(entry.pluginId);
      await _writeInstalled(installed);
      return MarketInstallOutcome(
        ok: true,
        message: entry.isCorePackage
            ? '已卸载内置核心，回到空壳（只番茄红果）'
            : '已卸载站点合集（$removedModules 个站点）',
      );
    }
    // 海阔包卸载：按账摘规则。
    final hikerLedger = await _readIdLedger(_hikerIdsKey);
    final hikerIds = hikerLedger[entry.pluginId] ?? const <String>[];
    if (hikerIds.isNotEmpty) {
      try {
        await HaikuoStore().removeMany(hikerIds);
      } catch (_) {}
      hikerLedger.remove(entry.pluginId);
      await _writeIdLedger(_hikerIdsKey, hikerLedger);
    }
    // enc 包卸载：登记行按 extra['pluginId']（`enc:<sha16>`，
    // sha16 即安装时 sha256 摘要前 16 位）摘，载荷一并清掉；
    // 只摘已装账不摘行，下次对账会把残留包重新登记回来。
    // 注：removed 在下面的归属匹配段才声明，这里先记到局部表，
    // 末尾再并进去（Dart 不许先用后声明）。
    final removedEnc = <String>[];
    if (entry.isEnc && entry.sha256.length >= 16) {
      final encId = entry.sha256.substring(0, 16);
      for (final source in registry.custom.toList()) {
        if (source.kind != SourceKind.encPlugin) continue;
        if (source.extra['pluginId'] != 'enc:$encId') continue;
        try {
          await registry.removeCustom(source.id);
          removedEnc.add(source.name);
        } catch (_) {}
      }
      try {
        await EncPluginStore.instance.uninstall(encId);
      } catch (_) {}
    }
    // 归属匹配认两种形态：jar 站地址是落盘路径、含 pluginId
    // 原形；py 站地址是落盘文件名，pluginId 里的点已被清洗成
    // 下划线（SourceRegistry._sanitizeFileBase 口径）——只认原形
    // 会让 py 站卸不掉（已装账摘了、站行残留）。
    final idForms = <String>{
      entry.pluginId,
      entry.pluginId.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_'),
    };
    final removed = <String>[...removedEnc];
    for (final source in registry.custom.toList()) {
      final address = source.address;
      if (!idForms.any(address.contains)) continue;
      try {
        await registry.removeCustom(source.id);
        removed.add(source.name);
      } catch (_) {
        // 单个删失败不影响其它站点。
      }
    }
    // jar 包的落盘载荷在包目录里（fxp_plugins/<pluginId>），
    // 登记摘掉后连文件一并摘净，与登记对称（py 路 removeCustom
    // 删源文件同口径）。
    try {
      final support = await getApplicationSupportDirectory();
      final packageDir = Directory(
        '${support.path}/fxp_plugins/${entry.pluginId}',
      );
      if (await packageDir.exists()) {
        await packageDir.delete(recursive: true);
      }
    } catch (_) {
      // 落盘目录删失败不挡卸载结论：登记与已装账已经摘除。
    }
    final installed = await installedVersions();
    installed.remove(entry.pluginId);
    await _writeInstalled(installed);
    if (removed.isEmpty) {
      return const MarketInstallOutcome(ok: true, message: '已从已装列表移除');
    }
    return MarketInstallOutcome(ok: true, message: '已卸载 ${removed.length} 个站点');
  }
}
