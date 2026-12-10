// 设置分类重排（2026-12-10，用户令：设置里有些功能怎么在主题里面了，
// 按功能归类重排，进 12.80）：
// ① 外观只留主题 / 布局 / 显示类（主题模式、主题风格、背景主题、
//    背景动效、选集剧照、底部导航管理）；
// ② 新建「播放」（播放预览、音频输出设备）、「字幕」（自动字幕、
//    字幕显示）、「内容」（18 成人内容、页面净化）三类；内容过滤
//    已按用户令整体移除（2026-12-10 集成解），内容类第二项为页面净化；
// ③ 只做分组归属移动：偏好本体、开关默认值、功能逻辑、入口路径
//    均不动；黑名单过滤不恢复、不改动（只搬「内容过滤」入口行）。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/film_strip_preview_preferences.dart';
import 'package:fqapp/services/midnight_gate.dart';
import 'package:fqapp/services/page_purify.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/subtitle_online.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    themeModeNotifier.value = ThemeMode.light;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    // 开关复位到默认值（各偏好初值即默认值，与重排前一致）。
    FilmStripPreviewPreferences.instance.enabled.value = true;
    AutoSubtitle.enabled.value = true;
    PlayerMenuPreferences.subtitleVisible.value = true;
    MidnightGate.activated.value = false;
    PagePurifyPreferences.enabled.value = true;
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  /// 平台覆盖必须在用例体内 try/finally 复位：flutter_test 在用例
  /// tearDown 之前就校验 foundation debug 变量是否归位，放到
  /// tearDown 里复位会晚一步（同 settings_player_layout_test 的写法）。
  Future<void> withAndroid(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> mountSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openCategory(WidgetTester tester, String title) async {
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
  }

  List<String> homeCategoryTitles(WidgetTester tester) => [
    for (final row in tester.widgetList<SettingsRow>(
      find.byType(SettingsRow),
    ))
      row.title,
  ];

  bool switchValueOf(WidgetTester tester, String label) {
    // 开关是行标题的兄弟件（同属 SettingsRow），不是标题的祖先：
    // 先定位到行，再在行内找 SettingsSwitch。
    final row = find.ancestor(
      of: find.text(label),
      matching: find.byType(SettingsRow),
    );
    final sw = find.descendant(of: row, matching: find.byType(SettingsSwitch));
    return tester.widget<SettingsSwitch>(sw).value;
  }

  testWidgets('设置首页新增播放/字幕/内容三类，紧跟外观之后', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    final titles = homeCategoryTitles(tester);
    expect(
      titles.sublist(0, 4),
      ['外观', '播放', '字幕', '内容'],
    );
    expect(titles, containsAll(['阅读', '听书', '短剧', '账号', '数据', '关于']));
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('外观只留主题/布局/显示类，迁出五行不再出现', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '外观');
    for (final row in [
      '主题模式',
      '主题风格',
      '背景主题',
      '背景动效',
      '选集剧照',
      '底部导航管理',
    ]) {
      expect(find.text(row), findsOneWidget);
    }
    for (final moved in ['播放预览', '自动字幕', '字幕显示', '18 成人内容', '内容过滤']) {
      expect(find.text(moved), findsNothing);
    }
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('播放分类含播放预览与音频输出设备，开关默认值仍为开', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '播放');
    expect(find.text('播放预览'), findsOneWidget);
    expect(find.text('音频输出设备'), findsOneWidget);
    expect(switchValueOf(tester, '播放预览'), isTrue);
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('字幕分类含自动字幕与字幕显示，开关默认值仍为开', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '字幕');
    expect(find.text('自动字幕'), findsOneWidget);
    expect(find.text('字幕显示'), findsOneWidget);
    expect(switchValueOf(tester, '自动字幕'), isTrue);
    expect(switchValueOf(tester, '字幕显示'), isTrue);
    expect(tester.takeException(), isNull);
    });
  });

  // 2026-12-10 集成解：内容过滤整体移除（用户令不要黑名单），内容类
  // 第二项改为页面净化开关（审计 B-B5，默认开）；「内容过滤」入口
  // 不再存在，旧管理页测试随之改为净化开关可操作。
  testWidgets('内容分类含 18 成人内容与页面净化，成人开关默认值仍为关', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '内容');
    expect(find.text('18 成人内容'), findsOneWidget);
    expect(find.text('页面净化'), findsOneWidget);
    expect(find.text('内容过滤'), findsNothing);
    expect(switchValueOf(tester, '18 成人内容'), isFalse);
    expect(switchValueOf(tester, '页面净化'), isTrue);
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('搬家后开关仍能操作：内容分类点页面净化行可关掉', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '内容');
    await tester.tap(find.text('页面净化'));
    await tester.pumpAndSettle();
    expect(PagePurifyPreferences.enabled.value, isFalse);
    expect(switchValueOf(tester, '页面净化'), isFalse);
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('搬家后开关仍能操作：播放分类点播放预览行可关掉', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '播放');
    await tester.tap(find.text('播放预览'));
    await tester.pumpAndSettle();
    expect(FilmStripPreviewPreferences.instance.enabled.value, isFalse);
    expect(switchValueOf(tester, '播放预览'), isFalse);
    expect(tester.takeException(), isNull);
    });
  });

  testWidgets('短剧分类不再挂音频输出设备行', (tester) async {
    await withAndroid(tester, () async {
    await mountSettings(tester);
    await openCategory(tester, '短剧');
    expect(find.text('音频输出设备'), findsNothing);
    expect(find.text('解析源聚合中心'), findsOneWidget);
    expect(find.text('红果线路与协议'), findsOneWidget);
    expect(tester.takeException(), isNull);
    });
  });
}
