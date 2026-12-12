import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/xp/minimized_windows.dart';
import 'package:fqapp/widgets/xp/xp_dialog_shell.dart';

void main() {
  testWidgets('弹窗最小化收成右下角浮条，点条恢复', (tester) async {
    final controller = MinimizedWindowsController();
    // 用全局单例登记，宿主注入同一 controller 时需一致：
    // 这里直接测全局单例 + 宿主缺省。
    minimizedWindows.remove('test-win');
    await tester.pumpWidget(
      MaterialApp(
        home: MinimizedWindowsHost(
          child: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const XpDialogShell(
                    title: '站点库',
                    minimizeId: 'test-win',
                    child: SizedBox(width: 200, height: 100, child: Text('内容')),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('内容'), findsOneWidget);
    // 点标题栏最小化键（XpCaptionButton 无 key，找标题栏右侧第一键）
    await tester.tap(find.byKey(const ValueKey('xp-dialog-minimize')));
    await tester.pumpAndSettle();
    expect(find.text('内容'), findsNothing);
    expect(
      find.byKey(const ValueKey('minimized-window-bar-test-win')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('minimized-window-bar-test-win')),
    );
    await tester.pumpAndSettle();
    expect(find.text('内容'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('minimized-window-bar-test-win')),
      findsNothing,
    );
    expect(controller.entries, isEmpty);
  });

  test('同 id 重复最小化只留一条，恢复后清掉', () {
    final controller = MinimizedWindowsController();
    var restored = 0;
    controller.add(
      MinimizedWindowEntry(
        id: 'a',
        title: '甲',
        onRestore: () => restored++,
      ),
    );
    controller.add(
      MinimizedWindowEntry(
        id: 'a',
        title: '甲2',
        onRestore: () => restored++,
      ),
    );
    expect(controller.entries.length, 1);
    expect(controller.entries.single.title, '甲2');
    controller.restore(controller.entries.single);
    expect(restored, 1);
    expect(controller.entries, isEmpty);
  });
}
