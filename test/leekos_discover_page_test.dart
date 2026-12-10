import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/search_discovery.dart';
import 'package:fqapp/pages/leekos_discover_page.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/shelf_store.dart';

MediaItem fakeItem(String title) => MediaItem(
  id: 'id-$title',
  title: title,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'film',
);

void main() {
  testWidgets('发现页四段：热搜/频道/最近添加/平台格都有真实数据', (tester) async {
    tester.view.physicalSize = const Size(800, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: LeekosDiscoverPage(
          hotLoader: () async => const HotSearch(
            entries: [
              HotSearchEntry(title: '模范出租车', hotValue: '183.8万', badge: '热'),
            ],
          ),
          liveLoader: () async => [
            LiveChannel(title: 'CCTV1综合', url: 'http://x', number: '001'),
            LiveChannel(title: '辽宁卫视', url: 'http://x', number: '032'),
          ],
          localLoader: () async => [
            ShelfRecord(
              item: fakeItem('最近入架影片'),
              addedAt: DateTime(2026, 12, 10),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('点播·热门推荐'), findsOneWidget);
    expect(find.text('模范出租车'), findsOneWidget);
    expect(find.text('热 · 183.8万'), findsOneWidget);
    expect(find.text('直播·我的频道'), findsOneWidget);
    expect(find.text('CCTV1综合'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);
    expect(find.text('辽宁卫视'), findsOneWidget);
    expect(find.text('本地·最近添加'), findsOneWidget);
    expect(find.text('最近入架影片'), findsOneWidget);
    expect(find.text('网页·收藏夹'), findsOneWidget);
    expect(find.text('Bilibili'), findsOneWidget);
    expect(find.text('爱奇艺'), findsOneWidget);
  });

  testWidgets('三段无数据时显示空态，不编造', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LeekosDiscoverPage(
          hotLoader: () async => HotSearch.empty,
          liveLoader: () async => const <LiveChannel>[],
          localLoader: () async => const <ShelfRecord>[],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无热搜数据。'), findsOneWidget);
    expect(find.text('暂无直播频道。'), findsOneWidget);
    expect(find.text('暂无最近添加：书架还是空的。'), findsOneWidget);
    // 平台格是展示入口，不是用户收藏数据，仍画出。
    expect(find.text('Bilibili'), findsOneWidget);
  });

  testWidgets('取数失败时显示失败空态', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LeekosDiscoverPage(
          hotLoader: () async => throw StateError('断网'),
          liveLoader: () async => throw StateError('断网'),
          localLoader: () async => throw StateError('断网'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('热搜拉取失败，请稍后重试。'), findsOneWidget);
    expect(find.text('直播频道拉取失败，请稍后重试。'), findsOneWidget);
    expect(find.text('最近添加读取失败，请稍后重试。'), findsOneWidget);
  });
}
