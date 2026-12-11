import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hiker/haikuo_program.dart';
import '../hiker/haikuo_store.dart';
import '../hiker/hiker_sites.dart';
import '../pages/fav_dashboard_page.dart';
import '../widgets/site_import_flow.dart';

/// 小程序页签刷新请求：壳层切到小程序页签时 +1（见 main.dart 的
/// `_selectTab`），本页监听到即重读仓库。规则可能在别的页签或
/// 全局剪贴板导入里刚入库，IndexedStack 常驻的本页不会自己重建，
/// 必须由切签动作推一把；回前台时本页自己也刷一次（见
/// `didChangeAppLifecycleState`）。
final ValueNotifier<int> hikerTabRefreshRequests = ValueNotifier<int>(0);

/// 小程序页签（2026-12-11，用户令：照官方海阔 APP，海阔
/// 小程序单独一个页签，不走站点列表；2026-12-11 晚，用户令：
/// 页签改名「小程序」，版式按别人家程序录屏里的小程序页落）。
///
/// 网格 = 仓库里全部规则：内置规则与用户导入的规则都在这里，
/// 不再进影视区站点列表。顶部一张工具卡：标题「小程序」＋搜索、
/// 筛选图标，下面一行「历史 / 收藏 / 编辑 / ＋」按钮，再加
/// 「全部」分类胶囊；卡片每行 3 个，圆角矩形、彩色图标＋站名。
/// 点卡片打开规则运行页（`openHikerSite`，规则作者排版的
/// WebView 页）；长按卡片打开菜单（分享口令、导出规则文件、
/// 删除规则）；「＋」只走导入海阔规则一路（选文件、粘贴口令或
/// 填链接），不带影视区站点列表那套。剪贴板口令导入仍由全局
/// `HaikuoClipboardMonitor` 在回前台/冷启时弹窗，本页回前台时
/// 刷新列表把它收进来。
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

  /// 页内搜索：只搜规则名与作者，不动仓库。
  String _query = '';
  bool _searching = false;
  final _searchController = TextEditingController();

  /// 排序：default 入库顺序、name 按名称、recent 最近导入在前。
  String _sortMode = 'default';

  /// 分类胶囊：'全部' 或一条规则自带的 ruleType。
  String _selectedCategory = '全部';

  /// 编辑态：卡片右上角出现删除角标，点卡片即删（先弹窗确认）。
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    hikerTabRefreshRequests.addListener(_onRefreshRequested);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _searchController.dispose();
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

  /// 「＋」：只走导入海阔规则一路（选文件/粘贴口令/填链接），
  /// 不带影视区站点列表的导入本地文件、绑定文件夹、远程配置。
  Future<void> _import() async {
    final result = await runHikerOnlyImportFlow(
      context,
      storeOverride: widget.store,
    );
    if (!mounted) return;
    await _refresh();
    if (!mounted) return;
    final hikerCount = result.importedSiteIds
        .where(isHikerSiteId)
        .length;
    if (hikerCount > 0) {
      _snack('已导入 $hikerCount 条小程序规则');
    }
  }

  /// 历史：壳里没有独立的观看历史列表页，接现有收藏与观影大屏
  /// 的「观影数据」页签（读既有播放历史 + readTime 日桶）。
  void _openHistory() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const FavDashboardPage(initialTab: 2)));
  }

  /// 收藏：现有收藏与观影大屏的「收藏」页签。
  void _openFavorites() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const FavDashboardPage(initialTab: 0)));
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
        content: const Text('这条小程序规则会从仓库里删掉，删了找不回来。'),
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

  void _onMenuSelected(HaikuoProgram program, String value) {
    switch (value) {
      case 'share':
        unawaited(_share(program));
      case 'export':
        unawaited(_export(program));
      case 'delete':
        unawaited(_delete(program));
    }
  }

  /// 分类胶囊：'全部' ＋仓库里实际出现的 ruleType，不编假分类。
  List<String> get _categories {
    final types = <String>{
      for (final program in _programs)
        if (program.ruleType.isNotEmpty) program.ruleType,
    }.toList()
      ..sort();
    return ['全部', ...types];
  }

  /// 当前过滤＋排序后的规则：分类胶囊 → 页内搜索 → 排序。
  List<HaikuoProgram> get _visiblePrograms {
    final query = _query.trim().toLowerCase();
    var list = _programs.where((program) {
      if (_selectedCategory != '全部' &&
          program.ruleType != _selectedCategory) {
        return false;
      }
      if (query.isEmpty) return true;
      return program.name.toLowerCase().contains(query) ||
          program.author.toLowerCase().contains(query);
    }).toList();
    switch (_sortMode) {
      case 'name':
        list.sort((a, b) => a.name.compareTo(b.name));
      case 'recent':
        list.sort((a, b) {
          final at = a.importedAt;
          final bt = b.importedAt;
          if (at == null && bt == null) return 0;
          if (at == null) return 1;
          if (bt == null) return -1;
          return bt.compareTo(at);
        });
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _programs.isEmpty
          ? _emptyState()
          : RefreshIndicator(
              onRefresh: _refresh,
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(child: _headerCard(scheme)),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            // 横向圆角卡片：图标＋站名。
                            childAspectRatio: 1.7,
                          ),
                      itemCount: _visiblePrograms.length,
                      itemBuilder: (context, index) {
                        final program = _visiblePrograms[index];
                        return _MiniAppCard(
                          key: ValueKey('hiker-rule-${program.id}'),
                          program: program,
                          editing: _editing,
                          onTap: _editing
                              ? () => unawaited(_delete(program))
                              : () => unawaited(
                                  openHikerSite(
                                    context,
                                    hikerSiteIdOf(program),
                                    store: widget.store,
                                  ),
                                ),
                          onMenuSelected: (value) =>
                              _onMenuSelected(program, value),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  /// 顶部工具卡：标题＋搜索/筛选，下面一行历史/收藏/编辑/＋，
  /// 再加分类胶囊。照录屏里那家小程序页的样子落。
  Widget _headerCard(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(20),
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '小程序',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                IconButton(
                  key: const ValueKey('miniapp-search'),
                  icon: const Icon(Icons.search),
                  tooltip: '搜索小程序',
                  onPressed: () {
                    setState(() {
                      _searching = !_searching;
                      if (!_searching) {
                        _query = '';
                        _searchController.clear();
                      }
                    });
                  },
                ),
                PopupMenuButton<String>(
                  key: const ValueKey('miniapp-filter'),
                  icon: const Icon(Icons.filter_list),
                  tooltip: '排序',
                  onSelected: (value) =>
                      setState(() => _sortMode = value),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'default', child: Text('默认顺序')),
                    PopupMenuItem(value: 'name', child: Text('按名称排序')),
                    PopupMenuItem(
                      value: 'recent',
                      child: Text('最近导入在前'),
                    ),
                  ],
                ),
              ],
            ),
            if (_searching) ...[
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('miniapp-search-field'),
                controller: _searchController,
                autofocus: true,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  hintText: '搜小程序名称、作者',
                  hintStyle: const TextStyle(fontSize: 13),
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  ),
                  border: const OutlineInputBorder(),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                _headerPillButton(
                  key: const ValueKey('miniapp-history'),
                  label: '历史',
                  icon: Icons.history,
                  onPressed: _openHistory,
                ),
                const SizedBox(width: 8),
                _headerPillButton(
                  key: const ValueKey('miniapp-favorites'),
                  label: '收藏',
                  icon: Icons.star_border,
                  onPressed: _openFavorites,
                ),
                const SizedBox(width: 8),
                _headerPillButton(
                  key: const ValueKey('miniapp-edit'),
                  label: _editing ? '完成' : '编辑',
                  icon: Icons.edit_outlined,
                  onPressed: () => setState(() => _editing = !_editing),
                ),
                const Spacer(),
                IconButton.filled(
                  key: const ValueKey('miniapp-add'),
                  icon: const Icon(Icons.add),
                  tooltip: '导入小程序规则',
                  onPressed: _import,
                ),
              ],
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final category in _categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _CategoryChip(
                        key: ValueKey('miniapp-category-$category'),
                        label: category,
                        selected: _selectedCategory == category,
                        onTap: () =>
                            setState(() => _selectedCategory = category),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerPillButton({
    required Key key,
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return OutlinedButton.icon(
      key: key,
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontSize: 13)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.grid_view_outlined, size: 48),
            const SizedBox(height: 16),
            const Text(
              '还没有小程序规则',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              '导入官方海阔小程序规则，在这里打开',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('miniapp-add-empty'),
              onPressed: _import,
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('导入规则'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 分类胶囊：选中填底色，未选中描边。
class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? scheme.primaryContainer : scheme.outline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            color: selected ? scheme.onPrimaryContainer : null,
          ),
        ),
      ),
    );
  }
}

/// 小程序卡片：横向圆角矩形，彩色图标在左、站名在右（照录屏里
/// 那家的小程序卡片样子）。点卡片进规则运行页；长按卡片打开
/// 菜单（分享口令、导出规则文件、删除）；编辑态点卡片即删。
class _MiniAppCard extends StatefulWidget {
  const _MiniAppCard({
    super.key,
    required this.program,
    required this.editing,
    required this.onTap,
    required this.onMenuSelected,
  });

  final HaikuoProgram program;
  final bool editing;
  final VoidCallback onTap;
  final ValueChanged<String> onMenuSelected;

  @override
  State<_MiniAppCard> createState() => _MiniAppCardState();
}

class _MiniAppCardState extends State<_MiniAppCard> {
  final _menuKey = GlobalKey<PopupMenuButtonState<String>>();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        InkWell(
          key: ValueKey('hiker-rule-tap-${widget.program.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: widget.onTap,
          onLongPress: () => _menuKey.currentState?.showButtonMenu(),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Theme.of(
                    context,
                  ).shadowColor.withValues(alpha: 0.12),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                _SiteIcon(program: widget.program, size: 40),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.program.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // 长按菜单的锚点：不占视觉位置，只给长按开菜单用。
        Positioned(
          right: 0,
          bottom: 0,
          child: SizedBox(
            width: 1,
            height: 1,
            child: PopupMenuButton<String>(
              key: _menuKey,
              padding: EdgeInsets.zero,
              iconSize: 1,
              icon: const SizedBox.shrink(),
              onSelected: widget.onMenuSelected,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'share', child: Text('分享口令')),
                PopupMenuItem(value: 'export', child: Text('导出规则文件')),
                PopupMenuItem(value: 'delete', child: Text('删除')),
              ],
            ),
          ),
        ),
        if (widget.editing)
          Positioned(
            top: -6,
            right: -6,
            child: Container(
              width: 22,
              height: 22,
              decoration: const BoxDecoration(
                color: Colors.red,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: const Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
      ],
    );
  }
}

/// 站点图标：规则自带 data: 图标优先，其次站点 favicon，
/// 都没有回落首字色块，绝不编一个假图。
class _SiteIcon extends StatelessWidget {
  const _SiteIcon({required this.program, this.size = 56});

  final HaikuoProgram program;
  final double size;

  static const _fallbackColors = <Color>[
    Color(0xFF7C4DFF),
    Color(0xFF00ACC1),
    Color(0xFF8D6E63),
    Color(0xFF43A047),
    Color(0xFFEF6C00),
    Color(0xFF5C6BC0),
    Color(0xFFEC407A),
    Color(0xFF00897B),
  ];

  @override
  Widget build(BuildContext context) {
    final dataBytes = haikuoDataIconBytes(program.icon);
    if (dataBytes != null) {
      return _iconClip(
        Image.memory(dataBytes, width: size, height: size, fit: BoxFit.cover),
      );
    }
    final favicon = haikuoFaviconUrl(program);
    if (favicon != null) {
      return _iconClip(
        Image.network(
          favicon,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _fallbackBlock(),
        ),
      );
    }
    return _fallbackBlock();
  }

  Widget _iconClip(Widget child) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: child,
    );
  }

  Widget _fallbackBlock() {
    final name = program.name.trim();
    final first = name.isEmpty ? '小' : name.characters.first;
    final color =
        _fallbackColors[name.hashCode.abs() % _fallbackColors.length];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: Text(
        first,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }
}
