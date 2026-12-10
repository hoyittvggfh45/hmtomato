import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/leekos_comic_page.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/reading_zone_sites.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

class _FakeComicClient implements DramaSiteContentClient {
  @override
  Future<List<DramaSiteCategory>> categories() async =>
      const <DramaSiteCategory>[];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async =>
      const DramaSiteCatalogPage(items: [], hasMore: false);

  @override
  Future<DramaSiteDetail> detail(String seriesId) => throw UnimplementedError();

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) =>
      throw UnimplementedError();

  @override
  Future<List<DramaSiteItem>> search(String query) async =>
      const <DramaSiteItem>[];
}

const _mergedSite = (
  id: readingZoneMergedSiteId,
  name: '多源合并（默认）',
  zone: SiteGridZone.builtin,
  group: SiteGridGroup.comic,
);

const _testSite = (
  id: 'test-comic',
  name: '图宅',
  zone: SiteGridZone.builtin,
  group: SiteGridGroup.comic,
);

void main() {
  testWidgets('无漫画站源时显示空态', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: LeekosComicPage(siteLoader: () async => const [])),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无漫画站源。'), findsWidgets);
  });

  testWidgets('多源合并时提示选具体站点，不下钻', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LeekosComicPage(
          siteLoader: () async => const [_mergedSite],
          categoryLoader: (_) async => const <DramaSiteCategory>[],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('多源合并（默认）'), findsOneWidget);
    expect(find.text('多源合并下无单站分类，请选具体站点。'), findsOneWidget);
    expect(find.textContaining('请在上方选一个具体漫画站后浏览作品'), findsOneWidget);
  });

  testWidgets('选具体站点后出分类胶囊', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LeekosComicPage(
          siteLoader: () async => const [_testSite],
          categoryLoader: (_) async => const [
            DramaSiteCategory('cat1', '轻文库说'),
            DramaSiteCategory('cat2', '狸猫故事'),
          ],
          browseClient: _FakeComicClient(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 站名在本站选择器胶囊与 SiteBrowsePage 自带标题里各出现一次。
    expect(find.text('图宅'), findsWidgets);
    expect(find.text('轻文库说'), findsOneWidget);
    expect(find.text('狸猫故事'), findsOneWidget);
  });
}
