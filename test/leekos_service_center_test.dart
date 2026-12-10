import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/service_center_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpServiceCenter(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const MaterialApp(home: ServiceCenterPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('服务中心 8 卡齐全，待接入三卡带角标', (tester) async {
    await pumpServiceCenter(tester);
    for (final title in [
      'TMDB',
      '下载服务',
      '工具箱',
      '素材服务',
      '弹幕服务',
      '云服务',
      '本地服务',
      '源管理',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('待接入'), findsNWidgets(3));
    expect(find.text('运行时、下载、云端与工具，长按卡片可拖动排序'), findsOneWidget);
  });

  testWidgets('点工具箱进待接入空态页，写明原因不假装有功能', (tester) async {
    await pumpServiceCenter(tester);
    await tester.tap(find.text('工具箱'));
    await tester.pumpAndSettle();
    expect(find.text('工具箱待接入'), findsOneWidget);
    expect(find.textContaining('工具箱待接入：壳内暂无生活服务小工具集合'), findsOneWidget);
  });

  testWidgets('点 TMDB 进说明页，给搜片入口', (tester) async {
    await pumpServiceCenter(tester);
    await tester.tap(find.text('TMDB'));
    await tester.pumpAndSettle();
    expect(find.text('TMDB 元数据'), findsWidgets);
    expect(find.text('去搜索影片'), findsOneWidget);
    expect(find.textContaining('没有独立的 TMDB 查询页'), findsOneWidget);
  });

  testWidgets('内容页入口三项齐全', (tester) async {
    await pumpServiceCenter(tester);
    expect(find.text('发现'), findsOneWidget);
    expect(find.text('片库'), findsOneWidget);
    expect(find.text('漫画'), findsOneWidget);
    expect(find.text('悬浮小窗演示'), findsOneWidget);
  });
}
