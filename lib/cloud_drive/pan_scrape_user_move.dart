/// 刮削条目手动移动（2026-12-11 用户问「刮到的文件有没
/// 有移动文件的功能」补入口批）：
///
/// 核实结论：移动能力一直在引擎层、没有用户入口——
/// 各家 provider 的 moveFile（115/夸克/阿里/百度/移动/
/// 光鸭）＋引擎的 moveDriveFileToFolderById（广告处置回
/// 退用）／archiveMoveToCategoryFolder（刮后归档用）／
/// organizeMoveToFolderPath（自动整理用）都在，只被后台
/// 自动链路调；海报墙与文件夹视图的长按原来都只做强制
/// 重刮，用户从任何界面都点不到移动。
///
/// 本文件只放「用户手动移动」的编排（可单测钉死），不另
/// 写移动接口：执行经调用方注入的 [PanUserMoveRunner]
/// （生产接引擎 moveDriveFileToFolderById → provider.
/// moveFile），成功后才把刮削记录的位置同步到新夹
/// （[PanScrapeCache.markLocation]，与自动整理同口径）；
/// 失败（接口回 false 或抛错）原记录一动不动、条目不丢。
///
/// 条目键说明：缓存 itemKey 是 `<网盘>|<文件id>`，文件
/// id 移动不变、键本身不用变；变的是记录里的 folderId/
/// folderPath（父目录）。markLocation 是原地改写，不产
/// 生新记录、不留旧位置残留；记录不存在时 markLocation
/// 本身不动（不凭空造记录）。
library;

import 'pan_scrape_cache.dart';

/// 用户移动一次的结果。
class PanUserMoveResult {
  const PanUserMoveResult({required this.moved, required this.reason});

  /// 是否真的移走了。
  final bool moved;

  /// 成功时为落点说明，失败时为原因（直接给用户看）。
  final String reason;
}

/// 手动移动的执行注入点：把 [fileId] 移进 [targetFolderId]
/// 夹（只移动、不改名、不建夹）。生产实现是引擎的
/// moveDriveFileToFolderById。
typedef PanUserMoveRunner =
    Future<({bool moved, String reason})> Function({
      required String providerId,
      required String fileId,
      required String targetFolderId,
    });

/// 用户手动移动编排器：同夹守卫 → 执行 → 成功才同步记
/// 录位置。失败不抛错、结果里带原因。
class PanScrapeUserMove {
  PanScrapeUserMove({required PanScrapeCache cache, required PanUserMoveRunner moveFile})
    : _cache = cache,
      _moveFile = moveFile;

  final PanScrapeCache _cache;
  final PanUserMoveRunner _moveFile;

  Future<PanUserMoveResult> move({
    required String providerId,
    required String itemKey,
    required String fileId,
    required String targetFolderId,
    required String targetFolderPath,
    String sourceFolderId = '',
  }) async {
    // 同夹守卫：已知在目标夹里就不调接口（source 为空＝
    // 位置未知，不拦、照常移，接口侧会如实回结果）。
    if (sourceFolderId.isNotEmpty && sourceFolderId == targetFolderId) {
      return const PanUserMoveResult(moved: false, reason: '已经在这个文件夹里了');
    }
    final result = await _guardedMove(
      providerId: providerId,
      fileId: fileId,
      targetFolderId: targetFolderId,
    );
    if (!result.moved) return result;
    // 成功才同步记录位置：失败时记录保持原位置，条目不
    // 丢、下次还能重试；itemKey 不变（文件 id 不变）。
    await _cache.markLocation(itemKey, targetFolderId, targetFolderPath);
    return result;
  }

  Future<PanUserMoveResult> _guardedMove({
    required String providerId,
    required String fileId,
    required String targetFolderId,
  }) async {
    try {
      final result = await _moveFile(
        providerId: providerId,
        fileId: fileId,
        targetFolderId: targetFolderId,
      );
      return PanUserMoveResult(moved: result.moved, reason: result.reason);
    } catch (e) {
      return PanUserMoveResult(moved: false, reason: '移动失败：$e');
    }
  }
}

/// 移动目标文件夹（选夹器一行）：id 是网盘侧文件夹 id
/// （根目录用引擎的 driveRootFolderId），path 是根下相
/// 对全路径（段以 / 连，根目录为空串，与刮削记录的
/// folderPath 同口径）。
class PanMoveTargetFolder {
  const PanMoveTargetFolder({
    required this.folderId,
    required this.folderPath,
    required this.name,
  });

  final String folderId;
  final String folderPath;
  final String name;
}
