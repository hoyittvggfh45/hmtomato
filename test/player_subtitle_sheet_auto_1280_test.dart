// 字幕弹层打开即自动搜挂（1280 批）：
// - 打开弹层自动搜索在线字幕，不用再点「搜索字幕」；
// - 有匹配结果默认挂最佳一条并打开字幕显示；
// - 无结果给明确空态（不是空白）；
// - 长标题换行显示不截断；
// - 已挂载时不重搜；关键词为空不发空请求。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/subtitle_online.dart';
import 'package:fqapp/widgets/player/player_track_picker.dart';

import 'support/fakes.dart';

class _FakeSubtitleService extends OnlineSubtitleService {
  _FakeSubtitleService({this.results = const [], this.downloadThrows = false});

  final List<OnlineSubtitle> results;
  final bool downloadThrows;
  int searchCalls = 0;
  int downloadCalls = 0;
  String lastKeyword = '';

  @override
  Future<List<OnlineSubtitle>> searchAll(String keyword) async {
    searchCalls++;
    lastKeyword = keyword;
    return results;
  }

  @override
  Future<MountedSubtitle> download(
    OnlineSubtitle sub, {
    String keyword = '',
  }) async {
    downloadCalls++;
    if (downloadThrows) throw SubtitlePackException('下载失败');
    return MountedSubtitle(
      name: sub.title,
      cues: const [
        SubtitleCue(Duration.zero, Duration(seconds: 2), '你好'),
      ],
      sourceId: 'online:test:1',
    );
  }
}

const _result = OnlineSubtitle(
  site: SubtitleSite.cat,
  id: '1',
  title: 'JQJ-019',
  lang: '简体',
  format: 'srt',
  downloadUrl: 'https://example.test/jqj-019.srt',
);

Future<void> _openSheet(
  WidgetTester tester, {
  required String title,
  OnlineSubtitleService? service,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showPlayerTrackPicker(
              context: context,
              player: FakeNativePlayer(),
              section: PlayerTrackSection.subtitles,
              seriesTitle: title,
              subtitleService: service,
            ),
            child: const Text('打开字幕'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开字幕'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlayerMenuPreferences.resetForTest();
    mountedSubtitle.value = null;
  });

  tearDown(() {
    mountedSubtitle.value = null;
    PlayerMenuPreferences.resetForTest();
  });

  group('弹层打开自动搜挂', () {
    testWidgets('打开即自动搜索，有结果默认挂最佳一条并开显示', (tester) async {
      final service = _FakeSubtitleService(results: const [_result]);
      await _openSheet(
        tester,
        title: 'JQJ-019 人妻秘書、汗と…',
        service: service,
      );

      expect(service.searchCalls, 1);
      expect(service.lastKeyword, contains('JQJ-019'));
      expect(service.downloadCalls, 1);
      expect(mountedSubtitle.value, isNotNull);
      expect(mountedSubtitle.value!.name, 'JQJ-019');
      expect(PlayerMenuPreferences.subtitleVisible.value, isTrue);
      expect(find.textContaining('已挂载'), findsOneWidget);
    });

    testWidgets('无结果给明确空态，不是空白', (tester) async {
      final service = _FakeSubtitleService(results: const []);
      await _openSheet(tester, title: 'JQJ-019 人妻秘書', service: service);

      expect(service.searchCalls, 1);
      expect(service.downloadCalls, 0);
      expect(mountedSubtitle.value, isNull);
      expect(find.textContaining('暂无在线字幕'), findsOneWidget);
      expect(find.textContaining('可修改上方关键词再搜'), findsOneWidget);
    });

    testWidgets('自动挂载失败留结果列表给手动点选', (tester) async {
      final service = _FakeSubtitleService(
        results: const [_result],
        downloadThrows: true,
      );
      await _openSheet(tester, title: 'JQJ-019', service: service);

      expect(service.searchCalls, 1);
      expect(mountedSubtitle.value, isNull);
      expect(find.textContaining('自动挂载失败'), findsOneWidget);
      expect(find.textContaining('JQJ-019'), findsWidgets);
    });

    testWidgets('已挂载时不重搜', (tester) async {
      mountedSubtitle.value = const MountedSubtitle(
        name: '已挂的字幕',
        cues: [SubtitleCue(Duration.zero, Duration(seconds: 2), '你好')],
      );
      final service = _FakeSubtitleService(results: const [_result]);
      await _openSheet(tester, title: 'JQJ-019', service: service);

      expect(service.searchCalls, 0);
      expect(find.text('已挂的字幕'), findsOneWidget);
    });

    testWidgets('关键词为空不发空请求，给明确空态', (tester) async {
      final service = _FakeSubtitleService(results: const [_result]);
      await _openSheet(tester, title: '', service: service);

      expect(service.searchCalls, 0);
      expect(find.textContaining('无片名'), findsOneWidget);
    });
  });

  group('标题不截断', () {
    test('JQJ-019 长标题提关键词为番号', () {
      expect(
        AutoSubtitle.keywordForTitle('JQJ-019 人妻秘書、汗と…'),
        'JQJ-019',
      );
    });

    testWidgets('搜索框允许多行换行，长标题不截断', (tester) async {
      const longTitle = 'JQJ-019 人妻秘書、汗と涙が滴るような情事の記録完全版';
      final service = _FakeSubtitleService(results: const []);
      await _openSheet(tester, title: longTitle, service: service);

      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.maxLines, greaterThan(1));
      expect(field.controller!.text, longTitle);
    });
  });
}
