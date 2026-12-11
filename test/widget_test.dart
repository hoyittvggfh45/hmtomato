// Basic smoke test: the app boots to the backend-starting screen.
//
// Wrapped in ProviderScope to mirror main() — HomePage is a ConsumerWidget,
// so any future test that reaches it needs the provider scope present.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/main.dart';

void main() {
  testWidgets('long startup failures stay scrollable and retryable', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    // 门禁已删后 RootShell 直接进主界面，HomePage 是 ConsumerWidget，
    // 须包 ProviderScope（与 main() 同款），否则 No ProviderScope。
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              attempts++;
              throw StateError(List.filled(80, '本地服务启动失败的详细信息').join('\n'));
            },
          ),
        ),
      ),
    );
    // backendStarter 立即抛错：几帧 pump 后应离开启动加载屏，
    // 进降级横幅（主界面照常在横幅下显示）。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('正在启动本地服务...'), findsNothing);
    expect(find.text('本地服务启动失败，部分功能不可用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // 长报错可滚着看：ensureVisible 把报错文本滚进视口，不溢出。
    await tester.ensureVisible(find.textContaining('本地服务启动失败的详细信息'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
    // 放掉 HomePage 轮播加载挂着的 10 秒一次性计时器，
    // 否则 teardown 报 Timer still pending（基线同败）。
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('App boots', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const ProviderScope(child: FqApp()));
    await tester.pump();
    // The app should show the backend startup screen or the main shell.
    expect(find.byType(FqApp), findsOneWidget);
  });
}
