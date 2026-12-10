import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/player/story_player_panel.dart';

/// 1.2.0 清单第 11 项：播放选集改方块视图增加信息密度——格子正方形，
/// 一行序号 + 一行信息（真集名 / 已看 / 新）。
void main() {
  group('episodeTileSubline 第二行', () {
    test('真集名显示集名', () {
      expect(
        episodeTileSubline(
          index: 0,
          title: '初入仙门',
          watched: false,
          newlyUpdate: false,
        ),
        '初入仙门',
      );
    });

    test('纯序号 / 第 N 集 / 清晰度档名不占第二行', () {
      for (final title in ['1', '第1集', '1080P', '4K', '']) {
        expect(
          episodeTileSubline(
            index: 0,
            title: title,
            watched: false,
            newlyUpdate: false,
          ),
          isNull,
          reason: title,
        );
      }
    });

    test('没真名时已看优先于新', () {
      expect(
        episodeTileSubline(
          index: 0,
          title: '第1集',
          watched: true,
          newlyUpdate: true,
        ),
        '已看',
      );
      expect(
        episodeTileSubline(
          index: 0,
          title: '第1集',
          watched: false,
          newlyUpdate: true,
        ),
        '新',
      );
    });
  });

  testWidgets('播放选集格子是正方形，第二行带集名/已看', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final episodes = [
      Chapter(itemId: 'e0', title: '初入仙门', volumeName: ''),
      Chapter(itemId: 'e1', title: '第2集', volumeName: ''),
      Chapter(itemId: 'e2', title: '第3集', volumeName: ''),
      Chapter(itemId: 'e3', title: '第4集', volumeName: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: StoryPlayerPanel(
              scrollController: controller,
              episodes: episodes,
              currentIndex: 1,
              playingIndex: 1,
              watched: const {2},
              onSelectEpisode: (_) {},
              onDragStart: (_) {},
              onDragUpdate: (_) {},
              onDragEnd: (_) {},
              onDragCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 真集名进第二行。
    expect(find.text('初入仙门'), findsOneWidget);
    expect(find.byKey(const ValueKey('story-episode-sub-0')), findsOneWidget);
    // 已看集第二行写「已看」。
    expect(find.text('已看'), findsOneWidget);
    expect(find.byKey(const ValueKey('story-episode-sub-2')), findsOneWidget);
    // 格子是正方形（宽 = 高）。
    final tileSize = tester.getSize(
      find.byKey(const ValueKey('story-episode-0')),
    );
    expect(tileSize.width, moreOrLessEquals(tileSize.height, epsilon: 1.0));
    expect(tileSize.width, greaterThan(40));
  });

  testWidgets('横屏选集抽屉格子同样带第二行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    final episodes = [
      Chapter(itemId: 'e0', title: '初入仙门', volumeName: ''),
      Chapter(itemId: 'e1', title: '第2集', volumeName: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 400,
            child: StoryEpisodeDrawer(
              episodes: episodes,
              currentIndex: 1,
              playingIndex: 1,
              watched: const {},
              onSelectEpisode: (_) {},
              onClose: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('初入仙门'), findsOneWidget);
    expect(find.byKey(const ValueKey('story-episode-sub-0')), findsOneWidget);
    final tileSize = tester.getSize(
      find.byKey(const ValueKey('story-episode-0')),
    );
    expect(tileSize.width, moreOrLessEquals(tileSize.height, epsilon: 1.0));
  });
}
