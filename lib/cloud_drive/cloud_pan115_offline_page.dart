/// 网盘离线面板（2026-12-12 用户令：网盘页签左上角头像弹窗
/// 与影视/短剧/听书/小说/漫画的站点列表弹窗不一样，里面是
/// 离线输入框——离线功能整体移到这个弹窗）。同一份主体两种
/// 形态：弹窗嵌入（embedded，头像弹窗与网盘卡片入口共用，
/// 115/PikPak 按登录态切换）与独立页（115 离线任务页，
/// 保留作全屏形态）。
///
/// 进面板自动：剪贴板磁力填充、种子目录扫描提交、115 任务
/// 列表 + 配额（PikPak 无任务列表接口，只提交、完成后在
/// 网盘里看，如实标注）。数据层函数都可注入假件，生产缺省
/// 走引擎单例/凭证库。点已完成任务先按任务名搜文件、搜到
/// 就拼条目走现有的 openDramaSiteItem 浏览/播放链；长按
/// 任务可删除（轻确认，flag 0 只删任务记录不删文件）。
///
/// 状态推导只认 Pan115OfflineTask 的真实字段：failed →
/// 「离线失败」；done →「已完成」；percent 在 (0,1) →
/// 「下载中 x%」；其余 →「等待中」。
library;

import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../widgets/xp/xp_dialog.dart';

import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import '../services/public_folder.dart';
import 'auto_offline.dart';
import 'clipboard_magnet.dart';
import 'cloud_115_offline.dart';
import 'cloud_drive_engine.dart';
import 'cloud_drive_factory.dart';
import 'cloud_drive_types.dart';
import 'cloud_provider_pikpak.dart';
import 'cloud_providers.dart';
import 'magnet_offline.dart';
import 'torrent_file.dart';
import 'torrent_scan.dart';

typedef Pan115TasksLoader = Future<List<Pan115OfflineTask>> Function();
typedef Pan115QuotaLoader = Future<({int total, int used})?> Function();
typedef Pan115FileSearcher =
    Future<List<CloudDriveFile>> Function(String keyword);
typedef Pan115FileOpener =
    Future<void> Function(BuildContext context, CloudDriveFile file);
typedef Pan115MagnetSubmitter = Future<Pan115SubmitResult> Function(String url);
typedef Pan115ClipboardReader = Future<String?> Function();

/// 删除一条离线任务：回 true 才算真删成。
typedef Pan115TaskDeleter = Future<bool> Function(Pan115OfflineTask task);

/// 离线提交目标：按已登录网盘自动扩展（2026-12-12
/// 用户令）：登入哪家出哪家档，档位行按本枚举顺序
/// 自动排布不写死。额度各家分开记。
enum PanOfflineTarget { pan115, pikpak, guangya, telegram }

extension PanOfflineTargetLabel on PanOfflineTarget {
  String get label => switch (this) {
    PanOfflineTarget.pan115 => '115',
    PanOfflineTarget.pikpak => 'PikPak',
    PanOfflineTarget.guangya => '光鸭',
    PanOfflineTarget.telegram => 'TG',
  };
}

/// 已登录的离线目标集合（面板切换用）：生产读凭证库，
/// 测试注入。
typedef PanOfflineTargetsLoader = Future<Set<PanOfflineTarget>> Function();

/// 选种子文件：回所选文件（文件名 + 字节），取消回空表。
typedef Pan115TorrentPicker =
    Future<List<({String name, List<int> bytes})>> Function();

/// 扫种子目录（MYTV/种子）：生产走真实文件系统，测试注入。
typedef Pan115TorrentScanner = Future<TorrentDirScan> Function();

/// 任务状态文案（只由 done/percent 推导，见文件头）。
String pan115OfflineTaskStatusLabel(Pan115OfflineTask task) {
  if (task.failed) return '离线失败';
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
    this.pickTorrents,
    this.scanTorrents,
    this.embedded = false,
    this.showProviderSwitch = false,
    this.initialTarget,
    this.pikpakSubmit,
    this.guangyaSubmit,
    this.loadTargets,
    this.deleteTask,
  });

  /// 注入接缝（组件测试用）；为空走引擎单例的生产实现。
  final Pan115TasksLoader? loadTasks;
  final Pan115QuotaLoader? loadQuota;
  final Pan115FileSearcher? searchFiles;
  final Pan115FileOpener? openFile;
  final Pan115MagnetSubmitter? submitMagnet;
  final Pan115ClipboardReader? readClipboard;
  final Pan115TorrentPicker? pickTorrents;
  final Pan115TorrentScanner? scanTorrents;

  /// 嵌入模式（头像离线弹窗）：不套 Scaffold/AppBar，
  /// 主体直接贴进弹窗（弹窗形态与站点列表同款，内容是
  /// 离线输入框）。
  final bool embedded;

  /// 显示 115/PikPak 切换（弹窗形态开）：按登录态列可切换
  /// 目标，两家都登录可切、只登录一家固定那家、都没登录
  /// 出未登录提示。独立页不开，固定 115。
  final bool showProviderSwitch;

  /// 打开面板时先落的目标（网盘卡片入口传自家）；该家
  /// 没登录则回落已登录的另一家。
  final PanOfflineTarget? initialTarget;

  /// PikPak 提交接缝（测试注入）；为空走凭证库 + provider。
  final Pan115MagnetSubmitter? pikpakSubmit;

  /// 光鸭提交接缝（测试注入）；为空走默认实现（开放平台
  /// 无离线接口时诚实报错，见 [_defaultGuangyaSubmit]）。
  final Pan115MagnetSubmitter? guangyaSubmit;

  /// 已登录目标接缝（测试注入）；为空读凭证库。
  final PanOfflineTargetsLoader? loadTargets;

  /// 删任务接缝（测试注入）；为空走 115 离线客户端。
  final Pan115TaskDeleter? deleteTask;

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

  static Future<Pan115SubmitResult> _defaultPikpakSubmit(String url) async {
    final store = await CloudDriveFactory.credentialStore();
    final credentials = store.load('pikpak');
    if (credentials == null) {
      throw CloudDriveException('未登录 PikPak 网盘');
    }
    final client = http.Client();
    try {
      await PikPakProvider().submitOffline(client, credentials, url);
      return const Pan115SubmitResult(ok: true);
    } finally {
      client.close();
    }
  }

  /// 光鸭离线：官方开放平台文档（2026-12-12 实取
  /// app.guangyapan.com/pan/docs/open-api）接口清单里
  /// 没有离线下载/磁力提交接口，只有文件列表/直链/建夹/
  /// 移动/改名。登入光鸭后档位照常出现（用户令），提交
  /// 时如实报错不假装提交成功；平台日后开放接口在此接。
  static Future<Pan115SubmitResult> _defaultGuangyaSubmit(String url) async {
    throw CloudDriveException(
      '光鸭开放平台暂未提供离线下载接口，磁力无法提交到光鸭；'
      '可改交 115 / PikPak，或在光鸭 App 内离线后回这里浏览播放',
    );
  }

  /// TG 离线：Telegram 没有磁力离线下载概念，登入 TG 后档位
  /// 照常出现（档位自动扩展口径），提交如实报错不假装成功。
  static Future<Pan115SubmitResult> _defaultTelegramSubmit(String url) async {
    throw CloudDriveException(
      'Telegram 没有磁力离线下载，磁力无法提交到 TG；'
      '可改交 115 / PikPak，或把文件发到自己收藏夹后在 TG网盘里浏览播放',
    );
  }

  static Future<Set<PanOfflineTarget>> _defaultLoadTargets() async {
    final store = await CloudDriveFactory.credentialStore();
    return {
      if (store.load('pan115') != null) PanOfflineTarget.pan115,
      if (store.load('pikpak') != null) PanOfflineTarget.pikpak,
      if (store.load('guangya') != null) PanOfflineTarget.guangya,
      if (store.load('telegram') != null) PanOfflineTarget.telegram,
    };
  }

  static Future<bool> _defaultDeleteTask(Pan115OfflineTask task) async {
    final engine = await CloudDriveFactory.engine();
    final client = engine.pan115OfflineClient();
    if (client == null) {
      throw CloudDriveException('未登录 115 网盘');
    }
    return client.deleteTask(task.infoHash);
  }

  static Future<String?> _defaultClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  /// 系统文件选择器多选 .torrent（迅雷保存的种子同格式），
  /// 种子文件小、整份读字节解析；取消回空表。
  static Future<List<({String name, List<int> bytes})>>
  _defaultPickTorrents() async {
    final files = await openFiles(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '种子文件',
          extensions: ['torrent'],
          mimeTypes: ['application/x-bittorrent'],
        ),
      ],
    );
    return [
      for (final file in files)
        (name: file.name, bytes: await file.readAsBytes()),
    ];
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

class _CloudPan115OfflinePageState extends State<CloudPan115OfflinePage> {
  List<Pan115OfflineTask>? _tasks;
  ({int total, int used})? _quota;
  String? _error;
  bool _refreshing = false;
  bool _opening = false;
  final _magnetController = TextEditingController();
  bool _submittingBatch = false;
  bool _importingTorrents = false;
  List<MagnetBatchItemResult> _batchResults = const [];
  List<MagnetBatchItemResult> _torrentResults = const [];
  String? _scanNote;
  bool _scanNeedsPermission = false;

  /// 当前提交目标与已登录目标（弹窗切换形态用；独立页
  /// 固定 115，_targets 恒空不参与判定）。
  PanOfflineTarget _target = PanOfflineTarget.pan115;
  Set<PanOfflineTarget>? _targets;
  bool _deletingTask = false;

  Pan115TasksLoader get _loadTasks =>
      widget.loadTasks ?? CloudPan115OfflinePage._defaultLoadTasks;
  Pan115QuotaLoader get _loadQuota =>
      widget.loadQuota ?? CloudPan115OfflinePage._defaultLoadQuota;
  Pan115FileSearcher get _search =>
      widget.searchFiles ?? CloudPan115OfflinePage._defaultSearch;
  Pan115FileOpener get _open =>
      widget.openFile ?? CloudPan115OfflinePage._defaultOpen;
  Pan115MagnetSubmitter get _submit115 =>
      widget.submitMagnet ?? CloudPan115OfflinePage._defaultSubmit;
  Pan115MagnetSubmitter get _submitPikpak =>
      widget.pikpakSubmit ?? CloudPan115OfflinePage._defaultPikpakSubmit;
  Pan115MagnetSubmitter get _submitGuangya =>
      widget.guangyaSubmit ?? CloudPan115OfflinePage._defaultGuangyaSubmit;
  Pan115MagnetSubmitter get _submitTelegram =>
      CloudPan115OfflinePage._defaultTelegramSubmit;

  /// 提交分发：磁力批量与种子处理共用，按当前目标走
  /// 115 / PikPak（额度分开记，界面切换明示）。
  Future<Pan115SubmitResult> _submit(String url) => switch (_target) {
    PanOfflineTarget.pikpak => _submitPikpak(url),
    PanOfflineTarget.guangya => _submitGuangya(url),
    PanOfflineTarget.telegram => _submitTelegram(url),
    PanOfflineTarget.pan115 => _submit115(url),
  };

  Pan115TaskDeleter get _deleteTask =>
      widget.deleteTask ?? CloudPan115OfflinePage._defaultDeleteTask;
  Pan115ClipboardReader get _clipboard =>
      widget.readClipboard ?? CloudPan115OfflinePage._defaultClipboard;
  Pan115TorrentPicker get _pickTorrents =>
      widget.pickTorrents ?? CloudPan115OfflinePage._defaultPickTorrents;
  Pan115TorrentScanner get _scanTorrents =>
      widget.scanTorrents ?? scanMytvTorrentDirectory;

  @override
  void initState() {
    super.initState();
    if (widget.showProviderSwitch) {
      // 弹窗形态：先认登录态定目标（初始目标优先、否则
      // 115 优先），再跑剪贴板填充/种子扫描——扫描提交
      // 落到当前目标，不能抢在目标定下来之前交错家。
      unawaited(_initTargetsThenStart());
    } else {
      unawaited(_refresh());
      unawaited(_fillFromClipboard());
      unawaited(_scanTorrentDirectory());
    }
  }

  Future<void> _initTargetsThenStart() async {
    Set<PanOfflineTarget> targets;
    try {
      targets =
          await (widget.loadTargets ??
              CloudPan115OfflinePage._defaultLoadTargets)();
    } catch (_) {
      targets = const {};
    }
    if (!mounted) return;
    setState(() {
      _targets = targets;
      final initial = widget.initialTarget;
      _target = initial != null && targets.contains(initial)
          ? initial
          : PanOfflineTarget.values.firstWhere(
              targets.contains,
              orElse: () => PanOfflineTarget.pan115,
            );
    });
    if (targets.isEmpty) return;
    unawaited(_refresh());
    unawaited(_fillFromClipboard());
    unawaited(_scanTorrentDirectory());
  }

  /// 面板内切换提交目标：任务/配额只 115 有，切走清掉
  /// 旧列表不串家；输入框内容保留（同一批磁力可改交
  /// 另一家），结果行清掉重来。
  void _switchTarget(PanOfflineTarget target) {
    if (target == _target || _submittingBatch || _importingTorrents) return;
    setState(() {
      _target = target;
      _tasks = null;
      _quota = null;
      _error = null;
      _batchResults = const [];
      _torrentResults = const [];
    });
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _magnetController.dispose();
    super.dispose();
  }

  /// 进页自动检测剪贴板：有磁力、输入框为空、且这批没填过
  /// 没交过（已处理签名）才自动填入；无磁力/读不到剪贴板
  /// （鸿蒙容器权限等）静默跳过，不弹窗不报错。填入即记
  /// 签名——清掉或退出重进，剪贴板还是同一批不会再填回来。
  Future<void> _fillFromClipboard() async {
    try {
      final text = await _clipboard();
      final handled = await ClipboardMagnetHandled.read();
      if (!mounted) return;
      final fill = clipboardMagnetFill(
        clipboardText: text,
        currentInput: _magnetController.text,
        handledSignature: handled,
      );
      if (fill == null) return;
      _magnetController.text = fill.links.join('\n');
      unawaited(ClipboardMagnetHandled.record(fill.signature));
      setState(() {});
    } catch (_) {}
  }

  Future<void> _submitBatch() async {
    if (_submittingBatch || _importingTorrents) return;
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
    if (!mounted) return;
    final ok = results.where((r) => r.ok).length;
    setState(() {
      _submittingBatch = false;
      // 点一键离线后自动清输入框：成功的清掉，失败的留框里
      // 方便重试；全部失败则原样保留并在结果行如实报错。
      _magnetController.text = results
          .where((r) => !r.ok)
          .map((r) => r.url)
          .join('\n');
    });
    if (ok > 0) {
      // 交过的这批记已处理签名 + 已提交指纹：剪贴板同一批
      // 不再自动填，种子导入同 infohash 跳过不重复交。
      unawaited(ClipboardMagnetHandled.recordLinks(links));
      for (final r in results.where((r) => r.ok)) {
        unawaited(_markSubmitted(r.url));
      }
      unawaited(_refresh());
    }
    _snack('批量离线完成：成功 $ok / 共 ${results.length}');
  }

  Future<void> _markSubmitted(String url) async {
    try {
      await SubmittedOfflineLinks.add(offlineLinkFingerprint(url));
    } catch (_) {}
  }

  Future<bool> _wasSubmitted(String url) async {
    try {
      return await SubmittedOfflineLinks.contains(offlineLinkFingerprint(url));
    } catch (_) {
      return false;
    }
  }

  /// 手动导入种子文件（兜底入口）：多选 .torrent 逐个处理。
  Future<void> _importTorrents() async {
    if (_submittingBatch || _importingTorrents) return;
    List<({String name, List<int> bytes})> picked;
    try {
      picked = await _pickTorrents();
    } catch (_) {
      _snack('打开文件选择器失败，请重试');
      return;
    }
    if (picked.isEmpty || !mounted) return;
    final submitted = await _processTorrents([
      for (final f in picked)
        TorrentScanFile(name: f.name, bytes: f.bytes, signature: ''),
    ]);
    _snack('种子导入完成：提交 $submitted / 共 ${picked.length}');
  }

  /// 进页自动扫描种子目录（主路径）：扫
  /// /storage/emulated/0/MYTV/种子/ 下新种子自动提交离线，
  /// 已处理过的跳过；目录不存在/没权限如实提示不打扰。
  Future<void> _scanTorrentDirectory() async {
    if (_importingTorrents) return;
    TorrentDirScan scan;
    try {
      scan = await _scanTorrents();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (!scan.directoryExists) {
      setState(() {
        _scanNeedsPermission = !scan.hasAccess;
        _scanNote = scan.hasAccess
            ? '把种子文件放到 ${scan.directoryPath}/，进本页自动离线'
            : '读不到种子目录 ${scan.directoryPath}/：'
                  '需要全部文件访问权限，开启后把种子放进去，进本页自动离线';
      });
      return;
    }
    if (!scan.hasAccess && scan.files.isEmpty && scan.skippedProcessed == 0) {
      setState(() {
        _scanNeedsPermission = true;
        _scanNote =
            '读不到种子目录 ${scan.directoryPath}/：'
            '需要全部文件访问权限，开启后把种子放进去，进本页自动离线';
      });
      return;
    }
    setState(() {
      _scanNeedsPermission = false;
      _scanNote = scan.files.isEmpty
          ? (scan.skippedProcessed > 0
                ? '种子目录已扫：${scan.skippedProcessed} 个种子都处理过了，'
                      '新种子放进 ${scan.directoryPath}/ 后进本页自动离线'
                : '种子目录是空的：把种子文件放到 ${scan.directoryPath}/，'
                      '进本页自动离线')
          : '种子目录发现 ${scan.files.length} 个新种子，自动离线中…';
    });
    if (scan.files.isEmpty) return;
    final submitted = await _processTorrents(scan.files);
    if (!mounted) return;
    setState(() {
      _scanNote =
          '种子目录扫描完成：提交 $submitted / 新种子 ${scan.files.length}'
          '${scan.skippedProcessed > 0 ? '，已处理跳过 ${scan.skippedProcessed}' : ''}';
    });
  }

  /// 逐个处理种子：解析 infohash 拼磁力走同一条提交链；
  /// 本批重复/已离线过跳过，解析不了/提交失败逐条如实
  /// 显示，不静默吞。回实际提交成功数。带文件签名的
  /// （目录扫描）处理完记已处理表——提交失败不记，下次
  /// 进页自动重试；解析失败记（文件不变不重复报错）。
  Future<int> _processTorrents(List<TorrentScanFile> files) async {
    setState(() {
      _importingTorrents = true;
      _torrentResults = const [];
    });
    final results = <MagnetBatchItemResult>[];
    final seenHashes = <String>{};
    var submitted = 0;
    for (final file in files) {
      MagnetBatchItemResult item;
      var markProcessed = file.signature.isNotEmpty;
      try {
        final info = parseTorrentFile(file.bytes);
        final label = info.name.isEmpty ? file.name : info.name;
        if (!seenHashes.add(info.infoHash)) {
          item = MagnetBatchItemResult(label, true, '本批重复种子，跳过');
        } else if (await _wasSubmitted(info.magnetUrl)) {
          item = MagnetBatchItemResult(label, true, '已离线过，跳过');
        } else {
          final r = await _submit(info.magnetUrl);
          if (r.ok) {
            submitted++;
            unawaited(_markSubmitted(info.magnetUrl));
            item = MagnetBatchItemResult(
              label,
              true,
              MagnetOfflineSubmitter.successMessage,
            );
          } else {
            markProcessed = false;
            item = MagnetBatchItemResult(
              label,
              false,
              MagnetOfflineSubmitter.genericFailureMessage,
            );
          }
        }
      } on TorrentParseException catch (e) {
        item = MagnetBatchItemResult(file.name, false, e.message);
      } catch (e) {
        markProcessed = false;
        item = MagnetBatchItemResult(
          file.name,
          false,
          MagnetOfflineSubmitter.failureMessageOf(e),
        );
      }
      if (markProcessed) {
        unawaited(ProcessedTorrentFiles.add(file.signature));
      }
      results.add(item);
      if (mounted) setState(() => _torrentResults = [...results]);
    }
    if (mounted) setState(() => _importingTorrents = false);
    if (submitted > 0) unawaited(_refresh());
    return submitted;
  }

  Future<void> _refresh() async {
    // PikPak 无任务列表/配额接口：不拉、不显，提交后
    // 在网盘里看（界面明示），不拿 115 的列表冒充。
    if (_target == PanOfflineTarget.pikpak) return;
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

  /// 长按删除离线任务（失败/等待中/已完成同口径）：
  /// 轻确认后走 task_del（flag 0 只删任务记录，不删
  /// 已下载文件）；删成摘行、删不成留行如实报错，
  /// 不本地假删。没 infohash 的任务接口删不了，明说。
  Future<void> _onTaskLongPress(Pan115OfflineTask task) async {
    if (_deletingTask) return;
    if (task.infoHash.trim().isEmpty) {
      _snack('这条任务没有 infohash，接口删不了');
      return;
    }
    final status = pan115OfflineTaskStatusLabel(task);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => XpAlertDialog(
        title: const Text('删除离线任务？'),
        content: Text(
          '${task.name}\n当前状态：$status\n'
          '${task.done ? '只删任务记录，不删已下载的文件。' : '删除后这条任务不再继续下载。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('pan115-task-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _deletingTask = true;
    try {
      final ok = await _deleteTask(task);
      if (!mounted) return;
      if (ok) {
        setState(() {
          _tasks = [
            for (final t in _tasks ?? const <Pan115OfflineTask>[])
              if (t.infoHash != task.infoHash) t,
          ];
        });
        _snack('已删除离线任务：${task.name}');
      } else {
        _snack('删除失败：115 没确认删掉，任务还在列表里');
      }
    } catch (e) {
      _snack(e is CloudDriveException ? e.message : '删除离线任务失败，请稍后重试');
    } finally {
      _deletingTask = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _buildBody();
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

  /// 115/PikPak 切换行：两家都登录出分段切换，只登录
  /// 一家只显当前家（不给假切换）。
  Widget _targetSwitcher() {
    final targets = _targets ?? const <PanOfflineTarget>{};
    if (targets.length < 2) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Chip(
          key: const ValueKey('pan-offline-target-single'),
          label: Text('离线到 ${_target.label}'),
        ),
      );
    }
    return SegmentedButton<PanOfflineTarget>(
      key: const ValueKey('pan-offline-target-switch'),
      segments: [
        for (final target in PanOfflineTarget.values)
          if (targets.contains(target))
            ButtonSegment(value: target, label: Text('${target.label} 离线')),
      ],
      selected: {_target},
      onSelectionChanged: (selection) => _switchTarget(selection.first),
    );
  }

  Widget _buildBody() {
    // 弹窗形态先认登录态：没认完转圈，都没登录出提示
    // （不给假输入框交了才报错）。
    if (widget.showProviderSwitch && _targets == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (widget.showProviderSwitch && (_targets?.isEmpty ?? false)) {
      return const Padding(
        key: ValueKey('pan-offline-no-login'),
        padding: EdgeInsets.all(24),
        child: Center(
          child: Text(
            '还没登录支持离线的网盘（115 / PikPak / 光鸭）。先在网盘区登录一家，'
            '再点头像用离线下载。',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final tasks = _tasks;
    final rows = tasks ?? const <Pan115OfflineTask>[];
    final isPikpak = _target != PanOfflineTarget.pan115;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(widget.embedded ? 4 : 16),
        children: [
          if (widget.showProviderSwitch) ...[
            _targetSwitcher(),
            const SizedBox(height: 10),
          ],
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
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('pan115-magnet-submit'),
                          onPressed: _submittingBatch || _importingTorrents
                              ? null
                              : () => unawaited(_submitBatch()),
                          child: Text(
                            _submittingBatch
                                ? '提交中 ${_batchResults.length} 条…'
                                : '一键全部离线',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const ValueKey('pan115-torrent-import'),
                        onPressed: _submittingBatch || _importingTorrents
                            ? null
                            : () => unawaited(_importTorrents()),
                        child: Text(_importingTorrents ? '导入中…' : '导入种子文件'),
                      ),
                    ],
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
                  if (_scanNote != null)
                    Padding(
                      key: const ValueKey('pan115-torrent-scan-note'),
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _scanNote!,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  if (_scanNeedsPermission)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          key: const ValueKey('pan115-torrent-permission'),
                          onPressed: () async {
                            final opened =
                                await PublicFolder.requestAllFilesAccess();
                            if (!opened) {
                              _snack(
                                '设置页打不开，请手动到系统设置 → 应用 → '
                                '鸿蒙视界 → 权限，开启「所有文件访问权限」',
                              );
                            }
                          },
                          child: const Text('获取全部文件权限'),
                        ),
                      ),
                    ),
                  for (var i = 0; i < _torrentResults.length; i++)
                    Padding(
                      key: ValueKey('pan115-torrent-result-$i'),
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '${_torrentResults[i].ok ? '✓' : '✗'} '
                        '${_torrentResults[i].message}：'
                        '${_torrentResults[i].url}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _torrentResults[i].ok
                              ? null
                              : Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (isPikpak)
            Padding(
              key: const ValueKey('pan-offline-pikpak-note'),
              padding: EdgeInsets.only(top: 4, bottom: 12),
              child: Text(
                _target == PanOfflineTarget.telegram
                    ? 'Telegram 没有磁力离线下载，磁力提交会如实报错；'
                          '把文件发到自己收藏夹后，可在 TG网盘里浏览播放。'
                    : _target == PanOfflineTarget.guangya
                    ? '光鸭开放平台暂未提供离线下载接口，磁力提交会如实报错；'
                          '在光鸭 App 内离线完成后，可在光鸭网盘里浏览播放。'
                    : 'PikPak 离线额度与 115 分开记；免费账号空间小，'
                          '大文件可能存不下。任务完成后在 PikPak 网盘里看。',
              ),
            ),
          if (!isPikpak && tasks == null && _error == null)
            const Padding(
              padding: EdgeInsets.only(top: 24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (!isPikpak && tasks == null && _error != null) ...[
            Text('离线任务加载失败：$_error'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => unawaited(_refresh()),
              child: const Text('重试'),
            ),
            const SizedBox(height: 12),
          ],
          if (!isPikpak && _error != null && tasks != null) ...[
            Text(
              '刷新失败：$_error（下面是上次拉到的列表）',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 8),
          ],
          if (!isPikpak && _quota != null)
            Padding(
              key: const ValueKey('pan115-offline-quota'),
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                '离线配额：已用 ${_quota!.used} / 共 ${_quota!.total}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          if (!isPikpak && tasks != null && rows.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32),
              child: Center(child: Text('暂无离线任务')),
            ),
          if (!isPikpak)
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
                  trailing: rows[i].failed
                      ? Icon(
                          Icons.error_outline,
                          color: Theme.of(context).colorScheme.error,
                        )
                      : rows[i].done
                      ? const Icon(Icons.play_circle_outline)
                      : null,
                  onTap: () => unawaited(_onTaskTap(rows[i])),
                  onLongPress: () => unawaited(_onTaskLongPress(rows[i])),
                ),
              ),
        ],
      ),
    );
  }
}
