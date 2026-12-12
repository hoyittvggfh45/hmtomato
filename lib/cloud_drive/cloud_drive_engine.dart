/// 网盘引擎：把五家网盘的客户端结果归一成魔蚁的目录/详情/播放模型。
///
/// 网盘作为一个“站”进站点列表（id `cloud:<网盘>`），文件夹作分类下钻，
/// 视频文件作卡片，走现有的浏览与播放链路，不做文件管理器式素列表。
///
/// 文件夹浏览：根目录列顶层文件夹卡 + 本夹视频卡；点文件夹卡以
/// `folderId` 为 category 再次请求目录，逐级下钻、层级不限（复用
/// Drama kind=folder 的现有下钻链路）；根目录首张卡是虚拟文件夹
/// “全部”，点进去是跨文件夹聚合视图（遍历上限见 [_AggregateCaps]）。
/// 夹内搜索：有站方搜索接口的用接口，没有的取当前夹列表按名过滤。
///
/// 剧集分组（飞牛式媒体库组织）：同一目录里文件名解析出同一剧名
/// + 不同集号的视频归成一个“剧集”条目，进详情选集；单集、无集号、
/// 集号重复的文件保持单卡，不硬归。光盘结构：VIDEO_TS/BDMV 文件夹
/// 归成一个光盘条目，VOB 分段归成一个“正片”条目；光盘只走 mpv。
///
/// 封面：①网盘缩略图 ②同夹同名图片的缩略图 ③占位；来源记在缓存里，
/// 详情页 tags 如实标注。直链播放：视频/音频取直链进自有播放器，
/// 不嵌网盘官方网页播放器；图片走 pics:// 浏览；字幕与其他类型只
/// 展示、不可播。疑似广告视频默认隐藏（设置里可显示），只过滤显示，
/// 绝不删文件。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'cloud_drive_models.dart';
import 'cloud_115_offline.dart';
import 'cloud_credential_store.dart';
import 'cloud_drive_types.dart';
import 'cloud_filename.dart';
import 'cloud_provider_pikpak.dart';
import 'cloud_providers.dart';
import 'pan_empty_folder_clean.dart';

/// “全部”聚合视图的遍历上限（与 TVBox_Web 的 maxDepth 3 口径一致，
/// 再加文件夹数与条数上限，避免大网盘一次遍历拖垮界面）。
class _AggregateCaps {
  /// 最多遍历多少个文件夹。
  static const maxFolders = 24;

  /// 最多汇总多少条视频。
  static const maxVideos = 300;

  /// 最多下钻几层（根目录为第 1 层）。
  static const maxDepth = 3;

  /// 每个文件夹最多取几页（聚合时只取前 2 页，避免单夹巨量拖慢）。
  static const maxPagesPerFolder = 2;
}

/// “全部”聚合视图的虚拟分类 id（文件夹卡的 folderId）。
const cloudDriveAllCategory = '__all__';

/// 目录页内存缓存条目：一个文件夹一页的原始文件列表。
class _FolderPageEntry {
  const _FolderPageEntry(this.files, this.hasMore);
  final List<CloudDriveFile> files;
  final bool hasMore;
}

/// 目录里一条卡片的缓存条目（详情/播放时取回文件信息与封面来源）。
class _CachedEntry {
  const _CachedEntry({
    required this.file,
    required this.coverSource,
    this.parentFolderId = '',
  });

  final CloudDriveFile file;
  final CloudCoverSource coverSource;

  /// 该文件所在的父文件夹 id（空表示未知）：内存缓存丢了之后，
  /// 靠它去父目录重列找回文件，不再回“已过期”。
  final String parentFolderId;
}

/// 剧集分组条目：成员文件按集号排序，详情时展开为选集。
class _GroupedEntry {
  const _GroupedEntry({
    required this.members,
    required this.episodeTitles,
    required this.episodeNumbers,
    required this.coverSource,
    this.forceMpv = false,
  });

  /// 成员文件（已按集号升序；VOB 组只有最大的一个 VOB）。
  final List<CloudDriveFile> members;

  /// 与 [members] 一一对应的选集标题（“第X集”或“正片”）。
  final List<String> episodeTitles;

  /// 与 [members] 一一对应的集号（选集排序与续播定位用）。
  final List<int> episodeNumbers;
  final CloudCoverSource coverSource;

  /// VOB 正片组强制走 mpv（DVD 内容）；普通剧集组为假。
  final bool forceMpv;
}

/// 光盘条目：详情时现取文件夹内容找正片文件。
class _DiscEntry {
  const _DiscEntry({
    required this.providerId,
    required this.folderId,
    required this.discType,
    this.encrypted = false,
  });

  final String providerId;
  final String folderId;

  /// 'dvd'（VIDEO_TS）或 'bd'（BDMV）。
  final String discType;

  /// 是否检出 AACS 加密（BDMV 里有 AACS 文件夹时为真，播不了）。
  final bool encrypted;
}

/// FNV-1a 32 位哈希（十六进制）：分组 id 须跨进程稳定，String.hashCode
/// 不保证跨次运行一致，不能用。
String _fnv1aHex(String value) {
  var hash = 0x811c9dc5;
  for (final unit in value.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

class CloudDriveEngine {
  CloudDriveEngine({
    required CloudCredentialStore credentialStore,
    required http.Client httpClient,
    required bool Function() showSuspectedAds,
    Map<String, CloudDriveProvider>? providers,
    Future<Directory> Function()? catalogCacheDir,
  }) : _credentialStore = credentialStore,
       _httpClient = httpClient,
       _showSuspectedAds = showSuspectedAds,
       _catalogCacheDir = catalogCacheDir,
       _providers = providers ??
           {for (final p in createCloudDriveProviders()) p.id: p} {
    for (final provider in _providers.values) {
      provider.onCredentialsRefreshed = (providerId, credentials) {
        _credentialStore.save(providerId, credentials);
        _clearCatalogCaches(clearFileCache: true);
      };
      provider.onSessionExpired = (providerId, expiredCookie) {
        // 只清「存着的正是那份过期凭证」的情况：在途旧请求的过期
        // 报错不许清掉刚重新登录的新凭证。
        final stored = _credentialStore.load(providerId);
        if (stored != null &&
            (stored.fields['cookie'] ?? '') == expiredCookie) {
          _credentialStore.clear(providerId);
          _clearCatalogCaches(clearFileCache: true);
        }
      };
    }
  }

  final CloudCredentialStore _credentialStore;
  final http.Client _httpClient;
  final bool Function() _showSuspectedAds;
  final Map<String, CloudDriveProvider> _providers;

  /// 卡片缓存（详情/播放时取回文件信息），简单 FIFO，上限 500 条。
  final Map<String, _CachedEntry> _cache = {};
  static const _cacheCap = 500;

  /// 整理路径缓存（2026-11-30 自动整理批）：「网盘|锚点|
  /// 段/段/…」→ 已解析出的夹 (id, 全路径)。整理是成批同
  /// 前缀移动（媒体库/女优专辑被几十个文件共用），逐级列
  /// 夹只走一遍——防封控口径下不为整理猛刷列表接口。建夹
  /// 失败不入缓存；进程重启自然重解析。
  final Map<String, ({String id, String path})> _organizeFolderIds = {};

  /// 剧集分组缓存（卡片 id → 分组成员），与 [_cache] 同口径 FIFO。
  final Map<String, _GroupedEntry> _groups = {};

  /// 光盘条目缓存（卡片 id → 光盘文件夹信息），与 [_cache] 同口径 FIFO。
  final Map<String, _DiscEntry> _discs = {};

  /// 目录页缓存（2026-11-27 问题 6「文件夹秒开」）：片库站入口
  /// 与网盘页都经本引擎取目录，此前零缓存、每次点文件夹都现拉
  /// 网络，弱网下点完长时间没动静。两级缓存：
  /// - 内存层存原始文件页（键 '<盘>|<文件夹>|<页>'），命中后
  ///   照常走 _toCatalogPage 转换（文件条目/分组/光盘缓存一并
  ///   重建），同时后台静默刷新，数据变了下一开就是新的；
  /// - 落盘层存转换后的条目页精简字段（Drama 的 JSON：标题/
  ///   封面/类型/文件夹 id 等展示字段，不含凭证与取链私有字
  ///   段），重启软件后第一开也能先出画、再后台刷新回填。
  /// 凭证刷新/会话过期即整表清掉，不给换账号后看旧账号目录
  /// 的机会。落盘目录由构造方注入（测试不注入即禁用落盘）。
  final Map<String, _FolderPageEntry> _folderPages = {};
  static const _folderPageCap = 96;
  final Set<String> _refreshingPages = {};
  final Map<String, CatalogPage> _diskPages = {};
  static const _diskPageCap = 128;
  Future<void>? _diskLoadFuture;
  Timer? _diskWriteTimer;
  final Future<Directory> Function()? _catalogCacheDir;

  /// 文件信息落盘缓存（2026-12-10 文件信息过期修复批）：
  /// 内存缓存（[_cache]/[_groups]/[_discs]，上限 500 条 FIFO）
  /// 丢了是旧详情页报“已过期”的根因——进程重启、
  /// 满 500 条顶掉、引擎重建都会丢，丢了就回空选集加过期
  /// 提示。文件本身没有期限，丢的只是内存里那条信息。
  /// 所以三张表各加一层落盘（上限 2000 条，比内存层大，
  /// 内存顶掉的条目盘里还在）：详情/播放缓存未命中时先从
  /// 盘里恢复，再走父目录重列，实在找不回来才报真实原因，
  /// “已过期”这句不再出现。凭证刷新/会话过期时
  /// 整表清掉（见 [_clearCatalogCaches]），不给换账号后看
  /// 旧账号文件的机会。落盘只存文件信息与封面来源，不含凭证。
  final Map<String, _CachedEntry> _diskFileEntries = {};
  final Map<String, _GroupedEntry> _diskGroups = {};
  final Map<String, _DiscEntry> _diskDiscs = {};
  static const _diskFileCap = 2000;
  Future<void>? _fileCacheLoadFuture;
  Timer? _fileCacheWriteTimer;

  /// 目录页静默刷新发现新文件的钩子（2026-11-29 刮削后台
  /// 自动批挂）：刷新成功且新页里有旧页没有的文件 id 时，
  /// 以 (网盘 id, 文件夹 id, 新出现的文件) 回调一次。队列
  /// 侧据此把新文件喂进后台刮削；钩子本身不做任何判定，
  /// 回调抛错不影响刷新主流程。
  void Function(
    String providerId,
    String folderId,
    List<CloudDriveFile> newFiles,
  )?
  onFolderPageRefreshed;

  /// STRM 内容读取上限（指针文件只有几行，8KB 足够；超了也只取前 8KB）。
  static const _strmMaxBytes = 8192;

  /// STRM 内容读取超时。
  static const _strmTimeout = Duration(seconds: 15);

  /// 站点 id `cloud:<网盘>` → 网盘 id；不是网盘站返回 ''。
  static String providerIdOf(String sourceId) {
    if (!sourceId.startsWith('cloud:')) return '';
    return sourceId.substring('cloud:'.length);
  }

  /// 站点 id 是否网盘站。
  static bool isCloudSource(String sourceId) => sourceId.startsWith('cloud:');

  /// 卡片 id：`<网盘>:<文件 id>`（跨网盘不重，目录合并去重不串台）。
  static String dramaId(String providerId, String fileId) => '$providerId:$fileId';

  /// 从卡片 id 还原文件 id（去掉 `<网盘>:` 前缀）。
  static String fileIdOf(String dramaIdValue) {
    final idx = dramaIdValue.indexOf(':');
    return idx < 0 ? dramaIdValue : dramaIdValue.substring(idx + 1);
  }

  CloudDriveProvider? _provider(String providerId) => _providers[providerId];

  CloudCredentials _credentials(String providerId) {
    final creds = _credentialStore.load(providerId);
    if (creds == null) {
      throw AppFailure('该网盘未登录，请先在设置 → 网盘登录里扫码登录');
    }
    return creds;
  }

  // -------------------------------------------------------------------------
  // 115 离线接入（演员库详情页，见 cloud_115_offline.dart）
  // -------------------------------------------------------------------------

  /// 115 是否已登录（存有 cookie 凭证）。
  bool get pan115LoggedIn {
    final creds = _credentialStore.load('pan115');
    return (creds?.fields['cookie'] ?? '').isNotEmpty;
  }

  /// 115 离线客户端：未登录返回 null（复用既有 qandroid
  /// 会话 cookie，不另起登录）。
  Pan115OfflineClient? pan115OfflineClient() {
    final creds = _credentialStore.load('pan115');
    final cookie = creds?.fields['cookie'] ?? '';
    if (cookie.isEmpty) return null;
    return Pan115OfflineClient(client: _httpClient, cookie: cookie);
  }

  /// PikPak 是否已登录（存有 refresh_token 凭证）。
  bool get pikPakLoggedIn {
    final creds = _credentialStore.load('pikpak');
    return (creds?.fields['refresh_token'] ?? '').isNotEmpty;
  }

  /// PikPak 磁力/直链离线提交（额度与 115 分开记）。未登录
  /// 抛 [AppFailure]，调用方按未登录引导处理。
  Future<String> submitPikPakOffline(String url, {String? name}) async {
    final provider = _provider('pikpak');
    if (provider is! PikPakProvider) throw AppFailure('PikPak 网盘不可用');
    return provider.submitOffline(
      _httpClient,
      _credentials('pikpak'),
      url,
      name: name,
    );
  }

  /// 115 按关键词搜文件（根目录搜索即全盘范围）。
  Future<List<CloudDriveFile>> searchPan115Files(String keyword) async {
    final provider = _provider('pan115');
    if (provider == null) return const [];
    final credentials = _credentials('pan115');
    return provider.search(
      _httpClient,
      credentials,
      keyword,
      provider.rootFolderId,
    );
  }

  /// 115 账号信息（昵称/VIP 到期等）：未登录、provider 不
  /// 在或接口读不到一律回 null、不抛错——会员状态只是如
  /// 实展示用（见 pan115IsVip），读不到就降级不显，绝不
  /// 挡播放。
  Future<Pan115AccountInfo?> pan115AccountInfo() async {
    final provider = _provider('pan115');
    if (provider is! Pan115Provider) return null;
    if (!pan115LoggedIn) return null;
    try {
      return await provider.accountInfo(_httpClient, _credentials('pan115'));
    } catch (_) {
      return null;
    }
  }

  /// 115 文件取直链（复用 Pan115Provider.directLink 既有链，
  /// 返回的 headers 已按取链口径组装好）。
  Future<CloudDirectLink> pan115DirectLink(CloudDriveFile file) async {
    final provider = _provider('pan115');
    if (provider == null) throw AppFailure('115 网盘不可用');
    final credentials = _credentials('pan115');
    return provider.directLink(_httpClient, credentials, file);
  }

  // -------------------------------------------------------------------------
  // 刮削归档：建分类文件夹 + 移动文件（2026-11-28 补移动批）
  // -------------------------------------------------------------------------

  /// 确保网盘根目录下名为 [folderName] 的文件夹存在，返回
  /// 它的条目：先翻根目录列表按名找（找到直接用、绝不重
  /// 建），找不到才调 provider 建夹。建夹后清目录缓存（根
  /// 列表已变）。只在根目录一层建，不递归建多级。
  Future<CloudDriveFile> ensureRootFolder(
    String providerId,
    String folderName,
  ) async {
    final provider = _provider(providerId);
    if (provider == null) throw AppFailure('未知的网盘：$providerId');
    final credentials = _credentials(providerId);
    try {
      for (var page = 1; page <= 10; page++) {
        final result = await provider.listFolder(
          _httpClient,
          credentials,
          provider.rootFolderId,
          page,
        );
        for (final file in result.files) {
          if (file.isFolder && file.name == folderName) return file;
        }
        if (!result.hasMore) break;
      }
      final created = await provider.createFolder(
        _httpClient,
        credentials,
        provider.rootFolderId,
        folderName,
      );
      _clearCatalogCaches();
      return created;
    } on CloudDriveException catch (e) {
      throw AppFailure(e.message);
    }
  }

  /// 归档移动一步到位：根下确保分类文件夹 → 把条目移入。
  /// [fileId] 是网盘侧文件 id（不是卡片 id）；文件本体优先
  /// 从条目缓存取（百度移动要靠它带回的 extra['path']），
  /// 缓存没有时用只有 id 的最小条目——百度会因此如实报
  /// 「缺少文件路径」，其余四家照常可移。移完清目录缓存
  /// （源文件夹列表已变）。失败回 (false, 原因)，不抛错，
  /// 调用方（归档器）逐条记账、不连坐。
  Future<({bool moved, String reason})> archiveMoveToCategoryFolder({
    required String providerId,
    required String fileId,
    required String folderName,
  }) async {
    final provider = _provider(providerId);
    if (provider == null) return (moved: false, reason: '未知的网盘：$providerId');
    try {
      final folder = await ensureRootFolder(providerId, folderName);
      final credentials = _credentials(providerId);
      final cached = _cache[dramaId(providerId, fileId)]?.file;
      final file =
          cached ??
          CloudDriveFile(
            id: fileId,
            name: '',
            isFolder: false,
            kind: CloudFileKind.other,
          );
      await provider.moveFile(
        _httpClient,
        credentials,
        file,
        folder.id,
        targetFolderPath: folder.extra['path'],
      );
      _clearCatalogCaches();
      return (moved: true, reason: '已移入「$folderName」');
    } on AppFailure catch (e) {
      return (moved: false, reason: e.message);
    } on CloudDriveException catch (e) {
      return (moved: false, reason: e.message);
    } catch (e) {
      return (moved: false, reason: '移动失败：$e');
    }
  }

  /// 后台发现专用列取（2026-11-29 刮削后台自动批）：按页
  /// 直取一家网盘一个文件夹的原始文件页（不经目录页缓存
  /// 转换），顺手把文件条目记进条目缓存（已有不覆盖）——
  /// 广告处置真移要靠条目缓存里的文件本体（百度 path 等
  /// 在 extra 里）。失败抛 [AppFailure]，调用方（队列）按
  /// 退避口径处理。
  Future<({List<CloudDriveFile> files, bool hasMore})> listDriveFolderFiles(
    String providerId,
    String folderId,
    int page,
  ) async {
    final provider = _provider(providerId);
    if (provider == null) throw AppFailure('未知的网盘：$providerId');
    final credentials = _credentials(providerId);
    try {
      final result = await provider.listFolder(
        _httpClient,
        credentials,
        folderId,
        page,
      );
      for (final file in result.files) {
        final key = dramaId(providerId, file.id);
        if (!_cache.containsKey(key)) {
          _remember(key, file, CloudCoverSource.placeholder,
              parentFolderId: folderId);
        }
      }
      return (files: result.files, hasMore: result.hasMore);
    } on CloudDriveException catch (e) {
      throw AppFailure(e.message);
    }
  }

  /// 网盘根文件夹 id（未知的网盘回空串）。
  String driveRootFolderId(String providerId) =>
      _provider(providerId)?.rootFolderId ?? '';

  /// 已登录（存有凭证）的网盘 id 列表（限本引擎认识的网盘）。
  List<String> loggedInDriveIds() =>
      _credentialStore.loggedInProviderIds(_providers.keys);

  /// 该网盘是否支持清理空文件夹（删除文件夹能力）。
  bool driveSupportsEmptyFolderClean(String providerId) =>
      _provider(providerId)?.supportsDeleteFolder ?? false;

  EmptyFolderCleaner _emptyFolderCleaner(String providerId) {
    final provider = _provider(providerId);
    if (provider == null) throw AppFailure('未知的网盘：$providerId');
    if (!provider.supportsDeleteFolder) {
      throw AppFailure('${provider.displayName} 不支持删除文件夹');
    }
    return EmptyFolderCleaner(
      provider: provider,
      httpClient: _httpClient,
      credentials: _credentials(providerId),
    );
  }

  /// 扫描空/广告文件夹清单（只读不删，手动触发）。
  Future<EmptyFolderScanResult> scanEmptyFolders(
    String providerId, {
    void Function(int scannedFolders)? onProgress,
  }) => _emptyFolderCleaner(providerId).scan(onProgress: onProgress);

  /// 删除用户已确认的清单（逐夹删前复核，失败如实回）。
  Future<List<EmptyFolderDeleteOutcome>> deleteEmptyFolders(
    String providerId,
    List<EmptyFolderCleanTarget> targets, {
    void Function(int done, int total)? onProgress,
  }) async {
    final outcomes = await _emptyFolderCleaner(
      providerId,
    ).deleteTargets(targets, onProgress: onProgress);
    if (outcomes.any((o) => o.deleted)) {
      _clearCatalogCaches(clearFileCache: true);
    }
    return outcomes;
  }

  /// 把文件移回指定 id 的文件夹（广告处置回退用）：文件与
  /// 目标夹本体优先从条目缓存取（百度的路径在 extra 里），
  /// 缓存没有时用只有 id 的最小条目——百度会因此如实报缺
  /// 路径、回退失败，文件仍留在广告夹里可人工移回。失败
  /// 回 (false, 原因)，不抛错。
  Future<({bool moved, String reason})> moveDriveFileToFolderById({
    required String providerId,
    required String fileId,
    required String targetFolderId,
  }) async {
    final provider = _provider(providerId);
    if (provider == null) return (moved: false, reason: '未知的网盘：$providerId');
    try {
      final credentials = _credentials(providerId);
      final file =
          _cache[dramaId(providerId, fileId)]?.file ??
          CloudDriveFile(
            id: fileId,
            name: '',
            isFolder: false,
            kind: CloudFileKind.other,
          );
      final cachedFolder = _cache[dramaId(providerId, targetFolderId)]?.file;
      final targetPath = targetFolderId == provider.rootFolderId
          ? (cachedFolder?.extra['path'] ?? '/')
          : cachedFolder?.extra['path'];
      await provider.moveFile(
        _httpClient,
        credentials,
        file,
        targetFolderId,
        targetFolderPath: targetPath,
      );
      _clearCatalogCaches();
      return (moved: true, reason: '已移回原文件夹');
    } on AppFailure catch (e) {
      return (moved: false, reason: e.message);
    } on CloudDriveException catch (e) {
      return (moved: false, reason: e.message);
    } catch (e) {
      return (moved: false, reason: '移动失败：$e');
    }
  }

  /// 整理移动一步到位（2026-11-30 自动整理批）：从锚点
  /// 夹（[anchorFolderId] 为空＝根目录）起，对 [segments]
  /// 逐级「按名找夹、没有就建」，最后把文件移入最末一
  /// 级。找夹只翻本夹列表（上限 10 页，与 ensureRootFolder
  /// 同口径），解析结果按路径进 [_organizeFolderIds] 缓
  /// 存，同前缀的后续文件不再重复列夹。
  ///
  /// 移动后处理与归档移动同口径：清目录缓存（源/目标列
  /// 表都变了）；条目缓存里的文件本体若带路径（百度的
  /// extra['path']），按新位置重算回填——百度取链靠路径，
  /// 不回填海报墙点卡就会拿着旧路径播不了。其余四家取
  /// 链只凭 id、extra 不动。
  ///
  /// 失败回 (moved: false, 原因)，不抛错（整理是后台低
  /// 优先，失败只记账跳过、不连坐不重试风暴）。
  Future<
    ({
      bool moved,
      String reason,
      String targetFolderId,
      String targetFolderPath,
    })
  >
  organizeMoveToFolderPath({
    required String providerId,
    required String fileId,
    required String anchorFolderId,
    required List<String> segments,
  }) async {
    final provider = _provider(providerId);
    if (provider == null) {
      return (
        moved: false,
        reason: '未知的网盘：$providerId',
        targetFolderId: '',
        targetFolderPath: '',
      );
    }
    if (segments.isEmpty) {
      return (
        moved: false,
        reason: '整理目标路径为空',
        targetFolderId: '',
        targetFolderPath: '',
      );
    }
    try {
      final credentials = _credentials(providerId);
      final rootId = provider.rootFolderId;
      var currentId = anchorFolderId.isEmpty ? rootId : anchorFolderId;
      // 锚点全路径（根下相对、段以 / 连）：根为 ''；非根锚
      // 点（现成女优专辑）优先取条目缓存里的夹本体路径。
      var currentPath = '';
      if (anchorFolderId.isNotEmpty && anchorFolderId != rootId) {
        final anchorFile = _cache[dramaId(providerId, anchorFolderId)]?.file;
        final anchorPath = anchorFile?.extra['path'];
        if (anchorPath != null && anchorPath.isNotEmpty) {
          currentPath = anchorPath.startsWith('/')
              ? anchorPath.substring(1)
              : anchorPath;
        } else if (anchorFile != null && anchorFile.name.isNotEmpty) {
          // 只有夹名没路径：路径记账按夹名近似（仅供账本
          // 显示；移动本身凭 id 落，百度锚点内移动要靠目
          // 标夹路径——取不到时 moveFile 会如实报缺路径）。
          currentPath = anchorFile.name;
        }
      }
      final walked = <String>[];
      for (final segment in segments) {
        walked.add(segment);
        final cacheKey =
            '$providerId|$anchorFolderId|${walked.join('/')}';
        final hit = _organizeFolderIds[cacheKey];
        if (hit != null) {
          currentId = hit.id;
          currentPath = hit.path;
          continue;
        }
        CloudDriveFile? found;
        for (var page = 1; page <= 10; page++) {
          final result = await provider.listFolder(
            _httpClient,
            credentials,
            currentId,
            page,
          );
          for (final file in result.files) {
            if (file.isFolder && file.name == segment) {
              found = file;
              break;
            }
          }
          if (found != null || !result.hasMore) break;
        }
        var folder = found;
        if (folder == null) {
          folder = await provider.createFolder(
            _httpClient,
            credentials,
            currentId,
            segment,
          );
          _clearCatalogCaches();
        }
        final folderPath = folder.extra['path']?.isNotEmpty == true
            ? (folder.extra['path']!.startsWith('/')
                  ? folder.extra['path']!.substring(1)
                  : folder.extra['path']!)
            : (currentPath.isEmpty ? segment : '$currentPath/$segment');
        _organizeFolderIds[cacheKey] = (id: folder.id, path: folderPath);
        currentId = folder.id;
        currentPath = folderPath;
      }

      final cached = _cache[dramaId(providerId, fileId)]?.file;
      final file =
          cached ??
          CloudDriveFile(
            id: fileId,
            name: '',
            isFolder: false,
            kind: CloudFileKind.other,
          );
      await provider.moveFile(
        _httpClient,
        credentials,
        file,
        currentId,
        targetFolderPath: currentPath.isEmpty ? '/' : '/$currentPath',
      );
      // 移后回填条目缓存：带路径的家（百度）按新位置重算
      // 文件路径，免得取链拿着旧路径失效。
      if (cached != null && cached.extra['path']?.isNotEmpty == true) {
        final newPath = currentPath.isEmpty
            ? '/${cached.name}'
            : '/$currentPath/${cached.name}';
        if (newPath != cached.extra['path']) {
          _remember(
            dramaId(providerId, fileId),
            CloudDriveFile(
              id: cached.id,
              name: cached.name,
              isFolder: cached.isFolder,
              kind: cached.kind,
              sizeBytes: cached.sizeBytes,
              modifiedMs: cached.modifiedMs,
              durationSeconds: cached.durationSeconds,
              thumbnailUrl: cached.thumbnailUrl,
              extra: {...cached.extra, 'path': newPath},
            ),
            _cache[dramaId(providerId, fileId)]?.coverSource ??
                CloudCoverSource.placeholder,
          );
        }
      }
      _clearCatalogCaches();
      return (
        moved: true,
        reason: '已移入「$currentPath」',
        targetFolderId: currentId,
        targetFolderPath: currentPath,
      );
    } on AppFailure catch (e) {
      return (
        moved: false,
        reason: e.message,
        targetFolderId: '',
        targetFolderPath: '',
      );
    } on CloudDriveException catch (e) {
      return (
        moved: false,
        reason: e.message,
        targetFolderId: '',
        targetFolderPath: '',
      );
    } catch (e) {
      return (
        moved: false,
        reason: '移动失败：$e',
        targetFolderId: '',
        targetFolderPath: '',
      );
    }
  }

  void _remember(
    String key,
    CloudDriveFile file,
    CloudCoverSource coverSource, {
    String parentFolderId = '',
  }) {
    if (_cache.length >= _cacheCap) {
      _cache.remove(_cache.keys.first);
    }
    final entry = _CachedEntry(
      file: file,
      coverSource: coverSource,
      parentFolderId: parentFolderId,
    );
    _cache[key] = entry;
    // 落盘层同记（上限比内存层大，内存顶掉的条目盘里还在，
    // 详情/播放冷开靠它恢复；已有条目只刷新父文件夹，
    // 不把旧的父文件夹信息丢掉）。
    final oldDisk = _diskFileEntries[key];
    _diskFileEntries.remove(key);
    _diskFileEntries[key] = parentFolderId.isEmpty && oldDisk != null
        ? _CachedEntry(
            file: file,
            coverSource: coverSource,
            parentFolderId: oldDisk.parentFolderId,
          )
        : entry;
    while (_diskFileEntries.length > _diskFileCap) {
      _diskFileEntries.remove(_diskFileEntries.keys.first);
    }
    _scheduleFileCacheWrite();
  }

  /// 预置一条文件条目进卡片缓存（2026-11-30 镜像批件①：
  /// 海报墙点卡直达）——墙上条目凭刮削记录自带的文件名
  /// 直接种进来，详情/播放就不再依赖实时列表回填，冷开
  /// 也能命中。已有真身（列表回填过的完整条目）不覆盖、
  /// 只补缺口：缓存里没有该键才种。返回是否就绪（种上
  /// 或本已有真身都算就绪）；网盘未知回 false。
  bool seedFileEntry(String providerId, CloudDriveFile file) {
    if (_provider(providerId) == null) return false;
    final key = dramaId(providerId, file.id);
    if (_cache.containsKey(key)) return true;
    _remember(key, file, CloudCoverSource.placeholder);
    return true;
  }

  void _rememberGroup(String key, _GroupedEntry entry) {
    if (_groups.length >= _cacheCap) {
      _groups.remove(_groups.keys.first);
    }
    _groups[key] = entry;
    _diskGroups.remove(key);
    _diskGroups[key] = entry;
    while (_diskGroups.length > _diskFileCap) {
      _diskGroups.remove(_diskGroups.keys.first);
    }
    _scheduleFileCacheWrite();
  }

  void _rememberDisc(String key, _DiscEntry entry) {
    if (_discs.length >= _cacheCap) {
      _discs.remove(_discs.keys.first);
    }
    _discs[key] = entry;
    _diskDiscs.remove(key);
    _diskDiscs[key] = entry;
    while (_diskDiscs.length > _diskFileCap) {
      _diskDiscs.remove(_diskDiscs.keys.first);
    }
    _scheduleFileCacheWrite();
  }

  // -------------------------------------------------------------------------
  // 目录页缓存（问题 6）
  // -------------------------------------------------------------------------

  /// 缓存键里的账号段（开源目录缓存的通行口径：键＝账号＋cid）：
  /// 凭证内容的 FNV 哈希，不落明文。换账号后键自然不同，旧账号
  /// 的缓存页不会被新账号读到（整表清理是第二道防线）。
  String _accountSeed(CloudCredentials credentials) {
    final keys = credentials.fields.keys.toList()..sort();
    return _fnv1aHex([for (final k in keys) '$k=${credentials.fields[k]}'].join('&'));
  }

  String _pageKey(
    String providerId,
    String accountSeed,
    String folderId,
    int page,
  ) => '$providerId|$accountSeed|$folderId|$page';

  /// 后台列表请求限频闸（问题 6）：刷新/预取这类不挡界面的请求
  /// 彼此至少间隔 300ms，避免一波预取把 115 的 405 限频打出来；
  /// 前台请求（用户正等着的）不走闸、不受影响。
  int _lastBackgroundListMs = 0;

  Future<void> _backgroundGate() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = _lastBackgroundListMs + 300 - now;
    if (wait > 0) {
      await Future<void>.delayed(Duration(milliseconds: wait));
    }
    _lastBackgroundListMs = DateTime.now().millisecondsSinceEpoch;
  }

  void _rememberFolderPage(String key, _FolderPageEntry entry) {
    _folderPages.remove(key);
    _folderPages[key] = entry;
    while (_folderPages.length > _folderPageCap) {
      _folderPages.remove(_folderPages.keys.first);
    }
  }

  void _clearCatalogCaches({bool clearFileCache = false}) {
    _folderPages.clear();
    _diskPages.clear();
    _scheduleDiskWrite();
    if (!clearFileCache) return;
    _diskFileEntries.clear();
    _diskGroups.clear();
    _diskDiscs.clear();
    // 首次懒加载前就清时，旧文件不能在之后又被读回来。
    _fileCacheLoadFuture = Future<void>.value();
    _scheduleFileCacheWrite();
  }

  Future<File?> _diskCacheFile() async {
    final dirFn = _catalogCacheDir;
    if (dirFn == null) return null;
    try {
      final dir = await dirFn();
      return File('${dir.path}/cloud_catalog_pages.json');
    } catch (_) {
      return null;
    }
  }

  /// 文件信息落盘缓存的文件（与目录页缓存分文件写，
  /// 两个写盘定时器互不干扰）。
  Future<File?> _fileCacheFile() async {
    final dirFn = _catalogCacheDir;
    if (dirFn == null) return null;
    try {
      final dir = await dirFn();
      return File('${dir.path}/cloud_file_cache.json');
    } catch (_) {
      return null;
    }
  }

  /// 懒加载文件信息落盘缓存：只在详情/播放缓存未命中时触发，
  /// 启动与浏览不因此多一次读盘。损坏或格式不对就当没有，
  /// 网络现拉为准，不抛错。
  Future<void> _ensureFileCacheLoaded() {
    return _fileCacheLoadFuture ??= () async {
      final file = await _fileCacheFile();
      if (file == null) return;
      try {
        if (!await file.exists()) return;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) return;
        final files = decoded['files'];
        if (files is Map) {
          for (final entry in files.entries) {
            final value = entry.value;
            if (value is! Map) continue;
            final fileJson = value['file'];
            if (fileJson is! Map) continue;
            final coverName = value['cover'] as String? ?? 'placeholder';
            _diskFileEntries.putIfAbsent(entry.key as String, () => _CachedEntry(
              file: CloudDriveFile.fromJson(
                Map<String, dynamic>.from(fileJson),
              ),
              coverSource: CloudCoverSource.values.firstWhere(
                (v) => v.name == coverName,
                orElse: () => CloudCoverSource.placeholder,
              ),
                parentFolderId: value['parent'] as String? ?? '',
              ),
            );
          }
        }
        final groups = decoded['groups'];
        if (groups is Map) {
          for (final entry in groups.entries) {
            final value = entry.value;
            if (value is! Map) continue;
            final members = <CloudDriveFile>[];
            for (final row in value['members'] as List? ?? const []) {
              if (row is Map) {
                members.add(
                  CloudDriveFile.fromJson(Map<String, dynamic>.from(row)),
                );
              }
            }
            if (members.isEmpty) continue;
            _diskGroups.putIfAbsent(entry.key as String, () => _GroupedEntry(
              members: members,
              episodeTitles: [
                for (final t in value['titles'] as List? ?? const [])
                  (t ?? '').toString(),
              ],
              episodeNumbers: [
                for (final n in value['numbers'] as List? ?? const [])
                  (n as num?)?.toInt() ?? 0,
              ],
              coverSource: CloudCoverSource.values.firstWhere(
                (v) => v.name == (value['cover'] as String? ?? 'placeholder'),
                orElse: () => CloudCoverSource.placeholder,
              ),
                forceMpv: value['forceMpv'] == true,
              ),
            );
          }
        }
        final discs = decoded['discs'];
        if (discs is Map) {
          for (final entry in discs.entries) {
            final value = entry.value;
            if (value is! Map) continue;
            _diskDiscs.putIfAbsent(entry.key as String, () => _DiscEntry(
              providerId: value['provider'] as String? ?? '',
              folderId: value['folder'] as String? ?? '',
              discType: value['type'] as String? ?? '',
                encrypted: value['encrypted'] == true,
              ),
            );
          }
        }
      } catch (_) {
        // 缓存文件损坏就当没有，网络现拉为准。
      }
    }();
  }

  void _scheduleFileCacheWrite() {
    if (_catalogCacheDir == null) return;
    _fileCacheWriteTimer?.cancel();
    _fileCacheWriteTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_writeFileCache());
    });
  }

  Future<void> _writeFileCache() async {
    await _ensureFileCacheLoaded();
    final file = await _fileCacheFile();
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      final data = <String, dynamic>{
        'files': {
          for (final entry in _diskFileEntries.entries)
            entry.key: {
              'file': entry.value.file.toJson(),
              'cover': entry.value.coverSource.name,
              'parent': entry.value.parentFolderId,
            },
        },
        'groups': {
          for (final entry in _diskGroups.entries)
            entry.key: {
              'members': [
                for (final m in entry.value.members) m.toJson(),
              ],
              'titles': entry.value.episodeTitles,
              'numbers': entry.value.episodeNumbers,
              'cover': entry.value.coverSource.name,
              'forceMpv': entry.value.forceMpv,
            },
        },
        'discs': {
          for (final entry in _diskDiscs.entries)
            entry.key: {
              'provider': entry.value.providerId,
              'folder': entry.value.folderId,
              'type': entry.value.discType,
              'encrypted': entry.value.encrypted,
            },
        },
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {
      // 落盘失败不影响内存缓存继续顶。
    }
  }

  Future<void> _ensureDiskLoaded() {
    return _diskLoadFuture ??= () async {
      final file = await _diskCacheFile();
      if (file == null) return;
      try {
        if (!await file.exists()) return;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) return;
        for (final entry in decoded.entries) {
          final value = entry.value;
          if (value is! Map) continue;
          _diskPages[entry.key as String] = CatalogPage(
            [
              for (final row in value['items'] as List? ?? const [])
                Drama.fromJson(Map<String, dynamic>.from(row as Map)),
            ],
            hasMore: value['hasMore'] == true,
            warning: value['warning'] as String? ?? '',
            page: (value['page'] as num?)?.toInt() ?? 1,
          );
        }
      } catch (_) {
        // 缓存文件损坏就当没有，网络现拉为准。
      }
    }();
  }

  void _rememberDiskPage(String key, CatalogPage page) {
    if (_catalogCacheDir == null) return;
    _diskPages.remove(key);
    _diskPages[key] = page;
    while (_diskPages.length > _diskPageCap) {
      _diskPages.remove(_diskPages.keys.first);
    }
    _scheduleDiskWrite();
  }

  void _scheduleDiskWrite() {
    if (_catalogCacheDir == null) return;
    _diskWriteTimer?.cancel();
    _diskWriteTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_writeDiskPages());
    });
  }

  Future<void> _writeDiskPages() async {
    final file = await _diskCacheFile();
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      final data = <String, dynamic>{
        for (final entry in _diskPages.entries)
          entry.key: {
            'items': [for (final drama in entry.value.items) drama.toJson()],
            'hasMore': entry.value.hasMore,
            'warning': entry.value.warning,
            'page': entry.value.page,
          },
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {
      // 落盘失败不影响内存缓存继续顶。
    }
  }

  /// 后台静默刷新一页目录：成功就换掉内存/落盘两级缓存，
  /// 失败静默（旧缓存继续顶着，下次打开再试）。
  void _refreshFolderPage(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String folderId,
    int page,
    String key,
    bool isRoot,
  ) {
    if (!_refreshingPages.add(key)) return;
    final oldFiles = _folderPages[key]?.files;
    unawaited(() async {
      try {
        await _backgroundGate();
        final result = await provider.listFolder(
          _httpClient,
          credentials,
          folderId,
          page,
        );
        // 空结果不进缓存、也不覆盖已有缓存（开源目录缓存口径：
        // 空页多半是临时抽风，钉住会把真文件夹显示成空的）。
        if (result.files.isEmpty) return;
        _rememberFolderPage(
          key,
          _FolderPageEntry(result.files, result.hasMore),
        );
        _rememberDiskPage(
          key,
          _toCatalogPage(
            providerId: provider.id,
            files: result.files,
            hasMore: result.hasMore,
            page: page,
            isRoot: isRoot,
            folderId: folderId,
          ),
        );
        // 新文件信号（刮削后台自动批）：新页里旧页没有的
        // 文件 id 喂给钩子，判定与入队都在队列侧。
        final hook = onFolderPageRefreshed;
        if (hook != null) {
          final oldIds = <String>{
            for (final file in oldFiles ?? const <CloudDriveFile>[]) file.id,
          };
          final fresh = [
            for (final file in result.files)
              if (!oldIds.contains(file.id)) file,
          ];
          if (fresh.isNotEmpty) {
            try {
              hook(provider.id, folderId, fresh);
            } catch (_) {
              // 钩子失败不影响刷新主流程。
            }
          }
        }
      } catch (_) {
        // 静默：刷新失败不打扰正在看的旧页。
      } finally {
        _refreshingPages.remove(key);
      }
    }());
  }

  /// 子文件夹预取：当前页出来后，把每个子文件夹的第一页悄悄
  /// 拉进内存缓存（并发 2、最多 6 个、失败静默、不级联），
  /// 用户点哪个子夹都是热开。
  void _prefetchChildren(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String accountSeed,
    List<CloudDriveFile> files,
  ) {
    final targets = <String>[
      for (final file in files)
        if (file.isFolder) file.id,
    ];
    if (targets.isEmpty) return;
    final limited = targets.length > 6 ? targets.sublist(0, 6) : targets;
    var index = 0;
    Future<void> worker() async {
      while (index < limited.length) {
        final folderId = limited[index++];
        final key = _pageKey(provider.id, accountSeed, folderId, 1);
        if (_folderPages.containsKey(key)) continue;
        if (!_refreshingPages.add(key)) continue;
        try {
          await _backgroundGate();
          final result = await provider.listFolder(
            _httpClient,
            credentials,
            folderId,
            1,
          );
          if (result.files.isNotEmpty) {
            _rememberFolderPage(
              key,
              _FolderPageEntry(result.files, result.hasMore),
            );
          }
        } catch (_) {
          // 预取失败静默，用户点进去时照常现拉。
        } finally {
          _refreshingPages.remove(key);
        }
      }
    }

    unawaited(Future.wait([worker(), worker()]));
  }

  // -------------------------------------------------------------------------
  // 目录
  // -------------------------------------------------------------------------

  Future<CatalogPage> catalog({
    required String source,
    required int page,
    required String query,
    required String category,
    bool force = false,
  }) async {
    final providerId = providerIdOf(source);
    final provider = _provider(providerId);
    if (provider == null) throw AppFailure('未知的网盘：$providerId');
    final credentials = _credentials(providerId);
    try {
      if (query.trim().isNotEmpty) {
        return await _search(provider, credentials, query.trim(), category, page);
      }
      await _ensureDiskLoaded();
      final accountSeed = _accountSeed(credentials);
      if (category == cloudDriveAllCategory) {
        return await _aggregateCatalog(provider, credentials, accountSeed, force);
      }
      final folderId = category.isEmpty ? provider.rootFolderId : category;
      final key = _pageKey(providerId, accountSeed, folderId, page);
      final isRoot = folderId == provider.rootFolderId && page == 1;
      final memory = force ? null : _folderPages[key];
      if (memory != null) {
        // 热开：内存有这一页，先出画，后台静默刷新换新数据。
        _refreshFolderPage(provider, credentials, folderId, page, key, isRoot);
        _prefetchChildren(provider, credentials, accountSeed, memory.files);
        return _toCatalogPage(
          providerId: providerId,
          files: memory.files,
          hasMore: memory.hasMore,
          page: page,
          isRoot: isRoot,
          folderId: folderId,
        );
      }
      final disk = force ? null : _diskPages[key];
      if (disk != null) {
        // 重启后第一开：落盘页先出画，后台刷新回填内存层。
        _refreshFolderPage(provider, credentials, folderId, page, key, isRoot);
        return disk;
      }
      final result = await provider.listFolder(
        _httpClient,
        credentials,
        folderId,
        page,
      );
      final catalogPage = _toCatalogPage(
        providerId: providerId,
        files: result.files,
        hasMore: result.hasMore,
        page: page,
        isRoot: isRoot,
        folderId: folderId,
      );
      if (result.files.isNotEmpty) {
        _rememberFolderPage(
          key,
          _FolderPageEntry(result.files, result.hasMore),
        );
        _rememberDiskPage(key, catalogPage);
      }
      _prefetchChildren(provider, credentials, accountSeed, result.files);
      return catalogPage;
    } on CloudDriveException catch (e) {
      throw AppFailure(e.message);
    }
  }

  /// 站内搜索：有接口的用接口；没有的取当前夹列表按名过滤（兜底注明）。
  Future<CatalogPage> _search(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String keyword,
    String category,
    int page,
  ) async {
    final folderId = category.isEmpty || category == cloudDriveAllCategory
        ? provider.rootFolderId
        : category;
    List<CloudDriveFile> files;
    var fallbackNote = '';
    try {
      files = await provider.search(_httpClient, credentials, keyword, folderId);
    } on UnsupportedError {
      final result = await provider.listFolder(
        _httpClient,
        credentials,
        folderId,
        1,
      );
      final lower = keyword.toLowerCase();
      files = result.files
          .where((f) => f.name.toLowerCase().contains(lower))
          .toList();
      fallbackNote = '（该网盘没有站方搜索接口，只在当前文件夹的第一页里按名过滤）';
    }
    final catalogPage = _toCatalogPage(
      providerId: provider.id,
      files: files,
      hasMore: false,
      page: page,
      isRoot: false,
      folderId: folderId,
    );
    if (fallbackNote.isNotEmpty) {
      return CatalogPage(
        catalogPage.items,
        hasMore: catalogPage.hasMore,
        warning: '${catalogPage.warning} $fallbackNote'.trim(),
        page: catalogPage.page,
      );
    }
    return catalogPage;
  }

  /// “全部”聚合目录：与其他目录页同一套两级缓存（问题 6）——
  /// 命中先出画、后台静默刷新；未命中才真遍历。
  Future<CatalogPage> _aggregateCatalog(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String accountSeed,
    bool force,
  ) async {
    final key = _pageKey(provider.id, accountSeed, cloudDriveAllCategory, 1);
    final memory = force ? null : _folderPages[key];
    if (memory != null) {
      _refreshAggregate(provider, credentials, key);
      // 聚合键的条目里 hasMore 槽存的是“是否触顶”（见
      // _fetchAggregate 返回值），不是分页语义。
      return _aggregatePage(provider.id, memory.files, memory.hasMore);
    }
    final disk = force ? null : _diskPages[key];
    if (disk != null) {
      _refreshAggregate(provider, credentials, key);
      return disk;
    }
    final (videos, hitCap) = await _fetchAggregate(provider, credentials);
    final page = _aggregatePage(provider.id, videos, hitCap);
    if (videos.isNotEmpty) {
      _rememberFolderPage(key, _FolderPageEntry(videos, hitCap));
      _rememberDiskPage(key, page);
    }
    return page;
  }

  void _refreshAggregate(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String key,
  ) {
    if (!_refreshingPages.add(key)) return;
    unawaited(() async {
      try {
        await _backgroundGate();
        final (videos, hitCap) = await _fetchAggregate(provider, credentials);
        if (videos.isEmpty) return;
        _rememberFolderPage(key, _FolderPageEntry(videos, hitCap));
        _rememberDiskPage(key, _aggregatePage(provider.id, videos, hitCap));
      } catch (_) {
        // 静默：刷新失败不打扰正在看的旧页。
      } finally {
        _refreshingPages.remove(key);
      }
    }());
  }

  CatalogPage _aggregatePage(
    String providerId,
    List<CloudDriveFile> videos,
    bool hitCap,
  ) {
    final catalogPage = _toCatalogPage(
      providerId: providerId,
      files: videos,
      hasMore: false,
      page: 1,
      isRoot: false,
    );
    final notes = <String>[
      if (catalogPage.warning.isNotEmpty) catalogPage.warning,
      if (hitCap)
        '聚合视图有上限（最多 ${_AggregateCaps.maxFolders} 个文件夹、'
            '${_AggregateCaps.maxVideos} 条视频、${_AggregateCaps.maxDepth} 层），'
            '超出部分请进文件夹逐个查看',
    ];
    return CatalogPage(catalogPage.items, warning: notes.join(' '), page: 1);
  }

  /// “全部”聚合的真遍历：广度优先汇总视频（上限见
  /// [_AggregateCaps]）。原来逐个文件夹串行拉满才出画，弱网下
  /// 长时间没动静；改成一波 3 个文件夹并行（同一文件夹的分页
  /// 仍按页串行），返回值第二项是“是否触顶”。
  Future<(List<CloudDriveFile>, bool)> _fetchAggregate(
    CloudDriveProvider provider,
    CloudCredentials credentials,
  ) async {
    final videos = <CloudDriveFile>[];
    final queue = <({String folderId, int depth})>[
      (folderId: provider.rootFolderId, depth: 1),
    ];
    var visitedFolders = 0;
    var hitCap = false;
    while (queue.isNotEmpty && videos.length < _AggregateCaps.maxVideos) {
      final wave = <({String folderId, int depth})>[];
      while (queue.isNotEmpty && wave.length < 3) {
        if (visitedFolders + wave.length >= _AggregateCaps.maxFolders) {
          hitCap = true;
          break;
        }
        wave.add(queue.removeAt(0));
      }
      if (wave.isEmpty) break;
      visitedFolders += wave.length;
      final results = await Future.wait([
        for (final current in wave)
          _listFolderAllPages(provider, credentials, current.folderId),
      ]);
      for (var i = 0; i < wave.length; i++) {
        final current = wave[i];
        for (final file in results[i]) {
          if (file.isFolder) {
            if (current.depth < _AggregateCaps.maxDepth) {
              queue.add((folderId: file.id, depth: current.depth + 1));
            }
          } else if (file.kind == CloudFileKind.video) {
            if (videos.length < _AggregateCaps.maxVideos) videos.add(file);
          }
        }
      }
    }
    if (queue.isNotEmpty) hitCap = true;
    return (videos, hitCap);
  }

  /// 聚合遍历里单个文件夹的全部页（按页串行，页数上限见
  /// [_AggregateCaps.maxPagesPerFolder]）。
  Future<List<CloudDriveFile>> _listFolderAllPages(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    String folderId,
  ) async {
    final files = <CloudDriveFile>[];
    for (var page = 1; page <= _AggregateCaps.maxPagesPerFolder; page++) {
      final result = await provider.listFolder(
        _httpClient,
        credentials,
        folderId,
        page,
      );
      files.addAll(result.files);
      if (!result.hasMore) break;
    }
    return files;
  }

  /// 文件列表 → 目录页：文件夹卡在前、视频卡在后；封面三级兜底；
  /// 非视频文件（推广 html/chm 等）不进列表；疑似广告视频默认隐藏并计数。
  CatalogPage _toCatalogPage({
    required String providerId,
    required List<CloudDriveFile> files,
    required bool hasMore,
    required int page,
    required bool isRoot,
    String folderId = '',
  }) {
    // 同夹图片索引：base 名 → 缩略图（视频封面第二级兜底用）。
    final imageThumbs = <String, String>{};
    for (final file in files) {
      if (file.kind == CloudFileKind.image && file.thumbnailUrl.isNotEmpty) {
        imageThumbs[_baseName(file.name)] = file.thumbnailUrl;
        if (_isPosterName(file.name)) {
          imageThumbs[''] = file.thumbnailUrl;
        }
      }
    }
    final items = <Drama>[];
    var hiddenAds = 0;
    if (isRoot) {
      // 虚拟文件夹卡“全部”：点进去是跨文件夹聚合视图。
      items.add(
        Drama(
          id: dramaId(providerId, cloudDriveAllCategory),
          source: 'cloud:$providerId',
          title: '全部',
          description: '跨文件夹汇总全部视频',
          kind: 'folder',
          folderId: cloudDriveAllCategory,
        ),
      );
    }
    final folders = files.where((f) => f.isFolder).toList();
    final rest = files.where((f) => !f.isFolder).toList();
    for (final folder in folders) {
      final discType = discTypeOfFolder(folder.name);
      if (discType != null) {
        // 光盘文件夹归成一个光盘条目，不再是可下钻的文件夹卡；
        // 详情时现取夹内内容找正片文件。
        final key = dramaId(providerId, 'disc:${folder.id}');
        _rememberDisc(
          key,
          _DiscEntry(
            providerId: providerId,
            folderId: folder.id,
            discType: discType,
          ),
        );
        items.add(
          Drama(
            id: key,
            source: 'cloud:$providerId',
            title: discType == 'dvd' ? 'DVD 光盘' : '蓝光光盘',
            description: discType == 'dvd'
                ? 'DVD 光盘（VIDEO_TS）· 点进详情播放正片'
                : '蓝光光盘（BDMV）· 点进详情播放正片',
            kind: 'video',
            tags: ['光盘', discType == 'dvd' ? 'DVD' : '蓝光'],
          ),
        );
        continue;
      }
      final key = dramaId(providerId, folder.id);
      _remember(key, folder, CloudCoverSource.placeholder,
          parentFolderId: folderId);
      items.add(
        Drama(
          id: key,
          source: 'cloud:$providerId',
          title: folder.name,
          description: '文件夹',
          kind: 'folder',
          folderId: folder.id,
        ),
      );
    }
    // 推广文件（html/chm/url/txt 等）不进列表（文件夹已在上面单列）；
    // 其余文件一律成卡；疑似广告过滤只对真视频文件生效。
    final visible = <CloudDriveFile>[];
    for (final file in rest) {
      if (!isListableDriveFile(file)) continue;
      // 确定性广告（2026-12-11 xuu62.com.mp4 / vip1129 报障、
      // mp4 小于 80MB / 时长 ≤30 秒硬口径）：关键词、品牌域名、
      // 裸域名文件、小 mp4、短 mp4，不进目录列表；与 _folderDetail
      // 同一过滤。
      if (panNameHasAdKeyword(file.name) ||
          panNameHasAdBrandDomain(file.name) ||
          panNameIsAdDomainFile(file.name) ||
          panFileIsSmallOrShortMp4Ad(file)) {
        hiddenAds++;
        continue;
      }
      if (isSuspectedAdVideo(file) && !_showSuspectedAds()) {
        hiddenAds++;
        continue;
      }
      visible.add(file);
    }
    // VOB 分段：同一目录里只要有 VOB，就归成一个“DVD 正片”条目，
    // IFO/BUP 元数据文件不再单独成卡；没有 VOB 时 IFO/BUP 保持原样。
    final vobs = visible.where((f) => isVobFile(f.name)).toList();
    final singles = <CloudDriveFile>[];
    final groupables = <CloudDriveFile>[];
    for (final file in visible) {
      if (isVobFile(file.name)) continue;
      if (vobs.isNotEmpty && isDiscMetadataFile(file.name)) continue;
      // ISO 不进剧集分组（一个 ISO 就是一张盘）；其它可分组视频
      // （含 STRM）按文件名解析结果进分组候选。
      if (file.kind == CloudFileKind.video &&
          !isIsoFile(file.name) &&
          parseCloudFileName(file.name).groupable) {
        groupables.add(file);
      } else {
        singles.add(file);
      }
    }
    if (vobs.isNotEmpty) {
      items.add(_vobGroupDrama(providerId, vobs, imageThumbs, folderId));
    }
    items.addAll(
      _seriesGroupDramas(providerId, groupables, imageThumbs, singles, folderId),
    );
    for (final file in singles) {
      final cover = _coverFor(file, imageThumbs);
      final key = dramaId(providerId, file.id);
      _remember(key, file, cover.source, parentFolderId: folderId);
      items.add(
        Drama(
          id: key,
          source: 'cloud:$providerId',
          title: file.name,
          description: _fileDescription(file),
          cover: cover.url,
          kind: 'video',
          tags: [
            if (isSuspectedAdVideo(file)) '疑似广告',
            _kindLabel(file.kind),
            if (isStrmFile(file.name)) 'STRM',
            if (isIsoFile(file.name)) 'ISO 光盘',
          ],
        ),
      );
    }
    return CatalogPage(
      items,
      hasMore: hasMore,
      warning: hiddenAds > 0
          ? '已隐藏 $hiddenAds 个疑似广告视频（设置 → 网盘登录里可显示）'
          : '',
      page: page,
    );
  }

  /// VOB 分段归成一个“DVD 正片”条目：主视频取最大的 VOB（DVD 正片
  /// 通常是最大的 VOB 文件），详情只有一集“正片”，播放强制走 mpv。
  Drama _vobGroupDrama(
    String providerId,
    List<CloudDriveFile> vobs,
    Map<String, String> imageThumbs,
    String folderId,
  ) {
    final sorted = [...vobs]
      ..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
    final main = sorted.first;
    final cover = _coverFor(main, imageThumbs);
    final sortedIds = vobs.map((f) => f.id).toList()..sort();
    final key = dramaId(
      providerId,
      'vobgroup:${_fnv1aHex(sortedIds.join('|'))}',
    );
    _remember(dramaId(providerId, main.id), main, cover.source,
        parentFolderId: folderId);
    _rememberGroup(
      key,
      _GroupedEntry(
        members: [main],
        episodeTitles: const ['正片'],
        episodeNumbers: const [1],
        coverSource: cover.source,
        forceMpv: true,
      ),
    );
    return Drama(
      id: key,
      source: 'cloud:$providerId',
      title: 'DVD 正片',
      description: 'DVD 光盘正片（${vobs.length} 个 VOB 分段，已合并）',
      cover: cover.url,
      kind: 'video',
      tags: const ['光盘', 'DVD'],
    );
  }

  /// 剧集分组：同一剧名（归一键 + 季号）且集号互不相同的视频归成
  /// 一个剧集条目；集号重复、只有一部的，退回 [leftovers] 各自成单卡。
  /// 分组 id 由成员 id 排序后哈希，跨进程稳定。
  List<Drama> _seriesGroupDramas(
    String providerId,
    List<CloudDriveFile> groupables,
    Map<String, String> imageThumbs,
    List<CloudDriveFile> leftovers,
    String folderId,
  ) {
    final buckets = <String, List<(CloudDriveFile, ParsedCloudFileName)>>{};
    final order = <String>[];
    for (final file in groupables) {
      final parsed = parseCloudFileName(file.name);
      final key = '${parsed.normalizedKey}|${parsed.season ?? ''}';
      if (!buckets.containsKey(key)) {
        buckets[key] = [];
        order.add(key);
      }
      buckets[key]!.add((file, parsed));
    }
    final groups = <Drama>[];
    for (final key in order) {
      final members = buckets[key]!;
      final episodes = members.map((m) => m.$2.episode!).toSet();
      if (members.length < 2 || episodes.length != members.length) {
        leftovers.addAll(members.map((m) => m.$1));
        continue;
      }
      members.sort((a, b) => a.$2.episode!.compareTo(b.$2.episode!));
      final first = members.first.$2;
      final title = first.season != null
          ? '${first.seriesTitle} 第${first.season}季'
          : first.seriesTitle;
      final sortedIds = members.map((m) => m.$1.id).toList()..sort();
      final groupKey = dramaId(
        providerId,
        'group:${_fnv1aHex(sortedIds.join('|'))}',
      );
      // 封面取成员里第一个非占位封面，都没有时用首个成员的。
      var cover = _coverFor(members.first.$1, imageThumbs);
      for (final member in members) {
        final candidate = _coverFor(member.$1, imageThumbs);
        if (candidate.source != CloudCoverSource.placeholder) {
          cover = candidate;
          break;
        }
      }
      for (final member in members) {
        _remember(
          dramaId(providerId, member.$1.id),
          member.$1,
          _coverFor(member.$1, imageThumbs).source,
          parentFolderId: folderId,
        );
      }
      _rememberGroup(
        groupKey,
        _GroupedEntry(
          members: members.map((m) => m.$1).toList(),
          episodeTitles: members
              .map((m) => '第${m.$2.episode}集')
              .toList(),
          episodeNumbers: members.map((m) => m.$2.episode!).toList(),
          coverSource: cover.source,
        ),
      );
      groups.add(
        Drama(
          id: groupKey,
          source: 'cloud:$providerId',
          title: title,
          description: '共 ${members.length} 集',
          cover: cover.url,
          episodes: members.length,
          kind: 'video',
          tags: [
            '剧集',
            '共${members.length}集',
            if (members.any((m) => isSuspectedAdVideo(m.$1))) '疑似广告',
          ],
        ),
      );
    }
    return groups;
  }

  /// 封面三级兜底：网盘缩略图 → 同名图片 → 占位（空 cover 走现有占位）。
  ({String url, CloudCoverSource source}) _coverFor(
    CloudDriveFile file,
    Map<String, String> imageThumbs,
  ) {
    if (file.thumbnailUrl.isNotEmpty) {
      return (url: file.thumbnailUrl, source: CloudCoverSource.providerThumbnail);
    }
    final sameName = imageThumbs[_baseName(file.name)];
    if (sameName != null && sameName.isNotEmpty) {
      return (url: sameName, source: CloudCoverSource.sameNameImage);
    }
    final poster = imageThumbs[''];
    if (poster != null && poster.isNotEmpty && file.kind == CloudFileKind.video) {
      return (url: poster, source: CloudCoverSource.sameNameImage);
    }
    return (url: '', source: CloudCoverSource.placeholder);
  }

  String _baseName(String name) {
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    return base.toLowerCase();
  }

  bool _isPosterName(String name) {
    final base = _baseName(name);
    return base == 'poster' || base == 'cover' || base == '海报' || base == '封面';
  }

  String _kindLabel(CloudFileKind kind) {
    switch (kind) {
      case CloudFileKind.folder:
        return '文件夹';
      case CloudFileKind.video:
        return '视频';
      case CloudFileKind.audio:
        return '音频';
      case CloudFileKind.image:
        return '图片';
      case CloudFileKind.subtitle:
        return '字幕';
      case CloudFileKind.other:
        return '文件';
    }
  }

  String _fileDescription(CloudDriveFile file) {
    final parts = <String>[_kindLabel(file.kind)];
    if (file.sizeBytes > 0) parts.add(_sizeLabel(file.sizeBytes));
    final duration = file.durationSeconds;
    if (duration != null && duration > 0) {
      parts.add(_durationLabel(duration));
    }
    return parts.join(' · ');
  }

  String _sizeLabel(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  String _durationLabel(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }
    return '$minutes:${secs.toString().padLeft(2, '0')}';
  }

  // -------------------------------------------------------------------------
  // 缓存未命中恢复（2026-12-10 文件信息过期修复批）
  // -------------------------------------------------------------------------

  /// 内存目录页里找文件：命中直接拿文件 + 父文件夹 id，
  /// 不走网络。聚合页（`__all__`）里的文件父文件夹未知，
  /// 只拿文件、父文件夹记空。
  ({CloudDriveFile file, String folderId})? _findFileInMemoryPages(
    String providerId,
    String fileId,
  ) {
    for (final entry in _folderPages.entries) {
      final parts = entry.key.split('|');
      if (parts.length < 4 || parts.first != providerId) continue;
      final found =
          entry.value.files.where((f) => f.id == fileId).firstOrNull;
      if (found == null) continue;
      final folderId = parts.sublist(2, parts.length - 1).join('|');
      return (
        file: found,
        folderId: folderId == cloudDriveAllCategory ? '' : folderId,
      );
    }
    return null;
  }

  /// 落盘目录页里找卡片所在的父文件夹 id（只拿文件夹 id，
  /// 文件详情要现列父目录再取）。键是
  /// '<网盘>|<账号段>|<文件夹>|<页>'，文件夹段里不含 '|'。
  Future<String?> _findParentFolderIdInDiskPages(
    String providerId,
    String dramaIdValue,
  ) async {
    await _ensureDiskLoaded();
    for (final entry in _diskPages.entries) {
      final parts = entry.key.split('|');
      if (parts.length < 4 || parts.first != providerId) continue;
      if (entry.value.items.any((d) => d.id == dramaIdValue)) {
        final folderId = parts.sublist(2, parts.length - 1).join('|');
        if (folderId == cloudDriveAllCategory) return null;
        return folderId;
      }
    }
    return null;
  }

  /// 内存缓存未命中时找回一条文件信息，按顺序试三路：
  /// ① 落盘缓存（进程重启、满 500 条顶掉都还在）；
  /// ② 内存目录页里直接有这条文件（同实例刚拉过目录）；
  /// ③ 落盘目录页找父文件夹，再现列一遍父目录。
  /// 三路都找不到回 null；现列父目录时网络报错不吞，抛出去让
  /// 调用方报真实原因，绝不再谎称“已过期”。
  Future<_CachedEntry?> _recoverFileEntry(
    String providerId,
    String dramaIdValue,
  ) async {
    await _ensureFileCacheLoaded();
    final diskEntry = _diskFileEntries[dramaIdValue];
    if (diskEntry != null) {
      _remember(
        dramaIdValue,
        diskEntry.file,
        diskEntry.coverSource,
        parentFolderId: diskEntry.parentFolderId,
      );
      return _cache[dramaIdValue];
    }
    final fileId = fileIdOf(dramaIdValue);
    final inMemoryPage = _findFileInMemoryPages(providerId, fileId);
    if (inMemoryPage != null) {
      _remember(
        dramaIdValue,
        inMemoryPage.file,
        CloudCoverSource.placeholder,
        parentFolderId: inMemoryPage.folderId,
      );
      return _cache[dramaIdValue];
    }
    final parentFolderId = await _findParentFolderIdInDiskPages(
      providerId,
      dramaIdValue,
    );
    if (parentFolderId == null) return null;
    final provider = _provider(providerId);
    if (provider == null) return null;
    final credentials = _credentials(providerId);
    final listing = await provider.listFolder(
      _httpClient,
      credentials,
      parentFolderId,
      1,
    );
    final found = listing.files.where((f) => f.id == fileId).firstOrNull;
    if (found == null) return null;
    _remember(
      dramaIdValue,
      found,
      CloudCoverSource.placeholder,
      parentFolderId: parentFolderId,
    );
    return _cache[dramaIdValue];
  }

  /// 剧集分组缓存未命中时从落盘恢复，成员单卡一并回填内存，
  /// 播放 resolve 直接命中。
  Future<_GroupedEntry?> _recoverGroup(String groupKey) async {
    await _ensureFileCacheLoaded();
    final diskEntry = _diskGroups[groupKey];
    if (diskEntry == null) return null;
    _rememberGroup(groupKey, diskEntry);
    final providerId = groupKey.contains(':')
        ? groupKey.substring(0, groupKey.indexOf(':'))
        : '';
    for (final member in diskEntry.members) {
      final memberKey = dramaId(providerId, member.id);
      final memberDisk = _diskFileEntries[memberKey];
      if (memberDisk != null) {
        _remember(
          memberKey,
          memberDisk.file,
          memberDisk.coverSource,
          parentFolderId: memberDisk.parentFolderId,
        );
      }
    }
    return _groups[groupKey];
  }

  /// 光盘条目缓存未命中时从落盘恢复（光盘卡 id 里只有文件夹 id，
  /// 类型无法反推，只能靠落盘）。
  Future<_DiscEntry?> _recoverDisc(String discKey) async {
    await _ensureFileCacheLoaded();
    final diskEntry = _diskDiscs[discKey];
    if (diskEntry == null) return null;
    _rememberDisc(discKey, diskEntry);
    return _discs[discKey];
  }

  // -------------------------------------------------------------------------
  // 详情
  // -------------------------------------------------------------------------

  Future<DramaDetail> detail(Drama drama) async {
    final disc = _discs[drama.id] ?? await _recoverDisc(drama.id);
    if (disc != null) return _discDetail(drama, disc);
    final group = _groups[drama.id] ?? await _recoverGroup(drama.id);
    if (group != null) {
      return DramaDetail(
        drama,
        [
          for (var i = 0; i < group.members.length; i++)
            Episode({
              'id': group.members[i].id,
              'title': group.episodeTitles[i],
              'currentEpisode': group.episodeNumbers[i],
            }, group.episodeNumbers[i]),
        ],
        warning: group.forceMpv ? 'DVD 菜单无法导航，已直接播放正片' : '',
        backdrop: drama.cover,
        tags: [
          const DetailTag(id: 'kind', name: '视频'),
          const DetailTag(id: 'group', name: '剧集'),
          DetailTag(id: 'cover', name: '封面：${group.coverSource.label}'),
        ],
      );
    }
    // 缓存未命中（进程重启后直接打开旧详情、满 500 条被顶掉、
    // 引擎重建）：先按落盘缓存 → 内存目录页 → 父目录重列三路
    // 找回文件信息；找不回来才如实说找不到，取数失败报真实
    // 原因。文件本身没有期限，“已过期”这句不再出现。
    _CachedEntry? entry = _cache[drama.id];
    String? recoverError;
    if (entry == null) {
      try {
        entry = await _recoverFileEntry(providerIdOf(drama.source), drama.id);
      } on CloudDriveException catch (e) {
        recoverError = e.message;
      } on AppFailure catch (e) {
        recoverError = e.message;
      }
    }
    if (entry == null) {
      return DramaDetail(
        drama,
        const [],
        warning: recoverError == null
            ? '找不到该文件的信息，请返回列表重新打开'
            : '文件信息获取失败：$recoverError',
      );
    }
    final file = entry.file;
    if (file.isFolder) {
      // 文件夹详情（2026-12-11 报障：BAB-188 夹详情「暂无剧集」）：
      // 现取夹内视频当剧集列出来，可播；取不到如实报原因，不编集。
      return _folderDetail(drama, file, providerIdOf(drama.source));
    }
    final tags = <DetailTag>[
      DetailTag(id: 'kind', name: _kindLabel(file.kind)),
      DetailTag(id: 'cover', name: '封面：${entry.coverSource.label}'),
      if (isSuspectedAdVideo(file))
        const DetailTag(id: 'ad', name: '疑似广告视频'),
    ];
    switch (file.kind) {
      case CloudFileKind.video:
      case CloudFileKind.audio:
      case CloudFileKind.image:
        return DramaDetail(
          drama,
          [Episode({'id': file.id, 'title': file.name}, 1)],
          backdrop: drama.cover,
          tags: tags,
        );
      case CloudFileKind.subtitle:
      case CloudFileKind.folder:
      case CloudFileKind.other:
        return DramaDetail(
          drama,
          const [],
          warning: '该文件类型不可播放，仅展示文件信息',
          backdrop: drama.cover,
          tags: tags,
        );
    }
  }

  /// 文件夹详情：现取夹内第一页，把可见视频当剧集列出来（与
  /// 目录页同一过滤：非视频/推广文件不进、疑似广告默认藏）。
  /// 子项逐条记进卡片缓存，选集点开直接能播；夹里没有视频、
  /// 取数失败都如实报，不编集。
  Future<DramaDetail> _folderDetail(
    Drama drama,
    CloudDriveFile folder,
    String providerId,
  ) async {
    final provider = _provider(providerId);
    if (provider == null) {
      return DramaDetail(drama, const [], warning: '文件夹请点卡片下钻浏览');
    }
    CloudFolderPage page;
    try {
      page = await provider.listFolder(
        _httpClient,
        _credentials(providerId),
        folder.id,
        1,
      );
    } on CloudDriveException catch (e) {
      return DramaDetail(drama, const [], warning: '文件夹内容取不到：${e.message}');
    } on AppFailure catch (e) {
      return DramaDetail(drama, const [], warning: '文件夹内容取不到：${e.message}');
    } catch (e) {
      return DramaDetail(drama, const [], warning: '文件夹内容取不到：$e');
    }
    final videos = <CloudDriveFile>[];
    for (final child in page.files) {
      if (child.isFolder) continue;
      if (child.kind != CloudFileKind.video) continue;
      if (!isListableDriveFile(child)) continue;
      // 确定性广告（2026-12-11 xuu62.com.mp4 / vip1129 报障、
      // mp4 小于 80MB / 时长 ≤30 秒硬口径）：关键词、品牌域名、
      // 裸域名文件、小 mp4、短 mp4，不进剧集；不走「疑似广告」
      // 开关（那是启发式评分的藏显，确定性广告不需要第二信号
      // 也不用放回）。
      if (panNameHasAdKeyword(child.name) ||
          panNameHasAdBrandDomain(child.name) ||
          panNameIsAdDomainFile(child.name) ||
          panFileIsSmallOrShortMp4Ad(child)) {
        continue;
      }
      if (isSuspectedAdVideo(child) && !_showSuspectedAds()) continue;
      videos.add(child);
    }
    if (videos.isEmpty) {
      return DramaDetail(drama, const [], warning: '文件夹里没有视频');
    }
    for (final video in videos) {
      _remember(
        dramaId(providerId, video.id),
        video,
        CloudCoverSource.placeholder,
        parentFolderId: folder.id,
      );
    }
    return DramaDetail(
      drama,
      [
        for (var i = 0; i < videos.length; i++)
          Episode({'id': videos[i].id, 'title': videos[i].name}, i + 1),
      ],
      backdrop: drama.cover,
      tags: const [
        DetailTag(id: 'kind', name: '视频'),
        DetailTag(id: 'group', name: '文件夹'),
      ],
    );
  }

  /// 光盘详情：现取光盘文件夹内容找正片文件。
  ///
  /// DVD（VIDEO_TS）：取最大的 VOB 作“正片”一集，菜单无法导航如实
  /// 提示；夹里没有 VOB 时零集 + 提示，不编选集。
  /// 蓝光（BDMV）：先看有没有 AACS 文件夹，有则零集 + 加密提示
  /// （正版加密蓝光播不了，不假播）；没有则进 STREAM 文件夹取
  /// 最大的 .m2ts 作“正片”。列表读取失败时零集 + 失败原因。
  Future<DramaDetail> _discDetail(Drama drama, _DiscEntry disc) async {
    final provider = _provider(disc.providerId);
    if (provider == null) throw AppFailure('未知的网盘：${disc.providerId}');
    final credentials = _credentials(disc.providerId);
    final tags = <DetailTag>[
      DetailTag(id: 'kind', name: disc.discType == 'dvd' ? 'DVD 光盘' : '蓝光光盘'),
      const DetailTag(id: 'player', name: 'mpv 播放'),
    ];
    DramaDetail noEpisodes(String warning) => DramaDetail(
      drama,
      const [],
      warning: warning,
      backdrop: drama.cover,
      tags: tags,
    );
    DramaDetail mainFeature(CloudDriveFile file, String warning) {
      _remember(dramaId(disc.providerId, file.id), file,
          CloudCoverSource.placeholder,
          parentFolderId: disc.folderId);
      return DramaDetail(
        drama,
        [
          Episode({'id': file.id, 'title': '正片', 'currentEpisode': 1}, 1),
        ],
        warning: warning,
        backdrop: drama.cover,
        tags: tags,
      );
    }

    try {
      final listing = await provider.listFolder(
        _httpClient,
        credentials,
        disc.folderId,
        1,
      );
      if (disc.discType == 'dvd') {
        final vobs = listing.files.where((f) => isVobFile(f.name)).toList()
          ..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
        if (vobs.isEmpty) {
          return noEpisodes('该 DVD 文件夹里没有找到 VOB 视频文件');
        }
        return mainFeature(vobs.first, 'DVD 菜单无法导航，已直接播放正片');
      }
      // 蓝光：AACS 文件夹存在即加密盘。
      final hasAacs = listing.files.any(
        (f) => f.isFolder && f.name.trim().toUpperCase() == 'AACS',
      );
      if (hasAacs) {
        _rememberDisc(
          drama.id,
          _DiscEntry(
            providerId: disc.providerId,
            folderId: disc.folderId,
            discType: disc.discType,
            encrypted: true,
          ),
        );
        return noEpisodes('检测到 AACS 加密，无法播放正版加密蓝光');
      }
      final stream = listing.files
          .where((f) => f.isFolder && f.name.trim().toUpperCase() == 'STREAM')
          .firstOrNull;
      if (stream == null) {
        return noEpisodes('该蓝光文件夹里没有找到 STREAM 流目录');
      }
      final streams = await provider.listFolder(
        _httpClient,
        credentials,
        stream.id,
        1,
      );
      final clips = streams.files
          .where((f) => fileExtension(f.name) == 'm2ts')
          .toList()
        ..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
      if (clips.isEmpty) {
        return noEpisodes('STREAM 目录里没有找到 m2ts 视频文件');
      }
      return mainFeature(clips.first, '蓝光菜单无法导航，已直接播放正片');
    } on CloudDriveException catch (e) {
      return noEpisodes('光盘内容读取失败：${e.message}');
    }
  }

  // -------------------------------------------------------------------------
  // 播放
  // -------------------------------------------------------------------------

  Future<PlaybackPlan> resolve(Drama drama, Episode episode) async {
    final providerId = providerIdOf(drama.source);
    final provider = _provider(providerId);
    if (provider == null) throw AppFailure('未知的网盘：$providerId');
    // 加密蓝光纵深拦截：详情已零集，正常流程到不了这里；万一到了
    // 也诚实报错，绝不把加密盘地址交给播放器假播。
    final disc = _discs[drama.id] ?? await _recoverDisc(drama.id);
    if (disc != null && disc.encrypted) {
      throw AppFailure('该蓝光盘带 AACS 加密，无法播放');
    }
    final fileId = episode.id.isNotEmpty ? episode.id : fileIdOf(drama.id);
    final key = dramaId(providerId, fileId);
    _CachedEntry? entry = _cache[key] ?? _cache[drama.id];
    if (entry == null) {
      // 缓存未命中：先按落盘缓存 → 内存目录页 → 父目录重列三路
      // 找回文件信息；找不回来才报找不到，取数失败报真实原因。
      try {
        entry = await _recoverFileEntry(providerId, key);
        entry ??= key == drama.id
            ? null
            : await _recoverFileEntry(providerId, drama.id);
      } on CloudDriveException catch (e) {
        throw AppFailure(e.message);
      }
    }
    if (entry == null) {
      throw AppFailure('找不到该文件的信息，请返回列表重新打开');
    }
    final file = entry.file;
    if (file.kind != CloudFileKind.video &&
        file.kind != CloudFileKind.audio &&
        file.kind != CloudFileKind.image) {
      throw AppFailure('该文件类型不可播放');
    }
    final credentials = _credentials(providerId);
    try {
      final link = await _directOrTranscode(provider, credentials, file);
      if (isStrmFile(file.name)) {
        // STRM 指针文件：读内容取第一行流地址，再走正常播放链；
        // 内容无效时诚实报错。只展开一层，不递归。
        final target = await _fetchStrmTarget(link);
        if (target == null) {
          throw AppFailure('STRM 文件内容不是有效的流地址');
        }
        // 播的是 strm 指向的网址（302 由播放器跟随到直链）；
        // 请求头只用 strm 文件自带的，网盘直链的 Cookie/UA
        // 不外泄给目标站。
        return PlaybackPlan(
          url: target.url,
          originalUrl: target.url,
          headers: target.headers,
        );
      }
      if (file.kind == CloudFileKind.image) {
        // 图片走 pics:// 浏览链路（与现有非视频内容协议一致）。
        // 注意：图片查看器只透传 User-Agent/Referer，不透传 Cookie，
        // 需要 Cookie 的图片直链在应用内可能打不开，
        // 已在回报里列为已知缺口。
        return PlaybackPlan(
          url: 'pics://${link.url}',
          originalUrl: link.url,
          headers: link.headers,
        );
      }
      // 光盘类强制走 mpv：ISO 文件、光盘条目、VOB 正片组。
      final forceMpv =
          isIsoFile(file.name) ||
          disc != null ||
          (_groups[drama.id]?.forceMpv ?? false);
      return PlaybackPlan(
        url: link.url,
        originalUrl: link.url,
        headers: link.headers,
        forceMpv: forceMpv,
      );
    } on CloudDriveException catch (e) {
      throw AppFailure(e.message);
    }
  }

  /// 取播放地址：一般网盘只走直链；115 的视频多一条转码兜底——
  /// 直链取不到、或直链首请求被 CDN 明确拒掉（403，多半是 f 校验
  /// 在当前环境对不上）时，回退转码 m3u8（安卓路）。两条都失败时
  /// 把两边的原因一起报，不让用户只看到一条路的错。
  Future<CloudDirectLink> _directOrTranscode(
    CloudDriveProvider provider,
    CloudCredentials credentials,
    CloudDriveFile file,
  ) async {
    final canTranscode =
        provider is Pan115Provider &&
        file.kind == CloudFileKind.video &&
        !isStrmFile(file.name);
    if (!canTranscode) {
      return provider.directLink(_httpClient, credentials, file);
    }
    CloudDriveException? directError;
    CloudDirectLink? link;
    try {
      link = await provider.directLink(_httpClient, credentials, file);
    } on CloudDriveException catch (e) {
      directError = e;
    }
    if (link != null && !await _probeForbidden(link)) return link;
    try {
      return await provider.transcodeLink(_httpClient, credentials, file);
    } on CloudDriveException catch (transError) {
      if (directError != null) {
        throw CloudDriveException(
          '115 直链取不到（${directError.message}），'
          '转码兜底也失败（${transError.message}）',
        );
      }
      throw CloudDriveException(
        '115 直链被服务器拒绝，转码兜底也失败（${transError.message}）',
      );
    }
  }

  /// 直链首请求探针：带上计划的请求头打一个 1 字节的 Range GET，
  /// 不跟重定向（302 跳 CDN 是正常形态）。只有明确回 403 才算被拒；
  /// 网络失败、超时、其它状态一律不拦——探不准就不惩罚，交给
  /// 播放器自己试。
  Future<bool> _probeForbidden(CloudDirectLink link) async {
    try {
      final request = http.Request('GET', Uri.parse(link.url));
      request.followRedirects = false;
      request.headers.addAll(link.headers);
      request.headers.putIfAbsent('Range', () => 'bytes=0-0');
      final response = await _httpClient
          .send(request)
          .timeout(const Duration(seconds: 10));
      await response.stream.listen(null).cancel().catchError((_) {});
      return response.statusCode == 403;
    } catch (_) {
      return false;
    }
  }

  /// 读 STRM 文件内容取流地址：直链 GET 只读前 8KB 就停（指针文件
  /// 只有几行）。读不到/超时/非 2xx 时抛“读取失败”；内容读到了但
  /// 第一行不是有效流地址时返回 null（调用方按“内容无效”报错）。
  /// 两者分开，报错才诚实。
  Future<StrmTarget?> _fetchStrmTarget(CloudDirectLink link) async {
    final uri = Uri.tryParse(link.url);
    if (uri == null) return null;
    http.StreamedResponse streamed;
    try {
      final request = http.Request('GET', uri)..headers.addAll(link.headers);
      streamed = await _httpClient.send(request).timeout(_strmTimeout);
    } catch (_) {
      throw AppFailure('STRM 文件读取失败，请检查网络后重试');
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      await streamed.stream.listen(null).cancel().catchError((_) {});
      throw AppFailure('STRM 文件读取失败（HTTP ${streamed.statusCode}）');
    }
    try {
      final bytes = <int>[];
      await for (final chunk in streamed.stream) {
        bytes.addAll(chunk);
        if (bytes.length >= _strmMaxBytes) break;
      }
      return parseStrmTarget(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {
      throw AppFailure('STRM 文件读取失败，请检查网络后重试');
    }
  }
}
