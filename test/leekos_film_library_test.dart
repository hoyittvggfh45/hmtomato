import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/film_library_page.dart';

void main() {
  Future<void> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const MaterialApp(home: FilmLibraryPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('片库页顶签 5 个，默认热播 tab 写明无独立数据源', (tester) async {
    await pumpLibrary(tester);
    for (final tab in ['热播', '片库', 'Top250', '榜单', '片单']) {
      expect(find.text(tab), findsWidgets);
    }
    expect(find.textContaining('热播榜暂未接通独立数据源'), findsOneWidget);
    expect(find.text('打开榜单'), findsOneWidget);
  });

  testWidgets('片库 tab 有 7 张类型大卡', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(
      find.descendant(of: find.byType(TabBar), matching: find.text('片库')),
    );
    await tester.pumpAndSettle();
    for (final genre in ['喜剧片', '动作片', '爱情片', '科幻片', '动画片', '悬疑片', '惊悚片']) {
      expect(find.text(genre), findsOneWidget);
    }
    expect(find.text('豆瓣官方榜单·查看完整名单'), findsNWidgets(7));
  });

  testWidgets('Top250 tab 写明不编造排名', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.text('Top250'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不编造 Top250 排名'), findsOneWidget);
  });

  testWidgets('榜单 tab 写明真实榜单接口来源', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.text('榜单'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ApiClient.rankCatalog'), findsOneWidget);
  });
}
