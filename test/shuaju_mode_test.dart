// 刷剧模式纯逻辑单测（移植自 DS `test/binge_mode_test.dart` 的判定口径，
// 按视界 `shuaju_mode.dart` 的函数名改写）：
// - 集数标题 / 完结判定 / 副行 / 选集胶囊 / 计数；
// - 入口守卫；
// - 上一条/下一条可播集（含禁用集跳过）；
// - 竖滑切集方向（上滑下一集、下滑上一集、幅度不够不切）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/shuaju_mode.dart';

void main() {
  group('集数标题', () {
    test('集名自带第N集/第N话直接用', () {
      expect(shuajuEpisodeTitle('第12集', 11), '第12集');
      expect(shuajuEpisodeTitle('第3话', 2), '第3话');
      expect(shuajuEpisodeTitle('<b>第5集</b>', 4), '第5集');
    });

    test('集名不带集号回退序号（1 起）', () {
      expect(shuajuEpisodeTitle('仙逆', 0), '第1集');
      expect(shuajuEpisodeTitle('', 108), '第109集');
    });
  });

  group('完结判定', () {
    test('含完结即完结', () {
      expect(shuajuIsFinished('已完结', 109), isTrue);
      expect(shuajuIsFinished('完结', 109), isTrue);
    });

    test('全N集且 N ≥ 总集数即完结', () {
      expect(shuajuIsFinished('全109集', 109), isTrue);
      expect(shuajuIsFinished('全 109 集', 109), isTrue);
      expect(shuajuIsFinished('全108集', 109), isFalse);
    });

    test('备注没写不推测完结', () {
      expect(shuajuIsFinished('', 109), isFalse);
      expect(shuajuIsFinished('更新至第50集', 109), isFalse);
    });
  });

  group('副行与选集胶囊', () {
    test('副行：第N集 · 全M集 · 已完结 · 线路名，缺项不留空分隔符', () {
      expect(
        shuajuSubtitle(
          episodeNumber: 1,
          total: 109,
          lineName: '千千影视',
          lineCount: 5,
          remarks: '已完结',
        ),
        '第1集 · 全109集 · 已完结 · 千千影视',
      );
      expect(
        shuajuSubtitle(
          episodeNumber: 3,
          total: 109,
          lineName: '在线播放',
          lineCount: 1,
          remarks: '',
        ),
        '第3集 · 全109集',
      );
      expect(
        shuajuSubtitle(
          episodeNumber: 3,
          total: 0,
          lineName: '',
          lineCount: 0,
          remarks: '',
        ),
        '第3集',
      );
    });

    test('选集胶囊：选集 · 已完结 · 全N集', () {
      expect(
        shuajuEpisodesLabel(finished: true, total: 109),
        '选集 · 已完结 · 全109集',
      );
      expect(shuajuEpisodesLabel(finished: false, total: 0), '选集');
    });

    test('计数：当前集/总集数（1 起）', () {
      expect(shuajuCounter(0, 109), '1/109');
      expect(shuajuCounter(108, 109), '109/109');
    });
  });

  group('入口守卫', () {
    test('内联播放链完整才出入口', () {
      expect(
        shuajuEntryAllowed(
          inlinePlayback: true,
          hasContentLoader: true,
          hasEpisodes: true,
          hasPlayable: true,
        ),
        isTrue,
      );
      for (final missing in const [
        (
          inlinePlayback: false,
          hasContentLoader: true,
          hasEpisodes: true,
          hasPlayable: true,
        ),
        (
          inlinePlayback: true,
          hasContentLoader: false,
          hasEpisodes: true,
          hasPlayable: true,
        ),
        (
          inlinePlayback: true,
          hasContentLoader: true,
          hasEpisodes: false,
          hasPlayable: false,
        ),
        (
          inlinePlayback: true,
          hasContentLoader: true,
          hasEpisodes: true,
          hasPlayable: false,
        ),
      ]) {
        expect(
          shuajuEntryAllowed(
            inlinePlayback: missing.inlinePlayback,
            hasContentLoader: missing.hasContentLoader,
            hasEpisodes: missing.hasEpisodes,
            hasPlayable: missing.hasPlayable,
          ),
          isFalse,
        );
      }
    });
  });

  group('切集下标', () {
    test('下一条跳过禁用集，没有返回 null', () {
      bool disabled(int i) => i == 1;
      expect(shuajuNextIndex(0, 3, isDisabled: disabled), 2);
      expect(shuajuNextIndex(1, 3, isDisabled: disabled), 2);
      expect(shuajuNextIndex(2, 3, isDisabled: disabled), isNull);
      expect(shuajuNextIndex(0, 3), 1);
    });

    test('上一条跳过禁用集，没有返回 null', () {
      bool disabled(int i) => i == 1;
      expect(shuajuPrevIndex(2, isDisabled: disabled), 0);
      expect(shuajuPrevIndex(1, isDisabled: disabled), 0);
      expect(shuajuPrevIndex(0, isDisabled: disabled), isNull);
      expect(shuajuPrevIndex(2), 1);
    });
  });

  group('竖滑切集方向', () {
    test('上滑下一集（位移或速度够其一）', () {
      expect(shuajuSwipeStep(dy: -100, velocity: 0), 1);
      expect(shuajuSwipeStep(dy: 0, velocity: -500), 1);
      expect(shuajuSwipeStep(dy: -100, velocity: -500), 1);
    });

    test('下滑上一集（位移或速度够其一）', () {
      expect(shuajuSwipeStep(dy: 100, velocity: 0), -1);
      expect(shuajuSwipeStep(dy: 0, velocity: 500), -1);
    });

    test('幅度不够不切', () {
      expect(shuajuSwipeStep(dy: -30, velocity: -100), 0);
      expect(shuajuSwipeStep(dy: 30, velocity: 100), 0);
      expect(shuajuSwipeStep(dy: 0, velocity: 0), 0);
    });
  });
}
