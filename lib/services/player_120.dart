/// 1.2.0 清单播放器组（2026-12-10）：长按倍速手势、进度条预览图门禁、
/// 屏显图标大小、本剧集固定倍速。
///
/// 只放可单测的纯判定与轻量持久化；控件/通道接线在各自文件里。
/// 鉴权零触碰：本文件不读不写任何鉴权键。
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'player_extras.dart';
import 'player_preferences.dart';

// ── 4. 长按倍速：上滑加档 / 下滑减档 / 横滑固定 ──────────────────────

/// 长按倍速可调档位（与菜单「长按倍速」可选值同表，默认起步 3.0x）。
/// 比例尺（`PlayerPreferences.playbackRates`）另含 0.75/1/1.25，
/// 长按只在加速档里调，不掉回 1x 以下。
const List<double> longPressBoostSteps = <double>[1.5, 2.0, 2.5, 3.0];

/// 上滑一档（到顶停在 3.0x，不循环）；当前值不在表里时按最接近档起步。
double stepLongPressBoostRateUp(double current) {
  final index = _nearestBoostStepIndex(current);
  if (index >= longPressBoostSteps.length - 1) {
    return longPressBoostSteps.last;
  }
  return longPressBoostSteps[index + 1];
}

/// 下滑一档（到底停在 1.5x，不循环）。
double stepLongPressBoostRateDown(double current) {
  final index = _nearestBoostStepIndex(current);
  if (index <= 0) return longPressBoostSteps.first;
  return longPressBoostSteps[index - 1];
}

int _nearestBoostStepIndex(double current) {
  var best = 0;
  for (var i = 1; i < longPressBoostSteps.length; i++) {
    if ((longPressBoostSteps[i] - current).abs() <
        (longPressBoostSteps[best] - current).abs()) {
      best = i;
    }
  }
  return best;
}

/// 长按倍速控制器：按住期间的档位状态机。
///
/// - 起步档 = 菜单「长按倍速」偏好（默认 3.0x）；
/// - 上滑加档、下滑减档：每 [pixelsPerStep]（默认 48px）一档，
///   不足一步不跳档，累计位移跨步才进档；
/// - 横滑固定：按住期间向右滑满 [lockSlidePixels]（默认 64px）
///   即锁定当前档，松手不恢复原速；再长按一次解锁并恢复原速，
///   或在倍速面板里另选一档也会解锁；
/// - [release] 返回松手后应恢复的倍速：未锁定返回起播前原速，
///   已锁定返回 null（保持当前档）。
class LongPressBoostController {
  LongPressBoostController({
    required this.baseRate,
    required double initialRate,
    this.pixelsPerStep = 48,
    this.lockSlidePixels = 64,
  }) : _rate = initialRate;

  /// 松手后应恢复的倍速（起播前全局倍速）。
  final double baseRate;

  /// 每调一档需要的垂直滑动距离（逻辑像素）。
  final double pixelsPerStep;

  /// 横滑锁定需要的向右滑动距离（逻辑像素）。
  final double lockSlidePixels;

  double _rate;
  double _accumulatedDy = 0;
  double _accumulatedDx = 0;
  bool _locked = false;

  double get currentRate => _rate;
  bool get locked => _locked;

  /// 垂直滑动增量：dy < 0 上滑（加档）、dy > 0 下滑（减档）。
  /// 返回档位是否变了（调用方变了才下发 setRate / 刷新屏显）。
  bool applyVerticalDrag(double dy) {
    if (_locked) return false;
    _accumulatedDy += dy;
    var changed = false;
    while (_accumulatedDy <= -pixelsPerStep) {
      final next = stepLongPressBoostRateUp(_rate);
      if (next == _rate) {
        _accumulatedDy = 0;
        break;
      }
      _rate = next;
      _accumulatedDy += pixelsPerStep;
      changed = true;
    }
    while (_accumulatedDy >= pixelsPerStep) {
      final next = stepLongPressBoostRateDown(_rate);
      if (next == _rate) {
        _accumulatedDy = 0;
        break;
      }
      _rate = next;
      _accumulatedDy -= pixelsPerStep;
      changed = true;
    }
    return changed;
  }

  /// 横向滑动增量：向右滑满阈值即锁定。返回是否刚锁定。
  bool applyHorizontalDrag(double dx) {
    if (_locked) return false;
    _accumulatedDx += dx;
    if (_accumulatedDx >= lockSlidePixels) {
      _locked = true;
      return true;
    }
    return false;
  }

  /// 松手：未锁定返回应恢复的原速，已锁定返回 null（保持当前档）。
  double? release() => _locked ? null : baseRate;
}

// ── 4. 本剧集固定倍速 ────────────────────────────────────────────────

/// 本剧集固定倍速：同一剧集内（以 [keyFor] 为键）锁定一档倍速，
/// 切集/重进仍用该档；关掉开关或换档即清除，只影响本剧集，不动全局倍速。
class EpisodeFixedRateStore {
  EpisodeFixedRateStore._();

  static const _keyPrefix = 'player_fixed_rate_v1:';

  /// 进程内缓存：chrome 在切集关键路径上同步读，不 await 读盘。
  static final Map<String, double> _cache = {};
  static bool _loaded = false;

  /// 剧集键：剧名 + 集名（两者都空时回空串，调用方不得用空键固定）。
  static String keyFor({required String title, required String episodeTitle}) {
    final key = '${title.trim()}|${episodeTitle.trim()}';
    return key == '|' ? '' : key;
  }

  /// 预热缓存（启动/进页时调一次即可；失败保持空缓存，不挡播放）。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (!key.startsWith(_keyPrefix)) continue;
        final value = prefs.getDouble(key);
        if (value != null) {
          _cache[key.substring(_keyPrefix.length)] = normalizePlaybackRate(
            value,
          );
        }
      }
    } catch (_) {
      // 读盘失败保持空缓存。
    }
  }

  /// 仅测试用：复位进程内状态。
  static void resetForTest() {
    _loaded = false;
    _cache.clear();
  }

  /// 本剧集固定档（无固定返回 null）。空键永远返回 null。
  static double? pinnedRateFor(String episodeKey) {
    if (episodeKey.isEmpty) return null;
    return _cache[episodeKey];
  }

  static bool isPinned(String episodeKey) => pinnedRateFor(episodeKey) != null;

  static Future<void> pin(String episodeKey, double rate) async {
    if (episodeKey.isEmpty) return;
    final normalized = normalizePlaybackRate(rate);
    _cache[episodeKey] = normalized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_keyPrefix + episodeKey, normalized);
    } catch (_) {
      // 落盘失败不掀界面：内存值已改，本次运行内生效。
    }
  }

  static Future<void> clear(String episodeKey) async {
    if (episodeKey.isEmpty) return;
    _cache.remove(episodeKey);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyPrefix + episodeKey);
    } catch (_) {}
  }
}

// ── 5. 进度条拖动预览图：只显已缓冲 ──────────────────────────────────

/// 进度条预览图门禁。
///
/// 预览图（关键帧抽帧图）只在目标时间已缓冲时显示：
/// - [bufferedEnd] 为空 = 内核没上报缓冲末端（MPV/MDK 等私有内核、
///   或尚未收到第一条缓冲事件），一律不显示；
/// - 加密分片（[encrypted]，C 加密核走私有流）不支持抽帧预览；
/// - 私有内核（[privateKernel]，非 EXO 路）同样不支持；
/// - 不支持时只返回 false/不显示，**不抛错、不弹提示**。
class SeekPreviewGate {
  SeekPreviewGate._();

  static bool thumbnailAvailable({
    required Duration target,
    required Duration? bufferedEnd,
    required bool encrypted,
    required bool privateKernel,
  }) {
    if (encrypted || privateKernel) return false;
    final end = bufferedEnd;
    if (end == null) return false;
    if (target < Duration.zero) return false;
    return target <= end;
  }

  /// 门禁 + 最近关键帧合一：门禁不过直接返回 null（界面不显图，
  /// 不报错）；过了才按 [KeyframePreview.nearest] 取最近帧。
  static KeyframeTick? resolveTick({
    required KeyframePreview preview,
    required Duration target,
    required Duration? bufferedEnd,
    required bool encrypted,
    required bool privateKernel,
  }) {
    if (!thumbnailAvailable(
      target: target,
      bufferedEnd: bufferedEnd,
      encrypted: encrypted,
      privateKernel: privateKernel,
    )) {
      return null;
    }
    return preview.nearest(target);
  }
}

// ── 6. 屏显图标大小 ──────────────────────────────────────────────────

/// 屏显图标大小（`PlayerOsdSettings.iconSize` 的档位口径）：
/// 默认 22（与顶栏返回键原尺寸一致），步进 1，范围 16..32。
/// iOS 电量/时间屏显问题本壳是安卓/鸿蒙，不做，只记于此：
/// 对照 App 的 iOS 顶栏电量时间遮挡在本壳不存在（安卓状态栏由系统绘），
/// 不改系统 UI、不做 iOS 分支。
class OsdIconSize {
  OsdIconSize._();

  static const int defaultSize = 22;
  static const int minSize = 16;
  static const int maxSize = 32;

  static int normalize(int value) => value.clamp(minSize, maxSize);
}
