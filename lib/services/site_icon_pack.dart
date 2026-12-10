import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 源图标包：站点小徽章（源图标）从哪来。
///
/// - `default`（默认）：沿用旧口径——规则自报 icon / favicon 联网取，
///   取不到回首字色块；
/// - `badge-v2`（新版徽章，内置）：不联网，按站点键算一套本地渐变徽章
///   （首字 + 固定色板），离线也有图；
/// - 下载包：用户给一个图标包地址（JSON 清单），整包下载到本地，
///   之后渲染只读本地文件，不再每次联网取图标。
///
/// 清单格式：`{"name": "包名", "icons": {"站点键": "图标地址", ...}}`，
/// 站点键与 [canonicalSiteKey] 同口径（`host:…` / `id:…`）；图标地址
/// 是 http(s) 图片地址，下载后按下发的本地路径登记。
class SiteIconPack {
  const SiteIconPack({
    required this.id,
    required this.name,
    this.builtin = false,
    this.icons = const {},
  });

  final String id;
  final String name;

  /// 内置包（随安装包走，不占下载目录）。
  final bool builtin;

  /// 站点键 → 图标位置：内置包不用它；下载包里是本地文件绝对路径。
  final Map<String, String> icons;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'icons': icons};

  static SiteIconPack? fromManifestJson(
    Map<String, dynamic> json, {
    required String id,
    String? name,
  }) {
    final iconsRaw = json['icons'];
    if (iconsRaw is! Map) return null;
    final icons = <String, String>{};
    for (final entry in iconsRaw.entries) {
      final key = entry.key.toString().trim();
      final value = entry.value is String ? (entry.value as String).trim() : '';
      if (key.isEmpty || value.isEmpty) continue;
      icons[key] = value;
    }
    if (icons.isEmpty) return null;
    final packName =
        name ?? (json['name'] is String ? json['name'] as String : '');
    return SiteIconPack(
      id: id,
      name: packName.isEmpty ? id : packName,
      icons: icons,
    );
  }

  static SiteIconPack? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    return fromManifestJson(json, id: id, name: json['name'] as String?);
  }
}

/// 新版徽章的固定色板：站点键哈希取一档，同一站每次算出来同一档，
/// 换包、重装、清缓存都不变色。
const List<(Color, Color)> badgeV2Gradients = [
  (Color(0xFFEC4899), Color(0xFF8B5CF6)),
  (Color(0xFF22D3EE), Color(0xFF3B82F6)),
  (Color(0xFFF59E0B), Color(0xFFEF4444)),
  (Color(0xFF10B981), Color(0xFF0EA5E9)),
  (Color(0xFFF2C14E), Color(0xFFB45309)),
  (Color(0xFFA78BFA), Color(0xFF6366F1)),
];

/// 站点键在新版徽章色板里的档位（纯函数，单测钉住确定性）。
int badgeV2GradientIndex(String siteKey) {
  var hash = 0;
  for (final unit in siteKey.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return hash % badgeV2Gradients.length;
}

class SiteIconPackService {
  SiteIconPackService._();

  static final SiteIconPackService instance = SiteIconPackService._();

  static const String activePackKey = 'site_icon_pack';

  /// 已下载包的完整清单（JSON 串），与 [downloadedPackDirName] 同步。
  static const String downloadedPackKey = 'site_icon_pack_downloaded';

  /// 下载包落盘目录名（应用文档目录下）。
  static const String downloadedPackDirName = 'site_icon_pack';

  static const String builtinDefaultId = 'default';

  /// 内置新图标包：手动切换才生效（见设置 → 站源 → 源图标包）。
  static const String builtinBadgeV2Id = 'badge-v2';

  static const List<SiteIconPack> builtinPacks = [
    SiteIconPack(id: builtinDefaultId, name: '默认', builtin: true),
    SiteIconPack(id: builtinBadgeV2Id, name: '新版徽章', builtin: true),
  ];

  /// 当前生效包 id；`downloaded` = 已下载包。
  final ValueNotifier<String> activePackId = ValueNotifier<String>(
    builtinDefaultId,
  );

  /// 已下载包（内存态，`load()` 后与落盘清单一致）。
  SiteIconPack? downloadedPack;

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getString(activePackKey);
      if (saved != null && saved.isNotEmpty) activePackId.value = saved;
      final raw = sp.getString(downloadedPackKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          downloadedPack = SiteIconPack.fromJson(decoded);
        }
      }
    } catch (_) {
      // 偏好读不出来就用默认包，不让站点列表因此报错。
    }
  }

  /// 只为测试存在。
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    activePackId.value = builtinDefaultId;
    downloadedPack = null;
  }

  bool get useBadgeV2 => activePackId.value == builtinBadgeV2Id;

  bool get useDownloaded =>
      activePackId.value == 'downloaded' && downloadedPack != null;

  /// 已下载包里某站的本地图标文件；没有（或文件已被删）回 null。
  String? downloadedIconPath(String siteKey) {
    final pack = downloadedPack;
    if (pack == null) return null;
    final path = pack.icons[siteKey];
    if (path == null || path.isEmpty) return null;
    return File(path).existsSync() ? path : null;
  }

  Future<void> setActivePack(String id) async {
    activePackId.value = id;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(activePackKey, id);
    } catch (_) {
      // 本次会话内仍然生效，只是没落盘。
    }
  }

  /// 下载图标包：先拉清单，再把清单里的图标逐个下载到本地目录，
  /// 全部落盘后才登记生效（中途失败不留半包、不改当前包）。
  ///
  /// [dir] 只为单测注入（默认应用文档目录下的 `site_icon_pack`）。
  Future<SiteIconPack?> downloadPack(
    String url, {
    http.Client? client,
    Directory? dir,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    final httpClient = client ?? http.Client();
    final targetDir = dir ?? await _defaultPackDir();
    try {
      final manifestResponse = await httpClient
          .get(uri)
          .timeout(const Duration(seconds: 30));
      if (manifestResponse.statusCode != 200) return null;
      // 不走 response.body：没带 charset 的回包会被按 latin1 解，
      // 中文包名直接变乱码、jsonDecode 失败；bodyBytes 按 utf8 解。
      final decoded = jsonDecode(utf8.decode(manifestResponse.bodyBytes));
      if (decoded is! Map<String, dynamic>) return null;
      final manifest = SiteIconPack.fromManifestJson(decoded, id: 'downloaded');
      if (manifest == null) return null;
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final localIcons = <String, String>{};
      for (final entry in manifest.icons.entries) {
        final iconUri = Uri.tryParse(entry.value);
        if (iconUri == null ||
            (iconUri.scheme != 'http' && iconUri.scheme != 'https')) {
          continue;
        }
        try {
          final response = await httpClient
              .get(iconUri)
              .timeout(const Duration(seconds: 30));
          if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
            continue;
          }
          final safeKey = entry.key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
          final ext = _imageExt(iconUri.path);
          final file = File('${targetDir.path}/$safeKey.$ext');
          await file.writeAsBytes(response.bodyBytes);
          localIcons[entry.key] = file.path;
        } catch (_) {
          // 单张图标失败只跳过它，不让整包失败。
          continue;
        }
      }
      if (localIcons.isEmpty) return null;
      final pack = SiteIconPack(
        id: 'downloaded',
        name: manifest.name,
        icons: localIcons,
      );
      downloadedPack = pack;
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(downloadedPackKey, jsonEncode(pack.toJson()));
      } catch (_) {
        // 落盘失败时内存态仍可用，下次启动按旧清单恢复。
      }
      return pack;
    } catch (_) {
      return null;
    } finally {
      if (client == null) httpClient.close();
    }
  }

  Future<void> clearDownloadedPack() async {
    downloadedPack = null;
    if (activePackId.value == 'downloaded') {
      await setActivePack(builtinDefaultId);
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(downloadedPackKey);
    } catch (_) {}
  }

  static String _imageExt(String path) {
    final lower = path.toLowerCase();
    for (final ext in const ['png', 'jpg', 'jpeg', 'webp', 'gif', 'ico']) {
      if (lower.endsWith('.$ext')) return ext;
    }
    return 'png';
  }

  Future<Directory> _defaultPackDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/$downloadedPackDirName');
  }
}
