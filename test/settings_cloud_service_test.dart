// 设置里云服务入口（2026-12-10 服务中心清理）：服务中心页与底栏
// 「服务」页签全部去掉，8 张卡里只有云服务有用，移到设置「数据」
// 类，点进去就是原来的云服务页（CloudDriveScreen）。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_drive_screen.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    themeModeNotifier.value = ThemeMode.light;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  testWidgets('设置「数据」类里有云服务行，点进去是云服务页', (tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.text('云服务'), findsOneWidget);
    expect(find.text('WebDAV / 115 等云盘'), findsOneWidget);

    await tester.tap(find.text('云服务'));
    await tester.pumpAndSettle();
    expect(find.byType(CloudDriveScreen), findsOneWidget);
  });
}
