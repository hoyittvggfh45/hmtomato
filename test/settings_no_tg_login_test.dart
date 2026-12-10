import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';

/// 守卫（2026-11-30 用户令：电报 TG 登入没用、删除；火蚁侧整套拆除电报
/// 子系统，凡人按镜像总规对齐）：凡人从来没有 TG 登入——设置账号分类下
/// 只有「红果账号」一项。本测试钉死这一状态，防止后续同步/搬运把 TG
/// 登入入口、登入页或登入态带回设置面。实查账见工地 REPORT.md
/// （xiuxian_tg_login_remove_20261130）。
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

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool isTgLoginText(String text) {
    final lower = text.toLowerCase();
    return text.contains('电报') ||
        lower.contains('telegram') ||
        lower.contains('tg 登录') ||
        lower.contains('tg登入') ||
        lower.contains('tg 登入');
  }

  List<String> visibleTexts(WidgetTester tester) {
    return tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .toList();
  }

  testWidgets('设置首页全部分类无电报/TG 登入字样', (tester) async {
    await pumpSettings(tester);

    // 首页是可滚动分类列表：逐段下滚收集全部可见文案再断言。
    final seen = <String>{};
    for (var i = 0; i < 12; i++) {
      seen.addAll(visibleTexts(tester));
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    seen.addAll(visibleTexts(tester));

    expect(seen.any((t) => t == '账号'), isTrue, reason: '账号分类应在设置首页');
    final offenders = seen.where(isTgLoginText).toList();
    expect(offenders, isEmpty, reason: '设置首页出现电报/TG 登入字样: $offenders');
  });

  testWidgets('账号分类只有红果账号一项，无电报/TG 登入入口', (tester) async {
    await pumpSettings(tester);

    // 2026-12-10 设置分类重排（1280）后首页分类变 14 行，「账号」被
    // 推得更靠下：scrollUntilVisible 步进 200 会把行停在可视边缘，
    // 点按可能落空；改用 ensureVisible 居中到可视区再点，断言意图不变。
    await tester.ensureVisible(find.text('账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账号'));
    await tester.pumpAndSettle();

    expect(find.text('红果账号'), findsOneWidget);
    final texts = visibleTexts(tester);
    final offenders = texts.where(isTgLoginText).toList();
    expect(offenders, isEmpty, reason: '账号分类出现电报/TG 登入字样: $offenders');
  });
}
