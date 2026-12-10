import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/widgets/leekos_floating_demo.dart';

void main() {
  testWidgets('控制器 show/hide 控制小窗显隐，点 × 关闭', (tester) async {
    final controller = LeekosFloatingDemoController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LeekosFloatingDemoHost(
            controller: controller,
            child: const Text('页面内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('小窗演示 · 示例画面'), findsNothing);

    controller.show();
    await tester.pumpAndSettle();
    expect(find.text('小窗演示 · 示例画面'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭小窗'));
    await tester.pumpAndSettle();
    expect(find.text('小窗演示 · 示例画面'), findsNothing);
    expect(controller.visible, isFalse);
  });

  testWidgets('无悬浮窗权限时明示不可用，不静默失败', (tester) async {
    final controller = LeekosFloatingDemoController(
      canDrawOverlays: () async => false,
      requestOverlayPermission: () async => false,
    );
    addTearDown(controller.dispose);
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return LeekosFloatingDemoHost(
                controller: controller,
                child: const Text('页面内容'),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await controller.requestShow(hostContext);
    await tester.pumpAndSettle();
    expect(find.text('未授予悬浮窗权限：应用外小窗不可用，当前仅应用内演示'), findsOneWidget);
    // 应用内演示窗照常打开。
    expect(find.text('小窗演示 · 示例画面'), findsOneWidget);
  });

  testWidgets('已授予权限时不弹提示，直接开窗', (tester) async {
    final controller = LeekosFloatingDemoController(
      canDrawOverlays: () async => true,
    );
    addTearDown(controller.dispose);
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return LeekosFloatingDemoHost(
                controller: controller,
                child: const Text('页面内容'),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await controller.requestShow(hostContext);
    await tester.pumpAndSettle();
    expect(find.text('未授予悬浮窗权限：应用外小窗不可用，当前仅应用内演示'), findsNothing);
    expect(find.text('小窗演示 · 示例画面'), findsOneWidget);
  });
}
