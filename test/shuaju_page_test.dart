// 刷剧页组件测（只写一个用例走完全程：起播要经 LibraryStore 单例写链，
// 同文件多个用例连续起播在本机有挂死前科，见
// film_inline_autoplay_test.dart 文件头）：
// - 进页自动起播第 1 集，顶栏计数 `1/3`、副行 `第1集 · 全3集 · 已完结 · 千千影视`；
// - 第 1 集播完自动切第 2 集（会话完播连播），计数变 `2/3`；
// - 上滑切到第 3 集，计数变 `3/3`；
// - 最后一集播完停完播态（「已播完」+ 重播钮），不再建播放器；
// - 系统返回退出回详情，带回最后集号 2。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/shuaju_page.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

class _HostPage extends StatefulWidget {
  const _HostPage();

  @override
  State<_HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<_HostPage> {
  int? returned;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              key: const ValueKey('host-open'),
              onPressed: () async {
                final result = await Navigator.of(context).push<int>(
                  MaterialPageRoute<int>(
                    builder: (_) => ShuajuPage(
                      seriesId: 'shuaju',
                      title: '测试片',
                      coverUrl: '',
                      episodes: [
                        Chapter(
                          itemId: 'shuaju-1',
                          title: '第1集',
                          volumeName: '剧集',
                        ),
                        Chapter(
                          itemId: 'shuaju-2',
                          title: '第2集',
                          volumeName: '剧集',
                        ),
                        Chapter(
                          itemId: 'shuaju-3',
                          title: '第3集',
                          volumeName: '剧集',
                        ),
                      ],
                      startIndex: 0,
                      contentLoader: (itemId, tab) async => {
                        'video_url': 'https://example.invalid/$itemId.mp4',
                      },
                      playerFactory: () {
                        final player = ControlledNativePlayer();
                        _players.add(player);
                        return player;
                      },
                      historyStore: MemoryReaderStore(),
                      lineName: '千千影视',
                      lineCount: 5,
                      remarks: '已完结',
                    ),
                  ),
                );
                if (!mounted) return;
                setState(() => returned = result);
              },
              child: const Text('打开刷剧'),
            ),
            Text('returned: $returned', key: const ValueKey('host-returned')),
          ],
        ),
      ),
    );
  }
}

final _players = <ControlledNativePlayer>[];

Future<void> _until(
  WidgetTester tester,
  bool Function() condition, {
  int rounds = 50,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
  fail('等待条件超时');
}

/// 控制栏 3 秒自动隐藏：断言前先确认计数可见，藏了就点画面唤回。
Future<void> _ensureControlsVisible(WidgetTester tester) async {
  if (find.byKey(const ValueKey('shuaju-counter')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('shuaju-video-area')));
    await tester.pump();
  }
  expect(find.byKey(const ValueKey('shuaju-counter')), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _players.clear();
    SharedPreferences.setMockInitialValues({});
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  tearDown(() {
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  testWidgets('刷剧全程：起播→完播连播→上滑切集→末集完播态→返回带回集号', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: _HostPage()));
    await tester.tap(find.byKey(const ValueKey('host-open')));
    await tester.pump();

    // 进页自动起播第 1 集。
    await _until(tester, () => _players.isNotEmpty);
    expect(_players, hasLength(1));
    _players.single.emitFirstFrame();
    await tester.pump();
    await _ensureControlsVisible(tester);
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('第1集 · 全3集 · 已完结 · 千千影视'), findsOneWidget);
    expect(find.text('第1集'), findsOneWidget);

    // 第 1 集播完 → 自动切第 2 集起播，计数跟着变。
    _players[0].emitCompleted();
    await _until(tester, () => _players.length == 2);
    _players[1].emitFirstFrame();
    await tester.pump();
    await _ensureControlsVisible(tester);
    expect(find.text('2/3'), findsOneWidget);
    expect(find.text('第2集 · 全3集 · 已完结 · 千千影视'), findsOneWidget);

    // 上滑切到第 3 集。
    await tester.fling(
      find.byKey(const ValueKey('shuaju-video-area')),
      const Offset(0, -300),
      1000,
    );
    await _until(tester, () => _players.length == 3);
    _players[2].emitFirstFrame();
    await tester.pump();
    await _ensureControlsVisible(tester);
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('第3集 · 全3集 · 已完结 · 千千影视'), findsOneWidget);

    // 最后一集播完 → 停完播态：出「已播完」+ 重播钮，不再建播放器。
    _players[2].emitCompleted();
    await _until(
      tester,
      () => find.byKey(const ValueKey('shuaju-replay')).evaluate().isNotEmpty,
    );
    expect(find.textContaining('已播完'), findsOneWidget);
    expect(_players, hasLength(3));

    // 系统返回退出回详情，带回最后集号 2（走 PopScope 的系统返回分发，
    // 不经过页内返回钮；pageBack 在测试默认平台下找 Cupertino 返回钮，
    // 这里直接调 handlePopRoute）。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('host-returned')), findsOneWidget);
    expect(find.text('returned: 2'), findsOneWidget);
  });
}
