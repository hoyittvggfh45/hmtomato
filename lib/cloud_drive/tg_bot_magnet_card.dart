/// TG 机器人收磁力卡片（2026-12-10 网盘页清理 1281 移入登入）。
///
/// 原本挂在 115 离线任务页顶上：填自家机器人 key → 壳内轮询
/// getUpdates → 收到磁力自动提交 115 离线，完成后通知、可播。
/// 用户令：不要单独放，移到登入里面，和 115／网盘登入放一起——
/// 现挂在 [CloudDriveScreen]（设置「数据」类「云服务」）的网盘
/// 卡片之后，离线任务页不再挂它。
///
/// 卡片自带轮询生命周期：进页（挂载）时读 key 与开关，开关开
/// 着且 key 在就接着上一轮 offset 继续轮询；离页（卸载）时停
/// 轮询——与原来在离线任务页时同一口径，同一时间只应挂一份。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../hiker/hiker_sites.dart';
import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import 'auto_offline.dart';
import 'cloud_115_offline.dart';
import 'cloud_credential_store.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'cloud_providers.dart';
import 'tg_bot_magnet.dart';
import 'tg_bot_router.dart';

/// TG 机器人轮询器构造器（组件测试注入假件；为空走生产实现：
/// http 直调 Bot API getUpdates + 引擎的 115 提交/任务列表）。
typedef TgBotPollerBuilder =
    TgBotMagnetPoller Function({
      required TgBotFetchUpdates fetchUpdates,
      required Future<Pan115SubmitResult> Function(String url) submit,
      required Future<List<Pan115OfflineTask>> Function() listTasks,
      required void Function(TgMagnetJob job) onEvent,
    });

/// TG 机器人收磁力卡片：key 输入 + 轮询开关 + 任务快照。
///
/// 生产缺省走引擎单例（提交／任务列表／文件搜索／打开均与
/// 115 离线任务页同一套）；测试可注入假件。
class TgBotMagnetCard extends StatefulWidget {
  const TgBotMagnetCard({
    super.key,
    this.botTokenStore,
    this.buildBotPoller,
    this.submitMagnet,
    this.loadTasks,
    this.searchFiles,
    this.openFile,
    this.pan115LoggedIn = true,
  });

  /// TG 机器人 key 存储（为空现建：SharedPreferences +
  /// CloudCredentialStore，本机混淆存、不上传、无默认值）。
  final TgBotTokenStore? botTokenStore;

  /// TG 轮询器构造器（为空走生产实现）。
  final TgBotPollerBuilder? buildBotPoller;

  /// 磁力提交（为空走引擎 115 离线客户端）。
  final Future<Pan115SubmitResult> Function(String url)? submitMagnet;

  /// 任务列表（为空走引擎 115 离线客户端）。
  final Future<List<Pan115OfflineTask>> Function()? loadTasks;

  /// 按任务名搜 115 文件（为空走引擎搜索）。
  final Future<List<CloudDriveFile>> Function(String keyword)? searchFiles;

  /// 打开搜到的文件（为空走现有浏览/播放链）。
  final Future<void> Function(BuildContext context, CloudDriveFile file)?
  openFile;

  /// 115 是否已登录：没登录时卡片里明示「需先登录 115，收到磁力
  /// 才会自动提交离线」，key 可以先存、轮询开关照常可用。
  final bool pan115LoggedIn;

  @override
  State<TgBotMagnetCard> createState() => _TgBotMagnetCardState();
}

class _TgBotMagnetCardState extends State<TgBotMagnetCard> {
  final _botTokenController = TextEditingController();
  TgBotTokenStore? _botTokenStore;
  String? _botTokenTail;
  bool _botPollEnabled = false;
  TgBotMagnetPoller? _botPoller;
  List<TgMagnetJob> _botJobs = const [];
  String _botStatus = '';
  bool _opening = false;
  static const _botEnabledPrefsKey = 'tg_bot_magnet_poll_enabled';
  static const _botOffsetPrefsKey = 'tg_bot_magnet_update_offset';

  static Future<Pan115SubmitResult> _defaultSubmit(String url) async {
    final engine = await CloudDriveFactory.engine();
    final client = engine.pan115OfflineClient();
    if (client == null) {
      throw CloudDriveException('未登录 115 网盘');
    }
    return client.submitOffline(url);
  }

  static Future<List<Pan115OfflineTask>> _defaultLoadTasks() async {
    final engine = await CloudDriveFactory.engine();
    return engine.pan115OfflineClient()?.listTasks() ?? const [];
  }

  static Future<List<CloudDriveFile>> _defaultSearch(String keyword) async {
    final engine = await CloudDriveFactory.engine();
    return engine.searchPan115Files(keyword);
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

  Future<Pan115SubmitResult> Function(String url) get _submit =>
      widget.submitMagnet ?? _defaultSubmit;
  Future<List<Pan115OfflineTask>> Function() get _loadTasks =>
      widget.loadTasks ?? _defaultLoadTasks;
  Future<List<CloudDriveFile>> Function(String keyword) get _search =>
      widget.searchFiles ?? _defaultSearch;
  Future<void> Function(BuildContext context, CloudDriveFile file) get _open =>
      widget.openFile ?? _defaultOpen;

  @override
  void initState() {
    super.initState();
    unawaited(_loadBotSettings());
  }

  @override
  void dispose() {
    _botPoller?.stop();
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
  /// 的注入予以保留）。轮询前轮询器先查 webhook（生产 builder
  /// 传 fetchWebhookUrl）；409／webhook 冲突时 onConflict
  /// 把开关翻关并写回偏好，下次进页不再自动续跑撞 409。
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
          fetchWebhookUrl: () =>
              TgBotMagnetPoller.getWebhookUrl(http.Client(), token),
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
    poller.onConflict ??= (reason) {
      if (!mounted) return;
      setState(() {
        _botPollEnabled = false;
        _botStatus = reason;
      });
      unawaited(
        SharedPreferences.getInstance().then(
          (prefs) => prefs.setBool(_botEnabledPrefsKey, false),
        ),
      );
      _snack(reason);
    };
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

  /// 轮询事件：刷新任务快照；完成时弹通知（已完成任务在
  /// 离线列表里也能点播）。
  void _onBotEvent(TgMagnetJob job) {
    if (!mounted) return;
    setState(() {
      _botJobs = _botPoller?.jobs ?? const [];
      _botStatus = _botPoller?.lastError ?? _botStatusText();
    });
    if (job.status == TgMagnetJobStatus.completed) {
      _snack('离线完成：${job.taskName.isNotEmpty ? job.taskName : job.magnet}，可以播放');
    } else if (job.status == TgMagnetJobStatus.failed) {
      _snack('磁力提交失败：${job.message}');
    }
  }

  String _botStatusText() {
    if (_botPoller == null) return _botStatus;
    final last = _botPoller!.lastPollAt;
    final pending = _botJobs.where((j) => !j.isDone).length;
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

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// 点已完成任务：按任务名搜文件，搜到（第一个非文件夹结果）
  /// 走现有浏览/播放链，搜不到提示去网盘目录的离线下载文件夹
  /// 里找；未完成只提示当前状态。
  Future<void> _onTaskTap(Pan115OfflineTask task) async {
    if (!task.done) {
      final label = task.percent > 0
          ? '下载中 ${(task.percent * 100).floor().clamp(0, 99)}%'
          : '等待中';
      _snack('这个任务还没下载完（$label）');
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
    return Card(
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
            if (!widget.pan115LoggedIn) ...[
              const SizedBox(height: 4),
              const Text('需先登录 115 网盘：收到磁力才会自动提交离线（key 可以先存）。'),
            ],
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
              Text(_botStatus, key: const ValueKey('tg-bot-status')),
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
                    if (_botJobs[i].status == TgMagnetJobStatus.completed)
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
    );
  }
}
