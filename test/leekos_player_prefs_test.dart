import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/leekos_player_prefs.dart';
import 'package:fqapp/services/leekos_structure.dart';
import 'package:fqapp/services/player_menu_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LeekosPlayerPrefs.resetForTest();
    PlayerMenuPreferences.resetForTest();
  });

  tearDown(() {
    LeekosPlayerPrefs.resetForTest();
    PlayerMenuPreferences.resetForTest();
  });

  test('无键时是默认态：形态悬浮窗、大小中、分类全开、字幕扩展默认', () async {
    await LeekosPlayerPrefs.loadAll();
    expect(LeekosPlayerPrefs.floatShape.value, LeekosFloatShape.window);
    expect(LeekosPlayerPrefs.floatSize.value, LeekosFloatSize.medium);
    expect(LeekosPlayerPrefs.inAppFloat.value, isFalse);
    expect(LeekosPlayerPrefs.outsideFloat.value, isFalse);
    expect(
      LeekosPlayerPrefs.categoryEnabled.value.values.every((v) => v),
      isTrue,
    );
    expect(LeekosPlayerPrefs.subtitleBgOpacity.value, 0.5);
    expect(LeekosPlayerPrefs.subtitleBottomOffset.value, 24);
  });

  test('形态/大小/分类/字幕扩展落盘后重载一致', () async {
    await LeekosPlayerPrefs.loadAll();
    await LeekosPlayerPrefs.setFloatShape(LeekosFloatShape.ball);
    await LeekosPlayerPrefs.setFloatSize(LeekosFloatSize.large);
    await LeekosPlayerPrefs.setInAppFloat(true);
    await LeekosPlayerPrefs.setOutsideFloat(true);
    await LeekosPlayerPrefs.setCategoryEnabled('live', false);
    await LeekosPlayerPrefs.setSubtitleBgOpacity(0.8);
    await LeekosPlayerPrefs.setSubtitleBottomOffset(48);

    final raw = await SharedPreferences.getInstance();
    expect(raw.getString('leekos_float_shape'), 'ball');
    expect(raw.getString('leekos_float_size'), 'large');
    expect(raw.getBool('leekos_float_in_app'), isTrue);
    expect(raw.getBool('leekos_category_live'), isFalse);
    expect(raw.getDouble('leekos_subtitle_bg_opacity'), 0.8);
    expect(raw.getDouble('leekos_subtitle_bottom_offset'), 48);

    LeekosPlayerPrefs.resetForTest();
    await LeekosPlayerPrefs.loadAll();
    expect(LeekosPlayerPrefs.floatShape.value, LeekosFloatShape.ball);
    expect(LeekosPlayerPrefs.floatSize.value, LeekosFloatSize.large);
    expect(LeekosPlayerPrefs.categoryEnabled.value['live'], isFalse);
    expect(LeekosPlayerPrefs.categoryEnabled.value['video'], isTrue);
    expect(LeekosPlayerPrefs.subtitleBgOpacity.value, 0.8);
    expect(LeekosPlayerPrefs.subtitleBottomOffset.value, 48);
  });

  test('非法落盘值夹取到合法区间', () async {
    await LeekosPlayerPrefs.loadAll();
    await LeekosPlayerPrefs.setSubtitleBgOpacity(2);
    await LeekosPlayerPrefs.setSubtitleBottomOffset(-5);
    expect(LeekosPlayerPrefs.subtitleBgOpacity.value, 1);
    expect(LeekosPlayerPrefs.subtitleBottomOffset.value, 0);
  });

  test('字幕启用与字号复用现有键，不另起 leekos 键', () async {
    await PlayerMenuPreferences.loadAll();
    await LeekosPlayerPrefs.setSubtitleVisible(false);
    await LeekosPlayerPrefs.setSubtitleFontScale(1.5);

    final raw = await SharedPreferences.getInstance();
    expect(raw.getBool('player_subtitle_visible'), isFalse);
    expect(raw.getDouble('player_subtitle_font_scale'), 1.5);
    expect(
      raw.getKeys().any((k) => k.startsWith('leekos_subtitle_visible')),
      isFalse,
    );
    expect(
      raw.getKeys().any((k) => k.startsWith('leekos_subtitle_font')),
      isFalse,
    );
    expect(PlayerMenuPreferences.subtitleVisible.value, isFalse);
    expect(PlayerMenuPreferences.subtitleStyle.value.fontScale, 1.5);
  });

  test('后台播放复用现有悬浮窗键', () async {
    await LeekosPlayerPrefs.setBackgroundPlayback(true);
    final raw = await SharedPreferences.getInstance();
    expect(raw.getBool('player_floating_window_enabled'), isTrue);
  });
}
