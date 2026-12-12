/// 网盘刮削设置页（2026-11-28 20:16 追加令：网盘界面留
/// 刮削设置区、站点可勾选）：打开就是出厂预置好的那套值
/// （主链全勾、冷门不勾），不是空设置等用户填。
///
/// 结构：
/// - 开关区（勾选式）：启动刮削（2026-12-11 手动启动批：
///   原「自动刮削」改名，默认关；打开即开始刮削、从头重刮
///   一遍，关掉即停；进网盘页不再自动刮削）、成人链、分类
///   视图、真实移动（默认关＋防误移说明）、JavDB 无水印图
///   通道；
/// - JavDB Cookie 输入（网页版无码内容用，可空）；
/// - 分类文件夹区：定稿 12 类逐个勾选；
/// - 站点区两组勾选：番号链组（本地/JavDB/DMM/JavBus/
///   JavLibrary/FC2 与无码各站＋MDCx 全名单）与影视库组
///   （TMDB/豆瓣/Bangumi）；每条链可展开调序（上移/下移）；
/// - 恢复默认一键回出厂档。
/// 改动即落盘（PanScrapeSettingsStore），返回时把新设置
/// 带回多媒体页即时生效。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'pan_scrape_adapter.dart';
import 'pan_scrape_archive.dart';
import 'pan_scrape_auto_queue.dart';
import '../services/book_txt_export.dart';
import '../services/playlet_share.dart';
import 'pan_empty_folder_clean_page.dart';
import 'pan_scrape_log.dart';
import 'pan_scrape_settings.dart';

class PanScrapeSettingsPage extends StatefulWidget {
  const PanScrapeSettingsPage({
    super.key,
    required this.initial,
    this.store,
    this.onStartScrape,
    this.progressOverride,
    this.scrapeLog,
    this.exportSink = const PlatformTxtSink(),
  });

  final PanScrapeSettings initial;
  final PanScrapeSettingsStore? store;

  /// 「启动刮削」开关由关变开时调（默认：确保后台队列已启
  /// 动并发起全量重刮；测试可注入假回调断言触发）。关开关
  /// 不调——关本身就是停（泵不取新任务、轮在页边界自停）。
  final Future<void> Function()? onStartScrape;

  /// 进行中状态的进度来源（默认：后台队列的 progress；队
  /// 列还没启动时为空，副标题只显示静态说明）。测试可注入
  /// 假进度断言「刮削中」副标题。
  final ValueListenable<PanScrapeProgressSnapshot>? progressOverride;

  /// 刮削日志（测试注入；缺省生产单例）。
  final PanScrapeLog? scrapeLog;

  /// TXT 导出通道（复用日志页/书籍导出同一路）。
  final TxtSink exportSink;

  @override
  State<PanScrapeSettingsPage> createState() => _PanScrapeSettingsPageState();
}

class _PanScrapeSettingsPageState extends State<PanScrapeSettingsPage> {
  late PanScrapeSettings _settings = widget.initial;
  late final _store = widget.store ?? PanScrapeSettingsStore();
  late final _cookieController = TextEditingController(
    text: widget.initial.javdbCookie,
  );

  /// 当前订阅的进度（队列还没启动时为空）。队列可能在开关
  /// 打开后才启动（设置页从全局设置进、不经过网盘页时），
  /// 每次落盘后都重新解析一次。
  ValueListenable<PanScrapeProgressSnapshot>? _progress;
  var _exportingLog = false;

  @override
  void initState() {
    super.initState();
    _refreshProgress();
  }

  @override
  void dispose() {
    _progress?.removeListener(_onProgress);
    _cookieController.dispose();
    super.dispose();
  }

  void _onProgress() {
    if (mounted) setState(() {});
  }

  void _refreshProgress() {
    final next =
        widget.progressOverride ??
        PanScrapeAutoBootstrap.queueOrNull?.progress;
    if (identical(next, _progress)) return;
    _progress?.removeListener(_onProgress);
    _progress = next;
    _progress?.addListener(_onProgress);
  }

  /// 刮削中副标题：进度汇总 done/total；不跑时只显示静态
  /// 说明。开关值本身就是进行中状态的另一半（开＝在跑或
  /// 将跑，关＝停）。
  String get _startSubtitle {
    final progress = _progress?.value;
    if (progress != null && progress.active) {
      final aggregate = progress.aggregate;
      return '刮削中：${aggregate.scrapeDone}/${aggregate.scrapeTotal}，'
          '关掉即停';
    }
    return '打开后开始刮削（从头重刮一遍）；关掉即停；'
        '进网盘页不再自动刮削';
  }

  Future<void> _apply(PanScrapeSettings next) async {
    final wasOn = _settings.autoScrape;
    setState(() => _settings = next);
    await _store.save(next);
    _refreshProgress();
    if (next.autoScrape && !wasOn) {
      // 由关变开：先把新设置喂给队列（否则队列服务还拿着旧
      // 的关档、重刮请求会被吞），再发起全量重刮并起前台服务。
      await PanScrapeAutoBootstrap.reloadSettings(next);
      await (widget.onStartScrape ?? PanScrapeAutoBootstrap.startScrape)();
      _refreshProgress();
    } else if (!next.autoScrape && wasOn) {
      // 关掉即停：立刻喂新设置，泵停取新任务、前台服务撤掉，
      // 不等返回设置页才生效。
      await PanScrapeAutoBootstrap.reloadSettings(next);
      _refreshProgress();
    }
  }

  static const _chainLabels = {
    'coded': '有码链',
    'uncensored': '无码链',
    'fc2': 'FC2 链',
    'cid': '连写 cid 链',
    'film': '普通影视链',
    'domestic': '国产成人链',
  };

  PanScrapeLog get _log => widget.scrapeLog ?? PanScrapeLog.instance;

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _exportScrapeLog() async {
    if (_exportingLog) return;
    setState(() => _exportingLog = true);
    try {
      final text = await _log.exportText();
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
      final target = await widget.exportSink.saveText(
        fileName: 'pan-scrape-log-$stamp.txt',
        text: text,
      );
      _message(
        '刮削日志已导出${target.isPublic ? '到 Downloads' : '到应用目录'}：${target.path}',
      );
    } on ExportWriteException catch (error) {
      _message('导出失败：${error.message}');
    } catch (_) {
      _message('导出失败，请重试');
    } finally {
      if (mounted) setState(() => _exportingLog = false);
    }
  }

  Future<void> _shareScrapeLog() async {
    final text = await _log.exportText();
    if (text.length > 100000) {
      _message('刮削日志内容较多，请使用 TXT 导出');
      return;
    }
    final outcome = await SharePlusLite.share(title: '网盘刮削日志', text: text);
    _message(
      outcome == ShareLaunchOutcome.launched ? '已调起分享' : '没有可用的分享应用，请使用 TXT 导出',
    );
  }

  Future<void> _resetDefaults() async {
    final wasOn = _settings.autoScrape;
    await _store.reset();
    setState(() {
      _settings = PanScrapeDefaults.settings;
      _cookieController.text = '';
    });
    if (wasOn) {
      await PanScrapeAutoBootstrap.reloadSettings(_settings);
      _refreshProgress();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_settings);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('刮削设置')),
        body: ListView(
          key: const ValueKey('pan-scrape-settings'),
          children: [
            _sectionTitle('刮削开关'),
            CheckboxListTile(
              key: const ValueKey('pan-setting-start-scrape'),
              title: const Text('启动刮削'),
              subtitle: Text(_startSubtitle),
              value: _settings.autoScrape,
              onChanged: (v) =>
                  _apply(_settings.copyWith(autoScrape: v ?? true)),
            ),
            CheckboxListTile(
              key: const ValueKey('pan-setting-adult'),
              title: const Text('成人（番号）链'),
              subtitle: const Text('关掉后番号/无码/FC2/国产条目不再刮削'),
              value: _settings.adultChainEnabled,
              onChanged: (v) =>
                  _apply(_settings.copyWith(adultChainEnabled: v ?? true)),
            ),
            CheckboxListTile(
              key: const ValueKey('pan-setting-archive-view'),
              title: const Text('刮后分类视图'),
              subtitle: const Text('多媒体页按分类筛选（虚拟归档，不动网盘文件）'),
              value: _settings.archiveViewEnabled,
              onChanged: (v) =>
                  _apply(_settings.copyWith(archiveViewEnabled: v ?? true)),
            ),
            CheckboxListTile(
              key: const ValueKey('pan-setting-real-move'),
              title: const Text('真实建夹移动'),
              subtitle: const Text(
                '把刮成的条目移进网盘里的分类文件夹（会改动网盘文件）。'
                '只移刮成且分类明确的，未识别不动；五家网盘（115/夸克/'
                '阿里/百度/移动云盘）均已支持建夹与移动，真账号实移'
                '待真机验证',
              ),
              value: _settings.realMoveEnabled,
              onChanged: (v) =>
                  _apply(_settings.copyWith(realMoveEnabled: v ?? false)),
            ),
            CheckboxListTile(
              key: const ValueKey('pan-setting-auto-organize'),
              title: const Text('自动整理到媒体库'),
              subtitle: const Text(
                '识别成功（有番号）的视频自动归入网盘根目录「媒体库」：'
                '按女优分专辑、专辑内一个番号一夹；已在女优专辑里的'
                '只在专辑内归夹。只移动不改名，每次移动留日志可回退',
              ),
              value: _settings.autoOrganize,
              onChanged: (v) =>
                  _apply(_settings.copyWith(autoOrganize: v ?? true)),
            ),
            CheckboxListTile(
              key: const ValueKey('pan-setting-cdn-rewrite'),
              title: const Text('JavDB 无水印图通道'),
              subtitle: const Text('封面图走 tp.spfcas.com（未实证，默认关）'),
              value: _settings.javdbImageCdnRewrite,
              onChanged: (v) =>
                  _apply(_settings.copyWith(javdbImageCdnRewrite: v ?? false)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: TextField(
                key: const ValueKey('pan-setting-cookie'),
                controller: _cookieController,
                decoration: const InputDecoration(
                  labelText: 'JavDB 网页版 Cookie（可空）',
                  hintText: '无码内容网页版需要；接口路不用填',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (v) => _apply(_settings.copyWith(javdbCookie: v)),
              ),
            ),
            _sectionTitle('分类文件夹（刮后归档）'),
            for (final category in panScrapeCategories)
              CheckboxListTile(
                key: ValueKey('pan-setting-category-${category.id}'),
                title: Text(category.label),
                value: _settings.enabledCategories.contains(category.id),
                onChanged: (v) {
                  final next = Set<String>.from(_settings.enabledCategories);
                  if (v ?? false) {
                    next.add(category.id);
                  } else {
                    next.remove(category.id);
                  }
                  _apply(_settings.copyWith(enabledCategories: next));
                },
              ),
            _sectionTitle('站点（按类型自动分组，组级可整组启停）'),
            _selectAllTile(),
            for (final group in panSiteGroups) ...[
              _groupHeader(group),
              for (final spec in panGroupedSiteSpecs()[group.id]!)
                _siteTile(spec),
            ],
            _sectionTitle('站点链顺序（展开调序）'),
            for (final entry in _settings.chains.entries)
              _chainTile(entry.key, entry.value),
            _sectionTitle('刮削日志'),
            ListTile(
              key: const ValueKey('pan-setting-export-log'),
              leading: const Icon(Icons.download_outlined),
              title: const Text('导出刮削日志'),
              subtitle: const Text(
                '每条刮削结果都记日志；未识别带文件名与原因。导出为 TXT 到 Downloads',
              ),
              trailing: _exportingLog
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.chevron_right),
              onTap: _exportingLog ? null : () => _exportScrapeLog(),
            ),
            ListTile(
              key: const ValueKey('pan-setting-share-log'),
              leading: const Icon(Icons.share_outlined),
              title: const Text('分享刮削日志'),
              subtitle: const Text('日志较多时请用上面的 TXT 导出'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _shareScrapeLog(),
            ),
            _sectionTitle('清理空文件夹'),
            ListTile(
              key: const ValueKey('pan-setting-empty-folder-clean'),
              leading: const Icon(Icons.folder_delete_outlined),
              title: const Text('清理空文件夹'),
              subtitle: const Text(
                '手动扫描 115/PikPak，列出真空与广告文件夹'
                '（无超过 100MB 的 mp4、无正片），确认后才删',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const PanEmptyFolderCleanPage(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: OutlinedButton(
                key: const ValueKey('pan-setting-reset'),
                onPressed: _resetDefaults,
                child: const Text('恢复默认设置'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 全选：覆盖当前列表全部站点（所有组）。值每次 build 从
  /// 当前勾选集现算——全部勾上才算勾，逐个勾满后自动变勾、
  /// 取消其中一个后自动变不勾；点一下全勾、再点全不勾。
  /// 只改当前勾选状态，不动新站默认不勾的口径——新登记
  /// 的站仍默认不勾，下次进设置页不会自动全选。
  Widget _selectAllTile() {
    final all = panGroupedSiteSpecs().values
        .expand((specs) => specs)
        .toList();
    if (all.isEmpty) return const SizedBox.shrink();
    final enabledCount = all
        .where((spec) => _settings.enabledSites.contains(spec.id))
        .length;
    final allEnabled = enabledCount == all.length;
    return CheckboxListTile(
      key: const ValueKey('pan-setting-site-select-all'),
      title: Text(
        '全选（$enabledCount/${all.length} 站）',
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      value: allEnabled,
      onChanged: (v) {
        final next = Set<String>.from(_settings.enabledSites);
        if (v ?? false) {
          next.addAll(all.map((spec) => spec.id));
        } else {
          next.removeAll(all.map((spec) => spec.id));
        }
        _apply(_settings.copyWith(enabledSites: next));
      },
    );
  }

  /// 组头：组名＋站数＋整组勾选（全勾才算勾，点一下整组
  /// 开/关）。组别由适配器自描述自动归（panSiteGroupOf），
  /// 新加的站自动进组，这里不维护任何人工名单。
  Widget _groupHeader(PanSiteGroup group) {
    final specs = panGroupedSiteSpecs()[group.id]!;
    if (specs.isEmpty) return const SizedBox.shrink();
    final allEnabled = specs.every(
      (spec) => _settings.enabledSites.contains(spec.id),
    );
    return CheckboxListTile(
      key: ValueKey('pan-setting-group-${group.id}'),
      title: Text(
        '${group.label}（${specs.length} 站）',
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      value: allEnabled,
      onChanged: (v) {
        final next = Set<String>.from(_settings.enabledSites);
        if (v ?? false) {
          next.addAll(specs.map((spec) => spec.id));
        } else {
          next.removeAll(specs.map((spec) => spec.id));
        }
        _apply(_settings.copyWith(enabledSites: next));
      },
    );
  }

  Widget _siteTile(PanScrapeSiteSpec spec) {
    final enabled = _settings.enabledSites.contains(spec.id);
    final cross = panSiteCrossGroupsOf(spec);
    final subtitleParts = [
      if (cross.isNotEmpty) '兼属：${cross.join('、')}',
      if (spec.note.isNotEmpty) spec.note,
    ];
    return CheckboxListTile(
      key: ValueKey('pan-setting-site-${spec.id}'),
      title: Text(spec.name),
      subtitle: subtitleParts.isEmpty ? null : Text(subtitleParts.join('；')),
      value: enabled,
      onChanged: (v) {
        final next = Set<String>.from(_settings.enabledSites);
        if (v ?? false) {
          next.add(spec.id);
        } else {
          next.remove(spec.id);
        }
        _apply(_settings.copyWith(enabledSites: next));
      },
    );
  }

  Widget _chainTile(String chainKey, List<String> chain) {
    return ExpansionTile(
      key: ValueKey('pan-setting-chain-$chainKey'),
      title: Text(_chainLabels[chainKey] ?? chainKey),
      children: [
        for (var i = 0; i < chain.length; i++)
          ListTile(
            key: ValueKey('pan-setting-chain-$chainKey-${chain[i]}'),
            dense: true,
            title: Text(
              '${i + 1}. ${panScrapeSiteSpecs[chain[i]]?.name ?? chain[i]}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_upward, size: 18),
                  onPressed: i == 0 ? null : () => _move(chainKey, i, -1),
                ),
                IconButton(
                  icon: const Icon(Icons.arrow_downward, size: 18),
                  onPressed: i == chain.length - 1
                      ? null
                      : () => _move(chainKey, i, 1),
                ),
              ],
            ),
          ),
      ],
    );
  }

  void _move(String chainKey, int index, int delta) {
    final chains = {
      for (final entry in _settings.chains.entries)
        entry.key: List<String>.from(entry.value),
    };
    final list = chains[chainKey]!;
    final target = index + delta;
    if (target < 0 || target >= list.length) return;
    final item = list.removeAt(index);
    list.insert(target, item);
    _apply(_settings.copyWith(chains: chains));
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
      ),
    );
  }
}
