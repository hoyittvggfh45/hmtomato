/// 磁力索引页（115 离线任务页「磁力索引」卡的入口）。
///
/// 列出自动索引识别到的磁力（番号/标题/来源/状态），一键把全部
/// 未离线磁力提交 115 离线下载，逐条报结果；额度上限 1500 条，
/// 到上限即停并明示。开关默认开、可关。
///
/// 数据层都可注入假件（组件测试用），为空走生产实现：索引库走
/// [MagnetIndexStore.shared]、开关走 [CloudDriveSettings]、登录/
/// 提交/任务走引擎的 115 离线客户端、额度走
/// [resolveMagnetIndexQuota]（115 任务总数优先，取不到走本地
/// 已提交指纹计数并明示口径）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'auto_offline.dart';
import 'cloud_115_offline.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_settings.dart';
import 'cloud_providers.dart';
import 'magnet_index.dart';

typedef MagnetIndexEntriesLoader = Future<List<MagnetIndexEntry>> Function();
typedef MagnetIndexTasksLoader = Future<List<Pan115OfflineTask>> Function();
typedef MagnetIndexTasksTotalLoader = Future<int?> Function();
typedef MagnetIndexLoggedInChecker = Future<bool> Function();
typedef MagnetIndexSubmitter = Future<Pan115SubmitResult> Function(String url);

/// 索引条目状态上屏文案。
String magnetIndexStatusLabel(MagnetIndexEntry entry) {
  return switch (entry.status) {
    MagnetIndexStatus.pending => '待离线',
    MagnetIndexStatus.submitted => '已提交',
    MagnetIndexStatus.alreadyOffline => '已在离线中/已离线过',
    MagnetIndexStatus.failed =>
      entry.failureMessage.isEmpty ? '提交失败' : '提交失败：${entry.failureMessage}',
  };
}

class MagnetIndexPage extends StatefulWidget {
  const MagnetIndexPage({
    super.key,
    this.store,
    this.loadTasks,
    this.loadTasksTotal,
    this.isLoggedIn,
    this.submitMagnet,
    this.settingsLoader,
  });

  /// 注入接缝（组件测试用）；为空走生产实现。
  final MagnetIndexStore? store;
  final MagnetIndexTasksLoader? loadTasks;
  final MagnetIndexTasksTotalLoader? loadTasksTotal;
  final MagnetIndexLoggedInChecker? isLoggedIn;
  final MagnetIndexSubmitter? submitMagnet;
  final Future<CloudDriveSettings> Function()? settingsLoader;

  static Future<List<Pan115OfflineTask>> _defaultLoadTasks() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115OfflineClient()?.listTasks() ?? const [];
  }

  static Future<int?> _defaultLoadTasksTotal() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115OfflineClient()?.listTasksTotal();
  }

  static Future<bool> _defaultLoggedIn() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115LoggedIn;
  }

  static Future<Pan115SubmitResult> _defaultSubmit(String url) async {
    final engine = await CloudDriveFactory.engine();
    final client = engine.pan115OfflineClient();
    if (client == null) {
      throw CloudDriveException('未登录 115 网盘');
    }
    return client.submitOffline(url);
  }

  @override
  State<MagnetIndexPage> createState() => _MagnetIndexPageState();
}

class _MagnetIndexPageState extends State<MagnetIndexPage> {
  List<MagnetIndexEntry>? _entries;
  MagnetIndexQuota? _quota;
  bool _running = false;
  String? _summary;
  bool _indexEnabled = true;
  CloudDriveSettings? _settings;
  final _textController = TextEditingController();
  bool _indexingText = false;
  List<Pan115OfflineTask>? _tasks;

  MagnetIndexStore get _store => widget.store ?? MagnetIndexStore.shared;
  MagnetIndexTasksLoader get _loadTasks =>
      widget.loadTasks ?? MagnetIndexPage._defaultLoadTasks;
  MagnetIndexTasksTotalLoader get _loadTasksTotal =>
      widget.loadTasksTotal ?? MagnetIndexPage._defaultLoadTasksTotal;
  MagnetIndexLoggedInChecker get _loggedIn =>
      widget.isLoggedIn ?? MagnetIndexPage._defaultLoggedIn;
  MagnetIndexSubmitter get _submit =>
      widget.submitMagnet ?? MagnetIndexPage._defaultSubmit;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    CloudDriveSettings? settings;
    try {
      settings = await (widget.settingsLoader ?? CloudDriveSettings.load)();
    } catch (_) {
      settings = null;
    }
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _indexEnabled = settings?.magnetIndexEnabled ?? true;
    });
    await _refresh();
  }

  Future<void> _refresh() async {
    List<MagnetIndexEntry> entries;
    MagnetIndexQuota quota;
    List<Pan115OfflineTask>? tasks;
    try {
      entries = await _store.load();
    } catch (_) {
      entries = const [];
    }
    try {
      tasks = await _loadTasks();
    } catch (_) {
      tasks = null;
    }
    try {
      quota = await resolveMagnetIndexQuota(
        tasksTotal: _loadTasksTotal,
        localSubmittedCount: SubmittedOfflineLinks.count,
      );
    } catch (_) {
      quota = const MagnetIndexQuota(
        used: 0,
        source: MagnetIndexQuotaSource.localFingerprints,
      );
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _quota = quota;
      _tasks = tasks;
    });
  }

  Future<void> _setEnabled(bool value) async {
    setState(() => _indexEnabled = value);
    try {
      await _settings?.setMagnetIndexEnabled(value);
    } catch (_) {
      // 开关落不下只影响下次进页，不挡当前页。
    }
  }

  /// 从粘贴文本建索引：识别到的磁力进库（番号/infohash 去重），
  /// 识别不到提示一句。
  Future<void> _indexFromText() async {
    if (_indexingText) return;
    final text = _textController.text;
    if (text.trim().isEmpty) {
      _snack('先粘贴含磁力链接的文本');
      return;
    }
    setState(() => _indexingText = true);
    final added = await _store.addFromText(text, source: '索引页粘贴文本');
    if (!mounted) return;
    setState(() => _indexingText = false);
    _textController.clear();
    if (added == 0) {
      _snack('没识别到新磁力（文本里没有磁力链接，或已在索引里）');
    } else {
      _snack('已建索引 $added 条');
      await _refresh();
    }
  }

  Future<void> _runOneClick() async {
    if (_running) return;
    final entries = _entries ?? const [];
    if (entries.isEmpty) {
      _snack('索引是空的，先从搜索结果或粘贴文本建索引');
      return;
    }
    setState(() {
      _running = true;
      _summary = null;
    });
    // 115 离线任务快照（本轮查重用；拉不到当没有，提交前还有
    // 指纹表那道闸，115 侧本身也会拦重复任务）。
    final taskHashes = <String>{
      for (final task in _tasks ?? const <Pan115OfflineTask>[])
        if (task.infoHash.isNotEmpty) task.infoHash,
    };
    final runner = MagnetIndexOneClick(
      isEnabled: () async => _indexEnabled,
      isLoggedIn: _loggedIn,
      wasSubmitted: SubmittedOfflineLinks.contains,
      markSubmitted: SubmittedOfflineLinks.add,
      taskHasInfoHash: (hash) async => taskHashes.contains(hash),
      submit: _submit,
      resolveQuota: () async =>
          _quota ??
          const MagnetIndexQuota(
            used: 0,
            source: MagnetIndexQuotaSource.localFingerprints,
          ),
    );
    final result = await runner.run(entries);
    // 回写条目状态（已提交/已离线/失败都记进索引库）。
    await _store.updateStatuses(result.entries);
    if (!mounted) return;
    setState(() {
      _running = false;
      _summary = result.message;
      _entries = result.entries;
    });
    _snack(result.message);
    // 额度与任务快照可能变了，刷新一次。
    await _refresh();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return Scaffold(
      appBar: AppBar(title: const Text('磁力索引')),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    key: const ValueKey('magnet-index-quota'),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SwitchListTile(
                            key: const ValueKey('magnet-index-enabled-switch'),
                            contentPadding: EdgeInsets.zero,
                            title: const Text('自动索引识别磁力'),
                            subtitle: const Text('开着时全局搜索结果里的磁力会在后台进索引'),
                            value: _indexEnabled,
                            onChanged: (v) => unawaited(_setEnabled(v)),
                          ),
                          if (_quota != null)
                            Text(
                              _quota!.label,
                              key: const ValueKey('magnet-index-quota-label'),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          const SizedBox(height: 8),
                          FilledButton(
                            key: const ValueKey('magnet-index-oneclick'),
                            onPressed: _running
                                ? null
                                : () => unawaited(_runOneClick()),
                            child: Text(
                              _running
                                  ? '提交中…'
                                  : '一键离线（未离线 ${entries.where((e) => e.status == MagnetIndexStatus.pending).length} 条）',
                            ),
                          ),
                          if (_summary != null)
                            Padding(
                              key: const ValueKey('magnet-index-summary'),
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(_summary!),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Card(
                    key: const ValueKey('magnet-index-add-text'),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('magnet-index-text-input'),
                            controller: _textController,
                            minLines: 2,
                            maxLines: 5,
                            decoration: const InputDecoration(
                              labelText: '粘贴含磁力链接的文本建索引',
                              hintText: 'magnet:?xt=urn:btih:...',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton(
                            key: const ValueKey('magnet-index-add-button'),
                            onPressed: _indexingText
                                ? null
                                : () => unawaited(_indexFromText()),
                            child: Text(_indexingText ? '识别中…' : '从文本建索引'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (entries.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 32),
                      child: Center(child: Text('索引是空的')),
                    ),
                  for (var i = 0; i < entries.length; i++)
                    Card(
                      key: ValueKey('magnet-index-entry-$i'),
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Text(
                          entries[i].code.isNotEmpty
                              ? '${entries[i].code}　${entries[i].title}'
                              : entries[i].title.isNotEmpty
                              ? entries[i].title
                              : entries[i].url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '来源：${entries[i].source}　'
                          '${magnetIndexStatusLabel(entries[i])}',
                        ),
                        trailing: entries[i].status == MagnetIndexStatus.pending
                            ? const Icon(Icons.cloud_upload_outlined)
                            : entries[i].status ==
                                  MagnetIndexStatus.alreadyOffline
                            ? const Icon(Icons.check_circle_outline)
                            : entries[i].status == MagnetIndexStatus.submitted
                            ? const Icon(Icons.check)
                            : const Icon(Icons.error_outline),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
