// C-B7：全滤空后空态——空判断用过滤后可见条目，不画零卡空白网格。
//
// 关键词黑名单命中全部条目时，网格应走 HomeFeedEmpty（「暂无内容」），
// 而不是空白网格 + 底部「没有更多了」。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/content_filter.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/widgets/home/drama_site_grid.dart';

/// 假客户端：首页固定吐两条标题都含屏蔽词的影片。
class _BlockedClient extends DramaSiteContentClient {
  _BlockedClient();

  @override
  Future<DramaSiteCatalogPage> catalog(
    String categoryId,
    int page,
  ) async => const DramaSiteCatalogPage(
    items: [
      DramaSiteItem(id: 'v1', title: 'XXBLOCK 影片一', cover: ''),
      DramaSiteItem(id: 'v2', title: 'XXBLOCK 影片二', cover: ''),
    ],
    hasMore: false,
  );

  @override
  Future<List<DramaSiteCategory>> categories() async => [
    DramaSiteCategory('all', '全部'),
  ];

  @override
  Future<DramaSiteDetail> detail(String seriesId) async =>
      DramaSiteDetail(id: seriesId, title: seriesId, cover: '', episodes: const []);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async =>
      DramaPlaySource(url: '');
}

Widget _host(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: CustomScrollView(slivers: [child])),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpGrid(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _host(
      DramaSiteGrid(
        siteId: 'hiker:blocked',
        categoryId: 'all',
        gridWidth: 1080,
        columns: 3,
        showFilterBar: false,
        client: _BlockedClient(),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ContentFilterPreferences.instance.resetForTest();
  });

  tearDown(() {
    ContentFilterPreferences.instance.resetForTest();
  });

  testWidgets('不过滤：两条都出卡', (tester) async {
    await _pumpGrid(tester);
    expect(find.text('XXBLOCK 影片一'), findsOneWidget);
    expect(find.text('XXBLOCK 影片二'), findsOneWidget);
    expect(find.text('暂无内容'), findsNothing);
  });

  testWidgets('全滤空：走空态，不出卡、不画空白网格', (tester) async {
    ContentFilterPreferences.instance.config.value =
        const ContentFilterConfig(keywords: ['XXBLOCK']);
    await _pumpGrid(tester);
    expect(find.text('暂无内容'), findsOneWidget);
    expect(find.text('XXBLOCK 影片一'), findsNothing);
    expect(find.text('XXBLOCK 影片二'), findsNothing);
    expect(find.text('没有更多了'), findsNothing);
  });
}
