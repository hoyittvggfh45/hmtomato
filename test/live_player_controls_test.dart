import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/live_player_controls.dart';

void main() {
  group('LiveSeekState 进度条直播点计算', () {
    test('纯直播流（duration 0）：不可 seek，进度满格，落后为 0', () {
      const state = LiveSeekState(
        position: Duration(seconds: 120),
        duration: Duration.zero,
      );
      expect(state.isSeekable, isFalse);
      expect(state.progress, 1.0);
      expect(state.behindLive, Duration.zero);
      expect(state.isAtLiveEdge, isTrue);
    });

    test('可回看流：进度 = position / duration，落后 = duration - position', () {
      const state = LiveSeekState(
        position: Duration(seconds: 1500),
        duration: Duration(seconds: 1800),
      );
      expect(state.isSeekable, isTrue);
      expect(state.progress, closeTo(1500 / 1800, 0.001));
      expect(state.behindLive, const Duration(seconds: 300));
      expect(state.isAtLiveEdge, isFalse);
      expect(state.liveEdge, const Duration(seconds: 1800));
    });

    test('在直播点 2 秒容差内算追上直播', () {
      const atEdge = LiveSeekState(
        position: Duration(seconds: 1799),
        duration: Duration(seconds: 1800),
      );
      expect(atEdge.isAtLiveEdge, isTrue);
      const behind = LiveSeekState(
        position: Duration(seconds: 1700),
        duration: Duration(seconds: 1800),
      );
      expect(behind.isAtLiveEdge, isFalse);
    });

    test('formatTime：分/时两种格式', () {
      expect(LiveSeekState.formatTime(const Duration(seconds: 65)), '01:05');
      expect(
        LiveSeekState.formatTime(const Duration(seconds: 3723)),
        '1:02:03',
      );
    });
  });

  group('LiveSeekState 快进不超直播点', () {
    test('快进 10 秒：正常步进', () {
      const state = LiveSeekState(
        position: Duration(seconds: 100),
        duration: Duration(seconds: 1800),
      );
      expect(state.step(1), const Duration(seconds: 110));
      expect(state.step(-1), const Duration(seconds: 90));
    });

    test('快进到直播点前 5 秒：只进到直播点，不超', () {
      const state = LiveSeekState(
        position: Duration(seconds: 1795),
        duration: Duration(seconds: 1800),
      );
      expect(state.step(1), const Duration(seconds: 1800));
    });

    test('已在直播点快进：原地不动', () {
      const state = LiveSeekState(
        position: Duration(seconds: 1800),
        duration: Duration(seconds: 1800),
      );
      expect(state.step(1), const Duration(seconds: 1800));
    });

    test('快退到 0 之前：夹在 0', () {
      const state = LiveSeekState(
        position: Duration(seconds: 5),
        duration: Duration(seconds: 1800),
      );
      expect(state.step(-1), Duration.zero);
    });

    test('纯直播流快进快退：原地不动（不发 seek）', () {
      const state = LiveSeekState(
        position: Duration(seconds: 120),
        duration: Duration.zero,
      );
      expect(state.step(1), const Duration(seconds: 120));
      expect(state.step(-1), const Duration(seconds: 120));
    });

    test('seekHint 文案：快进/快退/已到直播点', () {
      expect(
        LiveSeekState.seekHint(
          const Duration(seconds: 100),
          const Duration(seconds: 110),
        ),
        '快进 10 秒',
      );
      expect(
        LiveSeekState.seekHint(
          const Duration(seconds: 100),
          const Duration(seconds: 90),
        ),
        '快退 10 秒',
      );
      expect(
        LiveSeekState.seekHint(
          const Duration(seconds: 1800),
          const Duration(seconds: 1800),
        ),
        '已到直播点',
      );
    });
  });

  group('LiveSeekState 可回看 seek', () {
    test('拖动进度条目标夹进窗口', () {
      const state = LiveSeekState(
        position: Duration(seconds: 900),
        duration: Duration(seconds: 1800),
      );
      expect(
        state.clampToWindow(const Duration(seconds: 2000)),
        const Duration(seconds: 1800),
      );
      expect(state.clampToWindow(const Duration(seconds: -30)), Duration.zero);
      expect(
        state.clampToWindow(const Duration(seconds: 600)),
        const Duration(seconds: 600),
      );
    });

    test('左右滑动：按位移占屏宽比例映射窗口时长', () {
      const state = LiveSeekState(
        position: Duration(seconds: 900),
        duration: Duration(seconds: 1800),
      );
      // 右滑半屏 = 前进半个窗口（900 秒），夹在直播点。
      expect(
        state.dragTarget(dx: 400, width: 800),
        const Duration(seconds: 1800),
      );
      // 左滑 1/4 屏 = 后退 450 秒。
      expect(
        state.dragTarget(dx: -200, width: 800),
        const Duration(seconds: 450),
      );
      // 左滑超窗口起点：夹在 0。
      expect(state.dragTarget(dx: -800, width: 800), Duration.zero);
    });

    test('左右滑动：纯直播流返回 null（不可 seek）', () {
      const state = LiveSeekState(
        position: Duration(seconds: 120),
        duration: Duration.zero,
      );
      expect(state.dragTarget(dx: 400, width: 800), isNull);
    });
  });

  group('LiveFullscreenState 双击/按钮全屏切换', () {
    test('toggle 翻转方向：横屏 -> 竖屏 -> 横屏', () {
      final state = LiveFullscreenState(landscape: true);
      expect(state.isLandscape, isTrue);
      expect(state.showsExitIcon, isTrue);
      expect(state.toggle(), isFalse);
      expect(state.isLandscape, isFalse);
      expect(state.showsExitIcon, isFalse);
      expect(state.toggle(), isTrue);
    });

    test('双击与按钮共用同一 toggle：两次切换回到原状态', () {
      final state = LiveFullscreenState(landscape: false);
      state.toggle(); // 双击
      state.toggle(); // 全屏按钮
      expect(state.isLandscape, isFalse);
    });
  });

  // Widget 层说明：LivePlayerPage 的底栏在测试里无法点按验证——
  // 测试环境没有原生播放器，起播必然失败，报错卡（Positioned.fill）
  // 盖住底栏；控制条 3 秒自动隐藏后也不在树里。这是
  // live_player_page_test.dart 已注明的同款限制。底栏的全部状态机
  // （进度/快进夹取/全屏切换）都在上面的纯逻辑单测里覆盖，
  // 页里双击与全屏按钮共用同一 _toggleFullscreen，按钮的
  // enabled/置灰只取决于 isSeekable。真机验证见报告未验项。
}
