import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 单个站源的自定义图标（用户自己导入的源图标）：
///
/// - 相册选图：把图片复制进应用文档目录登记；
/// - URL 导入：把地址上的图片下载到本地登记（只存本地路径，不存原
///   地址——之后渲染不联网，删图、断网都不影响显示）。
///
/// 登记表存在 SharedPreferences（`source_custom_icons`，站点键 →
/// `{kind: 'file', value: 本地路径}`），优先级高于图标包与规则自报
/// icon；清掉登记即回落到包/规则。站点键与 [canonicalSiteKey] 同
/// 口径（`host:…` / `id:…`）。
class SourceIconStore {
  SourceIconStore._();

  static final SourceIconStore instance = SourceIconStore._();

  static const String key = 'source_custom_icons';

  /// 自定义图标落盘目录名（应用文档目录下）。
  static const String customIconDirName = 'source_custom_icons';

  static const List<String> allowedExtensions = [
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'ico',
  ];

  final ValueNotifier<int> version = ValueNotifier<int>(0);

  Map<String, String> _customIcons = {};

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      _customIcons = _decode(sp.getString(key));
      version.value++;
    } catch (_) {
      // 偏好读不出来就当没有自定义图标，不让站点列表因此报错。
    }
  }

  /// 只为测试存在。
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _customIcons = {};
    version.value++;
  }

  static Map<String, String> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, String>{};
      for (final entry in decoded.entries) {
        final siteKey = entry.key.toString().trim();
        final value = entry.value;
        if (siteKey.isEmpty) continue;
        if (value is String && value.trim().isNotEmpty) {
          result[siteKey] = value.trim();
        } else if (value is Map && value['value'] is String) {
          final path = (value['value'] as String).trim();
          if (path.isNotEmpty) result[siteKey] = path;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  /// 某站的自定义图标本地路径；没有回 null。
  String? customIconFor(String siteKey) {
    final path = _customIcons[siteKey];
    if (path == null || path.isEmpty) return null;
    return File(path).existsSync() ? path : null;
  }

  Map<String, String> get allCustomIcons => Map.unmodifiable(_customIcons);

  Future<void> setCustomIcon(String siteKey, String localPath) async {
    _customIcons[siteKey] = localPath;
    version.value++;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(key, jsonEncode(_customIcons));
    } catch (_) {
      // 本次会话内仍然生效，只是没落盘。
    }
  }

  Future<void> clearCustomIcon(String siteKey) async {
    if (!_customIcons.containsKey(siteKey)) return;
    _customIcons.remove(siteKey);
    version.value++;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(key, jsonEncode(_customIcons));
    } catch (_) {}
  }

  /// 从相册/文件里导入：把源文件复制进应用文档目录并登记。
  ///
  /// [dir] 只为单测注入（默认应用文档目录下的 `source_custom_icons`）。
  Future<String?> importFromFile(
    String siteKey,
    String sourcePath, {
    Directory? dir,
  }) async {
    final source = File(sourcePath);
    if (!source.existsSync()) return null;
    final ext = _imageExt(sourcePath);
    if (ext == null) return null;
    try {
      final targetDir = dir ?? await _defaultIconDir();
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final safeKey = siteKey.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final dest = File('${targetDir.path}/$safeKey.$ext');
      await source.copy(dest.path);
      await setCustomIcon(siteKey, dest.path);
      return dest.path;
    } catch (_) {
      return null;
    }
  }

  /// 从 URL 导入：把地址上的图片下载到本地登记（只存本地路径）。
  ///
  /// 非 http(s) 地址、非 200、空体、非图片后缀与非图片
  /// Content-Type 都拒绝（不把来历不明的字节当图标落盘）。
  Future<String?> importFromUrl(
    String siteKey,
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
    try {
      final response = await httpClient
          .get(uri)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        return null;
      }
      final contentType = response.headers['content-type']?.toLowerCase() ?? '';
      final ext = _imageExt(uri.path);
      if (ext == null && !contentType.startsWith('image/')) return null;
      final targetDir = dir ?? await _defaultIconDir();
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final safeKey = siteKey.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final file = File('${targetDir.path}/$safeKey.${ext ?? 'png'}');
      await file.writeAsBytes(response.bodyBytes);
      await setCustomIcon(siteKey, file.path);
      return file.path;
    } catch (_) {
      return null;
    } finally {
      if (client == null) httpClient.close();
    }
  }

  static String? _imageExt(String path) {
    final lower = path.toLowerCase().split('?').first;
    for (final ext in allowedExtensions) {
      if (lower.endsWith('.$ext')) return ext;
    }
    return null;
  }

  Future<Directory> _defaultIconDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/$customIconDirName');
  }
}
