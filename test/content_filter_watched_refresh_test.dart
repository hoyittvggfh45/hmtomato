// C-B8：历史写入后 watchedIds 缓存跟随刷新——新看的记录不用等
// 重启/改设置就进入「已看隐藏」判定。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/content_filter.dart';
import 'package:fqapp/services/library_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LibraryStore.instance;
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ContentFilterPreferences.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp(
      'fqapp-content-filter-watched-test-',
    );
    Hive.init(directory.path);
    await store.init();
  });

  tearDown(() async {
    ContentFilterPreferences.instance.resetForTest();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('addHistory 后 watchedIds 立即含新 id，不用手动 refresh', () async {
    ContentFilterPreferences.instance.config.value =
        const ContentFilterConfig(hideWatched: true);
    ContentFilterPreferences.instance.refreshWatched();
    expect(ContentFilterPreferences.instance.watchedIds, isEmpty);

    await store.addHistory({
      'id': 'v-watched-1',
      'title': '刚看过的影片',
      'time': 100,
    });

    expect(
      ContentFilterPreferences.instance.watchedIds,
      contains('v-watched-1'),
    );
  });

  test('再写一条后两条都在快照里', () async {
    ContentFilterPreferences.instance.config.value =
        const ContentFilterConfig(hideWatched: true);
    await store.addHistory({'id': 'v-a', 'title': '影片 A', 'time': 100});
    await store.addHistory({'id': 'v-b', 'title': '影片 B', 'time': 200});
    expect(
      ContentFilterPreferences.instance.watchedIds,
      containsAll(['v-a', 'v-b']),
    );
  });

  test('已看隐藏关着时不付快照重建代价（热路径守卫）', () async {
    expect(
      ContentFilterPreferences.instance.config.value.hideWatched,
      isFalse,
    );
    final buildsBefore = store.historySnapshotBuilds;
    await store.addHistory({'id': 'v-c', 'title': '影片 C', 'time': 100});
    expect(store.historySnapshotBuilds, buildsBefore);
    expect(
      ContentFilterPreferences.instance.watchedIds,
      isNot(contains('v-c')),
    );
  });
}
