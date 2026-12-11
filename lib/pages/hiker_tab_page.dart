import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hiker/haikuo_program.dart';
import '../hiker/haikuo_store.dart';
import '../hiker/hiker_sites.dart';
import '../widgets/site_import_flow.dart';

/// 海阔页签刷新请求：壳层切到海阔页签时 +1（见 main.dart 的
/// `_selectTab`），本页监听到即重读仓库。规则可能在别的页签或
/// 全局剪贴板导入里刚入库，IndexedStack 常驻的本页不会自己重建，
/// 必须由切签动作推一把；回前台时本页自己也刷一次（见
/// `didChangeAppLifecycleState`）。
final ValueNotifier<int> hikerTabRefreshRequests = ValueNotifier<int>(0);

/// 海阔引擎独立页签（2026-12-11，用户令：照官方海阔 APP，海阔
/// 小程序单独一个页签，不走站点列表）。
///
/// 列表 = 仓库里全部规则：内置规则与用户导入的规则都在这里，
/// 不再进影视区站点列表。点一条打开规则运行页（`openHikerSite`，
/// 规则作者排版的 WebView 页）；右上角「导入」走导入分流框的
/// 海阔一路（文件/口令/链接）；长按…菜单可分享口令、导出文件、
/// 删除规则。剪贴板口令导入仍由全局 `HaikuoClipboardMonitor`
/// 在回前台/冷启时弹窗，本页回前台时刷新列表把它收进来。
class HikerTabPage extends StatefulWidget {
  const HikerTabPage({super.key, this.store});

  /// 测试注入用仓库；生产走全局 [haikuoStore]。
  final HaikuoStore? store;

  @override
  State<HikerTabPage> createState() => _HikerTabPageState();
}

class _HikerTabPageState extends State<HikerTabPage>
    with WidgetsBindingObserver {
  List<HaikuoProgram> _programs = [];
  bool _loading = true;
  int _seenRefreshRequest = hikerTabRefreshRequests.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    hikerTabRefreshRequests.addListener(_onRefreshRequested);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    hikerTabRefreshRequests.removeListener(_onRefreshRequested);
    super.dispose();
  }

  void _onRefreshRequested() {
    if (hikerTabRefreshRequests.value != _seenRefreshRequest) {
      _seenRefreshRequest = hikerTabRefreshRequests.value;
      unawaited(_refresh());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // 全局剪贴板导入可能刚在回前台的弹窗里入库：先刷一次，
    // 2 秒后再补刷一次，盖住导入弹窗关掉的时差。
    unawaited(_refresh());
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    List<HaikuoProgram> programs;
    try {
      programs = await (widget.store ?? haikuoStore).list();
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      return;
    }
    if (!mounted) return;
    setState(() {
      _programs = programs;
      _loading = false;
    });
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _import() async {
    final result = await runSiteImportFlow(
      context,
      includeHikerRoute: true,
    );
    if (!mounted) return;
    await _refresh();
    if (!mounted) return;
    final hikerCount = result.importedSiteIds
        .where(isHikerSiteId)
        .length;
    if (hikerCount > 0) {
      _snack('已导入 $hikerCount 条海阔规则');
    }
  }

  Future<void> _share(HaikuoProgram program) async {
    final siteId = hikerSiteIdOf(program);
    final code = await hikerCloudShareCodeForSite(siteId, store: widget.store);
    if (!mounted) return;
    if (code == null) {
      _snack('分享失败：取不到这条规则');
      return;
    }
    await Clipboard.setData(ClipboardData(text: code.text));
    if (!mounted) return;
    _snack(code.shortForm ? '海阔口令已复制（云短码）' : '海阔口令已复制');
  }

  Future<void> _export(HaikuoProgram program) async {
    final message = await exportHikerRuleFile(
      hikerSiteIdOf(program),
      store: widget.store,
    );
    if (message != null) _snack(message);
  }

  Future<void> _delete(HaikuoProgram program) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除「${program.name}」？'),
        content: const Text('这条海阔规则会从仓库里删掉，删了找不回来。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await uninstallHikerSite(
      hikerSiteIdOf(program),
      store: widget.store,
    );
    if (!mounted) return;
    await _refresh();
    if (mounted) _snack(ok ? '已删除「${program.name}」' : '删除失败');
  }

  String _subtitle(HaikuoProgram program) {
    final parts = <String>[
      if (program.author.isNotEmpty) program.author,
      if (program.version.isNotEmpty) 'v${program.version}',
      if (program.ruleType.isNotEmpty) program.ruleType,
    ];
    if (parts.isEmpty && program.description.isNotEmpty) {
      return program.description;
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('海阔'),
        actions: [
          IconButton(
            key: const ValueKey('hiker-tab-refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () => unawaited(_refresh()),
          ),
          IconButton(
            key: const ValueKey('hiker-tab-import'),
            icon: const Icon(Icons.file_download_outlined),
            tooltip: '导入规则',
            onPressed: _import,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _programs.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.grid_view_outlined, size: 48),
                    const SizedBox(height: 16),
                    const Text(
                      '还没有海阔规则',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '导入官方海阔小程序规则，在这里打开',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _import,
                      icon: const Icon(Icons.file_download_outlined),
                      label: const Text('导入规则'),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView.builder(
                itemCount: _programs.length,
                itemBuilder: (context, index) {
                  final program = _programs[index];
                  final subtitle = _subtitle(program);
                  return ListTile(
                    key: ValueKey('hiker-rule-${program.id}'),
                    leading: const CircleAvatar(
                      child: Icon(Icons.grid_view_outlined, size: 20),
                    ),
                    title: Text(program.name),
                    subtitle: subtitle.isEmpty ? null : Text(subtitle),
                    trailing: PopupMenuButton<String>(
                      key: ValueKey('hiker-rule-menu-${program.id}'),
                      onSelected: (value) {
                        switch (value) {
                          case 'share':
                            unawaited(_share(program));
                          case 'export':
                            unawaited(_export(program));
                          case 'delete':
                            unawaited(_delete(program));
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'share',
                          child: Text('分享口令'),
                        ),
                        PopupMenuItem(
                          value: 'export',
                          child: Text('导出规则文件'),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text('删除'),
                        ),
                      ],
                    ),
                    onTap: () => unawaited(
                      openHikerSite(
                        context,
                        hikerSiteIdOf(program),
                        store: widget.store,
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}
