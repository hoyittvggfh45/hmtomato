import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/api_service_page.dart';
import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/home/home_back_button.dart';
import 'package:fqapp/widgets/series_detail/moyi_detail_theme.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

/// 设置与「我的」这一组的视觉收敛：分类行、尾部值、清空确认、接口页状态
/// 全部走 moyi 深底值 / settings 组件；墨水屏目前仍走魔蚁深底（纯黑白
/// 退化未做，见下面墨水屏用例的注释），不要按旧 HomePalette 浅色板断言。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
  });

  Future<void> pumpSettings(WidgetTester tester, {bool eink = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, einkMode: eink),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder rowOf(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(SettingsRow));

  // 设置页已按魔蚁设计全走深紫底：图标砖、图标、尾部值都用 moyi 值，
  // 不再走 HomePalette 浅色板（旧断言已随魔蚁化失效）。
  testWidgets('设置首页分类行统一使用 moyi 图标砖，尾部值用 moyi 次要字', (tester) async {
    await pumpSettings(tester);

    // 设置首页现 15 个分类行（直播批加「直播设置」时已变 11 但此处
    // 没跟改、B8 再加「关于」变 12；播放器内嵌改造批按用户令摘除
    // 「直播设置」整类、播放设置收进播放器内嵌菜单，变 11；
    // 2026-12-10 设置分类重排（1280）新增「播放」「字幕」「内容」三类，
    // 变 14；内置代理一期再加「网络」分类，变 15）。
    expect(find.byType(SettingsRow), findsNWidgets(15));
    final tile = tester.widget<Container>(
      find.descendant(of: rowOf('外观'), matching: find.byType(Container)).first,
    );
    expect(
      (tile.decoration! as BoxDecoration).color,
      moyiSheetCardFill,
    );
    final icon = tester.widget<Icon>(
      find.descendant(of: rowOf('外观'), matching: find.byType(Icon)).first,
    );
    expect(icon.color, moyiGold);

    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    final value = tester.widget<Text>(find.text('浅色'));
    expect(value.style?.color, moyiMutedOnDark);
  });

  // 墨水屏现状：设置页仍走魔蚁深底（MoyiPageBackground 无墨水屏分支），
  // 故图标砖、图标、尾部值与浅色模式一致走 moyi 值；纯黑白退化是未做
  // 的设计缺口（见收尾备注），不在本轮改——不要把断言改回白底黑字，
  // 那在深紫底上不可读。
  testWidgets('墨水屏下分类图标砖、图标、尾部值与浅色模式一致走 moyi 值', (tester) async {
    einkModeNotifier.value = true;
    await pumpSettings(tester, eink: true);

    final tile = tester.widget<Container>(
      find.descendant(of: rowOf('外观'), matching: find.byType(Container)).first,
    );
    expect((tile.decoration! as BoxDecoration).color, moyiSheetCardFill);
    final icon = tester.widget<Icon>(
      find.descendant(of: rowOf('外观'), matching: find.byType(Icon)).first,
    );
    expect(icon.color, moyiGold);

    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    // 墨水屏优先级最高，主题模式的尾部值显示「墨水屏」。
    expect(
      tester.widget<Text>(find.text('墨水屏')).style?.color,
      moyiMutedOnDark,
    );
  });

  testWidgets('清空历史使用破坏性确认框，确认键不再是红色文字按钮', (tester) async {
    await pumpSettings(tester);
    // 「数据」行在 800×600 默认画布下位于 y=609，落在视口外，直接 tap
    // 点不到（38h：tap 落点 Offset(97.3, 609.0) 超出视口）；先滚进视口再点。
    // ensureVisible 只改滚动偏移，几何要 pump 一帧才更新，不 pump 的话
    // tap 仍按旧坐标 609 去点（实测）。
    await tester.ensureVisible(find.text('数据'));
    await tester.pump();
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空历史'));
    await tester.pumpAndSettle();

    expect(find.byType(XpAlertDialog), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '清空'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '清空'), findsNothing);
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '清空'),
    );
    expect(
      confirm.style?.foregroundColor?.resolve(<WidgetState>{}),
      XpPalette.destructiveInk,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(XpAlertDialog), findsNothing);
  });

  testWidgets('本地接口状态点走 moyi 次要字，局域网开关用 SettingsSwitch', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const ApiServicePage(),
      ),
    );
    await tester.pumpAndSettle();

    // 两处「已停止」都是设计内的状态：本地接口服务 + 本地代理（9978），
    // 各自带自己的状态点（api-status-dot / local-proxy-status-dot）。
    expect(find.text('已停止'), findsNWidgets(2));
    // 三个开关都是设计内的：局域网共享 + 本地代理 + 网络容灾卡开关。
    expect(find.byType(SettingsSwitch), findsNWidgets(3));
    expect(find.byType(HomeBackButton), findsOneWidget);
    final dot = tester.widget<Container>(
      find.byKey(const ValueKey('api-status-dot')),
    );
    expect(
      (dot.decoration! as BoxDecoration).color,
      moyiMutedOnDark,
      reason: '停止状态不再使用 Material 绿 / error 红',
    );
  });

  testWidgets('备份与导入页的分区头和卡片改用 settings 组件', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const LibraryBackupPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsSectionHeader), findsNWidgets(2));
    expect(find.byType(SettingsGroupCard), findsNWidgets(3));
    expect(find.byType(SettingsRow), findsNWidgets(3));
    expect(find.text('书架随你走'), findsOneWidget);
  });
}
