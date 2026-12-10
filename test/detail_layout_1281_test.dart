import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

/// 详情页布局 1281（2026-12-10 用户令）：
/// 1. 「追剧 / 刷剧 / 一起看」不再占一整行大按钮，改成跟标题同一行平铺
///    的小芯片（高 26、字号 12）；
/// 2. 详情工具行（分享 / 复制 / 刷新 / 页面净化开关）整行删掉，不留空行。
void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp(
      'detail-layout-1281-test-',
    );
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ShelfStore.instance.clear();
  });

  Future<void> pumpFilmDetail(
    WidgetTester tester, {
    Future<Map<String, dynamic>> Function(String, String)? contentLoader,
  }) async {
    final list = [chapterAt(0), chapterAt(1)];
    await tester.pumpWidget(
      hostPage(
        KeyedSubtree(
          key: UniqueKey(),
          child: SeriesDetailPage(
            seriesId: 'film-1',
            historyStore: MemoryReaderStore(),
            title: '抽象三国第一季',
            cover: '',
            episodes: list,
            seriesLoader: (_) async => seriesDetailFixture(
              episodeCount: list.length,
              episodeLabel: '共${list.length}集',
            ),
            siteDetailLoader: (_) async => const FilmSiteDetail(
              synopsis: '这是一段影视简介。',
              extra: {'play_from': 'MissAV'},
              stills: [],
            ),
            commentLoader: (_) async => const PlayletCommentPage(),
            contentLoader: contentLoader,
            playerFactory: () => ControlledNativePlayer(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  testWidgets('标题行：追剧/刷剧/一起看是小芯片，跟标题同一行', (tester) async {
    await pumpFilmDetail(
      tester,
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId.mp4',
      },
    );
    // 三颗芯片都在，key 照旧。
    expect(find.byKey(const ValueKey('film-detail-follow')), findsOneWidget);
    expect(find.byKey(const ValueKey('film-detail-shuaju')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('film-detail-watch-together')),
      findsOneWidget,
    );
    expect(find.text('追剧'), findsOneWidget);
    expect(find.text('刷剧'), findsOneWidget);
    expect(find.text('一起看'), findsOneWidget);
    // 芯片高 26（原来大按钮高 44）。
    final followSize = tester.getSize(
      find.byKey(const ValueKey('film-detail-follow')),
    );
    expect(followSize.height, 26);
    final shuajuSize = tester.getSize(
      find.byKey(const ValueKey('film-detail-shuaju')),
    );
    expect(shuajuSize.height, 26);
    // 芯片与标题同一行：纵向中心基本对齐（标题换行时允差一行高）。
    final titleCenter = tester.getCenter(
      find.byKey(const ValueKey('film-detail-title')),
    );
    final followCenter = tester.getCenter(
      find.byKey(const ValueKey('film-detail-follow')),
    );
    expect((titleCenter.dy - followCenter.dy).abs(), lessThan(24));
    // 标题行与芯片在同一横排：芯片纵向位置高于集数行。
    final countTop = tester.getTopLeft(find.text('共 2 集 · 当前第 1 集'));
    expect(followCenter.dy, lessThan(countTop.dy));
    // 短评区 RequestBudget 带 4.5 秒延时定时器（基线同款旧账，见报告）：
    // 尽量跑完它；若后台重取又武装新的，属既有抖动。
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('工具行整行已删：分享/复制/刷新/净化都不在页上', (tester) async {
    await pumpFilmDetail(tester);
    expect(find.byKey(const ValueKey('film-detail-tools')), findsNothing);
    expect(find.text('分享'), findsNothing);
    expect(find.text('刷新'), findsNothing);
    expect(find.text('净化'), findsNothing);
    // 工具行删了不留空行：站源卡片之后仍是信息/选集，选集区不受影响。
    expect(find.text('站源： MissAV'), findsOneWidget);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('简介'), findsOneWidget);
    // 短评区 RequestBudget 带 4.5 秒延时定时器（基线同款旧账，见报告）：
    // 尽量跑完它；若后台重取又武装新的，属既有抖动。
    await tester.pump(const Duration(seconds: 5));
  });
}
