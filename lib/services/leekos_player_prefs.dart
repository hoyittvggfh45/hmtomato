/// LeekOS 播放设置页的偏好（fanqie-leekos-1280）：悬浮窗模式 /
/// 形态大小 / 分类开关 / 字幕扩展。
///
/// 键口径——不另起一套冲突的键：
/// - 字幕启用、字号：复用现有 [PlayerMenuPreferences] 的
///   `player_subtitle_visible` / `player_subtitle_font_scale`，本类只
///   转发，不自写同名键；
/// - 后台播放（切后台悬浮窗）：复用 [PlayerPreferences.floatingWindow]
///   的 `player_floating_window_enabled`，本类只转发；
/// - 其余（应用内/外悬浮、形态、大小、分类开关、字幕背景不透明度、
///   字幕距底部）是现有偏好里没有的项，走 `leekos_` 前缀新键。
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'leekos_structure.dart';
import 'player_menu_preferences.dart';
import 'player_preferences.dart';

class LeekosPlayerPrefs {
  LeekosPlayerPrefs._();

  static const _inAppFloatKey = 'leekos_float_in_app';
  static const _outsideFloatKey = 'leekos_float_outside';
  static const _floatShapeKey = 'leekos_float_shape';
  static const _floatSizeKey = 'leekos_float_size';
  static const _subtitleBgOpacityKey = 'leekos_subtitle_bg_opacity';
  static const _subtitleBottomOffsetKey = 'leekos_subtitle_bottom_offset';

  static String categoryKey(String id) => 'leekos_category_$id';

  /// 应用内悬浮（默认关）。
  static final ValueNotifier<bool> inAppFloat = ValueNotifier<bool>(false);

  /// 应用外悬浮（默认关；真生效还需系统悬浮窗权限，见播放设置页）。
  static final ValueNotifier<bool> outsideFloat = ValueNotifier<bool>(false);

  /// 悬浮形态（默认悬浮窗），改动立即落盘。
  static final ValueNotifier<LeekosFloatShape> floatShape =
      ValueNotifier<LeekosFloatShape>(LeekosFloatShape.window);

  /// 悬浮大小（默认中），改动立即落盘。
  static final ValueNotifier<LeekosFloatSize> floatSize =
      ValueNotifier<LeekosFloatSize>(LeekosFloatSize.medium);

  /// 分类开关（默认全开；供首页分组显隐用）。
  static final ValueNotifier<Map<String, bool>> categoryEnabled =
      ValueNotifier<Map<String, bool>>(<String, bool>{
        for (final toggle in kLeekosCategoryToggles) toggle.id: true,
      });

  /// 字幕背景不透明度（0..1，默认 0.5；现有字幕样式里没有此项）。
  static final ValueNotifier<double> subtitleBgOpacity = ValueNotifier<double>(
    0.5,
  );

  /// 字幕距底部（dp，0..120，默认 24；现有字幕样式里没有此项）。
  static final ValueNotifier<double> subtitleBottomOffset =
      ValueNotifier<double>(24);

  static bool _loaded = false;

  static Future<void> loadAll() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      inAppFloat.value = prefs.getBool(_inAppFloatKey) ?? false;
      outsideFloat.value = prefs.getBool(_outsideFloatKey) ?? false;
      floatShape.value = LeekosFloatShape.parse(
        prefs.getString(_floatShapeKey),
      );
      floatSize.value = LeekosFloatSize.parse(prefs.getString(_floatSizeKey));
      categoryEnabled.value = <String, bool>{
        for (final toggle in kLeekosCategoryToggles)
          toggle.id: prefs.getBool(categoryKey(toggle.id)) ?? true,
      };
      subtitleBgOpacity.value = (prefs.getDouble(_subtitleBgOpacityKey) ?? 0.5)
          .clamp(0, 1);
      subtitleBottomOffset.value =
          (prefs.getDouble(_subtitleBottomOffsetKey) ?? 24).clamp(0, 120);
    } catch (_) {
      // 读盘失败保持默认值。
    }
  }

  /// 仅测试用：复位进程内状态，让下一次 [loadAll] 重新读盘。
  @visibleForTesting
  static void resetForTest() {
    _loaded = false;
    inAppFloat.value = false;
    outsideFloat.value = false;
    floatShape.value = LeekosFloatShape.window;
    floatSize.value = LeekosFloatSize.medium;
    categoryEnabled.value = <String, bool>{
      for (final toggle in kLeekosCategoryToggles) toggle.id: true,
    };
    subtitleBgOpacity.value = 0.5;
    subtitleBottomOffset.value = 24;
  }

  static Future<void> setInAppFloat(bool value) async {
    inAppFloat.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_inAppFloatKey, value);
    } catch (_) {}
  }

  static Future<void> setOutsideFloat(bool value) async {
    outsideFloat.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_outsideFloatKey, value);
    } catch (_) {}
  }

  static Future<void> setFloatShape(LeekosFloatShape value) async {
    floatShape.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_floatShapeKey, value.id);
    } catch (_) {}
  }

  static Future<void> setFloatSize(LeekosFloatSize value) async {
    floatSize.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_floatSizeKey, value.id);
    } catch (_) {}
  }

  static Future<void> setCategoryEnabled(String id, bool value) async {
    categoryEnabled.value = <String, bool>{...categoryEnabled.value, id: value};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(categoryKey(id), value);
    } catch (_) {}
  }

  static Future<void> setSubtitleBgOpacity(double value) async {
    subtitleBgOpacity.value = value.clamp(0, 1);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_subtitleBgOpacityKey, subtitleBgOpacity.value);
    } catch (_) {}
  }

  static Future<void> setSubtitleBottomOffset(double value) async {
    subtitleBottomOffset.value = value.clamp(0, 120);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(
        _subtitleBottomOffsetKey,
        subtitleBottomOffset.value,
      );
    } catch (_) {}
  }

  /// 字幕启用：转发到现有 [PlayerMenuPreferences.subtitleVisible]
  ///（键 `player_subtitle_visible`），不另写键。
  static Future<void> setSubtitleVisible(bool value) =>
      PlayerMenuPreferences.setSubtitleVisible(value);

  /// 字幕字号：转发到现有 [PlayerMenuPreferences] 字幕样式
  ///（键 `player_subtitle_font_scale`），只改倍率，其余样式位不动。
  static Future<void> setSubtitleFontScale(double value) =>
      PlayerMenuPreferences.setSubtitleStyle(
        PlayerMenuPreferences.subtitleStyle.value.copyWith(
          fontScale: value.clamp(0.5, 2),
        ),
      );

  /// 后台播放（切后台悬浮窗）：转发到现有
  /// [PlayerPreferences.floatingWindow]（键
  /// `player_floating_window_enabled`），不另写键。
  static Future<void> setBackgroundPlayback(bool value) =>
      PlayerPreferences.setFloatingWindow(value);
}
