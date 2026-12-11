import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_store.dart';
import 'package:fqapp/hiker/hiker_sites.dart';
import 'package:fqapp/pages/hiker_tab_page.dart';
import 'package:fqapp/services/bottom_nav_prefs.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

/// 小程序页签（2026-12-11）：内置＋导入的规则都在小程序页签里，
/// 不再进影视区站点列表；底栏「游戏」已摘、「海阔」改名「小程序」。
/// 版式按录屏里那家小程序页落：顶部工具卡（标题＋搜索/筛选、
/// 历史/收藏/编辑/＋、「全部」分类胶囊），卡片每行 3 个、横向
/// 圆角矩形（彩色图标＋站名）。
///
/// 注意：widget 测试跑在 fake async 区，真实文件 I/O（建临时目录、
/// 入库、页内 _refresh 读盘）必须走同步建目录 + `tester.runAsync`，
/// 否则 Future 永远等不到、测试直接挂起（2026-12-11 探针定位）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HaikuoProgram program(String id, String name) =>
      HaikuoProgram(id: id, name: name, kind: HaikuoKind.rule);

  test('底栏默认顺序含小程序、无游戏', () {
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

  test('小程序页签定义：标签「小程序」；游戏不再是已知页签', () {
    final def = bottomNavTabDef('hiker');
    expect(def.id, 'hiker');
    expect(def.label, '小程序');
    // 'game' 不再有专属定义，只剩未知 id 的通用回落，不再叫「游戏」。
    expect(bottomNavTabDef('game').label, isNot('游戏'));
  });

  group('小程序页签列表', () {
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

      expect(find.text('小程序'), findsOneWidget);
      expect(find.text('内置规则站'), findsOneWidget);
      expect(find.text('导入的规则站'), findsOneWidget);
      // 导入入口在小程序页签里（顶部 ＋），不在站点列表那条线上。
      expect(find.byKey(const ValueKey('miniapp-add')), findsOneWidget);
      // 顶部工具行在场：历史／收藏／编辑。
      expect(find.byKey(const ValueKey('miniapp-history')), findsOneWidget);
      expect(find.byKey(const ValueKey('miniapp-favorites')), findsOneWidget);
      expect(find.byKey(const ValueKey('miniapp-edit')), findsOneWidget);
      // 「全部」分类胶囊在场。
      expect(
        find.byKey(const ValueKey('miniapp-category-全部')),
        findsOneWidget,
      );
    });

    testWidgets('仓库为空时显示空态＋导入入口', (tester) async {
      await pumpPage(tester, find.text('还没有小程序规则'));

      expect(find.text('还没有小程序规则'), findsOneWidget);
      expect(find.text('导入规则'), findsOneWidget);
    });

    testWidgets('三列网格：每行 3 个横向卡片（图标＋站名）', (tester) async {
      await tester.runAsync(
        () => store.addAll([
          for (var i = 1; i <= 5; i++) program('grid-$i', '网格站$i'),
        ]),
      );
      await pumpPage(tester, find.text('网格站1'));

      // 网格本身在场、3 列。
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 3);
      // 5 条全在同一页渲染。
      for (var i = 1; i <= 5; i++) {
        expect(find.text('网格站$i'), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('hiker-rule-grid-1')), findsOneWidget);
    });

    testWidgets('搜索框按名称过滤', (tester) async {
      await tester.runAsync(
        () => store.addAll([
          program('search-a', '内置规则站'),
          program('search-b', '导入的规则站'),
        ]),
      );
      await pumpPage(tester, find.text('内置规则站'));

      await tester.tap(find.byKey(const ValueKey('miniapp-search')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('miniapp-search-field')),
        '导入',
      );
      await tester.pump();

      expect(find.text('导入的规则站'), findsOneWidget);
      expect(find.text('内置规则站'), findsNothing);
    });

    testWidgets('分类胶囊按 ruleType 过滤', (tester) async {
      await tester.runAsync(
        () => store.addAll([
          HaikuoProgram(
            id: 'cat-video',
            name: '视频站',
            kind: HaikuoKind.rule,
            ruleType: 'video',
          ),
          HaikuoProgram(
            id: 'cat-live',
            name: '直播站',
            kind: HaikuoKind.rule,
            ruleType: 'live',
          ),
        ]),
      );
      await pumpPage(tester, find.text('视频站'));

      expect(find.byKey(const ValueKey('miniapp-category-video')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('miniapp-category-video')));
      await tester.pump();

      expect(find.text('视频站'), findsOneWidget);
      expect(find.text('直播站'), findsNothing);
    });

    testWidgets('编辑态点卡片弹出删除确认', (tester) async {
      await tester.runAsync(
        () => store.addAll([program('edit-one', '编辑站')]),
      );
      await pumpPage(tester, find.text('编辑站'));

      await tester.tap(find.byKey(const ValueKey('miniapp-edit')));
      await tester.pump();
      expect(find.text('完成'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('hiker-rule-tap-edit-one')));
      await tester.pumpAndSettle();
      expect(find.text('删除「编辑站」？'), findsOneWidget);
      // 取消，不真删。
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('编辑站'), findsOneWidget);
    });

    testWidgets('＋ 只走导入海阔规则，不带影视区站点列表那套', (tester) async {
      await tester.runAsync(
        () => store.addAll([program('import-one', '导入口站')]),
      );
      await pumpPage(tester, find.text('导入口站'));

      await tester.tap(find.byKey(const ValueKey('miniapp-add')));
      await tester.pumpAndSettle();

      // 直接是「导入海阔规则」子选框，没有「导入站点」分流框。
      expect(find.text('导入海阔规则'), findsOneWidget);
      expect(find.text('导入站点'), findsNothing);
      expect(find.text('导入本地文件'), findsNothing);
      expect(find.text('绑定文件夹批量导入'), findsNothing);
      expect(find.text('添加远程配置'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('hiker-import-route-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('长按卡片打开菜单（分享口令／导出／删除）', (tester) async {
      await tester.runAsync(
        () => store.addAll([program('longpress-one', '长按站')]),
      );
      await pumpPage(tester, find.text('长按站'));

      await tester.longPress(
        find.byKey(const ValueKey('hiker-rule-tap-longpress-one')),
      );
      await tester.pumpAndSettle();

      expect(find.text('分享口令'), findsOneWidget);
      expect(find.text('导出规则文件'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
    });

    testWidgets('删规则后列表刷新', (tester) async {
      await tester.runAsync(
        () => store.addAll([program('to-delete', '待删规则站')]),
      );
      await pumpPage(tester, find.text('待删规则站'));
      expect(find.text('待删规则站'), findsOneWidget);

      await tester.longPress(
        find.byKey(const ValueKey('hiker-rule-tap-to-delete')),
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

  test('小程序站 id 仍带 hiker: 前缀（页签内打开/卸载共用）', () async {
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
