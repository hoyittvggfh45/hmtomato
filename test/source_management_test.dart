import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/source_management_page.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

SourceEntry _entry(
  String id,
  String name,
  SourceKind kind, {
  String contentType = 'video',
  bool builtin = false,
}) {
  return SourceEntry(
    id: id,
    name: name,
    kind: kind,
    extra: {'contentType': contentType, if (builtin) 'builtin': true},
  );
}

void main() {
  // 登记表是单例：load() 命中 _loaded 直接返回。同一文件里两个
  // widget 测试各用一套 mock 偏好，不重置的话后跑的那个会读到
  // 前一个的登记行。
  setUp(() {
    SourceRegistry.instance.debugResetForTest();
  });

  test('技术分组：顺序与归位，预置内置站不进技术组，旧组名不存在', () {
    final groups = managementTechGroups([
      _entry('m1', '我的 MacCMS 站', SourceKind.customMaccms),
      _entry('r1', '我的远程 JSON 站', SourceKind.remoteJson),
      _entry('j1', '我的 JS 站', SourceKind.jsImport),
      _entry('p1', '我的 Python 小说站', SourceKind.pyImport, contentType: 'novel'),
      _entry('jar1', '我的 Jar 站', SourceKind.jarImport),
      _entry('x1', '我的 XBPQ 规则', SourceKind.xbpqImport),
      _entry('h1', '我的本地网页', SourceKind.htmlImport),
      _entry('l1', '我的阅读书源', SourceKind.legadoImport, contentType: 'novel'),
      _entry('b1', '预置内置 Jar', SourceKind.jarImport, builtin: true),
    ]);
    expect(groups.map((g) => g.title), [
      'JSON 网页源',
      'JS 内容源',
      'Python 内容源',
      'Jar 内容源',
      'XBPQ',
      '本地网页',
      '阅读书源',
    ]);
    expect(groups[0].entries.map((e) => e.id), ['m1', 'r1']);
    expect(groups[1].entries.map((e) => e.id), ['j1']);
    expect(groups[2].entries.map((e) => e.id), ['p1']);
    expect(groups[3].entries.map((e) => e.id), ['jar1']);
    expect(groups[4].entries.map((e) => e.id), ['x1']);
    expect(groups[5].entries.map((e) => e.id), ['h1']);
    expect(groups[6].entries.map((e) => e.id), ['l1']);
    // 旧的按类型分组名不在新分组里。
    expect(groups.map((g) => g.title), isNot(contains('影视源')));
    expect(groups.map((g) => g.title), isNot(contains('书源')));
  });

  testWidgets('站源管理页：滚动到技术组可见行与直播源计数', (tester) async {
    SharedPreferences.setMockInitialValues({
      'juhe_custom_sources': jsonEncode([
        {
          'id': 'p1',
          'name': '我的 Python 小说站',
          'kind': 'pyImport',
          'enabled': true,
          'extra': {'contentType': 'novel'},
        },
        {
          'id': 'l1',
          'name': '我的阅读书源',
          'kind': 'legadoImport',
          'enabled': true,
          'extra': {'contentType': 'novel'},
        },
      ]),
    });
    await tester.pumpWidget(const MaterialApp(home: SourceManagementPage()));
    await tester.pump(const Duration(milliseconds: 200));
    // 等首屏建出来再滚：搜索框是 ListView 第一个孩子，出现即代表
    // 加载完成（等分组头不可靠：ListView 懒加载，首屏外的头本来就
    // 不建出来）。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('source-management-search'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 搜索框是单行 TextField，自带一个横向 Scrollable；不指定时
    // scrollUntilVisible 默认找 byType(Scrollable) 会命中两个。
    // 只认纵向的那个（即 ListView 本身）。
    final verticalScrollable = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axis == Axis.vertical,
    );
    // ListView 懒加载：滚到目标组再断言。
    // scrollUntilVisible 结尾的 ensureVisible 是 100ms 动画，返回时动画
    // 还没跑完，目标行下一行还没建出来；先 settle 再断言。
    await tester.scrollUntilVisible(
      find.text('Python 内容源'),
      500,
      scrollable: verticalScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('我的 Python 小说站'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('阅读书源'),
      500,
      scrollable: verticalScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('我的阅读书源'), findsOneWidget);
    // 断言对象是副标题里的计数：直接滚到计数字样再断言，行高变化
    // （如站源行折叠变矮）不会把副标题顶出可视区导致误判。
    await tester.scrollUntilVisible(
      find.textContaining('个直播源'),
      500,
      scrollable: verticalScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('个直播源'), findsOneWidget);
  });

  testWidgets('站源管理搜索：按站名 / 地址找线路，站名命中排在前面', (tester) async {
    SharedPreferences.setMockInitialValues({
      'juhe_custom_sources': jsonEncode([
        {
          'id': 'p1',
          'name': '测试站A',
          'kind': 'pyImport',
          'address': 'a1.py',
          'enabled': true,
          'extra': {'contentType': 'video'},
        },
        {
          'id': 'm1',
          'name': '另一站',
          'kind': 'customMaccms',
          'address': 'https://bbb.example.com',
          'enabled': true,
          'extra': {'contentType': 'video'},
        },
        {
          'id': 'j1',
          'name': '测试站B',
          'kind': 'jsImport',
          'address': 'https://ccc.example.com',
          'enabled': true,
          'extra': {'contentType': 'video'},
        },
      ]),
    });
    await tester.pumpWidget(const MaterialApp(home: SourceManagementPage()));
    await tester.pump(const Duration(milliseconds: 200));
    // 等搜索框建出来（即加载完成）再输词：等分组头不可靠，
    // ListView 懒加载，首屏外的头本来就不建出来。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('source-management-search'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    final searchField = find.byKey(const ValueKey('source-management-search'));
    expect(searchField, findsOneWidget);
    // 按站名搜：两站命中，另一站被滤掉，计数 2。
    await tester.enterText(searchField, '测试');
    await tester.pumpAndSettle();
    expect(find.textContaining('找到 2 条线路'), findsOneWidget);
    expect(find.text('测试站A'), findsOneWidget);
    expect(find.text('测试站B'), findsOneWidget);
    expect(find.text('另一站'), findsNothing);
    // 按地址搜：只剩地址含 bbb 的那一站。
    await tester.enterText(searchField, 'bbb');
    await tester.pumpAndSettle();
    expect(find.textContaining('找到 1 条线路'), findsOneWidget);
    expect(find.text('另一站'), findsOneWidget);
    expect(find.text('测试站A'), findsNothing);
    // 无命中：给空态文案，不闪旧列表。
    await tester.enterText(searchField, '不存在的站');
    await tester.pumpAndSettle();
    expect(find.textContaining('未找到与'), findsOneWidget);
    // 点清除回到全量：计数行消失，被滤掉的站回来。
    await tester.tap(
      find.byKey(const ValueKey('source-management-search-clear')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('条线路'), findsNothing);
    // 搜索框是单行 TextField，自带一个横向 Scrollable；滚列表须
    // 指明纵向的那个（即 ListView 本身），否则命中两个。
    final verticalScrollable = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axis == Axis.vertical,
    );
    await tester.scrollUntilVisible(
      find.text('测试站A'),
      500,
      scrollable: verticalScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('测试站A'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('另一站'),
      -500,
      scrollable: verticalScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('另一站'), findsOneWidget);
  });
}
