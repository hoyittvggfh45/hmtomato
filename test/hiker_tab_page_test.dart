import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';
import 'package:fqapp/pages/hiker_tab_page.dart';
import 'package:fqapp/services/bottom_nav_prefs.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

/// 海阔独立页签（2026-12-11）：内置＋导入的规则都在海阔页签里，
/// 不再进影视区站点列表；底栏「游戏」已摘、「海阔」新增。
///
/// 注意：widget 测试跑在 fake async 区，真实文件 I/O（建临时目录、
/// 入库、页内 _refresh 读盘）必须走同步建目录 + `tester.runAsync`，
/// 否则 Future 永远等不到、测试直接挂起（2026-12-11 探针定位）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HaikuoProgram program(String id, String name) =>
      HaikuoProgram(id: id, name: name, kind: HaikuoKind.rule);

  test('底栏默认顺序含海阔、无游戏', () {
    expect(kBottomNavDefaultOrder, [
      'home',
      'drama',
      'hiker',
      'actress',
      'live',
      'library',
      'mine',
    ]);
    expect(kBottomNavDefaultOrder, isNot(contains('game')));
  });

  test('海阔页签定义：标签「海阔」；游戏不再是已知页签', () {
    final def = bottomNavTabDef('hiker');
    expect(def.id, 'hiker');
    expect(def.label, '海阔');
    // 'game' 不再有专属定义，只剩未知 id 的通用回落，不再叫「游戏」。
    expect(bottomNavTabDef('game').label, isNot('游戏'));
  });

  group('海阔页签列表', () {
    late Directory root;
    late HaikuoStore store;

    setUp(() {
      root = Directory.systemTemp.createTempSync('hiker_tab');
      store = HaikuoStore(rootOverride: root);
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    /// 泵页后等页内 _refresh() 的真实读盘跑完，再渲染断言（同
    /// hiker_plugin_zone_dialog_test 的 pumpUntilFound 口径：真实
    /// I/O 只在 runAsync 里跑，循环等目标出现）。
    Future<void> pumpPage(WidgetTester tester, Finder waitFor) async {
      await tester.pumpWidget(
        MaterialApp(home: HikerTabPage(store: store)),
      );
      for (var i = 0; i < 30; i++) {
        if (waitFor.evaluate().isNotEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// 等目标消失（删规则后列表刷新用）。
    Future<void> pumpUntilGone(WidgetTester tester, Finder gone) async {
      for (var i = 0; i < 30; i++) {
        if (gone.evaluate().isEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('列出仓库里全部规则（内置＋导入同表）', (tester) async {
      await tester.runAsync(
        () => store.addAll([
          program('builtin-one', '内置规则站'),
          program('imported-one', '导入的规则站'),
        ]),
      );
      await pumpPage(tester, find.text('内置规则站'));

      expect(find.text('海阔'), findsWidgets);
      expect(find.text('内置规则站'), findsOneWidget);
      expect(find.text('导入的规则站'), findsOneWidget);
      // 导入入口在海阔页签里（右上角），不在站点列表那条线上。
      expect(
        find.byKey(const ValueKey('hiker-tab-import')),
        findsOneWidget,
      );
    });

    testWidgets('仓库为空时显示空态＋导入入口', (tester) async {
      await pumpPage(tester, find.text('还没有海阔规则'));

      expect(find.text('还没有海阔规则'), findsOneWidget);
      expect(find.text('导入规则'), findsOneWidget);
    });

    testWidgets('删规则后列表刷新', (tester) async {
      await tester.runAsync(
        () => store.addAll([program('to-delete', '待删规则站')]),
      );
      await pumpPage(tester, find.text('待删规则站'));
      expect(find.text('待删规则站'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('hiker-rule-menu-to-delete')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      // 确认弹窗里的「删除」（菜单已关，只剩弹窗里这一个）。
      await tester.tap(find.text('删除'));
      // 卸载与页内刷新都是真实文件 I/O：等它跑完再渲染。
      await pumpUntilGone(tester, find.text('待删规则站'));

      expect(find.text('待删规则站'), findsNothing);
      final remaining = await tester.runAsync(() => store.list());
      expect(remaining, isEmpty);
    });
  });

  test('海阔站 id 仍带 hiker: 前缀（页签内打开/卸载共用）', () async {
    final root = Directory.systemTemp.createTempSync('hiker_tab_id');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final store = HaikuoStore(rootOverride: root);
    await store.addAll([program('some-rule', '某规则')]);
    final stored = (await store.list()).single;
    expect(hikerSiteIdOf(stored), 'hiker:some-rule');
    expect(isHikerSiteId(hikerSiteIdOf(stored)), isTrue);
  });
}
