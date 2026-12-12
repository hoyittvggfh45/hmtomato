import 'package:flutter/material.dart';

import 'xp_window_kit.dart';

/// 通用弹窗最小化（2026-12-12 用户令）：点标题栏「─」收起成
/// 右下角悬浮小条（照导入数据库迷你条形态），后台任务继续跑，
/// 点小条恢复原弹窗。检测/离线/导入/站点库同口径。
class MinimizedWindowEntry {
  MinimizedWindowEntry({
    required this.id,
    required this.title,
    required this.onRestore,
    this.labelListenable,
    this.labelBuilder,
  });

  final String id;
  final String title;
  final VoidCallback onRestore;

  /// 进度等动态标签：[labelListenable] 变化时重画，文本由
  /// [labelBuilder] 给；缺省只显标题。
  final Listenable? labelListenable;
  final String Function()? labelBuilder;

  String get label => labelBuilder?.call() ?? title;
}

class MinimizedWindowsController extends ChangeNotifier {
  final List<MinimizedWindowEntry> _entries = [];

  List<MinimizedWindowEntry> get entries => List.unmodifiable(_entries);

  /// 同 id 只留一条（重复最小化不叠条）。
  void add(MinimizedWindowEntry entry) {
    _entries.removeWhere((e) => e.id == entry.id);
    _entries.add(entry);
    notifyListeners();
  }

  void remove(String id) {
    final before = _entries.length;
    _entries.removeWhere((e) => e.id == id);
    if (_entries.length != before) notifyListeners();
  }

  void restore(MinimizedWindowEntry entry) {
    remove(entry.id);
    entry.onRestore();
  }
}

/// 全 App 共用一份。
final MinimizedWindowsController minimizedWindows =
    MinimizedWindowsController();

/// 全局悬浮小条宿主：包在 App 最外层（与导入迷你条同层），
/// 最小化的窗在右下角浮条，点开恢复；可关掉浮条（不恢复）。
class MinimizedWindowsHost extends StatelessWidget {
  const MinimizedWindowsHost({
    super.key,
    required this.child,
    this.controller,
  });

  final Widget child;
  final MinimizedWindowsController? controller;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? minimizedWindows;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final entries = ctrl.entries;
        return Stack(
          children: [
            child,
            if (entries.isNotEmpty)
              Positioned(
                right: 12,
                // 导入迷你条（bottom+84）之上叠放，不压导航条。
                bottom: MediaQuery.paddingOf(context).bottom + 140,
                child: SafeArea(
                  top: false,
                  left: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final entry in entries)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: _MinimizedBar(
                            entry: entry,
                            onOpen: () => ctrl.restore(entry),
                            onDismiss: () => ctrl.remove(entry.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MinimizedBar extends StatelessWidget {
  const _MinimizedBar({
    required this.entry,
    required this.onOpen,
    required this.onDismiss,
  });

  final MinimizedWindowEntry entry;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    Widget bar() => Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        gradient: XpPalette.titleGradient,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: XpPalette.frameBlue, width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              entry.label,
              key: ValueKey('minimized-window-label-${entry.id}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0x33FFFFFF),
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: const Color(0x88FFFFFF)),
            ),
            child: const Text(
              '打开',
              style: TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
          GestureDetector(
            key: ValueKey('minimized-window-dismiss-${entry.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
            child: const Padding(
              padding: EdgeInsets.fromLTRB(8, 2, 4, 2),
              child: Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
        ],
      ),
    );
    final listenable = entry.labelListenable;
    return Semantics(
      button: true,
      label: '${entry.label}，点开恢复',
      child: GestureDetector(
        key: ValueKey('minimized-window-bar-${entry.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: listenable == null
              ? bar()
              : ListenableBuilder(
                  listenable: listenable,
                  builder: (context, _) => bar(),
                ),
        ),
      ),
    );
  }
}

/// 把当前弹窗最小化：登记悬浮条后关窗，点条用 [restoreBuilder]
/// 把弹窗重新弹回来（根导航， 切页签也能恢复）。
void minimizeCurrentDialog(
  BuildContext context, {
  required String id,
  required String title,
  required WidgetBuilder restoreBuilder,
  Listenable? labelListenable,
  String Function()? labelBuilder,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  minimizedWindows.add(
    MinimizedWindowEntry(
      id: id,
      title: title,
      labelListenable: labelListenable,
      labelBuilder: labelBuilder,
      onRestore: () {
        final navContext = navigator.context;
        showDialog<void>(context: navContext, builder: restoreBuilder);
      },
    ),
  );
  Navigator.of(context).maybePop();
}
