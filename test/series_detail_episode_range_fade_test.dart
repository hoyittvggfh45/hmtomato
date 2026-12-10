import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/episode_still_preferences.dart';
import 'package:fqapp/widgets/series_detail/series_detail_episode_stills.dart';
import 'package:fqapp/widgets/series_detail/series_detail_episodes.dart';

/// 1.2.0 清单第 1 项：详情选集分段条右缘虚化（右缘渐隐，不硬切）；
/// 第 10 项：详情页内可关剧集封面匹配（方块/列表切换，设置里同款开关
/// 早已存在——这里钉住详情页内的切换本身）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    EpisodeStillPreferences.instance.resetForTest();
  });

  Chapter ep(int index, {String pic = ''}) => Chapter(
    itemId: 'e$index',
    title: '第${index + 1}集',
    volumeName: '',
    pic: pic,
  );

  Widget section({
    required List<Chapter> episodes,
    EpisodeStillResolver? resolver,
    int pageSize = 50,
  }) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: SeriesDetailEpisodes(
          episodes: episodes,
          currentIndex: 0,
          watched: const {},
          initialRange: 0,
          pageSize: pageSize,
          statusText: '共${episodes.length}集',
          hasRelatedSeries: false,
          onOpenRelatedSeries: () {},
          loading: false,
          failed: false,
          onRetry: () {},
          onSelect: (_) {},
          stillResolver: resolver,
        ),
      ),
    ),
  );

  testWidgets('多段时分段条右缘挂渐隐遮罩', (tester) async {
    final episodes = [for (var i = 0; i < 120; i++) ep(i)];
    await tester.pumpWidget(section(episodes: episodes));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('series-episode-pages-fade')),
      findsOneWidget,
    );
    expect(find.byType(ShaderMask), findsOneWidget);
  });

  testWidgets('单段时不画分段条，也不挂渐隐', (tester) async {
    final episodes = [for (var i = 0; i < 10; i++) ep(i)];
    await tester.pumpWidget(section(episodes: episodes));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('series-episode-pages-fade')),
      findsNothing,
    );
  });

  testWidgets('详情页内点方块/列表切换：剧照匹配可关、可开', (tester) async {
    final episodes = [for (var i = 0; i < 4; i++) ep(i)];
    final resolver = EpisodeStillResolver(
      episodes: episodes,
      seriesStills: const ['s1.jpg', 's2.jpg'],
      seriesCover: 'cover.jpg',
      absoluteUrl: (raw) => 'https://cdn/$raw',
    );
    EpisodeStillPreferences.instance.showStills.value = true;
    await tester.pumpWidget(section(episodes: episodes, resolver: resolver));
    await tester.pump();
    // 默认开：剧照瓦片。
    expect(
      find.byKey(const ValueKey('series-episode-still-grid')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('series-episode-grid')), findsNothing);
    expect(find.text('方块'), findsOneWidget);

    // 点一次：关掉剧集封面匹配，回集名小格。
    await tester.tap(find.byKey(const ValueKey('series-episode-layout')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('series-episode-still-grid')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('series-episode-grid')), findsOneWidget);
    expect(find.text('列表'), findsOneWidget);
    expect(EpisodeStillPreferences.instance.showStills.value, isFalse);

    // 再点一次：开回来。
    await tester.tap(find.byKey(const ValueKey('series-episode-layout')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('series-episode-still-grid')),
      findsOneWidget,
    );
  });
}
