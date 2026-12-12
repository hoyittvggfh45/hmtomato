/// 清理空文件夹（2026-12-12 用户令「刮削能不能删除空
/// 文件夹」＋判定补充「没有超过100m的mp4是广告空文件
/// 夹删除」）：手动触发、先清单后确认、绝不自动删。
///
/// 可删判定（递归看夹内全部文件）两类：
/// - 真空：夹内（递归）没有任何文件；
/// - 广告夹：夹内只有广告件——不超过 100MB 的 mp4、
///   txt/html/apk/url 等广告文件、图片——且没有任何
///   正片。只要有任一 mp4 超过 100MB，或有其他正片
///   视频/音频/字幕/压缩包等非广告文件，整夹不动。
/// 大小未知（0）的 mp4 证明不了不超过 100MB，按正片
/// 保守保留。列夹失败的文件夹判定为未知，祖先夹一律
/// 不动（证明不了空就不删）。
///
/// 删除走各网盘回收站/垃圾箱口径（115 rb/delete、
/// PikPak batchTrash），可恢复；不支持删除的网盘界面
/// 如实标注。删前逐夹复核一遍判定，复核不过跳过。
library;

import 'package:http/http.dart' as http;

import 'cloud_credential_store.dart';
import 'cloud_drive_types.dart';
import 'cloud_providers.dart';

/// 广告 mp4 大小上限：超过此值算正片（100MB）。
const int kAdMp4MaxBytes = 100 * 1024 * 1024;

/// 广告文件扩展名（小 mp4 与图片另按类型判）。
const Set<String> kAdFileExtensions = {'txt', 'html', 'htm', 'apk', 'url'};

enum FolderCleanVerdict {
  /// 真空，可删。
  empty,

  /// 只有广告件，可删（连夹带广告文件一起删）。
  adOnly,

  /// 有正片/非广告文件/未知，不动。
  keep,
}

extension FolderCleanVerdictLabel on FolderCleanVerdict {
  String get label => switch (this) {
        FolderCleanVerdict.empty => '空文件夹',
        FolderCleanVerdict.adOnly => '广告文件夹',
        FolderCleanVerdict.keep => '保留',
      };
  bool get deletable => this != FolderCleanVerdict.keep;
}

String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

/// 单个文件是否广告件：不超过 100MB 的 mp4、广告扩展名、
/// 图片。其余（正片视频/音频/字幕/压缩包/未知类型/大小
/// 未知的 mp4）一律不是广告件。
bool isAdCleanFile(CloudDriveFile file) {
  if (file.isFolder) return false;
  final ext = _extensionOf(file.name);
  if (ext == 'mp4') {
    return file.sizeBytes > 0 && file.sizeBytes <= kAdMp4MaxBytes;
  }
  if (kAdFileExtensions.contains(ext)) return true;
  if (file.kind == CloudFileKind.image) return true;
  return false;
}

/// 递归文件清单判定：无文件=真空；全广告件=广告夹；
/// 只要有一个非广告文件=保留。
FolderCleanVerdict classifyCleanFiles(List<CloudDriveFile> files) {
  if (files.isEmpty) return FolderCleanVerdict.empty;
  for (final file in files) {
    if (!isAdCleanFile(file)) return FolderCleanVerdict.keep;
  }
  return FolderCleanVerdict.adOnly;
}

/// 清单里的一夹（最顶层可删夹，嵌套的不重复列）。
class EmptyFolderCleanTarget {
  const EmptyFolderCleanTarget({
    required this.folder,
    required this.parentId,
    required this.path,
    required this.verdict,
    required this.fileCount,
    required this.totalBytes,
  });

  final CloudDriveFile folder;
  final String parentId;

  /// 从根到本夹的路径（展示用）。
  final String path;
  final FolderCleanVerdict verdict;

  /// 夹内递归文件数（真空为 0）。
  final int fileCount;
  final int totalBytes;
}

class EmptyFolderScanResult {
  const EmptyFolderScanResult({
    required this.targets,
    required this.scannedFolders,
    required this.errors,
    required this.truncated,
  });

  final List<EmptyFolderCleanTarget> targets;
  final int scannedFolders;

  /// 列夹失败记录（路径：原因），这些夹及其祖先未列入清单。
  final List<String> errors;

  /// 扫描夹数到上限截断（清单可能不全，如实标注）。
  final bool truncated;
}

class EmptyFolderDeleteOutcome {
  const EmptyFolderDeleteOutcome({
    required this.target,
    required this.deleted,
    required this.reason,
  });

  final EmptyFolderCleanTarget target;
  final bool deleted;

  /// 失败/跳过原因（成功为空串）。
  final String reason;
}

class _Node {
  _Node(this.folder, this.parentId, this.path);
  final CloudDriveFile folder;
  final String parentId;
  final String path;
  final List<CloudDriveFile> files = [];
  final List<_Node> children = [];
  bool listFailed = false;
}

/// 扫描＋删除执行器（provider/凭证由引擎注入，单测可
/// 用假 provider）。
class EmptyFolderCleaner {
  EmptyFolderCleaner({
    required this.provider,
    required this.httpClient,
    required this.credentials,
    this.maxFolders = 2000,
  });

  final CloudDriveProvider provider;
  final http.Client httpClient;
  final CloudCredentials credentials;

  /// 单次扫描文件夹上限（防大盘无限刷接口），到顶截断
  /// 并在结果里标注。
  final int maxFolders;

  Future<List<CloudDriveFile>> _listAll(String folderId) async {
    final all = <CloudDriveFile>[];
    var page = 1;
    while (true) {
      final result = await provider.listFolder(
        httpClient,
        credentials,
        folderId,
        page,
      );
      all.addAll(result.files);
      if (!result.hasMore) break;
      page++;
    }
    return all;
  }

  /// 从根递归扫描，返回最顶层可删夹清单。只读，不删。
  Future<EmptyFolderScanResult> scan({
    void Function(int scannedFolders)? onProgress,
  }) async {
    final errors = <String>[];
    var scanned = 0;
    var truncated = false;

    Future<_Node?> build(
      CloudDriveFile folder,
      String parentId,
      String path,
    ) async {
      if (scanned >= maxFolders) {
        truncated = true;
        return null;
      }
      scanned++;
      onProgress?.call(scanned);
      final node = _Node(folder, parentId, path);
      List<CloudDriveFile> entries;
      try {
        entries = await _listAll(folder.id);
      } catch (e) {
        node.listFailed = true;
        errors.add('$path：$e');
        return node;
      }
      for (final entry in entries) {
        if (entry.isFolder) {
          final child = await build(
            entry,
            folder.id,
            path.isEmpty ? entry.name : '$path/${entry.name}',
          );
          if (child == null) {
            // 截断：子夹没扫完，本夹证明不了可删。
            node.listFailed = true;
          } else {
            node.children.add(child);
          }
        } else {
          node.files.add(entry);
        }
      }
      return node;
    }

    final root = CloudDriveFile(
      id: provider.rootFolderId,
      name: '',
      isFolder: true,
      kind: CloudFileKind.folder,
    );
    final rootNode = await build(root, '', '');
    final targets = <EmptyFolderCleanTarget>[];
    if (rootNode != null) {
      // 根夹本身永不删，只看它的子夹。
      for (final child in rootNode.children) {
        _collect(child, targets);
      }
    }
    targets.sort((a, b) => a.path.compareTo(b.path));
    return EmptyFolderScanResult(
      targets: targets,
      scannedFolders: scanned,
      errors: errors,
      truncated: truncated,
    );
  }

  /// 节点递归判定；listFailed（自己或后代列夹失败/截断）
  /// 一律保留。
  FolderCleanVerdict _verdictOf(_Node node) {
    if (_hasKeepFile(node)) return FolderCleanVerdict.keep;
    return classifyCleanFiles(_allFiles(node));
  }

  bool _hasKeepFile(_Node node) {
    if (node.listFailed) return true;
    if (node.files.any((f) => !isAdCleanFile(f))) return true;
    return node.children.any(_hasKeepFile);
  }

  List<CloudDriveFile> _allFiles(_Node node) => [
        ...node.files,
        for (final child in node.children) ..._allFiles(child),
      ];

  void _collect(_Node node, List<EmptyFolderCleanTarget> out) {
    final verdict = _verdictOf(node);
    if (verdict.deletable) {
      final files = _allFiles(node);
      out.add(
        EmptyFolderCleanTarget(
          folder: node.folder,
          parentId: node.parentId,
          path: node.path,
          verdict: verdict,
          fileCount: files.length,
          totalBytes: files.fold(0, (sum, f) => sum + f.sizeBytes),
        ),
      );
      return;
    }
    for (final child in node.children) {
      _collect(child, out);
    }
  }

  /// 删前复核单个夹：重新递归列一遍，判定仍可删才删。
  Future<FolderCleanVerdict> _recheck(EmptyFolderCleanTarget target) async {
    var scanned = 0;
    Future<_Node> build(CloudDriveFile folder, String parentId) async {
      scanned++;
      final node = _Node(folder, parentId, folder.name);
      if (scanned > maxFolders) {
        node.listFailed = true;
        return node;
      }
      List<CloudDriveFile> entries;
      try {
        entries = await _listAll(folder.id);
      } catch (_) {
        node.listFailed = true;
        return node;
      }
      for (final entry in entries) {
        if (entry.isFolder) {
          node.children.add(await build(entry, folder.id));
        } else {
          node.files.add(entry);
        }
      }
      return node;
    }

    final node = await build(target.folder, target.parentId);
    return _verdictOf(node);
  }

  /// 删除已确认清单：逐夹复核后删，失败/跳过如实列出。
  Future<List<EmptyFolderDeleteOutcome>> deleteTargets(
    List<EmptyFolderCleanTarget> targets, {
    void Function(int done, int total)? onProgress,
  }) async {
    final outcomes = <EmptyFolderDeleteOutcome>[];
    for (var i = 0; i < targets.length; i++) {
      final target = targets[i];
      try {
        final verdict = await _recheck(target);
        if (!verdict.deletable) {
          outcomes.add(
            EmptyFolderDeleteOutcome(
              target: target,
              deleted: false,
              reason: '复核发现夹内已有正片或列夹失败，已跳过未删',
            ),
          );
        } else {
          await provider.deleteFolder(
            httpClient,
            credentials,
            target.folder,
            parentId: target.parentId,
          );
          outcomes.add(
            EmptyFolderDeleteOutcome(target: target, deleted: true, reason: ''),
          );
        }
      } catch (e) {
        outcomes.add(
          EmptyFolderDeleteOutcome(
            target: target,
            deleted: false,
            reason: '$e',
          ),
        );
      }
      onProgress?.call(i + 1, targets.length);
    }
    return outcomes;
  }
}
