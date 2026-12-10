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
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import '../hiker/hiker_sites.dart';
import 'auto_offline.dart';
import 'clipboard_auto_offline.dart';
import 'cloud_115_offline.dart';
import 'cloud_credential_store.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'cloud_providers.dart';
import 'magnet_index.dart';
import 'magnet_index_page.dart';
import 'magnet_offline.dart';
import 'tg_bot_magnet.dart';
import 'tg_bot_router.dart';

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

/// TG 机器人轮询器构造器（组件测试注入假件；为空走生产实现：
/// http 直调 Bot API getUpdates + 引擎的 115 提交/任务列表）。
typedef TgBotPollerBuilder =
    TgBotMagnetPoller Function({
      required TgBotFetchUpdates fetchUpdates,
      required Future<Pan115SubmitResult> Function(String url) submit,
      required Future<List<Pan115OfflineTask>> Function() listTasks,
      required void Function(TgMagnetJob job) onEvent,
    });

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
    this.botTokenStore,
    this.buildBotPoller,
    this.clipboardAutoOffline,
  });

  /// 注入接缝（组件测试用）；为空走引擎单例的生产实现。
  final Pan115TasksLoader? loadTasks;
  final Pan115QuotaLoader? loadQuota;
  final Pan115FileSearcher? searchFiles;
  final Pan115FileOpener? openFile;
  final Pan115MagnetSubmitter? submitMagnet;
  final Pan115ClipboardReader? readClipboard;

  /// TG 机器人 key 存储（为空现建：SharedPreferences +
  /// CloudCredentialStore，本机混淆存、不上传、无默认值）。
  final TgBotTokenStore? botTokenStore;

  /// TG 轮询器构造器（为空走生产实现）。
  final TgBotPollerBuilder? buildBotPoller;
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

  // TG 机器人收磁力：key 输入 + 轮询开关 + 任务快照。
  final _botTokenController = TextEditingController();
  TgBotTokenStore? _botTokenStore;
  String? _botTokenTail;
  bool _botPollEnabled = false;
  TgBotMagnetPoller? _botPoller;
  List<TgMagnetJob> _botJobs = const [];
  String _botStatus = '';
  static const _botEnabledPrefsKey = 'tg_bot_magnet_poll_enabled';
  static const _botOffsetPrefsKey = 'tg_bot_magnet_update_offset';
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
    unawaited(_loadBotSettings());
    unawaited(_initClipboardAutoOffline());
  }

  @override
  void dispose() {
    _botPoller?.stop();
    WidgetsBinding.instance.removeObserver(this);
    _magnetController.dispose();
    _botTokenController.dispose();
    super.dispose();
  }

  /// TG 机器人设置读取：key 有没有 + 轮询开关；开关开着
  /// 且 key 在，就接着上一轮的 offset 继续轮询。
  Future<void> _loadBotSettings() async {
    try {
      final store =
          widget.botTokenStore ??
          TgBotTokenStore(
            CloudCredentialStore(await SharedPreferences.getInstance()),
          );
      final prefs = await SharedPreferences.getInstance();
      final token = store.loadToken();
      final enabled = prefs.getBool(_botEnabledPrefsKey) ?? false;
      if (!mounted) return;
      setState(() {
        _botTokenStore = store;
        _botTokenTail = token == null ? null : tgBotTokenTail(token);
        _botPollEnabled = enabled;
      });
      if (enabled && token != null) _startBotPoller(token);
    } catch (_) {
      // key/开关读不出来：轮询不启动，页面其余功能不受影响。
    }
  }

  Future<TgBotTokenStore> _botStore() async =>
      _botTokenStore ??
      TgBotTokenStore(
        CloudCredentialStore(await SharedPreferences.getInstance()),
      );

  Future<void> _saveBotToken() async {
    final value = _botTokenController.text.trim();
    if (!tgBotTokenLooksValid(value)) {
      _snack('key 格式不对：去 @BotFather 领形如 123456:ABC… 的 Bot Token');
      return;
    }
    final store = await _botStore();
    final ok = await store.saveToken(value);
    if (!mounted) return;
    if (!ok) {
      _snack('保存失败，请重试');
      return;
    }
    _botTokenController.clear();
    setState(() {
      _botTokenStore = store;
      _botTokenTail = tgBotTokenTail(value);
      _botStatus = 'key 已保存（${tgBotTokenTail(value)}），打开轮询开关开始收磁力';
    });
    _snack('TG 机器人 key 已保存到本机');
  }

  Future<void> _clearBotToken() async {
    _botPoller?.stop();
    _botPoller = null;
    final store = await _botStore();
    await store.clearToken();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_botEnabledPrefsKey, false);
    if (!mounted) return;
    setState(() {
      _botTokenStore = store;
      _botTokenTail = null;
      _botPollEnabled = false;
      _botJobs = const [];
      _botStatus = 'key 已清除，轮询已停';
    });
  }

  Future<void> _toggleBotPoll(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value) {
      final store = await _botStore();
      final token = store.loadToken();
      if (token == null) {
        _snack('先在上面保存 TG 机器人 key，再开轮询');
        return;
      }
      await prefs.setBool(_botEnabledPrefsKey, true);
      if (!mounted) return;
      setState(() => _botPollEnabled = true);
      _startBotPoller(token);
    } else {
      _botPoller?.stop();
      _botPoller = null;
      await prefs.setBool(_botEnabledPrefsKey, false);
      if (!mounted) return;
      setState(() {
        _botPollEnabled = false;
        _botStatus = '轮询已停，已提交的任务不受影响';
      });
    }
  }

  /// 起轮询：生产走 Bot API long polling + 引擎 115 提交/
  /// 任务列表；去重指纹与自动离线共用 SubmittedOfflineLinks。
  /// 每条 update 的原文还经 TgBotMessageRouter 分流：磁力进
  /// 演员库增量层、海阔口令进规则区（115 提交仍由轮询器做，
  /// 路由不重复提交）。路由接在构造好的轮询器上（不在 builder
  /// 签名里加参数：Dart 函数类型要求注入字面量接受全部具名
  /// 参数，加参会让旧注入编译失败；构造器已带 onUpdateText
  /// 的注入予以保留）。
  void _startBotPoller(String token) {
    _botPoller?.stop();
    final router = TgBotMessageRouter.production(haikuoStore: haikuoStore);
    final builder =
        widget.buildBotPoller ??
        ({
          required fetchUpdates,
          required submit,
          required listTasks,
          required onEvent,
        }) => TgBotMagnetPoller(
          fetchUpdates: fetchUpdates,
          submit: submit,
          listTasks: listTasks,
          onEvent: onEvent,
          wasSubmitted: SubmittedOfflineLinks.contains,
          markSubmitted: SubmittedOfflineLinks.add,
          loadOffset: () async {
            final prefs = await SharedPreferences.getInstance();
            return prefs.getInt(_botOffsetPrefsKey);
          },
          saveOffset: (offset) async {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setInt(_botOffsetPrefsKey, offset);
          },
        );
    final poller = builder(
      fetchUpdates: TgBotMagnetPoller.productionFetch(http.Client(), token),
      submit: _submit,
      listTasks: _loadTasks,
      onEvent: _onBotEvent,
    );
    poller.onUpdateText ??= (text) async {
      final result = await router.routeText(text);
      if (!mounted || !result.hasRouted) return;
      setState(() => _botStatus = result.summaryText);
      _snack(result.summaryText);
    };
    _botPoller = poller;
    setState(() => _botStatus = '轮询进行中：发磁力给机器人即可自动离线');
    unawaited(poller.start());
  }

  /// 轮询事件：刷新任务快照；完成时弹通知并刷新任务列表
  /// （已完成任务在离线列表里也能点播）。
  void _onBotEvent(TgMagnetJob job) {
    if (!mounted) return;
    setState(() {
      _botJobs = _botPoller?.jobs ?? const [];
      _botStatus = _botPoller?.lastError ?? _botStatusText();
    });
    if (job.status == TgMagnetJobStatus.completed) {
      _snack('离线完成：${job.taskName.isNotEmpty ? job.taskName : job.magnet}，可以播放');
      unawaited(_refresh());
    } else if (job.status == TgMagnetJobStatus.failed) {
      _snack('磁力提交失败：${job.message}');
    }
  }

  String _botStatusText() {
    if (_botPoller == null) return _botStatus;
    final last = _botPoller!.lastPollAt;
    final pending = _botJobs
        .where((j) => !j.isDone)
        .length;
    final done = _botJobs
        .where((j) => j.status == TgMagnetJobStatus.completed)
        .length;
    final when = last == null
        ? '尚未轮询'
        : '上次轮询 ${last.hour.toString().padLeft(2, '0')}:'
              '${last.minute.toString().padLeft(2, '0')}';
    return '轮询进行中（$when）：等完成 $pending 条，已完成 $done 条';
  }

  String _botJobStatusText(TgMagnetJob job) => switch (job.status) {
    TgMagnetJobStatus.submitted => '已提交，离线中…',
    TgMagnetJobStatus.alreadySubmitted => '已提交过，等待离线完成',
    TgMagnetJobStatus.failed => '提交失败：${job.message}',
    TgMagnetJobStatus.completed => '离线完成，可以播放',
    TgMagnetJobStatus.timedOut => '等待超时：${job.message}',
  };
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
            key: const ValueKey('tg-bot-magnet-card'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'TG 机器人收磁力',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    '把磁力链接发给自己的机器人（@BotFather 领 key），壳内轮询收到后自动提交 115 离线，完成后通知、可播。key 只存本机，不上传。',
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('tg-bot-token-input'),
                    controller: _botTokenController,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: _botTokenTail == null
                          ? 'TG 机器人 key'
                          : 'TG 机器人 key（已保存 $_botTokenTail）',
                      hintText: '123456:ABC…',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      FilledButton(
                        key: const ValueKey('tg-bot-token-save'),
                        onPressed: () => unawaited(_saveBotToken()),
                        child: const Text('保存 key'),
                      ),
                      const SizedBox(width: 8),
                      if (_botTokenTail != null)
                        OutlinedButton(
                          key: const ValueKey('tg-bot-token-clear'),
                          onPressed: () => unawaited(_clearBotToken()),
                          child: const Text('清除 key'),
                        ),
                    ],
                  ),
                  SwitchListTile(
                    key: const ValueKey('tg-bot-poll-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('轮询接收并自动离线'),
                    subtitle: const Text('开着时壳内每 30 秒问一次机器人，收到磁力就提交 115'),
                    value: _botPollEnabled,
                    onChanged: (value) => unawaited(_toggleBotPoll(value)),
                  ),
                  if (_botStatus.isNotEmpty)
                    Text(
                      _botStatus,
                      key: const ValueKey('tg-bot-status'),
                    ),
                  for (var i = 0; i < _botJobs.length; i++)
                    Padding(
                      key: ValueKey('tg-bot-job-$i'),
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${_botJobStatusText(_botJobs[i])}：${_botJobs[i].taskName.isNotEmpty ? _botJobs[i].taskName : _botJobs[i].magnet}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (_botJobs[i].status ==
                              TgMagnetJobStatus.completed)
                            TextButton(
                              key: ValueKey('tg-bot-job-play-$i'),
                              onPressed: () => unawaited(
                                _onTaskTap(
                                  Pan115OfflineTask(
                                    infoHash: _botJobs[i].infoHash,
                                    name: _botJobs[i].taskName,
                                    percent: 1,
                                    done: true,
                                  ),
                                ),
                              ),
                              child: const Text('播放'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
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
