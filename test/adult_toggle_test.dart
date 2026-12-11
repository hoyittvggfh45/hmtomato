// 18 开关（MidnightGate）与成人池：门禁已删（空壳版去游戏，2026-12-10），
// 成人站只按 18 开关显隐，不再按修为分档。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/drama_adult_channel.dart';
import 'package:fqapp/services/drama_feed_adult_mix.dart';
import 'package:fqapp/services/midnight_gate.dart';
import 'package:fqapp/services/site_id_utils.dart';
import 'package:fqapp/pages/video_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => MidnightGate.activated.value = false);

  test('默认关闭，持久化后开启', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await MidnightGate.load(), isFalse);
    await MidnightGate.setEnabled(true);
    expect(MidnightGate.activated.value, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(MidnightGate.key), isTrue);
  });

  test('关闭时成人档与混入池为空', () {
    MidnightGate.activated.value = false;
    expect(adultDramaPool(sites: const []), isEmpty);
    expect(adultMixPool(const []), isEmpty);
    expect(visibleVideoZoneSites(const []), isEmpty);
  });

  test('开启时成人站按登记表进池，不分档', () {
    MidnightGate.activated.value = true;
    expect(isAdultVideoSiteId('missav'), isTrue);
    expect(isAdultVideoSiteId('plain1'), isFalse);
  });
}
