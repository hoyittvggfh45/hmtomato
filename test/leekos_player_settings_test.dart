import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/leekos_player_settings_page.dart';
import 'package:fqapp/services/leekos_player_prefs.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LeekosPlayerPrefs.resetForTest();
    PlayerMenuPreferences.resetForTest();
    PlayerPreferences.resetKernelForTest();
    PlayerPreferences.resetFloatingWindowForTest();
    // 悬浮窗权限查询走原生通道并带 10 秒超时计时器：测试里 mock 通道
    // 立即返回，否则计时器挂起导致测试后置断言失败（见 native_player_test
    // 的同款 mock 口径）。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('fqapp/native_player'), (
          call,
        ) async {
          if (call.method == 'canDrawOverlays') return false;
          if (call.method == 'requestOverlayPermission') return false;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          null,
        );
    LeekosPlayerPrefs.resetForTest();
    PlayerMenuPreferences.resetForTest();
    PlayerPreferences.resetKernelForTest();
    PlayerPreferences.resetFloatingWindowForTest();
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      const MaterialApp(home: LeekosPlayerSettingsPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('播放设置页五区齐全，IJK 不可选且写明未接入', (tester) async {
    await pumpSettings(tester);
    expect(find.text('播放内核'), findsOneWidget);
    expect(find.text('EXO'), findsOneWidget);
    expect(find.text('MPV'), findsOneWidget);
    expect(find.text('MDK'), findsOneWidget);
    expect(find.text('IJK（未接入）'), findsOneWidget);
    expect(find.textContaining('壳内无 IJK 播放器实现'), findsOneWidget);
    expect(find.text('悬浮窗模式'), findsOneWidget);
    expect(find.text('应用外悬浮权限'), findsOneWidget);
    expect(find.text('后台播放'), findsOneWidget);
    expect(find.text('应用内悬浮'), findsOneWidget);
    expect(find.text('应用外悬浮'), findsOneWidget);
    expect(find.text('形态和大小'), findsOneWidget);
    expect(find.text('悬浮窗'), findsOneWidget);
    expect(find.text('悬浮球'), findsOneWidget);
    expect(find.text('分类开关'), findsOneWidget);
    for (final label in ['点播', '直播', '短剧', '音乐', '小说', '漫画', '网页']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('字幕'), findsOneWidget);
    expect(find.text('启用字幕'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(find.text('背景不透明度'), findsOneWidget);
    expect(find.text('距底部位置'), findsOneWidget);
  });

  testWidgets('分类开关可关，落盘到 leekos 键', (tester) async {
    await pumpSettings(tester);
    final liveSwitch = tester.widget<SwitchListTile>(
      find.ancestor(of: find.text('直播'), matching: find.byType(SwitchListTile)),
    );
    expect(liveSwitch.value, isTrue);
    await tester.tap(find.text('直播'));
    await tester.pumpAndSettle();
    final raw = await SharedPreferences.getInstance();
    expect(raw.getBool('leekos_category_live'), isFalse);
  });
}
