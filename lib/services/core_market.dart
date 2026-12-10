import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core_library_binary.dart';
import 'egress_http.dart';
import 'core_library_manager.dart';

/// 内核市场索引里的一条产物：某一个平台/架构的那一个文件。
class CoreMarketArtifact {
  const CoreMarketArtifact({
    required this.platform,
    required this.file,
    required this.url,
    this.size,
    this.sha256,
  });

  final String platform;
  final String file;
  final String url;
  final int? size;
  final String? sha256;

  static CoreMarketArtifact? fromJson(
    String platform,
    Map<String, dynamic> json,
  ) {
    final file = json['file'];
    final url = json['url'];
    if (file is! String || url is! String || file.isEmpty || url.isEmpty) {
      return null;
    }
    return CoreMarketArtifact(
      platform: platform,
      file: file,
      url: url,
      size: json['size'] is num ? (json['size'] as num).toInt() : null,
      sha256: json['sha256'] is String
          ? (json['sha256'] as String).toLowerCase()
          : null,
    );
  }

  String get sizeLabel {
    final bytes = size;
    if (bytes == null || bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
}

/// 一个可换的核心版本。
class CoreMarketRelease {
  const CoreMarketRelease({
    required this.id,
    required this.version,
    required this.artifacts,
    this.released,
    this.notes,
    this.minApp,
  });

  final String id;
  final String version;
  final String? released;
  final String? notes;
  final String? minApp;
  final Map<String, CoreMarketArtifact> artifacts;

  CoreMarketArtifact? artifactFor(CoreLibraryTarget target) =>
      artifacts[coreTargetKey(target)];

  static CoreMarketRelease? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final version = json['version'];
    if (id is! String || version is! String) return null;
    final rawArtifacts = json['artifacts'];
    final artifacts = <String, CoreMarketArtifact>{};
    if (rawArtifacts is Map) {
      for (final entry in rawArtifacts.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final artifact = CoreMarketArtifact.fromJson(
          '${entry.key}',
          Map<String, dynamic>.from(value),
        );
        if (artifact != null) artifacts[artifact.platform] = artifact;
      }
    }
    if (artifacts.isEmpty) return null;
    return CoreMarketRelease(
      id: id,
      version: version,
      released: json['released'] is String ? json['released'] as String : null,
      notes: json['notes'] is String ? json['notes'] as String : null,
      minApp: json['min_app'] is String ? json['min_app'] as String : null,
      artifacts: artifacts,
    );
  }
}

class CoreMarketIndex {
  const CoreMarketIndex({
    required this.releases,
    required this.sourceUrl,
    this.updated,
  });

  final List<CoreMarketRelease> releases;
  final String sourceUrl;
  final String? updated;

  CoreMarketRelease? get latest => releases.isEmpty ? null : releases.first;
}

class CoreMarketException implements Exception {
  const CoreMarketException(this.message, {this.statusCode});

  final String message;

  /// HTTP 状态码（网络层失败为 null）。全源 404 = 市场还没上架清单，
  /// 与连不上分开判定。
  final int? statusCode;

  @override
  String toString() => message;
}

/// 下载进度（0..1，总长未知时为 null）。
class CoreMarketProgress {
  const CoreMarketProgress(this.received, this.total);

  final int received;
  final int? total;

  double? get fraction {
    final total = this.total;
    if (total == null || total <= 0) return null;
    return (received / total).clamp(0.0, 1.0);
  }
}

String coreTargetKey(CoreLibraryTarget target) => switch (target) {
  CoreLibraryTarget.androidArmv7 => 'android-armv7',
  CoreLibraryTarget.androidArm64 => 'android-arm64',
  CoreLibraryTarget.windowsX64 => 'windows-x64',
  CoreLibraryTarget.linuxX64 => 'linux-x86_64',
  CoreLibraryTarget.macOSArm64 => 'macos-arm64',
  CoreLibraryTarget.macOSX64 => 'macos-x86_64',
};

String coreTargetLabel(CoreLibraryTarget target) => switch (target) {
  CoreLibraryTarget.androidArmv7 => 'Android 32 位',
  CoreLibraryTarget.androidArm64 => 'Android 64 位',
  CoreLibraryTarget.windowsX64 => 'Windows x64',
  CoreLibraryTarget.linuxX64 => 'Linux x64',
  CoreLibraryTarget.macOSArm64 => 'macOS Apple 芯片',
  CoreLibraryTarget.macOSX64 => 'macOS Intel',
};

/// 内核市场。
///
/// 核心（Rust 引擎）不再跟主仓一起发：主仓只留一份可用产物，其余版本从
/// 独立的核心仓库按需取。市场只负责「找、下、校验」，真正落地与启用仍旧
/// 交给 [CoreLibraryManager]，所以格式、架构、接口指纹三道闸一条都不少。
class CoreMarket {
  /// 默认客户端经统一出口工厂（内置代理一期）：内核市场是长驻
  /// 单例，用 liveClient 按出口代数自动换内层；测试可注入假客户端。
  CoreMarket({http.Client? client}) : _client = client ?? EgressHttp.liveClient();

  static const _sourceKey = 'core_market_source';

  /// 默认市场源：与插件市场同仓（fanren-apk-plugins）的 core/manifest.json。
  /// 旧源 fqapi-core 仓 2026-12-08 已删，raw/jsdelivr 双 404（真机报障
  /// 「市场索引读取失败（404）」定根）。直连→CDN→加速前缀依次兜底。
  static const defaultSources = <String>[
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/core/manifest.json',
    'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fanren-apk-plugins@main/core/manifest.json',
    'https://gh-proxy.com/https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/core/manifest.json',
    'https://gh-proxy.playdreamer.cn/https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/core/manifest.json',
  ];

  /// 已失效的旧市场源标记：自定义源里残留就自清回默认。
  static const _deadSourceMarks = <String>['fqapi-core'];

  static final _defaultInstance = CoreMarket();
  static CoreMarket _instance = _defaultInstance;

  static CoreMarket get instance => _instance;

  static void setInstanceForTest(CoreMarket? value) {
    _instance = value ?? _defaultInstance;
  }

  final http.Client _client;

  Future<String> sourceUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final custom = prefs.getString(_sourceKey)?.trim();
    if (custom != null && custom.isNotEmpty) {
      // 坏源自清：残留已删仓地址强制校正回默认，不让用户手动改。
      if (_deadSourceMarks.any(custom.contains)) {
        await prefs.remove(_sourceKey);
      } else {
        return custom;
      }
    }
    return defaultSources.first;
  }

  Future<void> setSourceUrl(String? url) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = url?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      await prefs.remove(_sourceKey);
    } else {
      await prefs.setString(_sourceKey, trimmed);
    }
  }

  /// 拉索引。直连失败就依次换备用源，全都失败才报错。
  Future<CoreMarketIndex> fetchIndex({String? overrideUrl}) async {
    final primary = overrideUrl ?? await sourceUrl();
    final candidates = <String>[
      primary,
      ...defaultSources.where((item) => item != primary),
    ];
    Object? lastError;
    var allNotFound = true;
    for (final url in candidates) {
      try {
        return await _fetchOne(url);
      } catch (error) {
        lastError = error;
        if (error is! CoreMarketException || error.statusCode != 404) {
          allNotFound = false;
        }
      }
    }
    // 全源 404 = 清单还没上架，不是故障：给空清单，界面显示暂无可换核心，
    // 不再把 404 摆给用户。连不上/格式错仍报错可重试。
    if (allNotFound) {
      return CoreMarketIndex(releases: const [], sourceUrl: primary);
    }
    throw CoreMarketException(
      lastError is CoreMarketException
          ? lastError.message
          : '市场暂时连不上，稍后再试',
    );
  }

  Future<CoreMarketIndex> _fetchOne(String url) async {
    final response = await _client
        .get(Uri.parse(url), headers: const {'Cache-Control': 'no-cache'})
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw CoreMarketException(
        '市场索引读取失败（${response.statusCode}）',
        statusCode: response.statusCode,
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const CoreMarketException('市场索引格式不对');
    }
    if (decoded is! Map) {
      throw const CoreMarketException('市场索引格式不对');
    }
    final rawReleases = decoded['cores'] ?? decoded['releases'];
    if (rawReleases is! List) {
      throw const CoreMarketException('市场里没有核心清单');
    }
    final releases = <CoreMarketRelease>[];
    for (final item in rawReleases) {
      if (item is! Map) continue;
      final release = CoreMarketRelease.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (release != null) releases.add(release);
    }
    if (releases.isEmpty) {
      throw const CoreMarketException('市场里没有可用的核心');
    }
    return CoreMarketIndex(
      releases: releases,
      sourceUrl: url,
      updated: decoded['updated'] is String
          ? decoded['updated'] as String
          : null,
    );
  }

  /// 当前平台支持换核吗。
  static bool get supported {
    try {
      CoreLibraryTarget target;
      if (Platform.isAndroid) {
        target = switch (ffi.Abi.current()) {
          ffi.Abi.androidArm => CoreLibraryTarget.androidArmv7,
          ffi.Abi.androidArm64 => CoreLibraryTarget.androidArm64,
          _ => throw const CoreMarketException('unsupported'),
        };
      } else if (Platform.isWindows) {
        target = CoreLibraryTarget.windowsX64;
      } else if (Platform.isLinux) {
        target = CoreLibraryTarget.linuxX64;
      } else if (Platform.isMacOS) {
        target = switch (ffi.Abi.current()) {
          ffi.Abi.macosArm64 => CoreLibraryTarget.macOSArm64,
          ffi.Abi.macosX64 => CoreLibraryTarget.macOSX64,
          _ => throw const CoreMarketException('unsupported'),
        };
      } else {
        throw const CoreMarketException('unsupported');
      }
      // 只是校验平台，不用结果。
      target.name;
      return true;
    } on CoreMarketException {
      return false;
    }
  }

  /// 下载产物到私有缓存并校验大小与摘要，返回本地路径。
  Future<String> download(
    CoreMarketArtifact artifact, {
    void Function(CoreMarketProgress)? onProgress,
  }) async {
    final directory = await _cacheDir();
    final target = File('${directory.path}/${artifact.file}');
    final partial = File('${target.path}.part');
    if (await partial.exists()) await partial.delete();

    int received;
    try {
      received = await _downloadOnce(artifact, partial, onProgress);
    } on CoreMarketException {
      final mirror = mirrorUrl(artifact.url);
      if (mirror == artifact.url) rethrow;
      if (await partial.exists()) await partial.delete();
      received = await _downloadOnce(
        artifact,
        partial,
        onProgress,
        overrideUrl: mirror,
      );
    }

    final expectedSize = artifact.size;
    if (expectedSize != null && expectedSize > 0 && received != expectedSize) {
      await partial.delete();
      throw const CoreMarketException('下载不完整，请重试');
    }

    final expectedSha = artifact.sha256;
    if (expectedSha != null && expectedSha.isNotEmpty) {
      final digest = await _digest(partial);
      if (digest != expectedSha) {
        await partial.delete();
        throw const CoreMarketException('文件校验没通过，已丢弃');
      }
    }

    if (await target.exists()) await target.delete();
    await partial.rename(target.path);
    return target.path;
  }

  /// 实际下一遍。失败由调用方决定要不要换镜像重来。
  Future<int> _downloadOnce(
    CoreMarketArtifact artifact,
    File partial,
    void Function(CoreMarketProgress)? onProgress, {
    String? overrideUrl,
  }) async {
    final url = overrideUrl ?? artifact.url;
    final request = http.Request('GET', Uri.parse(url));
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw CoreMarketException('下载失败（${response.statusCode}）');
    }
    final total = response.contentLength ?? artifact.size;
    var received = 0;
    final sink = partial.openWrite();
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(CoreMarketProgress(received, total));
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return received;
  }

  /// 把同一个产物的两种镜像地址互相换：
  /// jsDelivr 的 CDN 和 GitHub raw 各有各的墙，一条不通换另一条。
  static String mirrorUrl(String url) {
    final jsdelivr = RegExp(
      r'^https://cdn\.jsdelivr\.net/gh/([^/]+)/([^/@]+)@([^/]+)/(.*)$',
    ).firstMatch(url);
    if (jsdelivr != null) {
      final owner = jsdelivr.group(1);
      final repo = jsdelivr.group(2);
      final ref = jsdelivr.group(3);
      final path = jsdelivr.group(4);
      return 'https://raw.githubusercontent.com/$owner/$repo/$ref/$path';
    }
    final raw = RegExp(
      r'^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/([^/]+)/(.*)$',
    ).firstMatch(url);
    if (raw != null) {
      final owner = raw.group(1);
      final repo = raw.group(2);
      final ref = raw.group(3);
      final path = raw.group(4);
      return 'https://cdn.jsdelivr.net/gh/$owner/$repo@$ref/$path';
    }
    return url;
  }

  Future<String> _digest(File file) async {
    final sink = _DigestSink();
    final converter = sha256.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      converter.add(chunk);
    }
    converter.close();
    return sink.value;
  }

  Future<Directory> _cacheDir() async {
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/core_market');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  /// 清掉市场缓存里没被启用的旧包。
  Future<void> clearCache({String? keepPath}) async {
    try {
      final directory = await _cacheDir();
      await for (final entity in directory.list()) {
        if (entity is! File) continue;
        if (keepPath != null && entity.path == keepPath) continue;
        try {
          await entity.delete();
        } on FileSystemException {
          // 正被映射的库文件删不掉，下次启动再清。
        }
      }
    } on FileSystemException {
      // 缓存目录不存在时无需处理。
    }
  }

  void close() => _client.close();
}

class _DigestSink implements Sink<Digest> {
  String value = '';

  @override
  void add(Digest data) {
    value = data.toString();
  }

  @override
  void close() {}
}
