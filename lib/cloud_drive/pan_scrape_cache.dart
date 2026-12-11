/// 网盘刮削持久缓存（调查 §4.6：结果落库缓存、增量刮、
/// 失败负缓存）：SharedPreferences 单键 JSON，按「网盘条
/// 目 ID」存一份、按「刮后番号/TMDB 标识」再索引一份——
/// 同一番号换个文件夹出现直接命中，不重复打站点。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pan_scrape_models.dart';

/// 一条缓存记录：meta 为 null 表示负缓存（刮过但没刮到）。
class PanScrapeCacheRecord {
  const PanScrapeCacheRecord({
    required this.atMs,
    required this.identityKey,
    this.meta,
    this.archivedCategory = '',
    this.fileName = '',
    this.folderId = '',
    this.folderPath = '',
    this.reason = '',
    // 原始文件大小（字节；0 = 未知——老记录与没带大小的新记录
    // 都读 0，墙上大小口径只看 >0 的值，未知不拦）。
    this.sizeBytes = 0,
    // 原始文件时长（秒；null = 未知——老记录与没带时长的新记录
    // 都读 null，墙上时长口径只看非 null 的值，未知不拦）。
    this.durationSeconds,
  });

  final int atMs;
  final String identityKey;
  final PanScrapedMeta? meta;

  /// 原始文件大小（字节），0 表示未知。
  final int sizeBytes;

  /// 原始文件时长（秒），null 表示未知。
  final int? durationSeconds;

  /// 未刮到的原因（2026-12-10 女优名识别追加：认不出的
  /// 不再只丢进未识别——原因写进记录，墙上未识别卡面直
  /// 接给原因。正记录为空串；老记录没有这个字段、读回为空）。
  final String reason;

  /// 原始文件名（2026-11-30 镜像批件①）：海报墙点卡直达
  /// 靠它给引擎种条目（引擎详情/播放只认文件名重建的条
  /// 目）。老记录没有这个字段、读回为空串，点卡时如实提
  /// 示、进文件夹打开一次即由重刮补上。
  final String fileName;

  /// 归档标记（2026-11-28 补移动批）：本条目已被真实移动
  /// 归入的分类 id；空 = 未归档。归档幂等靠它：标记与目
  /// 标分类一致时重复执行直接跳过、不重复移。
  final String archivedCategory;

  /// 条目当前所在文件夹 id（2026-11-30 自动整理批）：刮
  /// 削发现时按发现位置写入、整理移动成功后按新位置改
  /// 写——「移动后同步更新刮削记录的位置」的落点。空 =
  /// 还没记过位置（老存档兼容）。播放/海报墙凭条目键取
  /// 数、不依赖本字段，位置只作记账与整理规划的依据。
  final String folderId;

  /// 条目当前所在文件夹全路径（根下相对、段以 / 连，根
  /// 目录为空串），与 [folderId] 同步维护。
  final String folderPath;

  bool get isNegative => meta == null;

  PanScrapeCacheRecord withArchivedCategory(String categoryId) =>
      PanScrapeCacheRecord(
        atMs: atMs,
        identityKey: identityKey,
        meta: meta,
        archivedCategory: categoryId,
        fileName: fileName,
        folderId: folderId,
        folderPath: folderPath,
        reason: reason,
        sizeBytes: sizeBytes,
        durationSeconds: durationSeconds,
      );

  PanScrapeCacheRecord withLocation(String folderId, String folderPath) =>
      PanScrapeCacheRecord(
        atMs: atMs,
        identityKey: identityKey,
        meta: meta,
        archivedCategory: archivedCategory,
        fileName: fileName,
        folderId: folderId,
        folderPath: folderPath,
        reason: reason,
        sizeBytes: sizeBytes,
        durationSeconds: durationSeconds,
      );

  Map<String, dynamic> toJson() => {
    'at': atMs,
    'idk': identityKey,
    'meta': meta?.toJson(),
    if (archivedCategory.isNotEmpty) 'arc': archivedCategory,
    if (fileName.isNotEmpty) 'fn': fileName,
    if (folderId.isNotEmpty) 'fid': folderId,
    if (folderPath.isNotEmpty) 'fpath': folderPath,
    if (reason.isNotEmpty) 'rsn': reason,
    if (sizeBytes > 0) 'sz': sizeBytes,
    if (durationSeconds != null) 'dur': durationSeconds,
  };

  factory PanScrapeCacheRecord.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['meta'];
    return PanScrapeCacheRecord(
      atMs: (json['at'] as num?)?.toInt() ?? 0,
      identityKey: json['idk']?.toString() ?? '',
      meta: rawMeta is Map<String, dynamic>
          ? PanScrapedMeta.fromJson(rawMeta)
          : null,
      archivedCategory: json['arc']?.toString() ?? '',
      fileName: json['fn']?.toString() ?? '',
      folderId: json['fid']?.toString() ?? '',
      folderPath: json['fpath']?.toString() ?? '',
      reason: json['rsn']?.toString() ?? '',
      sizeBytes: (json['sz'] as num?)?.toInt() ?? 0,
      durationSeconds: (json['dur'] as num?)?.toInt(),
    );
  }
}

/// 缓存存取（可整体注入内存实现供测试）。
abstract class PanScrapeCache {
  Future<PanScrapeCacheRecord?> byItem(String itemKey);
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey);

  /// 全部记录快照（条目键 → 记录），只读。媒体库海报墙
  /// 枚举刮削成果组墙用；不改任何既有读写语义。
  Future<Map<String, PanScrapeCacheRecord>> allRecords();

  /// 首载是否判定损坏（落盘 JSON 整串解析失败）：置位时内存
  /// 表为空但磁盘旧表还在，写盘必须先重读合并、绝不拿空表
  /// 覆盖（见 [PanScrapePrefsCache]）。内存实现永远 false。
  bool get loadFailed => false;

  /// 写一条记录。[fileName] 是原始文件名（海报墙直达种子
  /// 用）；为空时保留旧记录已有的文件名，不冲掉。[reason]
  /// 是没刮到的原因（只负记录有意义，正记录为空；重刮写
  /// 正记录时原因清掉、写负记录时按新原因覆盖）。[sizeBytes]
  /// / [durationSeconds] 是原始文件的大小/时长（墙上 mp4
  /// 大小/时长广告口径用）：没给时保留旧记录已有的值——
  /// 多媒体页手动重刮手里没有原始文件，不知道大小/时长，
  /// 不能把已记的值清掉。
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    String reason = '',
    int sizeBytes = 0,
    int? durationSeconds,
  });

  /// 给条目打归档标记（记录不存在时不动）。同一条目重复
  /// 刮削（put 覆盖）时，只要识别钥匙没变，标记保留——
  /// 幂等不因重刮失效；钥匙变了（改名/换内容）标记作废。
  Future<void> markArchived(String itemKey, String categoryId);

  /// 同步条目的当前位置（记录不存在时不动）：刮削发现
  /// 时按发现位置对齐、整理移动成功后按新位置改写。put
  /// 覆盖时与归档标记同口径——钥匙没变保留位置（位置的
  /// 权威更新走本方法，put 不猜位置）。
  Future<void> markLocation(String itemKey, String folderId, String folderPath);
  Future<void> remove(String itemKey);
}

/// SharedPreferences 实现：容量上限按最旧淘汰。
class PanScrapePrefsCache implements PanScrapeCache {
  PanScrapePrefsCache({
    Future<SharedPreferences> Function()? prefsProvider,
    this.maxEntries = 0,
    int Function()? nowMs,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const String storageKey = 'fanren_pan_scrape_cache_v1';

  final Future<SharedPreferences> Function() _prefsProvider;
  final int maxEntries;
  final int Function() _nowMs;

  Map<String, PanScrapeCacheRecord>? _items;
  Map<String, String>? _identityIndex;

  /// 首载解析失败标志（2026-12-11 重启丢失批）：落盘 JSON 整串
  /// 解析失败时置位——内存表为空，但磁盘旧表还在；置位期间
  /// [_persistNow] 写盘前先重读磁盘合并，绝不拿空表覆盖。
  /// 盘上无值可保或重读解析成功时清掉。
  bool _loadFailed = false;

  @override
  bool get loadFailed => _loadFailed;

  /// 写节流（2026-12-11 重启丢失批）：1 秒内多次 put 只落
  /// 最后一次。[_lastPersistAt] 是上次真实落盘时间；窗口内
  /// 的写请求只排一个 trailing 定时器，trailing 必落。
  DateTime? _lastPersistAt;
  Timer? _persistTimer;

  /// 首载单飞：并发的首批调用共用同一条加载，全部等载
  /// 完再读写（2026-12-04 修复）。旧实现先把 _items 置空
  /// 再异步读盘，窗口内的并发 byItem 会误判未刮、并发
  /// put 还会把半成品整表写回盘、冲掉存量记录——已刮记
  /// 录「没被认住」的一条暗路。
  Future<void>? _loading;

  Future<void> _ensureLoaded() {
    if (_items != null) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    var items = <String, PanScrapeCacheRecord>{};
    var identityIndex = <String, String>{};
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final parsed = _tryParseTable(raw);
        if (parsed == null) {
          // 整串解析失败（写盘中途被杀留下的截断 JSON）：记标志，
          // 内存表保持空但禁止拿空表覆盖磁盘（见 [_persistNow]）。
          _loadFailed = true;
        } else {
          items = parsed.items;
          identityIndex = parsed.identityIndex;
        }
      }
    } catch (_) {
      // 读盘失败按空缓存起（与旧口径一致，不挡刮削），但记标志
      // 防空表反向覆盖：读都读不到，写更不能拿空表冲盘。
      _loadFailed = true;
    }
    _items = items;
    _identityIndex = identityIndex;
  }

  /// 解析一串落盘 JSON：整串解析失败回 null；单条记录坏了
  /// 只跳过这一条，不毁整表（旧实现里一条坏记录会让整表读作
  /// 空，之后第一次 put 就把磁盘旧表彻底覆盖）。
  static ({Map<String, PanScrapeCacheRecord> items, Map<String, String> identityIndex})?
  _tryParseTable(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final items = <String, PanScrapeCacheRecord>{};
      final identityIndex = <String, String>{};
      final rawItems = decoded['items'];
      if (rawItems is Map) {
        for (final entry in rawItems.entries) {
          final value = entry.value;
          if (value is! Map<String, dynamic>) continue;
          try {
            final record = PanScrapeCacheRecord.fromJson(value);
            items[entry.key.toString()] = record;
            if (record.identityKey.isNotEmpty) {
              identityIndex[record.identityKey] = entry.key.toString();
            }
          } catch (_) {
            // 单条坏记录跳过，不毁整表。
          }
        }
      }
      return (items: items, identityIndex: identityIndex);
    } catch (_) {
      return null;
    }
  }

  /// 按当前内存表重建番号索引（磁盘合并后用：磁盘表补进来的
  /// 记录也要进索引，否则 byIdentity 查不到）。
  void _rebuildIdentityIndex() {
    final identityIndex = <String, String>{};
    for (final entry in _items!.entries) {
      if (entry.value.identityKey.isNotEmpty) {
        identityIndex[entry.value.identityKey] = entry.key;
      }
    }
    _identityIndex = identityIndex;
  }

  /// 退出前刷盘：取消待落的 trailing 写、立即落一次（trailing
  /// 必落）。由 FairMemoryService 的 KILL 回调／桌面退出路径
  /// 调（登记见 PanScrapeAutoQueue.sharedCacheFor）。
  Future<void> flush() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    await _persistNow();
  }

  /// 1 秒内多次 put 只落最后一次（trailing 必落）：窗口内
  /// 的写请求只排一个 trailing 定时器；窗口外的写立即落。
  /// 122 条一轮刮削原来是 122 次全表重写，现在压到几次。
  Future<void> _persist() async {
    final last = _lastPersistAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 1)) {
      _persistTimer ??= Timer(const Duration(seconds: 1), () {
        _persistTimer = null;
        unawaited(_persistNow());
      });
      return;
    }
    await _persistNow();
  }

  Future<void> _persistNow() async {
    _lastPersistAt = DateTime.now();
    final items = _items;
    if (items == null) return;
    try {
      final prefs = await _prefsProvider();
      if (_loadFailed) {
        // 首载解析失败：内存表是空的（或只有本进程新刮的），绝
        // 不直接拿它覆盖磁盘。先重读磁盘：能解析就以磁盘表为底
        // 合并写入；盘上无值可保时直接写内存表；仍解析失败则跳
        // 过本次落盘（记日志），磁盘旧值原样保留。
        final raw = prefs.getString(storageKey);
        if (raw == null || raw.isEmpty) {
          _loadFailed = false;
        } else {
          final parsed = _tryParseTable(raw);
          if (parsed != null) {
            for (final entry in parsed.items.entries) {
              _items!.putIfAbsent(entry.key, () => entry.value);
            }
            _rebuildIdentityIndex();
            _loadFailed = false;
          } else {
            debugPrint('[PanScrapePrefsCache] 落盘损坏，跳过本次写盘保旧表');
            return;
          }
        }
      }
      await prefs.setString(
        storageKey,
        jsonEncode({
          'items': {
            for (final entry in _items!.entries)
              entry.key: entry.value.toJson(),
          },
        }),
      );
    } catch (_) {
      // 缓存写失败不挡刮削主流程。
    }
  }

  @override
  Future<Map<String, PanScrapeCacheRecord>> allRecords() async {
    await _ensureLoaded();
    return Map.unmodifiable(_items!);
  }

  @override
  Future<PanScrapeCacheRecord?> byItem(String itemKey) async {
    await _ensureLoaded();
    return _items![itemKey];
  }

  @override
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey) async {
    await _ensureLoaded();
    final itemKey = _identityIndex![identityKey];
    if (itemKey == null) return null;
    return _items![itemKey];
  }

  @override
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    String reason = '',
    int sizeBytes = 0,
    int? durationSeconds,
  }) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    _items![itemKey] = PanScrapeCacheRecord(
      atMs: _nowMs(),
      identityKey: identityKey,
      meta: meta,
      // 归档标记保留：同一条目、同一识别钥匙的重刮不冲掉
      // 已归档标记（幂等）；钥匙变了标记自然作废。
      archivedCategory:
          previous != null && previous.identityKey == identityKey
          ? previous.archivedCategory
          : '',
      fileName: fileName.isNotEmpty ? fileName : (previous?.fileName ?? ''),
      // 位置同口径保留：put 不知道条目现在在哪，位置由
      // markLocation 按发现/移动事实维护。
      folderId: previous != null && previous.identityKey == identityKey
          ? previous.folderId
          : '',
      folderPath: previous != null && previous.identityKey == identityKey
          ? previous.folderPath
          : '',
      // 大小/时长同口径保留：没给新值且钥匙没变时保留旧值
      // （多媒体页手动重刮手里没有原始文件）；钥匙变了
      // （改名/换内容）旧值作废、按新值（未知即 0/null）。
      sizeBytes: sizeBytes > 0
          ? sizeBytes
          : (previous != null && previous.identityKey == identityKey
                ? previous.sizeBytes
                : 0),
      durationSeconds: durationSeconds ??
          (previous != null && previous.identityKey == identityKey
              ? previous.durationSeconds
              : null),
      // 原因同口径：正记录清掉；负记录用新原因，没给新原因
      // 且钥匙没变时保留旧原因（调用方没算原因不等于没原因）。
      reason: meta != null
          ? ''
          : (reason.isNotEmpty
                ? reason
                : (previous != null && previous.identityKey == identityKey
                      ? previous.reason
                      : '')),
    );
    if (identityKey.isNotEmpty) _identityIndex![identityKey] = itemKey;
    // maxEntries <= 0 means unlimited (user ruling 2026-12-04):
    // never evict; a positive value is only an anti-blowup valve.
    while (maxEntries > 0 && _items!.length > maxEntries) {
      final oldest = _items!.entries.reduce(
        (a, b) => a.value.atMs <= b.value.atMs ? a : b,
      );
      _items!.remove(oldest.key);
      if (oldest.value.identityKey.isNotEmpty) {
        _identityIndex!.remove(oldest.value.identityKey);
      }
    }
    await _persist();
  }

  @override
  Future<void> markArchived(String itemKey, String categoryId) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    if (previous == null) return;
    _items![itemKey] = previous.withArchivedCategory(categoryId);
    await _persist();
  }

  @override
  Future<void> markLocation(
    String itemKey,
    String folderId,
    String folderPath,
  ) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    if (previous == null) return;
    if (previous.folderId == folderId && previous.folderPath == folderPath) {
      return;
    }
    _items![itemKey] = previous.withLocation(folderId, folderPath);
    await _persist();
  }

  @override
  Future<void> remove(String itemKey) async {
    await _ensureLoaded();
    final removed = _items!.remove(itemKey);
    if (removed != null && removed.identityKey.isNotEmpty) {
      _identityIndex!.remove(removed.identityKey);
    }
    await _persist();
  }
}

/// 内存实现（测试用，语义与持久实现一致）。
class PanScrapeMemoryCache implements PanScrapeCache {
  PanScrapeMemoryCache({int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int Function() _nowMs;
  final _items = <String, PanScrapeCacheRecord>{};
  final _identityIndex = <String, String>{};

  /// 内存实现不落盘，永远不判损坏。
  @override
  bool get loadFailed => false;

  @override
  Future<Map<String, PanScrapeCacheRecord>> allRecords() async =>
      Map.unmodifiable(_items);

  @override
  Future<PanScrapeCacheRecord?> byItem(String itemKey) async => _items[itemKey];

  @override
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey) async {
    final itemKey = _identityIndex[identityKey];
    return itemKey == null ? null : _items[itemKey];
  }

  @override
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    String reason = '',
    int sizeBytes = 0,
    int? durationSeconds,
  }) async {
    final previous = _items[itemKey];
    _items[itemKey] = PanScrapeCacheRecord(
      atMs: _nowMs(),
      identityKey: identityKey,
      meta: meta,
      archivedCategory:
          previous != null && previous.identityKey == identityKey
          ? previous.archivedCategory
          : '',
      fileName: fileName.isNotEmpty ? fileName : (previous?.fileName ?? ''),
      folderId: previous != null && previous.identityKey == identityKey
          ? previous.folderId
          : '',
      folderPath: previous != null && previous.identityKey == identityKey
          ? previous.folderPath
          : '',
      sizeBytes: sizeBytes > 0
          ? sizeBytes
          : (previous != null && previous.identityKey == identityKey
                ? previous.sizeBytes
                : 0),
      durationSeconds: durationSeconds ??
          (previous != null && previous.identityKey == identityKey
              ? previous.durationSeconds
              : null),
      // 原因同口径：正记录清掉；负记录用新原因，没给新原因
      // 且钥匙没变时保留旧原因。
      reason: meta != null
          ? ''
          : (reason.isNotEmpty
                ? reason
                : (previous != null && previous.identityKey == identityKey
                      ? previous.reason
                      : '')),
    );
    if (identityKey.isNotEmpty) _identityIndex[identityKey] = itemKey;
  }

  @override
  Future<void> markArchived(String itemKey, String categoryId) async {
    final previous = _items[itemKey];
    if (previous == null) return;
    _items[itemKey] = previous.withArchivedCategory(categoryId);
  }

  @override
  Future<void> markLocation(
    String itemKey,
    String folderId,
    String folderPath,
  ) async {
    final previous = _items[itemKey];
    if (previous == null) return;
    _items[itemKey] = previous.withLocation(folderId, folderPath);
  }

  @override
  Future<void> remove(String itemKey) async {
    final removed = _items.remove(itemKey);
    if (removed != null) _identityIndex.remove(removed.identityKey);
  }
}
