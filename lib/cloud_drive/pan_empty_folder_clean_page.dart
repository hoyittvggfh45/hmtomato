/// 清理空文件夹页（2026-12-12 用户令）：手动扫描已登录
/// 网盘，列出真空文件夹与广告文件夹（递归无超过 100MB
/// 的 mp4、无正片）清单，标明类型与夹内文件数，用户
/// 确认后才删，删完报结果。绝不自动删。不支持删除的
/// 网盘如实标注。
library;

import 'package:flutter/material.dart';

import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_providers.dart';
import 'pan_empty_folder_clean.dart';

class PanEmptyFolderCleanPage extends StatefulWidget {
  const PanEmptyFolderCleanPage({super.key, this.engineOverride});

  /// 测试注入假引擎；缺省走单例。
  final Future<CloudDriveEngine> Function()? engineOverride;

  @override
  State<PanEmptyFolderCleanPage> createState() =>
      _PanEmptyFolderCleanPageState();
}

class _PanEmptyFolderCleanPageState extends State<PanEmptyFolderCleanPage> {
  CloudDriveEngine? _engine;
  List<String> _loggedIn = const [];
  String? _selected;
  var _scanning = false;
  var _scanned = 0;
  EmptyFolderScanResult? _result;
  String _error = '';
  var _deleting = false;
  List<EmptyFolderDeleteOutcome>? _outcomes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final engine = await (widget.engineOverride ?? CloudDriveFactory.engine)();
    if (!mounted) return;
    final loggedIn = engine.loggedInDriveIds();
    setState(() {
      _engine = engine;
      _loggedIn = loggedIn;
      _selected = loggedIn
          .where(engine.driveSupportsEmptyFolderClean)
          .firstOrNull;
    });
  }

  String _nameOf(String providerId) =>
      cloudDriveDisplayNames[providerId] ?? providerId;

  Future<void> _scan() async {
    final engine = _engine;
    final providerId = _selected;
    if (engine == null || providerId == null || _scanning) return;
    setState(() {
      _scanning = true;
      _scanned = 0;
      _result = null;
      _outcomes = null;
      _error = '';
    });
    try {
      final result = await engine.scanEmptyFolders(
        providerId,
        onProgress: (n) {
          if (mounted) setState(() => _scanned = n);
        },
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _scanning = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '扫描失败：$e';
        _scanning = false;
      });
    }
  }

  Future<void> _confirmAndDelete() async {
    final engine = _engine;
    final providerId = _selected;
    final result = _result;
    if (engine == null || providerId == null || result == null) return;
    final emptyCount = result.targets
        .where((t) => t.verdict == FolderCleanVerdict.empty)
        .length;
    final adCount = result.targets.length - emptyCount;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认删除'),
        content: Text(
          '将删除 ${_nameOf(providerId)} 的 ${result.targets.length} 个文件夹'
          '（空文件夹 $emptyCount 个、广告文件夹 $adCount 个，'
          '广告夹连夹内广告文件一起删），进入网盘回收站/垃圾箱，'
          '可在网盘里恢复。确定删除？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('pan-clean-confirm-delete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _outcomes = null;
    });
    try {
      final outcomes = await engine.deleteEmptyFolders(
        providerId,
        result.targets,
      );
      if (!mounted) return;
      setState(() {
        _outcomes = outcomes;
        _deleting = false;
        _result = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '删除失败：$e';
        _deleting = false;
      });
    }
  }

  String _sizeLabel(int bytes) {
    if (bytes <= 0) return '';
    final mb = bytes / (1024 * 1024);
    return mb >= 1
        ? ' · ${mb.toStringAsFixed(1)}MB'
        : ' · ${(bytes / 1024).toStringAsFixed(0)}KB';
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    return Scaffold(
      appBar: AppBar(title: const Text('清理空文件夹')),
      body: ListView(
        key: const ValueKey('pan-empty-folder-clean'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              '扫描已登录网盘，找出真空文件夹和广告文件夹'
              '（夹内递归没有超过 100MB 的 mp4、没有正片，'
              '只有小 mp4/广告文件/图片）。先出清单，确认后'
              '才删，进回收站可恢复；有正片的文件夹不动。',
            ),
          ),
          if (engine == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_loggedIn.isEmpty)
            const ListTile(
              title: Text('没有已登录的网盘'),
              subtitle: Text('先在设置 → 网盘登录里登录 115 或 PikPak'),
            )
          else ...[
            RadioGroup<String>(
              groupValue: _selected,
              onChanged: (v) => setState(() {
                _selected = v;
                _result = null;
                _outcomes = null;
              }),
              child: Column(
                children: [
                  for (final providerId in _loggedIn)
                    RadioListTile<String>(
                      key: ValueKey('pan-clean-drive-$providerId'),
                      title: Text(_nameOf(providerId)),
                      subtitle:
                          engine.driveSupportsEmptyFolderClean(providerId)
                          ? null
                          : const Text('不支持删除文件夹'),
                      value: providerId,
                      enabled:
                          engine.driveSupportsEmptyFolderClean(providerId),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                key: const ValueKey('pan-clean-scan'),
                onPressed: _selected == null || _scanning || _deleting
                    ? null
                    : _scan,
                child: Text(_scanning ? '扫描中（已扫 $_scanned 个文件夹）…' : '开始扫描'),
              ),
            ),
          ],
          if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                _error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_result != null) ..._resultSection(_result!),
          if (_deleting)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_outcomes != null) ..._outcomeSection(_outcomes!),
        ],
      ),
    );
  }

  List<Widget> _resultSection(EmptyFolderScanResult result) {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(
          result.targets.isEmpty
              ? '扫描了 ${result.scannedFolders} 个文件夹，没有可清理的空/广告文件夹'
              : '扫描了 ${result.scannedFolders} 个文件夹，可清理 ${result.targets.length} 个：',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      if (result.truncated)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text('文件夹太多，扫描到上限已截断，清单可能不全'),
        ),
      for (final target in result.targets)
        ListTile(
          dense: true,
          leading: Icon(
            target.verdict == FolderCleanVerdict.empty
                ? Icons.folder_outlined
                : Icons.campaign_outlined,
          ),
          title: Text(target.path),
          subtitle: Text(
            '${target.verdict.label} · 夹内 ${target.fileCount} 个文件'
            '${_sizeLabel(target.totalBytes)}',
          ),
        ),
      if (result.errors.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Text(
            '有 ${result.errors.length} 个文件夹列取失败，未列入清单（证明不了空就不删）',
          ),
        ),
      if (result.targets.isNotEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            key: const ValueKey('pan-clean-delete'),
            onPressed: _deleting ? null : _confirmAndDelete,
            child: Text('删除这 ${result.targets.length} 个文件夹'),
          ),
        ),
    ];
  }

  List<Widget> _outcomeSection(List<EmptyFolderDeleteOutcome> outcomes) {
    final deleted = outcomes.where((o) => o.deleted).length;
    final failed = outcomes.where((o) => !o.deleted).toList();
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(
          '删除完成：成功 $deleted 个，失败/跳过 ${failed.length} 个',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      for (final outcome in failed)
        ListTile(
          dense: true,
          leading: const Icon(Icons.error_outline),
          title: Text(outcome.target.path),
          subtitle: Text(outcome.reason),
        ),
    ];
  }
}
