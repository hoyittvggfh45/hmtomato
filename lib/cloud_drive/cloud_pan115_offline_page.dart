/// 115 离线任务页（网盘页 115 卡片的「离线任务」入口，仅登录后可用）。
///
/// 进页自动拉一次任务列表 + 配额，支持手动刷新（右上角按钮 +
/// 下拉刷新）。数据层三个函数（任务/配额/搜索）都可注入假件，
/// 生产缺省走引擎单例：任务与配额走引擎的 115 离线客户端，
/// 点已完成任务先按任务名搜文件、搜到就拼条目走现有的
/// openDramaSiteItem 浏览/播放链。
///
/// 状态推导只认 Pan115OfflineTask 的真实字段（done / percent）：
/// done →「已完成」；percent 在 (0,1) →「下载中 x%」；其余
/// （percent 为 0 且未完成）→「等待中」。接口没有失败态字段，
/// 这里不假造失败状态。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import 'clipboard_auto_offline.dart';
import 'cloud_115_offline.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'cloud_providers.dart';
import 'magnet_index.dart';
import 'magnet_index_page.dart';
import 'magnet_offline.dart';

typedef Pan115TasksLoader = Future<List<Pan115OfflineTask>> Function();
typedef Pan115QuotaLoader = Future<({int total, int used})?> Function();
typedef Pan115FileSearcher = Future<List<CloudDriveFile>> Function(
  String keyword,
);
typedef Pan115FileOpener = Future<void> Function(
  BuildContext context,
  CloudDriveFile file,
);
typedef Pan115MagnetSubmitter = Future<Pan115SubmitResult> Function(String url);
typedef Pan115ClipboardReader = Future<String?> Function();

/// 任务状态文案（只由 done/percent 推导，见文件头）。
String pan115OfflineTaskStatusLabel(Pan115OfflineTask task) {
  if (task.done) return '已完成';
  if (task.percent > 0) {
    final pct = (task.percent * 100).floor().clamp(0, 99);
    return '下载中 $pct%';
  }
  return '等待中';
}

class CloudPan115OfflinePage extends StatefulWidget {
  const CloudPan115OfflinePage({
    super.key,
    this.loadTasks,
    this.loadQuota,
    this.searchFiles,
    this.openFile,
    this.submitMagnet,
    this.readClipboard,
    this.clipboardAutoOffline,
  });

  /// 注入接缝（组件测试用）；为空走引擎单例的生产实现。
  final Pan115TasksLoader? loadTasks;
  final Pan115QuotaLoader? loadQuota;
  final Pan115FileSearcher? searchFiles;
  final Pan115FileOpener? openFile;
  final Pan115MagnetSubmitter? submitMagnet;
  final Pan115ClipboardReader? readClipboard;

  /// 剪贴板自动离线编排器（组件测试用）；为空时按生产接线
  /// 现建（读剪贴板/提交走本页的接缝，开关走
  /// CloudDriveSettings）。
  final ClipboardAutoOffline? clipboardAutoOffline;
  static Future<List<Pan115OfflineTask>> _defaultLoadTasks() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115OfflineClient()?.listTasks() ?? const [];
  }

  static Future<({int total, int used})?> _defaultLoadQuota() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115OfflineClient()?.quota();
  }

  static Future<List<CloudDriveFile>> _defaultSearch(String keyword) async {
    final engine = await CloudDriveFactory.engine();
    return engine.searchPan115Files(keyword);
  }

  static Future<Pan115SubmitResult> _defaultSubmit(String url) async {
    final engine = await CloudDriveFactory.engine();
    final client = engine.pan115OfflineClient();
    if (client == null) {
      throw CloudDriveException('未登录 115 网盘');
    }
    return client.submitOffline(url);
  }

  static Future<String?> _defaultClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  static Future<void> _defaultOpen(BuildContext context, CloudDriveFile file) {
    return openDramaSiteItem(
      context,
      'cloud:pan115',
      DramaSiteItem(
        id: CloudDriveEngine.dramaId('pan115', file.id),
        title: file.name,
        cover: file.thumbnailUrl,
      ),
    );
  }

  @override
  State<CloudPan115OfflinePage> createState() => _CloudPan115OfflinePageState();
}

class _CloudPan115OfflinePageState extends State<CloudPan115OfflinePage>
    with WidgetsBindingObserver {
  List<Pan115OfflineTask>? _tasks;
  ({int total, int used})? _quota;
  String? _error;
  bool _refreshing = false;
  bool _opening = false;
  final _magnetController = TextEditingController();
  bool _submittingBatch = false;
  List<MagnetBatchItemResult> _batchResults = const [];

  /// 剪贴板自动离线编排器（注入或生产现建；建不出来为 null，
  /// 只走老路自动填入，不挡页面）与开关现值（默认开）。
  ClipboardAutoOffline? _clipboardChecker;
  bool _clipboardEnabled = true;
  Pan115TasksLoader get _loadTasks =>
      widget.loadTasks ?? CloudPan115OfflinePage._defaultLoadTasks;
  Pan115QuotaLoader get _loadQuota =>
      widget.loadQuota ?? CloudPan115OfflinePage._defaultLoadQuota;
  Pan115FileSearcher get _search =>
      widget.searchFiles ?? CloudPan115OfflinePage._defaultSearch;
  Pan115FileOpener get _open =>
      widget.openFile ?? CloudPan115OfflinePage._defaultOpen;
  Pan115MagnetSubmitter get _submit =>
      widget.submitMagnet ?? CloudPan115OfflinePage._defaultSubmit;
  Pan115ClipboardReader get _clipboard =>
      widget.readClipboard ?? CloudPan115OfflinePage._defaultClipboard;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    unawaited(_fillFromClipboard());
    unawaited(_initClipboardAutoOffline());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _magnetController.dispose();
    super.dispose();
  }

  /// 回到前台再查一次剪贴板（在飞/2 秒内查过由编排器静默拦下，
  /// 不叠弹、不重交）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_runClipboardCheck());
    }
  }

  /// 进页：先跑剪贴板自动离线（有磁力就自动提交并弹提示），
  /// 没触发（开关关/无磁力/重复内容）时走老路：剪贴板有磁力
  /// 且输入框为空则自动填入，供手动点「一键全部离线」。
  Future<void> _initClipboardAutoOffline() async {
    try {
      _clipboardChecker =
          widget.clipboardAutoOffline ??
          await ClipboardAutoOffline.production(
            readClipboard: _clipboard,
            submit: _submit,
          );
    } catch (_) {
      _clipboardChecker = null;
    }
    final checker = _clipboardChecker;
    if (checker != null) {
      try {
        _clipboardEnabled = await checker.isEnabled();
      } catch (_) {
        _clipboardEnabled = true;
      }
      if (mounted) setState(() {});
    }
    final handled = await _runClipboardCheck();
    if (!handled) await _fillFromClipboard();
  }

  /// 跑一轮剪贴板自动离线；有提示文案就弹，失败/未登录时把
  /// 磁力填回输入框供手动重试。返回 true 表示本轮已处理
  /// （弹过提示或提交过），false 表示没触发、走老路填入。
  Future<bool> _runClipboardCheck() async {
    final checker = _clipboardChecker;
    if (checker == null || !mounted) return false;
    ClipboardAutoOfflineResult result;
    try {
      result = await checker.check();
    } catch (_) {
      return false;
    }
    final message = result.message;
    if (message == null) return false;
    if (!mounted) return true;
    if ((result.outcome == ClipboardAutoOfflineOutcome.failed ||
            result.outcome == ClipboardAutoOfflineOutcome.notLoggedIn) &&
        _magnetController.text.isEmpty &&
        result.links.isNotEmpty) {
      _magnetController.text = result.links.join('\n');
      setState(() {});
    }
    _snack(message);
    if (result.submittedCount > 0) unawaited(_refresh());
    return true;
  }
  /// 剪贴板有磁力且输入框为空：自动填入（不覆盖手输内容）。
  Future<void> _fillFromClipboard() async {
    try {
      final text = await _clipboard();
      if (!mounted || text == null || _magnetController.text.isNotEmpty) {
        return;
      }
      final links = extractMagnetLinks(text);
      if (links.isNotEmpty) {
        _magnetController.text = links.join('\n');
        setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _submitBatch() async {
    if (_submittingBatch) return;
    final links = extractMagnetLinks(_magnetController.text);
    if (links.isEmpty) {
      _snack('没识别到磁力链接，粘贴磁力后重试');
      return;
    }
    setState(() {
      _submittingBatch = true;
      _batchResults = const [];
    });
    final results = await submitMagnetBatch(
      links,
      submit: _submit,
      onProgress: (done, total, item) {
        if (mounted) {
          setState(() => _batchResults = [..._batchResults, item]);
        }
      },
    );
    // 批量粘贴的磁力顺手进磁力索引（番号/infohash 去重，与
    // 剪贴板/TG 同一张指纹表；失败不挡提示与刷新）。
    unawaited(
      MagnetIndexStore.shared.addFromText(
        _magnetController.text,
        source: '离线页批量粘贴',
      ),
    );
    if (!mounted) return;
    final ok = results.where((r) => r.ok).length;
    setState(() => _submittingBatch = false);
    _snack('批量离线完成：成功 $ok / 共 ${results.length}');
    if (ok > 0) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    if (mounted && _tasks == null) setState(() {});
    List<Pan115OfflineTask>? tasks;
    String? error;
    try {
      tasks = await _loadTasks();
    } catch (e) {
      error = e is CloudDriveException ? e.message : '离线任务加载失败，请检查网络后重试';
    }
    // 配额拉不到不挡任务列表：回 null 整行不显（页面口径）。
    ({int total, int used})? quota;
    try {
      quota = await _loadQuota();
    } catch (_) {
      quota = null;
    }
    _refreshing = false;
    if (!mounted) return;
    setState(() {
      if (tasks != null) _tasks = tasks;
      _error = error;
      _quota = quota;
    });
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// 点任务：未完成只提示当前状态、不做别的；已完成先按任务
  /// 名搜文件，搜到（第一个非文件夹结果）走现有浏览/播放链，
  /// 搜不到提示去网盘目录的离线下载文件夹里找。
  Future<void> _onTaskTap(Pan115OfflineTask task) async {
    if (!task.done) {
      _snack('这个任务还没下载完（${pan115OfflineTaskStatusLabel(task)}）');
      return;
    }
    if (_opening) return;
    _opening = true;
    try {
      final files = await _search(task.name);
      if (!mounted) return;
      CloudDriveFile? target;
      for (final file in files) {
        if (!file.isFolder) {
          target = file;
          break;
        }
      }
      if (target == null) {
        _snack('没在网盘里搜到这个文件，去网盘目录的离线下载文件夹里找找');
        return;
      }
      await _open(context, target);
    } catch (e) {
      _snack(e is CloudDriveException ? e.message : '搜索网盘文件失败，请稍后重试');
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('115 离线任务'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () => unawaited(_refresh()),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final tasks = _tasks;
    if (tasks == null && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (tasks == null && _error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('离线任务加载失败：$_error'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => unawaited(_refresh()),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final rows = tasks ?? const <Pan115OfflineTask>[];
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            key: const ValueKey('pan115-clipboard-auto-offline'),
            margin: const EdgeInsets.only(bottom: 12),
            child: SwitchListTile(
              key: const ValueKey('pan115-clipboard-auto-offline-switch'),
              title: const Text('剪贴板自动离线'),
              subtitle: const Text(
                '打开本页或回到前台时，剪贴板里的磁力链接自动提交到 115 离线下载（已提交过的不重复提交）；关掉后只自动填入输入框，不自动提交。',
              ),
              value: _clipboardEnabled,
              onChanged: (value) async {
                final checker = _clipboardChecker;
                if (checker?.setEnabled != null) {
                  await checker!.setEnabled!(value);
                }
                if (mounted) setState(() => _clipboardEnabled = value);
              },
            ),
          ),
          Card(
            key: const ValueKey('pan115-magnet-batch'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('pan115-magnet-input'),
                    controller: _magnetController,
                    minLines: 2,
                    maxLines: 5,
                    decoration: const InputDecoration(
                      labelText: '磁力链接（可批量粘贴多条）',
                      hintText: 'magnet:?xt=urn:btih:...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    key: const ValueKey('pan115-magnet-submit'),
                    onPressed: _submittingBatch
                        ? null
                        : () => unawaited(_submitBatch()),
                    child: Text(
                      _submittingBatch
                          ? '提交中 ${_batchResults.length} 条…'
                          : '一键全部离线',
                    ),
                  ),
                  for (var i = 0; i < _batchResults.length; i++)
                    Padding(
                      key: ValueKey('pan115-magnet-result-$i'),
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '${_batchResults[i].ok ? '✓' : '✗'} '
                        '${_batchResults[i].message}：'
                        '${_batchResults[i].url}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _batchResults[i].ok
                              ? null
                              : Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_error != null) ...[
            Text(
              '刷新失败：$_error（下面是上次拉到的列表）',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 8),
          ],
          Card(
            key: const ValueKey('pan115-magnet-index'),
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              title: const Text('磁力索引'),
              subtitle: const Text('自动识别的磁力统一在这里，一键离线（上限 1500 条）'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const MagnetIndexPage()),
                );
              },
            ),
          ),
          if (_quota != null)
            Padding(
              key: const ValueKey('pan115-offline-quota'),
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                '离线配额：已用 ${_quota!.used} / 共 ${_quota!.total}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32),
              child: Center(child: Text('暂无离线任务')),
            ),
          for (var i = 0; i < rows.length; i++)
            Card(
              key: ValueKey('pan115-offline-task-$i'),
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(
                  rows[i].name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(pan115OfflineTaskStatusLabel(rows[i])),
                trailing: rows[i].done
                    ? const Icon(Icons.play_circle_outline)
                    : null,
                onTap: () => unawaited(_onTaskTap(rows[i])),
              ),
            ),
        ],
      ),
    );
  }
}
