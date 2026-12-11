/// 网盘刮削后台自动队列（2026-11-29 用户令）：进程级单例，
/// 脱离多媒体页的 Widget 生命周期——登录后/目录刷新发现新
/// 文件就自动在后台刮（识别＋补封面/演员落同一份刮削缓存，
/// 页面打开即命中）；发现自己翻页翻到底＋子夹递归；失败静
/// 默退避重试、不挡界面；终局未识别与番号夹内类型直判的
/// 文件走队列尾部低优先广告处置（见 pan_scrape_ad_disposal）。
///
/// 分工（与清点报告四层拆分对齐）：
/// - 信号：登录集合差分（起轮/清队）＋引擎目录刷新 diff 钩
///   子（[offerRefreshedFiles]）＋发现轮自己的翻页列取；
/// - 指纹：条目指纹＝网盘|文件id|文件名|大小|修改时间，刮
///   完落「已办指纹账」，同指纹永不重刮、改名/换内容（指
///   纹变）强制重刮；
/// - 队列：待刮队列落盘、进程被杀后 [restore] 续跑；执行
///   直接复用 [PanScrapeService]（与多媒体页共用同一份缓存
///   实例 [sharedCacheFor]，限速账在服务内）；
/// - 处置：刮削主队列全空才开工、一次一件串行，真移走
///   [PanDriveMoveExecutor] 同路（引擎建「广告·未识别」夹
///   再移），移不动转虚拟集中，账本防重复处置。
///
/// 五家（115/夸克/百度/阿里/移动139）共用这一条管线，队
/// 列层无任何按家分叉——差异全在 provider 的 listFolder/
/// moveFile 里，队列只认 [CloudDriveFile]。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tmdb/tmdb_config.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'pan_scrape_adapter.dart';
import 'pan_scrape_ad_disposal.dart';
import 'pan_scrape_adapters_impl.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_move_executor.dart';
import 'pan_scrape_organize.dart';
import 'pan_scrape_service.dart';
import 'pan_scrape_settings.dart';

/// 条目键：与多媒体页 _PanEntry.key 同形（providerId|<网盘>:<文件id>），
/// 刮削缓存双索引才对得上。
String panAutoItemKey(String providerId, String fileId) =>
    '$providerId|${CloudDriveEngine.dramaId(providerId, fileId)}';

/// 条目指纹：身份（网盘+文件id）＋内容指纹（名/大小/修改
/// 时间）。改名不换 id 但刮削钥匙就是文件名，必须进指纹。
String panAutoFingerprint(String providerId, CloudDriveFile file) =>
    '$providerId|${file.id}|${file.name}|${file.sizeBytes}|${file.modifiedMs}';

/// 识别代际戳（2026-12-11 女优名文件夹仍未识别批）：
/// 队列的已办指纹账（_doneFp）只认「指纹没变」，不认「识别逻辑变了」——
/// 女优分型落地（12.83）与换库指纹守卫（12.84）之后，旧账里被判成 film 负
/// 的女优名文件夹永远不再入队：服务层的 film 负否决与女优匹配根本跑不到，
/// 墙上就一直挂着旧的未识别。代际变了，旧已办账整批失效、下一轮重喂一次
/// （刮削缓存本身不动：正记录走缓存不打站；负记录按现行逻辑重判）。
/// 识别／分型／匹配逻辑再改时把这个数 +1。
/// 代际：0 = 12.84 及以前（没写过代际戳的旧账）；1 = 女优分型落地后的代际。
const int kPanScrapeRecognitionEpoch = 1;

/// 限流判定（2026-11-30 镜像批件①，火蚁定版口径）：错误
/// 文案含「太频繁」/「429」/「rate limit」/「too many
/// requests」（大小写不敏感）即认限流。队列（整段休息后
/// 重试同一页）与页面（文件夹视图友好文案）共用这一份，
/// 不许各写一份漂移。
bool isScrapeRateLimitError(Object error) {
  final text = error.toString().toLowerCase();
  return text.contains('太频繁') ||
      text.contains('429') ||
      text.contains('rate limit') ||
      text.contains('too many requests');
}

/// 发现轮内部信号：列表请求撞限流——不走普通重试额度，
/// 由 _discover 接住后整段休息、休完重试同一页。
class _ScrapeRateLimited implements Exception {
  const _ScrapeRateLimited();
}

/// 番号夹内按类型直判广告的扩展名（用户原话点名四样）：
/// 广告类扩展名表在 cloud_drive_types.dart 的
/// [panAutoAdExtensions]（自动队列、多媒体页、刮削墙三处
/// 共用唯一来源，此处不再另立表）。

/// 目录列取（注入点）：按页取一家网盘一个文件夹的原始文件页。
typedef PanDriveFolderLister =
    Future<({List<CloudDriveFile> files, bool hasMore})> Function(
      String providerId,
      String folderId,
      int page,
    );

/// 广告真移（注入点）：把文件移进同盘根「广告·未识别」夹，
/// 成功回 true；移不动（分享/接口拒绝等）回 false 转虚拟。
typedef PanAdMover =
    Future<bool> Function({required String providerId, required String fileId});

/// 广告回退（注入点）：把文件移回原文件夹 id。
typedef PanAdRestorer =
    Future<bool> Function({
      required String providerId,
      required String fileId,
      required String targetFolderId,
    });

/// 一条待刮任务（落盘续跑的单位）。
class PanAutoJob {
  PanAutoJob({
    required this.providerId,
    required this.fileId,
    required this.name,
    required this.folderId,
    required this.fingerprint,
    required this.isFolder,
    this.folderName = '',
    this.folderPath = '',
    this.attempts = 0,
    this.errorStreak = 0,
    this.waitStreak = 0,
    this.nextAtMs = 0,
    this.forceFirst = false,
    this.ranChain = false,
    // 原始文件的大小/时长（入队时从原始文件带入）：跑任务时
    // 传给服务层写缓存，墙上 mp4 大小/时长广告口径用；
    // 0/null = 入队时未知（老存档任务），不按大小/时长拦。
    this.sizeBytes = 0,
    this.durationSeconds,
  });

  final String providerId;
  final String fileId;
  String name;
  String folderId;

  /// 所在夹的名与全路径（发现时带入；整理规划判「已在
  /// 现成女优专辑内」靠夹名、记录位置同步靠路径）。老存
  /// 档缺省空——规划按普通夹处理，安全侧。
  String folderName;
  String folderPath;
  String fingerprint;
  final bool isFolder;

  /// 链真跑过且没刮到的次数（终局判定只认这个数）。
  int attempts;

  /// 原始文件大小（字节），0 = 未知。
  int sizeBytes;

  /// 原始文件时长（秒），null = 未知。
  int? durationSeconds;

  /// 链抛错的连续次数（抛错不算走完，只退避、不判终局）。
  int errorStreak;

  /// 被负缓存顶住（链没真跑）的连续次数。
  int waitStreak;

  /// 下次可跑时间（退避）。
  int nextAtMs;

  /// 指纹变（改名/换内容）时首跑强制绕缓存。
  bool forceFirst;

  /// 本任务历史上链是否真跑过（终局处置的附加凭据）。
  bool ranChain;

  String get itemKey => panAutoItemKey(providerId, fileId);

  Map<String, dynamic> toJson() => {
    'p': providerId,
    'f': fileId,
    'n': name,
    'dir': folderId,
    if (folderName.isNotEmpty) 'dn': folderName,
    if (folderPath.isNotEmpty) 'dp': folderPath,
    'fp': fingerprint,
    if (isFolder) 'fo': 1,
    'a': attempts,
    'e': errorStreak,
    'w': waitStreak,
    'next': nextAtMs,
    if (forceFirst) 'ff': 1,
    if (ranChain) 'rc': 1,
    if (sizeBytes > 0) 'sz': sizeBytes,
    if (durationSeconds != null) 'dur': durationSeconds,
  };

  factory PanAutoJob.fromJson(Map<String, dynamic> json) {
    return PanAutoJob(
      providerId: json['p']?.toString() ?? '',
      fileId: json['f']?.toString() ?? '',
      name: json['n']?.toString() ?? '',
      folderId: json['dir']?.toString() ?? '',
      folderName: json['dn']?.toString() ?? '',
      folderPath: json['dp']?.toString() ?? '',
      fingerprint: json['fp']?.toString() ?? '',
      isFolder: json['fo'] == 1,
      attempts: (json['a'] as num?)?.toInt() ?? 0,
      errorStreak: (json['e'] as num?)?.toInt() ?? 0,
      waitStreak: (json['w'] as num?)?.toInt() ?? 0,
      nextAtMs: (json['next'] as num?)?.toInt() ?? 0,
      forceFirst: json['ff'] == 1,
      ranChain: json['rc'] == 1,
      sizeBytes: (json['sz'] as num?)?.toInt() ?? 0,
      durationSeconds: (json['dur'] as num?)?.toInt(),
    );
  }
}

/// 一条待处置任务（广告移走）：挂刮削队列尾部、低优先。
class PanAutoDisposalJob {
  const PanAutoDisposalJob({
    required this.providerId,
    required this.fileId,
    required this.name,
    required this.fromFolderId,
    required this.reason,
  });

  final String providerId;
  final String fileId;
  final String name;
  final String fromFolderId;

  /// 'unidentified' / 'type'（见 pan_scrape_ad_disposal）。
  final String reason;

  String get itemKey => panAutoItemKey(providerId, fileId);

  Map<String, dynamic> toJson() => {
    'p': providerId,
    'f': fileId,
    'n': name,
    'from': fromFolderId,
    'r': reason,
  };

  factory PanAutoDisposalJob.fromJson(Map<String, dynamic> json) {
    return PanAutoDisposalJob(
      providerId: json['p']?.toString() ?? '',
      fileId: json['f']?.toString() ?? '',
      name: json['n']?.toString() ?? '',
      fromFolderId: json['from']?.toString() ?? '',
      reason: json['r']?.toString() ?? 'unidentified',
    );
  }
}

/// 一条待整理任务（刮成后归入媒体库）：挂刮削＋处置之
/// 后、低优先。规划所需的元数据在入队时从刮削结果带入
/// （番号/标题/女优名单），执行时再按当时位置复算规划。
class PanAutoOrganizeJob {
  const PanAutoOrganizeJob({
    required this.providerId,
    required this.fileId,
    required this.name,
    required this.fromFolderId,
    required this.fromFolderName,
    required this.fromFolderPath,
    required this.code,
    required this.title,
    required this.actresses,
  });

  final String providerId;
  final String fileId;
  final String name;
  final String fromFolderId;
  final String fromFolderName;
  final String fromFolderPath;

  /// 刮削元数据（规划输入）：番号、标题、女优名单（有序，
  /// 第一位＝主女优）。
  final String code;
  final String title;
  final List<String> actresses;

  String get itemKey => panAutoItemKey(providerId, fileId);

  Map<String, dynamic> toJson() => {
    'p': providerId,
    'f': fileId,
    'n': name,
    'from': fromFolderId,
    'dn': fromFolderName,
    'dp': fromFolderPath,
    'code': code,
    't': title,
    'act': actresses,
  };

  factory PanAutoOrganizeJob.fromJson(Map<String, dynamic> json) {
    return PanAutoOrganizeJob(
      providerId: json['p']?.toString() ?? '',
      fileId: json['f']?.toString() ?? '',
      name: json['n']?.toString() ?? '',
      fromFolderId: json['from']?.toString() ?? '',
      fromFolderName: json['dn']?.toString() ?? '',
      fromFolderPath: json['dp']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
      title: json['t']?.toString() ?? '',
      actresses: [
        if (json['act'] is List)
          for (final e in json['act'] as List)
            if (e != null && e.toString().isNotEmpty) e.toString(),
      ],
    );
  }
}

/// 队列持久状态存取（待刮＋待处置＋待整理＋已办指纹账＋识别代际戳）。
abstract class PanAutoQueueStore {
  Future<
    ({
      List<PanAutoJob> pending,
      List<PanAutoDisposalJob> disposals,
      List<PanAutoOrganizeJob> organizes,
      Map<String, String> done,
      // 识别代际（见 [kPanScrapeRecognitionEpoch]）：没写过代际戳
      // 的旧账读作 0，restore 时按代际决定已办账要不要。
      int epoch,
    })
  >
  load();
  Future<void> save({
    required List<PanAutoJob> pending,
    required List<PanAutoDisposalJob> disposals,
    required List<PanAutoOrganizeJob> organizes,
    required Map<String, String> done,
  });
}

/// SharedPreferences 实现：单键 JSON。
class PanAutoQueuePrefsStore implements PanAutoQueueStore {
  PanAutoQueuePrefsStore({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const String storageKey = 'fanren_pan_scrape_auto_queue_v1';

  /// 已办指纹账上限（超出丢最旧）：指纹账只是增量跳过的凭
  /// 据，丢了最旧的至多让老文件被重刮一遍，不伤正确性。
  static const int doneCap = 4000;

  final Future<SharedPreferences> Function() _prefsProvider;

  @override
  Future<
    ({
      List<PanAutoJob> pending,
      List<PanAutoDisposalJob> disposals,
      List<PanAutoOrganizeJob> organizes,
      Map<String, String> done,
      int epoch,
    })
  >
  load() async {
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) {
        return (pending: <PanAutoJob>[], disposals: <PanAutoDisposalJob>[], organizes: <PanAutoOrganizeJob>[], done: <String, String>{}, epoch: 0);
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return (pending: <PanAutoJob>[], disposals: <PanAutoDisposalJob>[], organizes: <PanAutoOrganizeJob>[], done: <String, String>{}, epoch: 0);
      }
      return (
        pending: [
          for (final row in decoded['pending'] as List? ?? const [])
            if (row is Map<String, dynamic>) PanAutoJob.fromJson(row),
        ],
        disposals: [
          for (final row in decoded['disposals'] as List? ?? const [])
            if (row is Map<String, dynamic>) PanAutoDisposalJob.fromJson(row),
        ],
        // 老存档没有 organizes 键 → 空（整理是新功能，无旧账）。
        organizes: [
          for (final row in decoded['organizes'] as List? ?? const [])
            if (row is Map<String, dynamic>) PanAutoOrganizeJob.fromJson(row),
        ],
        done: {
          for (final entry
              in (decoded['done'] as Map? ?? const {}).entries)
            entry.key.toString(): entry.value.toString(),
        },
        // 没写过代际戳的旧账读作 0（见 kPanScrapeRecognitionEpoch）。
        epoch: decoded['epoch'] is int ? decoded['epoch'] as int : 0,
      );
    } catch (_) {
      return (pending: <PanAutoJob>[], disposals: <PanAutoDisposalJob>[], organizes: <PanAutoOrganizeJob>[], done: <String, String>{}, epoch: 0);
    }
  }

  @override
  Future<void> save({
    required List<PanAutoJob> pending,
    required List<PanAutoDisposalJob> disposals,
    required List<PanAutoOrganizeJob> organizes,
    required Map<String, String> done,
  }) async {
    try {
      var doneTrimmed = done;
      if (done.length > doneCap) {
        final keys = done.keys.toList();
        doneTrimmed = {
          for (final key in keys.sublist(keys.length - doneCap)) key: done[key]!,
        };
      }
      final prefs = await _prefsProvider();
      await prefs.setString(
        storageKey,
        jsonEncode({
          'pending': [for (final job in pending) job.toJson()],
          'disposals': [for (final job in disposals) job.toJson()],
          'organizes': [for (final job in organizes) job.toJson()],
          'done': doneTrimmed,
          // 识别代际戳（见 kPanScrapeRecognitionEpoch）：每次落盘都
          // 写当前代际，旧账下次读回时按代际决定已办账要不要。
          'epoch': kPanScrapeRecognitionEpoch,
        }),
      );
    } catch (_) {
      // 落盘失败不挡队列（内存状态继续跑，下次变更再试）。
    }
  }
}

/// 内存实现（测试用）。
class PanAutoQueueMemoryStore implements PanAutoQueueStore {
  List<PanAutoJob> savedPending = [];
  List<PanAutoDisposalJob> savedDisposals = [];
  List<PanAutoOrganizeJob> savedOrganizes = [];
  Map<String, String> savedDone = {};
  // 预置的识别代际：默认当前代际（现行测试预置的已办账按当前
  // 代际算）；要模拟 12.84 及以前的旧账时显式置 0。
  int savedEpoch = kPanScrapeRecognitionEpoch;

  @override
  Future<
    ({
      List<PanAutoJob> pending,
      List<PanAutoDisposalJob> disposals,
      List<PanAutoOrganizeJob> organizes,
      Map<String, String> done,
      int epoch,
    })
  >
  load() async => (
    pending: [...savedPending],
    disposals: [...savedDisposals],
    organizes: [...savedOrganizes],
    done: {...savedDone},
    epoch: savedEpoch,
  );

  @override
  Future<void> save({
    required List<PanAutoJob> pending,
    required List<PanAutoDisposalJob> disposals,
    required List<PanAutoOrganizeJob> organizes,
    required Map<String, String> done,
  }) async {
    savedPending = [...pending];
    savedDisposals = [...disposals];
    savedOrganizes = [...organizes];
    savedDone = {...done};
    savedEpoch = kPanScrapeRecognitionEpoch;
  }
}

/// 刮削封控节奏的休息账本（2026-11-30 镜像批件①）：只存
/// 每家网盘的休息截止时刻——进程被杀后新队列起轮先查它，
/// 没休完先休余量再发第一次列表调用，不许刚撞完限流重
/// 启又立刻去撞。
abstract class PanScrapePacingStore {
  Future<int?> restUntil(String providerId);
  Future<void> saveRestUntil(String providerId, int restUntilMs);
  Future<void> clear(String providerId);
}

/// SharedPreferences 实现：单键 JSON {网盘id: 休息截止毫秒}。
class PanScrapePacingPrefsStore implements PanScrapePacingStore {
  PanScrapePacingPrefsStore({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const String storageKey = 'fanren_pan_scrape_pacing_v1';

  final Future<SharedPreferences> Function() _prefsProvider;

  Future<Map<String, int>> _loadAll() async {
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      return {
        for (final entry in decoded.entries)
          entry.key: (entry.value as num?)?.toInt() ?? 0,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveAll(Map<String, int> rests) async {
    try {
      final prefs = await _prefsProvider();
      await prefs.setString(storageKey, jsonEncode(rests));
    } catch (_) {
      // 落盘失败不挡队列（内存休息态继续跑）。
    }
  }

  @override
  Future<int?> restUntil(String providerId) async {
    final rests = await _loadAll();
    final until = rests[providerId];
    return (until == null || until <= 0) ? null : until;
  }

  @override
  Future<void> saveRestUntil(String providerId, int restUntilMs) async {
    final rests = await _loadAll();
    rests[providerId] = restUntilMs;
    await _saveAll(rests);
  }

  @override
  Future<void> clear(String providerId) async {
    final rests = await _loadAll();
    if (rests.remove(providerId) != null) await _saveAll(rests);
  }
}

/// 内存实现（测试用）。
class PanScrapePacingMemoryStore implements PanScrapePacingStore {
  final rests = <String, int>{};

  @override
  Future<int?> restUntil(String providerId) async => rests[providerId];

  @override
  Future<void> saveRestUntil(String providerId, int restUntilMs) async {
    rests[providerId] = restUntilMs;
  }

  @override
  Future<void> clear(String providerId) async {
    rests.remove(providerId);
  }
}

/// 一家网盘的进度真计数（进度条数据源，见
/// pan_scrape_progress_bar.dart）：发现与刮削分开记账。
class PanScrapeProviderProgress {
  const PanScrapeProviderProgress({
    required this.providerId,
    required this.discovering,
    required this.discoveryCapped,
    required this.discovered,
    required this.scrapeDone,
    required this.scrapeTotal,
    required this.disposing,
    this.resting = false,
    this.restUntilMs = 0,
    this.restMinutes = 0,
  });

  final String providerId;

  /// 发现轮是否在跑（翻页查找中）。
  final bool discovering;

  /// 发现是否撞了保险上限（撞顶不静默吞，进度里如实标）。
  final bool discoveryCapped;

  /// 本轮已发现条目数（发现阶段计数，与刮削分开）。
  final int discovered;

  /// 刮削已完成数（真正离队的才计，重试回队不重复计）。
  final int scrapeDone;

  /// 刮削总数＝已完成＋待刮＋在途（随发现推进会涨）。
  final int scrapeTotal;

  /// 待处置＋处置中的广告数。
  final int disposing;

  /// 是否在封控休息中（刮完一页停 5 分钟 / 撞限流整段
  /// 休息）：进度条如实显休息态，不显故障。
  final bool resting;

  /// 休息截止时刻（毫秒时间戳）；不在休息为 0。
  final int restUntilMs;

  /// 本段休息的分钟数（进度条文案取它）。
  final int restMinutes;

  bool get active =>
      discovering || scrapeDone < scrapeTotal || disposing > 0 || resting;
}

/// 全队列进度快照（按网盘分＋汇总）。
class PanScrapeProgressSnapshot {
  const PanScrapeProgressSnapshot(this.byProvider);

  final Map<String, PanScrapeProviderProgress> byProvider;

  PanScrapeProviderProgress? operator [](String providerId) =>
      byProvider[providerId];

  /// 全部网盘汇总（providerId 为空串）。
  PanScrapeProviderProgress get aggregate {
    var discovering = false;
    var capped = false;
    var discovered = 0;
    var done = 0;
    var total = 0;
    var disposing = 0;
    var resting = false;
    var restUntilMs = 0;
    var restMinutes = 0;
    for (final progress in byProvider.values) {
      discovering = discovering || progress.discovering;
      capped = capped || progress.discoveryCapped;
      discovered += progress.discovered;
      done += progress.scrapeDone;
      total += progress.scrapeTotal;
      disposing += progress.disposing;
      // 任一家休息即汇总休息，截止时刻取最大（最晚醒的那家）。
      if (progress.resting && progress.restUntilMs >= restUntilMs) {
        resting = true;
        restUntilMs = progress.restUntilMs;
        restMinutes = progress.restMinutes;
      }
    }
    return PanScrapeProviderProgress(
      providerId: '',
      discovering: discovering,
      discoveryCapped: capped,
      discovered: discovered,
      scrapeDone: done,
      scrapeTotal: total,
      disposing: disposing,
      resting: resting,
      restUntilMs: restUntilMs,
      restMinutes: restMinutes,
    );
  }

  bool get active => byProvider.values.any((p) => p.active);
}

/// 后台自动刮削队列本体。所有依赖可注入（测试用假列取/
/// 假服务/内存存储跑全链）；生产装配见 [PanScrapeAutoBootstrap]。
class PanScrapeAutoQueue {
  PanScrapeAutoQueue({
    required PanScrapeService service,
    required this.lister,
    required this.rootFolderIdOf,
    required this.disposalStore,
    required this.stateStore,
    required this.adMover,
    required this.adRestorer,
    Future<void> Function(Duration)? sleeper,
    int Function()? nowMs,
    this.concurrency = 3,
    this.maxAttempts = 3,
    this.maxErrorStreak = 4,
    this.maxWaitStreak = 10,
    // 单件看门狗（2026-12-10 切页续跑批）：刮削链每段取数
    // 都有 15–25 秒超时，但站锁链／本地库／头像索引仍可能
    // 悬住——一件悬住占一个并发槽，3 个槽占满整队冻住、
    // 发现轮卡在等页单位。15 分钟是合法最坏链（约 8 站 ×
    // 3 次 × 25 秒 ≈ 10 分钟）之上的余量：到时按抛错退
    // 避、重试耗尽后掉队由 resumeUnfinished 再喂。
    this.jobTimeout = const Duration(minutes: 15),
    this.backoffs = const [
      Duration(seconds: 30),
      Duration(minutes: 2),
      Duration(minutes: 10),
    ],
    this.pageDelay = const Duration(milliseconds: 300),
    this.pageRetryDelay = const Duration(seconds: 2),
    this.pageRestDuration = const Duration(minutes: 5),
    this.maxPagesPerFolder = 200,
    this.maxFoldersPerRound = 300,
    this.maxDiscoveredPerRound = 5000,
    PanScrapePacingStore? pacingStore,
    PanOrganizeMover? organizeMover,
    PanOrganizeStore? organizeStore,
    PanAdRestorer? organizeRestorer,
    this.organizeDelay = const Duration(seconds: 2),
    bool organizeEnabled = true,
  }) : _service = service,
       _pacingStore = pacingStore,
       _sleeper = sleeper ?? ((d) => Future<void>.delayed(d)),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
       _organizeMover = organizeMover,
       _organizeStore = organizeStore ?? PanOrganizeMemoryStore(),
       _organizeRestorer = organizeRestorer,
       _organizeEnabled = organizeEnabled;

  PanScrapeService _service;
  final PanDriveFolderLister lister;
  final String Function(String providerId) rootFolderIdOf;
  final PanAdDisposalStore disposalStore;
  final PanAutoQueueStore stateStore;
  final PanAdMover adMover;
  final PanAdRestorer adRestorer;
  final Future<void> Function(Duration) _sleeper;
  final int Function() _nowMs;

  /// 整理移动（注入点）：未注入＝本实例不做整理（页面手
  /// 动路径与旧测试装配不受影响）；生产装配走引擎
  /// organizeMoveToFolderPath。
  final PanOrganizeMover? _organizeMover;

  /// 整理账本（移动日志/回退凭据/防重复整理）。
  final PanOrganizeStore _organizeStore;

  /// 整理回退（注入点）：把文件移回原夹 id，复用广告回
  /// 退同形签名（引擎 moveDriveFileToFolderById）。
  final PanAdRestorer? _organizeRestorer;

  /// 相邻两件整理之间的间隔（防封控：整理与刮削同一节
  /// 流口径、串行慢走，不为整理猛刷接口）。测试可注入零。
  final Duration organizeDelay;

  bool _organizeEnabled;

  /// 刮削并发（与设置档 concurrency 对齐，装配时传入）。
  final int concurrency;

  /// 链真跑没刮到几次判终局未识别（判广告）。
  final int maxAttempts;

  /// 链抛错连续几次放弃本轮（不判终局，下轮发现再喂）。
  final int maxErrorStreak;

  /// 单件刮削最长耗时（看门狗，见构造器注释）：超时按
  /// 抛错退避，不让悬住的任务永久占并发槽。
  final Duration jobTimeout;

  /// 被负缓存连续顶住几次放弃本轮（链始终没真跑，不判终局）。
  final int maxWaitStreak;

  /// 退避表（按连续失败次数取，超表长用最后一档）。
  final List<Duration> backoffs;

  /// 翻页请求间隔（节流）。
  final Duration pageDelay;

  /// 单页请求失败后的重试等待（只重试一次）。
  final Duration pageRetryDelay;

  /// 封控节奏（2026-11-30 镜像批件①，火蚁定版）：刮完一
  /// 页（页单位办完）停这么久再刮下一页；撞限流同样整
  /// 段休息这么久。生产默认 5 分钟，集中这一处。
  final Duration pageRestDuration;

  /// 休息截止时刻落盘账本（生产装配注入 Prefs 实现；测
  /// 试注入内存实现；不注入则休息只在内存里跑）。
  final PanScrapePacingStore? _pacingStore;

  /// 保险上限：单夹最大页数（200 页×页长 20–100 远超真实
  /// 单夹规模；撞顶停本夹本轮、记 capped、下轮续翻）。
  final int maxPagesPerFolder;

  /// 保险上限：单轮最多遍历的文件夹数。
  final int maxFoldersPerRound;

  /// 保险上限：单轮最多发现的条目数。
  final int maxDiscoveredPerRound;

  /// 进度真计数（进度条订阅）。
  final ValueNotifier<PanScrapeProgressSnapshot> progress =
      ValueNotifier(const PanScrapeProgressSnapshot({}));

  /// 处置账本变更计数（页面据此重读虚拟集中集合）。
  final ValueNotifier<int> disposalVersion = ValueNotifier(0);

  /// 整理账本变更计数（页面据此重读海报墙——记录位置已
  /// 随移动同步更新）。
  final ValueNotifier<int> organizeVersion = ValueNotifier(0);

  final _pending = <PanAutoJob>[];
  final _inFlight = <String, PanAutoJob>{};
  final _disposals = <PanAutoDisposalJob>[];
  final _organizes = <PanAutoOrganizeJob>[];
  final _doneFp = <String, String>{};
  final _disposedKeys = <String>{};
  final _loggedIn = <String>{};
  final _discoveryGen = <String, int>{};
  final _discovering = <String>{};
  final _discoveredCount = <String, int>{};
  final _discoveryCapped = <String, bool>{};

  /// 本轮掉队的任务键（条目键集合）：连错耗尽／负缓存顶住
  /// 耗尽时记一笔，[resumeUnfinished] 靠它知道还有活没轮
  /// 可续。起新轮时整批挪进 [_refeedKeys]（轮内再掉重新记）；
  /// 登出清队时连同清掉。手动停不记——设置相关那条分支
  /// （链没配）不进这本账。
  final _droppedKeys = <String>{};

  /// 本轮正在重喂的掉队任务键：起轮时从 [_droppedKeys] 挪
  /// 过来，入队时消费（重喂首跑强制绕缓存——上次链错也写
  /// 了负记录，不绕就永远被顶住）；轮结束时剩下的（文件
  /// 已不在，没喂到）清掉，不留 futile 账。
  final _refeedKeys = <String>{};
  final _scrapeDoneCount = <String, int>{};
  final _folderNames = <String, String>{};
  final _folderPaths = <String, String>{};
  final _latestOffer =
      <String, ({CloudDriveFile file, String folderId, String folderName, String folderPath})>{};

  /// 封控休息态（网盘id → 休息截止毫秒／本段休息分钟数）。
  final _restingUntil = <String, int>{};
  final _restMinutes = <String, int>{};
  /// 待处理的全量重刮请求（2026-12-11 手动启动批）：开关
  /// 打开时由 [requestRescrape] 置位；已登录盘当场消费，
  /// 还没登录盘时留到登录时由 [onLoggedInProviders] 补消费，
  /// 只消费一次。进程内有效，不落盘——开关状态本身已落盘，
  /// 杀进程重进后开关仍开着但重刮请求不补跑（已重刮过的
  /// 不必再重刮）。
  var _rescanPending = false;

  /// 正在走全量重刮的网盘 id（2026-12-11 手动启动批）：
  /// [prepareRescrape] 置位，本轮发现到的条目一律首跑绕
  /// 缓存——只靠重喂集不够：负缓存顶住、等待次数未满、仍
  /// 在待刮队里的条目不在已办账也不在掉队账，重刮轮不强
  /// 制就会被 6 小时负记录继续顶住。轮尾由 [startRound]
  /// 的 finally（代号守卫）清掉；重刮时恰有旧轮在跑，旗
  /// 子会留到下一轮才清——多强制一轮而已，仍是重刮口径，
  /// 不是错。
  final _rescanProviders = <String>{};

  /// 手动启动全量重刮（设置页「启动刮削」开关打开时调）：
  /// 清已办指纹账、把已办键挪进重喂集（首跑强制绕缓存）、
  /// 回退未识别处置，再为每个已登录网盘起新轮。旧结果不
  /// 先清：重刮写回时按 put 口径覆盖（钥匙不变时归档标记
  /// 与位置保留），负记录 6h 期限由 force 绕过；广告类仍
  /// 按原口径跳过、不占刮削次数。开关没开时不做任何事；
  /// 还没登录盘时只记下请求，登录时补消费。
  void requestRescrape() {
    if (!_service.settings.autoScrape) return;
    _rescanPending = true;
    if (_loggedIn.isEmpty) return;
    _rescanPending = false;
    unawaited(_rescan(_loggedIn.toSet()));
  }

  /// 全量重刮的执行步（异步）：先同步准备（杀轮、清已办账、
  /// 置重刮旗），再回退未识别处置，最后为每个已登录网盘起
  /// 新轮。回退与起轮必须串行——起轮发现前文件须已移回原
  /// 夹，否则发现轮到不了它（「广告·未识别」夹不进发现）。
  Future<void> _rescan(Set<String> providerIds) async {
    prepareRescrape(providerIds);
    await _restoreUnidentified(providerIds);
    for (final providerId in providerIds) {
      if (_loggedIn.contains(providerId)) {
        unawaited(startRound(providerId));
      }
    }
  }

  /// 回退本轮重刮范围内的未识别处置（2026-12-11 手动启动
  /// 批）：链跑完落空的条目处置时被移进「广告·未识别」夹、
  /// 发现轮不到，不回退就永远重刮不到——而未识别正是用户
  /// 要重刮的那堆。只回退 reason == 'unidentified' 的；
  /// 'type'（类型直判的广告文件）不动，广告仍是广告。走现
  /// 成的 [restoreDisposed]：真移的移回原夹、虚拟的只销账，
  /// 销账后清已办，本轮发现到就重刮。移不回来的（回退失败）
  /// 留在处置账里，本轮跳过，下次重刮再试。
  Future<void> _restoreUnidentified(Set<String> providerIds) async {
    final List<PanAdDisposalRecord> records;
    try {
      records = await disposalStore.all();
    } catch (_) {
      return;
    }
    for (final record in records) {
      if (record.restored) continue;
      if (record.reason != 'unidentified') continue;
      if (!providerIds.contains(record.providerId)) continue;
      await restoreDisposed(record.itemKey);
    }
  }

  /// 全量重刮的准备步（同步，不新起轮）：杀掉在跑的发现轮（代
  /// 号+1，旧轮在页边界自停；其 finally 因代号不符不再清
  /// 理 _discovering，这里手动移除）、置重刮旗、清已办指纹
  /// 账、把已办键挪进重喂集、清计数与首轮账、落盘。供 [_rescan]
  /// 调用（回退未识别处置与起轮在 _rescan 里串行接上）。
  void prepareRescrape(Set<String> providerIds) {
    for (final providerId in providerIds) {
      _discoveryGen[providerId] = (_discoveryGen[providerId] ?? 0) + 1;
      _discovering.remove(providerId);
      _rescanProviders.add(providerId);
      final done = _doneFp.keys
          .where((key) => key.startsWith('$providerId|'))
          .toList();
      _refeedKeys.addAll(done);
      for (final key in done) {
        _doneFp.remove(key);
      }
      _firstRunDone.removeWhere((key) => key.startsWith('$providerId|'));
      _scrapeDoneCount.remove(providerId);
      _discoveredCount.remove(providerId);
      _discoveryCapped.remove(providerId);
    }
    unawaited(_persist());
    _emitProgress();
  }

  /// 撞限流停下的网盘 id 集合（2026-12-11 起）：停下后
  /// 只等用户手动继续，30 秒定时器与 resumeUnfinished
  /// 不自动续跑；登出清队时一并清掉。
  final _rateLimited = <String>{};

  /// 撞限流停下的网盘 id（只读快照，进度条/页面据此显
  /// 停下态与「继续」入口）。
  Set<String> get rateLimitedProviders => Set.unmodifiable(_rateLimited);

  /// 手动继续：清掉某家网盘的限流停下标志、起新一轮从
  /// 根重列（已办件靠指纹跳过，不重复刮）。只由用户点
  /// 「继续」调，不许定时器/后台路径调。
  void resumeRateLimited(String providerId) {
    if (!_rateLimited.remove(providerId)) return;
    _emitProgress();
    unawaited(startRound(providerId));
  }

  /// 记一笔限流停下：标志落集合、进度如实显停下态。
  void _markRateLimited(String providerId) {
    _rateLimited.add(providerId);
    _emitProgress();
  }

  /// 页单位等待者：发现轮等本页刮削任务首轮跑完／本页带
  /// 出的处置办完，才许进休息或发下一页请求。等待在任务
  /// outcome 处理完（刮削）／处置记录落账后（处置）兑现；
  /// 登出清队时一并兑现，免得发现轮悬死。
  final _jobWaiters = <String, List<Completer<void>>>{};
  final _disposalWaiters = <String, List<Completer<void>>>{};

  /// 已至少跑完首轮的刮削条目键（等待登记晚于完成时兜底）。
  final _firstRunDone = <String>{};
  var _disposing = false;
  var _organizing = false;
  var _restored = false;

  /// 待整理任务数（测试与记账用）。
  int get pendingOrganizeCount => _organizes.length;

  /// 整理账本（页面/回退入口读）。
  PanOrganizeStore get organizeStore => _organizeStore;

  /// 设置变更后改整理开关（关了不再新入队，在队任务执行
  /// 时也会再查一次）。
  void setOrganizeEnabled(bool enabled) {
    _organizeEnabled = enabled;
    if (enabled) unawaited(_maybeRunOrganizes());
  }

  /// 夹外同类（exe/apk/html/txt）观察计数：不扩判、只上报
  /// （实现批报告取数；真机实数待真账号跑一轮后才有）。
  var outsideTypeHitCount = 0;

  /// 夹外同类样本（「夹名/文件名」，上限 20 条）。
  final outsideTypeHitSamples = <String>[];

  PanScrapeService get service => _service;

  /// 设置变更后换服务（缓存实例不变，见 [sharedCacheFor]）。
  void reloadSettings(PanScrapeService next) {
    _service = next;
  }

  /// 全应用共用一份刮削缓存实例：队列与多媒体页的服务同
  /// 写同读一份，免得两个 PrefsCache 实例整表互覆。
  static PanScrapeCache? _sharedCache;
  static PanScrapeCache sharedCacheFor(PanScrapeSettings settings) =>
      _sharedCache ??= PanScrapePrefsCache(maxEntries: settings.maxCacheEntries);

  // -------------------------------------------------------------------------
  // 生命周期
  // -------------------------------------------------------------------------

  /// 进程启动后续跑：读回落盘的待刮/待处置/已办指纹账，
  /// 处置账本里的条目同步进内存防重复集，然后开泵。
  /// 识别代际变了（见 [kPanScrapeRecognitionEpoch]）时旧已办账
  /// 整批失效、不读回——下一轮发现重喂一次；刮削缓存本身不动，
  /// 正记录走缓存不打站，负记录按现行逻辑重判。
  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    try {
      final state = await stateStore.load();
      _pending.addAll(state.pending);
      _disposals.addAll(state.disposals);
      _organizes.addAll(state.organizes);
      if (state.epoch == kPanScrapeRecognitionEpoch) {
        _doneFp.addAll(state.done);
      }
    } catch (_) {
      // 状态读不回就从空起：发现轮靠指纹会把没刮的重新喂回。
    }
    try {
      final records = await disposalStore.all();
      for (final record in records) {
        if (!record.restored) _disposedKeys.add(record.itemKey);
      }
    } catch (_) {}
    _emitProgress();
    _pump();
  }

  /// 登录集合差分：新登录的起发现轮，退出的清队（待刮/待
  /// 处置/发现轮全清；在途的跑完只落缓存、不回队不判处置）。
  /// 同集重调（切页回来复挂）也走这里：掉队的活由末尾的
  /// [resumeUnfinished] 续跑，不靠新登录才起轮。
  void onLoggedInProviders(Set<String> ids) {
    final added = ids.difference(_loggedIn);
    final removed = _loggedIn.difference(ids);
    _loggedIn
      ..clear()
      ..addAll(ids);
    for (final providerId in removed) {
      _purgeProvider(providerId);
    }
    if (_rescanPending && added.isNotEmpty) {
      // 开关打开时还没登录盘：登录补消费重刮请求（清已办账、
      // 回退未识别、重喂强制首跑），只消费一次；起轮由 _rescan
      // 负责——重刮旗在 _rescan 同步准备步里已置位，下面循环
      // 认得出来、跳过这些网盘，不重复起轮。
      _rescanPending = false;
      unawaited(_rescan(added));
    }
    for (final providerId in added) {
      if (_rescanProviders.contains(providerId)) continue;
      unawaited(startRound(providerId));
    }
    _emitProgress();
    resumeUnfinished();
  }

  /// 续跑未完成的工作（切页回来复挂／后台 30 秒定时器
  /// 共用）：已登录的网盘里，没在跑发现轮、且本轮有掉队
  /// 任务的，起新一轮重新喂——掉队任务不在已办指纹里，
  /// 重喂会再刮；已办的靠指纹跳过，不重复。手动停
  /// （autoScrape 关）时不续跑；在途／退避中的任务由泵
  /// 与定时器自己接，不用新轮。
  void resumeUnfinished() {
    if (!_service.settings.autoScrape) return;
    for (final providerId in _loggedIn) {
      if (_discovering.contains(providerId)) continue;
      if (!_hasUnfinishedWork(providerId)) continue;
      unawaited(startRound(providerId));
    }
  }

  /// 还有没有轮可续的活：本轮掉队的任务（连错耗尽／负缓存
  /// 顶住耗尽）。待刮／在途的由泵接，不算；撞顶（发现达
  /// 上限）的不算——新轮从根重列、已办件仍计入上限计数，
  /// 立刻再撞顶，原地空转，余量续跑需另做断点续列。
  bool _hasUnfinishedWork(String providerId) =>
      _droppedKeys.any((k) => k.startsWith('$providerId|'));

  void _purgeProvider(String providerId) {
    _discoveryGen[providerId] = (_discoveryGen[providerId] ?? 0) + 1;
    _discovering.remove(providerId);
    _droppedKeys.removeWhere((k) => k.startsWith('$providerId|'));
    _refeedKeys.removeWhere((k) => k.startsWith('$providerId|'));
    _pending.removeWhere((job) => job.providerId == providerId);
    _disposals.removeWhere((job) => job.providerId == providerId);
    _organizes.removeWhere((job) => job.providerId == providerId);
    _scrapeDoneCount.remove(providerId);
    _discoveredCount.remove(providerId);
    _discoveryCapped.remove(providerId);
    // 休息态一并清：内存态＋落盘记录都不留（登出后这家的
    // 休息不再算数，下次登录重新起轮）。
    _restingUntil.remove(providerId);
    _restMinutes.remove(providerId);
    final pacing = _pacingStore;
    if (pacing != null) unawaited(pacing.clear(providerId));
    // 页单位等待者全兑现：被清掉的任务不会再跑完，发现
    // 轮靠代号自停，不能悬在等待上。
    for (final waiters in [_jobWaiters, _disposalWaiters]) {
      final keys = waiters.keys
          .where((key) => key.startsWith('$providerId|'))
          .toList();
      for (final key in keys) {
        for (final waiter in waiters.remove(key)!) {
          if (!waiter.isCompleted) waiter.complete();
        }
      }
    }
    unawaited(_persist());
  }

  // -------------------------------------------------------------------------
  // 封控节奏（页单位等待＋整段休息）
  // -------------------------------------------------------------------------

  void _completeJobWaiters(String itemKey) {
    _firstRunDone.add(itemKey);
    final waiters = _jobWaiters.remove(itemKey);
    if (waiters == null) return;
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void _completeDisposalWaiters(String itemKey) {
    final waiters = _disposalWaiters.remove(itemKey);
    if (waiters == null) return;
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  /// 等页单位办完：本页新入队的刮削任务首轮全跑完＋本页
  /// 带出的处置全处理完。已办完的直接过；任务/处置被清
  /// 队时由 [_purgeProvider] 兑现，不悬死。
  Future<void> _waitPageUnit(
    Set<String> scrapeKeys,
    Set<String> disposalKeys,
  ) async {
    final waits = <Future<void>>[];
    for (final key in scrapeKeys) {
      if (_firstRunDone.contains(key)) continue;
      final completer = Completer<void>();
      _jobWaiters.putIfAbsent(key, () => []).add(completer);
      waits.add(completer.future);
    }
    for (final key in disposalKeys) {
      if (_disposedKeys.contains(key)) continue;
      if (!_disposals.any((job) => job.itemKey == key)) continue;
      final completer = Completer<void>();
      _disposalWaiters.putIfAbsent(key, () => []).add(completer);
      waits.add(completer.future);
    }
    if (waits.isNotEmpty) await Future.wait(waits);
  }

  /// 整段休息：休息态先亮快照、截止时刻落盘，再睡满。
  /// [untilMs]/[duration] 由调用方按整段或剩余量给出。
  Future<void> _restUntil(String providerId, int untilMs, Duration duration) async {
    _restingUntil[providerId] = untilMs;
    _restMinutes[providerId] =
        (duration.inMilliseconds / Duration.millisecondsPerMinute).ceil();
    _emitProgress();
    await _sleeper(duration);
    if (_restingUntil[providerId] == untilMs) {
      _restingUntil.remove(providerId);
      _restMinutes.remove(providerId);
    }
    _emitProgress();
  }

  /// 整段休息一整档（页间／撞限流共用）：截止时刻先落盘
  /// 再睡，进程中途被杀、新队列起轮能续休余量。
  Future<void> _restFull(String providerId) async {
    if (pageRestDuration <= Duration.zero) return;
    final untilMs = _nowMs() + pageRestDuration.inMilliseconds;
    final pacing = _pacingStore;
    if (pacing != null) {
      try {
        await pacing.saveRestUntil(providerId, untilMs);
      } catch (_) {
        // 落盘失败不挡休息（内存态照常）。
      }
    }
    await _restUntil(providerId, untilMs, pageRestDuration);
    if (pacing != null) {
      try {
        await pacing.clear(providerId);
      } catch (_) {}
    }
  }

  /// 退避到点的任务靠它催泵（生产装配挂了 30 秒定时器；
  /// 测试直接调）。
  void pumpNow() => _pump();

  // -------------------------------------------------------------------------
  // 发现（翻页＋递归）
  // -------------------------------------------------------------------------

  /// 起一轮发现：从根目录广度优先，逐夹翻到底、子夹递归。
  /// 已在跑的轮不重起；登出/新轮靠代号让旧轮在页边界自停。
  /// 手动停（autoScrape 关）不新起轮——关开关就是停。
  Future<void> startRound(String providerId) async {
    if (!_service.settings.autoScrape) return;
    if (!_loggedIn.contains(providerId)) return;
    if (_discovering.contains(providerId)) return;
    final root = rootFolderIdOf(providerId);
    if (root.isEmpty) return;
    final gen = (_discoveryGen[providerId] ?? 0) + 1;
    _discoveryGen[providerId] = gen;
    _discovering.add(providerId);
    // 掉队账挪进本轮重喂集：入队时消费（强制绕缓存），
    // 轮内再掉的重新记进主账，不会被轮尾清理误清。
    final refeed = _droppedKeys
        .where((k) => k.startsWith('$providerId|'))
        .toSet();
    _refeedKeys.addAll(refeed);
    _droppedKeys.removeAll(refeed);
    _discoveredCount[providerId] = 0;
    _discoveryCapped[providerId] = false;
    _folderNames['$providerId|$root'] = '';
    _emitProgress();
    try {
      // 起轮先查落盘休息：上一程没休完的（撞限流后进程被
      // 杀等），先休余量再发第一次列表调用。
      final pacing = _pacingStore;
      if (pacing != null) {
        int? storedUntil;
        try {
          storedUntil = await pacing.restUntil(providerId);
        } catch (_) {
          storedUntil = null;
        }
        if (storedUntil != null) {
          final remainingMs = storedUntil - _nowMs();
          if (remainingMs > 0) {
            await _restUntil(
              providerId,
              storedUntil,
              Duration(milliseconds: remainingMs),
            );
            try {
              await pacing.clear(providerId);
            } catch (_) {}
            if (!_roundAlive(providerId, gen)) return;
          } else {
            try {
              await pacing.clear(providerId);
            } catch (_) {}
          }
        }
      }
      await _discover(providerId, root, gen);
    } catch (_) {
      // 发现轮任何异常都不冒泡：队列是后台补数，失败静默，
      // 下轮（登录/回前台/刷新信号）自然再来。
    } finally {
      if (_discoveryGen[providerId] == gen) {
        _discovering.remove(providerId);
        // 本轮没喂到的重喂键（文件已不在）清掉，不留 futile 账。
        _refeedKeys.removeWhere((k) => k.startsWith('$providerId|'));
        // 重刮轮结束：本轮旗子清掉，后续轮次恢复正常口径
        // （只重喂集里的键强制绕缓存）。
        _rescanProviders.remove(providerId);
        _emitProgress();
      }
    }
  }

  bool _roundAlive(String providerId, int gen) =>
      _discoveryGen[providerId] == gen &&
      _loggedIn.contains(providerId) &&
      // 手动停：轮在页边界自停，在途刮完只落缓存、不回队。
      _service.settings.autoScrape;

  Future<void> _discover(String providerId, String rootId, int gen) async {
    final queue = <({String id, String name, String path})>[
      (id: rootId, name: '', path: ''),
    ];
    _folderPaths['$providerId|$rootId'] = '';
    final visited = <String>{};
    var firstRequest = true;

    Future<({List<CloudDriveFile> files, bool hasMore})?> listPage(
      String folderId,
      int page,
    ) async {
      for (var attempt = 0; attempt < 2; attempt++) {
        if (!_roundAlive(providerId, gen)) return null;
        if (!firstRequest) await _sleeper(pageDelay);
        firstRequest = false;
        try {
          return await lister(providerId, folderId, page);
        } catch (e) {
          // 限流不消耗普通重试额度：信号上抛，整段休息后
          // 重试同一页（见下方页循环）。
          if (isScrapeRateLimitError(e)) throw const _ScrapeRateLimited();
          if (attempt == 0) await _sleeper(pageRetryDelay);
        }
      }
      return null;
    }

    while (queue.isNotEmpty) {
      if (!_roundAlive(providerId, gen)) return;
      if (visited.length >= maxFoldersPerRound) {
        _discoveryCapped[providerId] = true;
        _emitProgress();
        break;
      }
      final current = queue.removeAt(0);
      if (!visited.add(current.id)) continue;
      // 广告夹本身不下钻：已移走的别再发现再判。
      if (current.name == panAdFolderName) continue;
      for (var page = 1; page <= maxPagesPerFolder; page++) {
        if (!_roundAlive(providerId, gen)) return;
        // 一页列取：撞限流→整段休息→重试同一页（不进普通
        // 重试、不弃本夹）；其余失败仍按旧口径放弃本夹。
        ({List<CloudDriveFile> files, bool hasMore})? result;
        while (true) {
          try {
            result = await listPage(current.id, page);
            break;
          } on _ScrapeRateLimited {
            await _restFull(providerId);
            if (!_roundAlive(providerId, gen)) return;
          }
        }
        if (result == null) break; // 本夹本轮放弃，下轮续翻
        if (!_roundAlive(providerId, gen)) return; // 登出后不再回写计数
        _discoveredCount[providerId] =
            (_discoveredCount[providerId] ?? 0) + result.files.length;
        final disposalKeysBefore = <String>{
          for (final job in _disposals) job.itemKey,
          ..._disposedKeys,
        };
        final newScrapeKeys = offerFiles(
          providerId,
          folderId: current.id,
          folderName: current.name,
          folderPath: current.path,
          files: result.files,
        );
        final pageDisposalKeys = <String>{
          for (final job in _disposals) job.itemKey,
          ..._disposedKeys,
        }.difference(disposalKeysBefore);
        for (final file in result.files) {
          if (!file.isFolder) continue;
          _folderNames['$providerId|${file.id}'] = file.name;
          final childPath = current.path.isEmpty
              ? file.name
              : '${current.path}/${file.name}';
          _folderPaths['$providerId|${file.id}'] = childPath;
          if (file.name != panAdFolderName) {
            queue.add((id: file.id, name: file.name, path: childPath));
          }
        }
        _emitProgress();
        if ((_discoveredCount[providerId] ?? 0) >= maxDiscoveredPerRound) {
          _discoveryCapped[providerId] = true;
          _emitProgress();
          return;
        }
        // 页单位：本页条目的首轮刮削＋本页带出的广告处置
        // 都办完，才许往下走（休息或下一页请求）。
        await _waitPageUnit(newScrapeKeys, pageDisposalKeys);
        if (!_roundAlive(providerId, gen)) return;
        if (!result.hasMore) break;
        if (page == maxPagesPerFolder) {
          _discoveryCapped[providerId] = true;
          _emitProgress();
          break; // 已到页数上限：不再发下一页请求，无需休息
        }
        // 后面还有列表调用（同夹下一页）：先整段休息。
        await _restFull(providerId);
        if (!_roundAlive(providerId, gen)) return;
      }
      // 跨夹：下一夹的第一页也算下一页——本夹翻完、后面
      // 还有夹要列时同样先休息；轮次最后一页后不休息。
      if (!_roundAlive(providerId, gen)) return;
      if (queue.isNotEmpty) {
        await _restFull(providerId);
        if (!_roundAlive(providerId, gen)) return;
      }
    }
  }

  // -------------------------------------------------------------------------
  // 喂入（发现轮与引擎刷新钩子共用同一条入队筛）
  // -------------------------------------------------------------------------

  /// 引擎目录刷新 diff 的喂入口：新出现的文件按其所在夹喂
  /// 入（夹名靠发现轮记下的 folderId→名映射，查不到按普通
  /// 夹处理——不做类型直判，安全侧）。
  void offerRefreshedFiles(
    String providerId,
    String folderId,
    List<CloudDriveFile> newFiles,
  ) {
    final folderName = _folderNames['$providerId|$folderId'] ?? '';
    offerFiles(
      providerId,
      folderId: folderId,
      folderName: folderName,
      folderPath: _folderPaths['$providerId|$folderId'] ?? '',
      files: newFiles,
    );
  }

  /// 一批文件过入队筛：指纹跳过 → 广告类型判定 → 刮削入队。
  /// 返回本批新入队（或已在待刮/在途）的刮削条目键集合——
  /// 发现轮据此等页单位办完（见 [_waitPageUnit]）。
  Set<String> offerFiles(
    String providerId, {
    required String folderId,
    required String folderName,
    String folderPath = '',
    required List<CloudDriveFile> files,
  }) {
    if (!_loggedIn.contains(providerId)) return const {};
    if (folderName == panAdFolderName) return const {}; // 广告夹内不再处理
    final enqueued = <String>{};
    final parentIdentity = folderName.isEmpty ? null : panIdentify(folderName);
    final parentIsCodeFolder =
        parentIdentity != null &&
        parentIdentity.kind != PanScrapeKind.film &&
        (parentIdentity.code != null || parentIdentity.cid != null);
    for (final file in files) {
      final itemKey = panAutoItemKey(providerId, file.id);
      if (_disposedKeys.contains(itemKey)) continue;
      final fingerprint = panAutoFingerprint(providerId, file);
      if (!file.isFolder &&
          panAutoAdExtensions.contains(fileExtension(file.name))) {
        if (parentIsCodeFolder) {
          // 番号夹内非视频按类型直判：不等识别、直接进处置。
          _enqueueDisposal(
            PanAutoDisposalJob(
              providerId: providerId,
              fileId: file.id,
              name: file.name,
              fromFolderId: folderId,
              reason: 'type',
            ),
          );
          _doneFp[itemKey] = fingerprint;
          continue;
        }
        // 夹外同类不扩判：只计数＋留样本，文件也不入刮削
        // 队列（这类扩展名本就不进多媒体列表）。
        outsideTypeHitCount++;
        if (outsideTypeHitSamples.length < 20) {
          outsideTypeHitSamples.add(
            '${folderName.isEmpty ? '（根目录）' : folderName}/${file.name}',
          );
        }
        continue;
      }
      if (_doneFp[itemKey] == fingerprint) {
        // 指纹增量跳过（识别代际见 kPanScrapeRecognitionEpoch：
        // 代际变了时旧已办账在 restore 里已整批丢掉，不会走到这里）。
        continue;
      }
      // 明确广告关键词（2026-12-11）或品牌域名（2026-12-11
      // vip1129 报障）或文件名本身就是广告域名（2026-12-11
      // xuu62.com.mp4 报障）：不入刮削队列、不占刮削
      // 次数；指纹记下，改名前不再反复入队。
      if (panNameHasAdKeyword(file.name) ||
          panNameHasAdBrandDomain(file.name) ||
          panNameIsAdDomainFile(file.name)) {
        _doneFp[itemKey] = fingerprint;
        continue;
      }
      if (_enqueueScrape(
        providerId,
        file,
        folderId,
        fingerprint,
        folderName: folderName,
        folderPath: folderPath,
      )) {
        enqueued.add(itemKey);
      }
    }
    unawaited(_persist());
    _emitProgress();
    _pump();
    return enqueued;
  }

  /// 入队一条刮削任务；返回该条目是否处于待刮/在途（页
  /// 单位等待据此登记等待者）。
  bool _enqueueScrape(
    String providerId,
    CloudDriveFile file,
    String folderId,
    String fingerprint, {
    String folderName = '',
    String folderPath = '',
  }) {
    final itemKey = panAutoItemKey(providerId, file.id);
    final inFlight = _inFlight[itemKey];
    if (inFlight != null) {
      // 在途期间又喂到新指纹：记下，完事后补一单新的。
      if (inFlight.fingerprint != fingerprint) {
        _latestOffer[itemKey] = (
          file: file,
          folderId: folderId,
          folderName: folderName,
          folderPath: folderPath,
        );
      }
      return true;
    }
    for (final job in _pending) {
      if (job.itemKey != itemKey) continue;
      if (job.fingerprint != fingerprint) {
        // 同 id 改名/换内容：更新任务并强制首跑绕缓存。
        job.name = file.name;
        job.folderId = folderId;
        job.folderName = folderName;
        job.folderPath = folderPath;
        job.fingerprint = fingerprint;
        job.sizeBytes = file.sizeBytes;
        job.durationSeconds = file.durationSeconds;
        job.forceFirst = true;
        job.attempts = 0;
        job.errorStreak = 0;
        job.waitStreak = 0;
        job.ranChain = false;
        job.nextAtMs = 0;
      }
      if (_rescanProviders.contains(providerId)) {
        // 重刮轮又喂到已在队里的条目：同样强制首跑绕缓存、
        // 立即跑——否则负缓存顶住的条目要等退避耗尽才重刮，
        // 重刮就不是「从头重刮一遍」。
        job.forceFirst = true;
        job.attempts = 0;
        job.errorStreak = 0;
        job.waitStreak = 0;
        job.ranChain = false;
        job.nextAtMs = 0;
      }
      return true;
    }
    // 掉队重喂：本轮重喂集里的键，首跑强制绕缓存——上次
    // 链错也写了负记录，不绕就永远被顶住、链再也不跑。
    final forceDropped = _refeedKeys.remove(itemKey);
    _pending.add(
      PanAutoJob(
        providerId: providerId,
        fileId: file.id,
        name: file.name,
        folderId: folderId,
        folderName: folderName,
        folderPath: folderPath,
        fingerprint: fingerprint,
        isFolder: file.isFolder,
        sizeBytes: file.sizeBytes,
        durationSeconds: file.durationSeconds,
        // 已办账里有旧指纹、这次指纹变了（改名/换内容）：
        // 首跑强制绕缓存——刮削钥匙是文件名，旧结果作废。
        // 重刮轮：本轮发现到的条目一律首跑绕缓存（见
        // _rescanProviders）。
        forceFirst:
            (_doneFp.containsKey(itemKey) &&
                _doneFp[itemKey] != fingerprint) ||
            forceDropped ||
            _rescanProviders.contains(providerId),
      ),
    );
    return true;
  }

  // -------------------------------------------------------------------------
  // 刮削泵
  // -------------------------------------------------------------------------

  void _pump() {
    // 手动停：不新取任务（在途的跑完落缓存，待刮的留队落盘、
    // 开关重开后由定时器／复挂续跑）。
    if (!_service.settings.autoScrape) return;
    while (_inFlight.length < concurrency) {
      final job = _takeDueJob();
      if (job == null) break;
      _inFlight[job.itemKey] = job;
      unawaited(_runJob(job));
    }
    unawaited(_maybeRunDisposals());
    // 整理排在处置之后：处置非空时本调用会被其守卫挡下，
    // 处置排空后由其 finally 再链过来。
    unawaited(_maybeRunOrganizes());
  }

  PanAutoJob? _takeDueJob() {
    final now = _nowMs();
    for (var i = 0; i < _pending.length; i++) {
      final job = _pending[i];
      if (job.nextAtMs <= now && !_inFlight.containsKey(job.itemKey)) {
        _pending.removeAt(i);
        return job;
      }
    }
    return null;
  }

  Future<void> _runJob(PanAutoJob job) async {
    try {
      final identity = panIdentify(job.name);
      // 父文件夹是纯女优名时把人名透传给服务层（2026-12-11）：
      // 夹内文件链查不到时按文件夹归属关联，不进未识别。
      final parent = job.folderName.isEmpty
          ? null
          : panIdentify(job.folderName);
      final parentActressName =
          parent != null && parent.kind == PanScrapeKind.actress
          ? parent.actressName
          : null;
      // 看门狗：单件刮削到时按抛错退避（超时本身不取消底层
      // 取数，结果丢弃、只记一次错；耗尽后掉队由续跑再喂）。
      final outcome = await _service
          .scrape(
            identity,
            itemKey: job.itemKey,
            parentActressName: parentActressName,
            // 大小/时长随任务带入服务层写缓存（墙上 mp4 大小/
            // 时长广告口径用）；小 mp4 不在入队时跳过——用户令
            // 是“判广告、归广告组”，得有记录墙才能归组，跳过
            // 就没记录了（关键词/域名广告仍按 1284 口径入队跳过）。
            sizeBytes: job.sizeBytes,
            durationSeconds: job.durationSeconds,
            // 首跑绕缓存：新指纹。链真跑过后的重试也绕：服务
            // 的负缓存只说明「上次没刮到」，队列的终局判定要
            // 的是链真跑的次数，不能被负缓存顶成无限等待。
            force: job.forceFirst || job.ranChain,
          )
          .timeout(jobTimeout);
      _handleOutcome(job, outcome);
    } catch (_) {
      // 服务本体抛错（其内部本应全吞）：按抛错口径退避。
      _handleErrored(job);
    } finally {
      _inFlight.remove(job.itemKey);
      final dirty = _latestOffer.remove(job.itemKey);
      if (dirty != null && _loggedIn.contains(job.providerId)) {
        _enqueueScrape(
          job.providerId,
          dirty.file,
          dirty.folderId,
          panAutoFingerprint(job.providerId, dirty.file),
          folderName: dirty.folderName,
          folderPath: dirty.folderPath,
        );
      }
      unawaited(_persist());
      _emitProgress();
      _pump();
      // 首轮已办完（outcome 已处理）：兑现页单位等待者。
      _completeJobWaiters(job.itemKey);
    }
  }

  void _markDone(PanAutoJob job) {
    _doneFp[job.itemKey] = job.fingerprint;
    if (_loggedIn.contains(job.providerId)) {
      _scrapeDoneCount[job.providerId] =
          (_scrapeDoneCount[job.providerId] ?? 0) + 1;
    }
  }

  void _handleOutcome(PanAutoJob job, PanScrapeOutcome outcome) {
    if (outcome.meta != null) {
      _markDone(job);
      _afterScrapeSuccess(job, outcome);
      return;
    }
    // 文件夹只刮名补封面、永不处置：没刮到也算本轮办完。
    if (job.isFolder) {
      _markDone(job);
      return;
    }
    // 登出后跑完的在途：结果已落缓存，不回队、不判处置。
    if (!_loggedIn.contains(job.providerId)) return;
    if (outcome.chainErrored) {
      _handleErrored(job);
      return;
    }
    if (outcome.visitedSites.isNotEmpty) {
      // 链真跑完了、没刮到：计一次终局进度。
      job.ranChain = true;
      job.attempts++;
      job.errorStreak = 0;
      job.waitStreak = 0;
      if (job.attempts >= maxAttempts) {
        _markDone(job);
        _enqueueDisposal(
          PanAutoDisposalJob(
            providerId: job.providerId,
            fileId: job.fileId,
            name: job.name,
            fromFolderId: job.folderId,
            reason: 'unidentified',
          ),
        );
      } else {
        job.nextAtMs = _nowMs() + _backoffFor(job.attempts).inMilliseconds;
        _pending.add(job);
      }
      return;
    }
    if (outcome.fromCache) {
      // 负缓存顶着、链没真跑：退避后再来；等太久放弃本轮
      // （没真跑过就不判终局，下轮发现靠指纹再喂）。
      job.waitStreak++;
      if (job.waitStreak > maxWaitStreak) {
        // 掉队记账：续跑（resumeUnfinished）靠它知道还有活。
        _droppedKeys.add(job.itemKey);
        return;
      }
      job.nextAtMs = _nowMs() + backoffs.last.inMilliseconds;
      _pending.add(job);
      return;
    }
    // 没打站也没命中缓存（成人链总开关关等）：本轮放弃，
    // 不记已办——设置改回来后下轮发现会重新喂。
  }

  void _handleErrored(PanAutoJob job) {
    if (!_loggedIn.contains(job.providerId)) return;
    job.ranChain = true; // 抛错也是链真跑过（重试绕负缓存）
    job.errorStreak++;
    if (job.errorStreak >= maxErrorStreak) {
      // 放弃本轮，掉队记账：续跑（resumeUnfinished）靠它
      // 知道还有活，下轮发现靠指纹再喂。
      _droppedKeys.add(job.itemKey);
      return;
    }
    job.nextAtMs = _nowMs() + _backoffFor(job.errorStreak).inMilliseconds;
    _pending.add(job);
  }

  Duration _backoffFor(int streak) =>
      backoffs[(streak - 1).clamp(0, backoffs.length - 1)];

  // -------------------------------------------------------------------------
  // 广告处置（队列尾部低优先：无在途＋无已到期待刮才开工、
  // 一次一件；未到期的退避任务不挡——页单位等处置办完）
  // -------------------------------------------------------------------------

  void _enqueueDisposal(PanAutoDisposalJob job) {
    if (_disposedKeys.contains(job.itemKey)) return;
    if (_disposals.any((d) => d.itemKey == job.itemKey)) return;
    _disposals.add(job);
    unawaited(_persist());
    _emitProgress();
    unawaited(_maybeRunDisposals());
  }

  /// 是否有已到期可跑的待刮（在途中的不算待刮）。处置开
  /// 工门按它判：未到期的退避任务不挡处置——页单位要等本
  /// 页处置办完，若退避任务挡着就会互相悬死。
  bool _hasDuePending() {
    final now = _nowMs();
    return _pending.any(
      (job) => job.nextAtMs <= now && !_inFlight.containsKey(job.itemKey),
    );
  }

  Future<void> _maybeRunDisposals() async {
    if (_disposing) return;
    if (_inFlight.isNotEmpty || _hasDuePending()) return;
    if (_disposals.isEmpty) return;
    _disposing = true;
    try {
      while (_disposals.isNotEmpty &&
          _inFlight.isEmpty &&
          !_hasDuePending()) {
        final job = _disposals.removeAt(0);
        await _runDisposal(job);
        unawaited(_persist());
      }
    } finally {
      _disposing = false;
      _emitProgress();
      // 处置排空后轮到整理（刮削→处置→整理的低优先序）。
      unawaited(_maybeRunOrganizes());
    }
  }

  Future<void> _runDisposal(PanAutoDisposalJob job) async {
    try {
      if (_disposedKeys.contains(job.itemKey)) return;
      if (!_loggedIn.contains(job.providerId)) return;
      var mode = 'virtual';
      try {
        final moved = await adMover(providerId: job.providerId, fileId: job.fileId);
        if (moved) mode = 'real';
      } catch (_) {
        mode = 'virtual'; // 移不动转虚拟集中，不硬移
      }
      await disposalStore.record(
        PanAdDisposalRecord(
          itemKey: job.itemKey,
          providerId: job.providerId,
          fileId: job.fileId,
          name: job.name,
          fromFolderId: job.fromFolderId,
          mode: mode,
          reason: job.reason,
          atMs: _nowMs(),
        ),
      );
      _disposedKeys.add(job.itemKey);
      disposalVersion.value++;
      _emitProgress();
    } finally {
      // 处理完（或已处置/已登出跳过）：兑现页单位等待者。
      _completeDisposalWaiters(job.itemKey);
    }
  }

  /// 回退一条处置：virtual 只销账；real 走引擎移回原夹，
  /// 移不回去回 false、账本保留（文件仍在广告夹可人工移）。
  /// 销账后该条目恢复正常呈现，并允许重新被刮/被判。
  Future<bool> restoreDisposed(String itemKey) async {
    PanAdDisposalRecord? target;
    for (final record in await disposalStore.all()) {
      if (record.itemKey == itemKey && !record.restored) target = record;
    }
    if (target == null) return false;
    if (target.mode == 'real') {
      var moved = false;
      try {
        moved = await adRestorer(
          providerId: target.providerId,
          fileId: target.fileId,
          targetFolderId: target.fromFolderId,
        );
      } catch (_) {
        moved = false;
      }
      if (!moved) return false;
    }
    await disposalStore.markRestored(itemKey);
    _disposedKeys.remove(itemKey);
    _doneFp.remove(itemKey);
    disposalVersion.value++;
    return true;
  }

  // -------------------------------------------------------------------------
  // 自动整理（刮削＋处置之后低优先：两队列全空才开工、一次一件、件间间隔）
  // -------------------------------------------------------------------------

  /// 刮成后的整理入队＋位置对齐：记录先按发现位置对齐
  /// （整理移动后再按新位置改写）；带番号的视频才入队，
  /// 规划判「已在目标夹」的不入队。文件夹只刮名补封面、
  /// 永不整理；非视频文件不整理。
  void _afterScrapeSuccess(PanAutoJob job, PanScrapeOutcome outcome) {
    if (job.isFolder) return;
    if (!_loggedIn.contains(job.providerId)) return;
    final meta = outcome.meta!;
    unawaited(
      _service.cache.markLocation(job.itemKey, job.folderId, job.folderPath),
    );
    if (!_organizeEnabled || _organizeMover == null) return;
    if (kindFromExtension(job.name) != CloudFileKind.video) return;
    final code = meta.code.isNotEmpty
        ? meta.code
        : (outcome.identity.code ?? '');
    final plan = panOrganizePlanFor(
      code: code,
      title: meta.title,
      actresses: meta.actresses,
      currentFolderId: job.folderId,
      currentFolderName: job.folderName,
    );
    if (plan.action != PanOrganizeAction.move) return;
    if (_organizes.any((o) => o.itemKey == job.itemKey)) return;
    _organizes.add(
      PanAutoOrganizeJob(
        providerId: job.providerId,
        fileId: job.fileId,
        name: job.name,
        fromFolderId: job.folderId,
        fromFolderName: job.folderName,
        fromFolderPath: job.folderPath,
        code: code,
        title: meta.title,
        actresses: meta.actresses,
      ),
    );
    unawaited(_persist());
    unawaited(_maybeRunOrganizes());
  }

  Future<void> _maybeRunOrganizes() async {
    if (_organizing) return;
    if (!_organizeEnabled || _organizeMover == null) return;
    if (_pending.isNotEmpty || _inFlight.isNotEmpty) return;
    if (_disposing || _disposals.isNotEmpty) return;
    if (_organizes.isEmpty) return;
    _organizing = true;
    try {
      while (_pending.isEmpty &&
          _inFlight.isEmpty &&
          _disposals.isEmpty &&
          !_disposing) {
        // 只取已登录网盘的任务：落盘续跑时登录集合可能还
        // 没喂进来，未登录的留在队里等登录差分到达再跑，
        // 不许静默丢掉。
        final idx = _organizes.indexWhere(
          (job) => _loggedIn.contains(job.providerId),
        );
        if (idx < 0) break;
        final job = _organizes.removeAt(idx);
        await _runOrganize(job);
        unawaited(_persist());
        if (_organizes.isNotEmpty) await _sleeper(organizeDelay);
      }
    } finally {
      _organizing = false;
      _emitProgress();
    }
  }

  Future<void> _runOrganize(PanAutoOrganizeJob job) async {
    if (!_loggedIn.contains(job.providerId)) return;
    if (!_organizeEnabled) return;
    // 已整理过且未回退：不重复移（账本是防重复的凭据）。
    if (await _organizeStore.hasActiveOrganized(job.itemKey)) return;
    final plan = panOrganizePlanFor(
      code: job.code,
      title: job.title,
      actresses: job.actresses,
      currentFolderId: job.fromFolderId,
      currentFolderName: job.fromFolderName,
    );
    if (plan.action == PanOrganizeAction.skip) return;
    if (plan.action == PanOrganizeAction.alreadyInPlace) {
      unawaited(
        _service.cache.markLocation(
          job.itemKey,
          job.fromFolderId,
          job.fromFolderPath,
        ),
      );
      return;
    }
    PanOrganizeMoveResult result;
    try {
      result = await _organizeMover!(
        providerId: job.providerId,
        fileId: job.fileId,
        anchorFolderId: plan.anchorFolderId,
        segments: plan.segments,
      );
    } catch (e) {
      result = PanOrganizeMoveResult(moved: false, reason: '移动失败：$e');
    }
    await _organizeStore.record(
      PanOrganizeRecord(
        itemKey: job.itemKey,
        providerId: job.providerId,
        fileId: job.fileId,
        name: job.name,
        fromFolderId: job.fromFolderId,
        fromFolderPath: job.fromFolderPath,
        toFolderId: result.targetFolderId,
        toFolderPath: result.targetFolderPath,
        ok: result.moved,
        reason: result.moved ? result.reason : '跳过：${result.reason}',
        atMs: _nowMs(),
      ),
    );
    if (result.moved) {
      // 移动后同步更新刮削记录的位置：海报墙凭记录组墙、
      // 点卡凭条目键直达，位置跟上新夹才对得上账。
      await _service.cache.markLocation(
        job.itemKey,
        result.targetFolderId,
        result.targetFolderPath,
      );
      organizeVersion.value++;
    }
    _emitProgress();
  }

  /// 回退一条整理：走引擎移回原夹，成功才销账并把记录
  /// 位置改回原位置；移不回去回 false、账本保留（文件仍
  /// 在媒体库里可人工移回）。
  Future<bool> restoreOrganized(String itemKey) async {
    PanOrganizeRecord? target;
    for (final record in await _organizeStore.all()) {
      if (record.itemKey == itemKey && record.ok && !record.restored) {
        target = record;
      }
    }
    if (target == null) return false;
    final restorer = _organizeRestorer;
    if (restorer == null) return false;
    var moved = false;
    try {
      moved = await restorer(
        providerId: target.providerId,
        fileId: target.fileId,
        targetFolderId: target.fromFolderId,
      );
    } catch (_) {
      moved = false;
    }
    if (!moved) return false;
    await _organizeStore.markRestored(itemKey);
    await _service.cache.markLocation(
      itemKey,
      target.fromFolderId,
      target.fromFolderPath,
    );
    organizeVersion.value++;
    return true;
  }

  // -------------------------------------------------------------------------
  // 记账
  // -------------------------------------------------------------------------

  Future<void> _persist() async {
    try {
      await stateStore.save(
        pending: _pending,
        disposals: _disposals,
        organizes: _organizes,
        done: _doneFp,
      );
    } catch (_) {}
  }

  void _emitProgress() {
    final providers = <String>{
      ..._loggedIn,
      ..._discoveredCount.keys,
      ..._scrapeDoneCount.keys,
      ..._restingUntil.keys,
    };
    final map = <String, PanScrapeProviderProgress>{};
    for (final providerId in providers) {
      final pendingCount = _pending
          .where((job) => job.providerId == providerId)
          .length;
      final inFlightCount = _inFlight.values
          .where((job) => job.providerId == providerId)
          .length;
      final done = _scrapeDoneCount[providerId] ?? 0;
      final restUntilMs = _restingUntil[providerId] ?? 0;
      map[providerId] = PanScrapeProviderProgress(
        providerId: providerId,
        discovering: _discovering.contains(providerId),
        discoveryCapped: _discoveryCapped[providerId] ?? false,
        discovered: _discoveredCount[providerId] ?? 0,
        scrapeDone: done,
        scrapeTotal: done + pendingCount + inFlightCount,
        disposing:
            _disposals.where((job) => job.providerId == providerId).length,
        resting: restUntilMs > 0,
        restUntilMs: restUntilMs,
        restMinutes: _restMinutes[providerId] ?? 0,
      );
    }
    progress.value = PanScrapeProgressSnapshot(map);
  }
}

/// 生产装配：引擎单例当列取/移动，设置档当服务参数，与多
/// 媒体页共用同一份缓存实例。启动点＝多媒体页首次打开
/// （登录中心从多媒体页进出，登录集合变化由页的
/// [_syncDrives] 同路通知 [onLoggedInProviders]）；进程被杀
/// 后靠 [PanScrapeAutoQueue.restore] 落盘续跑。
class PanScrapeAutoBootstrap {
  PanScrapeAutoBootstrap._();

  static Future<PanScrapeAutoQueue>? _starting;
  static PanScrapeAutoQueue? _queue;
  static Timer? _tickTimer;

  static PanScrapeAutoQueue? get queueOrNull => _queue;

  static Future<PanScrapeAutoQueue> start() => _starting ??= _start();

  /// 设置页「启动刮削」开关打开时调：确保队列已启动，再发
  /// 起全量重刮。队列启动本身不挡设置页（失败静默，开关状
  /// 态已落盘，下次进网盘页起轮时再跑；开关没开则
  /// [PanScrapeAutoQueue.requestRescrape] 自身是空操作）。
  static Future<void> startScrape() async {
    try {
      final queue = await start();
      queue.requestRescrape();
    } catch (_) {}
  }

  /// 测试复位：停 30 秒定时器、清单例（下次 start 重建）。
  /// 与 ProxySettingsStore.resetForTest 同款口径——泵了真实
  /// 主体的用例收尾时调，否则定时器残留报 postTest。轮内
  /// 在途任务不受它管（测试里没登录盘时起不了轮）。
  static void resetForTest() {
    _tickTimer?.cancel();
    _tickTimer = null;
    _queue = null;
    _starting = null;
  }

  static Future<PanScrapeAutoQueue> _start() async {
    final engine = await CloudDriveFactory.engine();
    var settings = PanScrapeDefaults.settings;
    try {
      settings = await PanScrapeSettingsStore().load();
    } catch (_) {
      // 读不到用出厂默认档，队列是后台补数、不挡任何界面。
    }
    final cache = PanScrapeAutoQueue.sharedCacheFor(settings);
    final queue = PanScrapeAutoQueue(
      service: await _buildService(settings, cache),
      lister: (providerId, folderId, page) =>
          engine.listDriveFolderFiles(providerId, folderId, page),
      rootFolderIdOf: engine.driveRootFolderId,
      disposalStore: PanAdDisposalPrefsStore(),
      stateStore: PanAutoQueuePrefsStore(),
      pacingStore: PanScrapePacingPrefsStore(),
      adMover: ({required providerId, required fileId}) async {
        final executor = EnginePanDriveMoveExecutor(
          engineProvider: CloudDriveFactory.engine,
        );
        return executor.moveToCategoryFolder(
          providerId: providerId,
          itemId: fileId,
          folderName: panAdFolderName,
        );
      },
      adRestorer: ({required providerId, required fileId, required targetFolderId}) async {
        final resolved = await CloudDriveFactory.engine();
        final result = await resolved.moveDriveFileToFolderById(
          providerId: providerId,
          fileId: fileId,
          targetFolderId: targetFolderId,
        );
        return result.moved;
      },
      organizeMover: ({required providerId, required fileId, required anchorFolderId, required segments}) async {
        final resolved = await CloudDriveFactory.engine();
        final result = await resolved.organizeMoveToFolderPath(
          providerId: providerId,
          fileId: fileId,
          anchorFolderId: anchorFolderId,
          segments: segments,
        );
        return PanOrganizeMoveResult(
          moved: result.moved,
          targetFolderId: result.targetFolderId,
          targetFolderPath: result.targetFolderPath,
          reason: result.reason,
        );
      },
      organizeStore: PanOrganizePrefsStore(),
      organizeRestorer: ({required providerId, required fileId, required targetFolderId}) async {
        final resolved = await CloudDriveFactory.engine();
        final result = await resolved.moveDriveFileToFolderById(
          providerId: providerId,
          fileId: fileId,
          targetFolderId: targetFolderId,
        );
        return result.moved;
      },
      organizeEnabled: settings.autoOrganize,
      concurrency: settings.concurrency,
    );
    engine.onFolderPageRefreshed = (providerId, folderId, newFiles) {
      queue.offerRefreshedFiles(providerId, folderId, newFiles);
    };
    _queue = queue;
    await queue.restore();
    queue.onLoggedInProviders(engine.loggedInDriveIds().toSet());
    // 退避到点的任务靠定时器催泵（30 秒一档，队列空转无开销）。
    // 掉队／撞顶的活没轮可续时同档起新轮自愈，不用等用户回页。
    _tickTimer ??= Timer.periodic(
      const Duration(seconds: 30),
      (_) {
        queue.pumpNow();
        queue.resumeUnfinished();
      },
    );
    return queue;
  }

  /// 设置变更后重建队列服务（与多媒体页换服务同口径：缓存
  /// 实例不变、限速账随服务重建——页面服务本来也这样）。
  static Future<void> reloadSettings(PanScrapeSettings settings) async {
    final queue = _queue;
    if (queue == null) return;
    queue.setOrganizeEnabled(settings.autoOrganize);
    queue.reloadSettings(
      await _buildService(
        settings,
        PanScrapeAutoQueue.sharedCacheFor(settings),
      ),
    );
    // 开关重开后立刻续跑（待刮的泵起来、掉队的起新轮），
    // 不用等 30 秒定时器或回页；关着时两调用都是空操作。
    queue.pumpNow();
    queue.resumeUnfinished();
  }

  static Future<PanScrapeService> _buildService(
    PanScrapeSettings settings,
    PanScrapeCache cache,
  ) async {
    var tmdbConfig = const TmdbConfig();
    try {
      tmdbConfig = await TmdbConfig.load();
    } catch (_) {}
    final deps = PanScrapeDeps(tmdbConfig: tmdbConfig);
    final gfriends = PanGfriendsAvatarSource();
    return PanScrapeService(
      settings: settings,
      deps: deps,
      cache: cache,
      avatarFiller: (name) => gfriends.avatarFor(name, deps),
    );
  }
}
