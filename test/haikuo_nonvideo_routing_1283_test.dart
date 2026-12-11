// 海阔小说/漫画/听书类规则路由（12.83「都要」）：
// 先走同一标准详情页（标题、简介、章节列表按 FongMiTV 模式），
// 点章节再进阅读区统一的阅读器（小说进番茄小说阅读器、听书进番茄
// 听书播放器、漫画进番茄漫画阅读器）。详情页展示与阅读器阅读都要。
//
// 落码点：章节取流是 novel:// / pics:// / 音频直链时不进视频内联
// 播放器——播放器先判形态再起播，判出非视频就交详情页走整页分流
// （onPlaySelection → openDramaSitePlayback → 阅读器/看图/听书）；
// 进页自动播遇到非视频章节不起播，停在详情页。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/inline_video_playback.dart';
import 'package:fqapp/services/nonvideo_play.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/series_detail/film_inline_player.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

const _novelUrl =
    'novel://{"title":"第1章","content":"正文正文正文"}';
const _picsUrl =
    'pics://https://img.example.com/1.jpg&&https://img.example.com/2.jpg';
const _audioUrl = 'https://example.invalid/ep1.mp3';
const _videoUrl = 'https://example.invalid/ep1.mp4';

List<Chapter> _episodes(int count) => [
  for (var i = 0; i < count; i++)
    Chapter(itemId: 'film-$i', title: '第${i + 1}集', volumeName: '剧集'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('会话取流：原始地址不经 fromResponse 校验', () {
    test('novel:// 与视频地址都原样返回；取不到回 null', () async {
      Future<Map<String, dynamic>> loader(String itemId, String tab) async {
        return switch (itemId) {
          'novel' => {'video_url': _novelUrl},
          'nested' => {
            'data': {'video_url': _videoUrl},
          },
          'empty' => {'video_url': ''},
          _ => throw Exception('no-stream'),
        };
      }

      final session = InlineVideoPlayback(contentLoader: loader);
      addTearDown(session.dispose);
      expect(
        await session.resolveRawPlayUrl(
          Chapter(itemId: 'novel', title: '第1章', volumeName: ''),
        ),
        _novelUrl,
      );
      expect(
        await session.resolveRawPlayUrl(
          Chapter(itemId: 'nested', title: '第1集', volumeName: ''),
        ),
        _videoUrl,
      );
      expect(
        await session.resolveRawPlayUrl(
          Chapter(itemId: 'empty', title: '第1集', volumeName: ''),
        ),
        isNull,
      );
      expect(
        await session.resolveRawPlayUrl(
          Chapter(itemId: 'boom', title: '第1集', volumeName: ''),
        ),
        isNull,
      );
    });
  });

  group('内联播放器：非视频章节分流，不激活播放器', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      QualityMemory.clearForTesting();
      PlayerMenuPreferences.resetForTest();
    });

    tearDown(() {
      QualityMemory.clearForTesting();
      PlayerMenuPreferences.resetForTest();
    });

    Future<void> pumpPlayer(
      WidgetTester tester, {
      required Map<String, String> urlsByItem,
      required List<(int, PlayUrlKind)> diverted,
      required List<ControlledNativePlayer> players,
      required List<String> loadedItems,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 800,
                child: FilmInlinePlayer(
                  seriesId: 'film',
                  title: '测试小说',
                  coverUrl: '',
                  episodes: _episodes(2),
                  episodeIndex: 0,
                  contentLoader: (itemId, tab) async {
                    loadedItems.add(itemId);
                    return {'video_url': urlsByItem[itemId] ?? _videoUrl};
                  },
                  playerFactory: () {
                    final player = ControlledNativePlayer();
                    players.add(player);
                    return player;
                  },
                  onFullscreen: () {},
                  onNonVideoEpisode: (index, kind) =>
                      diverted.add((index, kind)),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('小说章节点播分流，不建播放器、不报错', (tester) async {
      final diverted = <(int, PlayUrlKind)>[];
      final players = <ControlledNativePlayer>[];
      final loadedItems = <String>[];
      await pumpPlayer(
        tester,
        urlsByItem: {'film-0': _novelUrl, 'film-1': _videoUrl},
        diverted: diverted,
        players: players,
        loadedItems: loadedItems,
      );

      await tester.tap(find.byKey(const ValueKey('film-inline-play')));
      for (var i = 0; i < 20 && diverted.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(diverted, [(0, PlayUrlKind.novel)]);
      // 分流后播放器没激活：没建播放器、取流只跑了一次（判定那次）。
      expect(players, isEmpty);
      expect(loadedItems, ['film-0']);
    });

    testWidgets('漫画 / 听书章节同样分流', (tester) async {
      final diverted = <(int, PlayUrlKind)>[];
      final players = <ControlledNativePlayer>[];
      final loadedItems = <String>[];
      await pumpPlayer(
        tester,
        urlsByItem: {'film-0': _picsUrl, 'film-1': _videoUrl},
        diverted: diverted,
        players: players,
        loadedItems: loadedItems,
      );

      await tester.tap(find.byKey(const ValueKey('film-inline-play')));
      for (var i = 0; i < 20 && diverted.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(diverted, [(0, PlayUrlKind.pics)]);
      expect(players, isEmpty);

      // 换音频直链再判：同一播放器实例、另一集。
      final state = tester.state<FilmInlinePlayerState>(
        find.byType(FilmInlinePlayer),
      );
      expect(await state.classifyEpisode(1), PlayUrlKind.video);
    });

    testWidgets('音频直链判成听书；视频集判成视频且只取一次流', (tester) async {
      final diverted = <(int, PlayUrlKind)>[];
      final players = <ControlledNativePlayer>[];
      final loadedItems = <String>[];
      await pumpPlayer(
        tester,
        urlsByItem: {'film-0': _audioUrl, 'film-1': _videoUrl},
        diverted: diverted,
        players: players,
        loadedItems: loadedItems,
      );

      final state = tester.state<FilmInlinePlayerState>(
        find.byType(FilmInlinePlayer),
      );
      expect(await state.classifyEpisode(0), PlayUrlKind.audio);
      expect(await state.classifyEpisode(1), PlayUrlKind.video);
      // 第二次判同一集命中缓存，不再取流。
      expect(await state.classifyEpisode(1), PlayUrlKind.video);
      expect(loadedItems, ['film-0', 'film-1']);
      expect(players, isEmpty);
    });
  });

  group('详情页：小说类规则进页不起播，点章节进整页分流', () {
    late Directory directory;
    setUpAll(() async {
      directory = await Directory.systemTemp.createTemp(
        'series-detail-nonvideo-test-',
      );
      Hive.init(directory.path);
      await ShelfStore.instance.init();
    });
    tearDownAll(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    setUp(() async => ShelfStore.instance.clear());

    Future<(List<int> selections, List<ControlledNativePlayer> players)>
    pumpNovelDetail(WidgetTester tester) async {
      final selections = <int>[];
      final players = <ControlledNativePlayer>[];
      final chapters = [for (var i = 0; i < 3; i++) chapterAt(i)];
      await tester.pumpWidget(
        hostPage(
          KeyedSubtree(
            key: UniqueKey(),
            child: SeriesDetailPage(
              seriesId: 'film-1',
              historyStore: MemoryReaderStore(),
              title: '测试小说',
              cover: '',
              episodes: chapters,
              seriesLoader: (_) async => seriesDetailFixture(
                episodeCount: chapters.length,
                episodeLabel: '共${chapters.length}章',
              ),
              siteDetailLoader: (_) async => const FilmSiteDetail(
                synopsis: '这是一部小说改编的测试作品简介。',
                extra: {'play_from': '测试站'},
                stills: [],
              ),
              commentLoader: (_) async => const PlayletCommentPage(),
              // 短评聚合器默认走网络带延迟兜底，单测不关心短评，
              // 直接回空表（与取流失败不走真联网同一做法）。
              shortReviewsLoader: (_) async => const [],
              // 章节取流全是 novel://：进页自动播与点播都不该进视频播放器。
              contentLoader: (_, _) async => {'video_url': _novelUrl},
              playerFactory: () {
                final player = ControlledNativePlayer();
                players.add(player);
                return player;
              },
              onPlaySelection: (index, _, _) => selections.add(index),
              relatedLoader: (_) async => const [],
            ),
          ),
        ),
      );
      // 等历史落定 + 进页自动播裁决 + 形态判定跑完。
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return (selections, players);
    }

    testWidgets('进页自动播跳过小说章节，不推整页、不建播放器', (tester) async {
      final (selections, players) = await pumpNovelDetail(tester);
      expect(selections, isEmpty);
      expect(players, isEmpty);
      // 详情页挂了一个基线就有的待触发 Timer（钉顶单测同款旧账），
      // 测完把假时间推够让它跑完，否则收尾断言报 Timer 未决。
      await tester.pump(const Duration(minutes: 10));
    });

    testWidgets('海报播放钮点小说章节走整页分流', (tester) async {
      final (selections, players) = await pumpNovelDetail(tester);
      await tester.tap(find.byKey(const ValueKey('film-inline-play')));
      for (var i = 0; i < 20 && selections.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(selections, [0]);
      expect(players, isEmpty);
      // 详情页挂了一个基线就有的待触发 Timer（钉顶单测同款旧账），
      // 测完把假时间推够让它跑完，否则收尾断言报 Timer 未决。
      await tester.pump(const Duration(minutes: 10));
    });

    testWidgets('选集格子点小说章节走整页分流', (tester) async {
      final (selections, players) = await pumpNovelDetail(tester);
      // 选集区在滚动区下方，先滚到可见再点（不滚点按会落空）。
      await tester.ensureVisible(
        find.byKey(const ValueKey('series-episode-1')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('series-episode-1')));
      for (var i = 0; i < 20 && selections.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(selections, [1]);
      expect(players, isEmpty);
      // 详情页挂了一个基线就有的待触发 Timer（钉顶单测同款旧账），
      // 测完把假时间推够让它跑完，否则收尾断言报 Timer 未决。
      await tester.pump(const Duration(minutes: 10));
    });
  });
}
