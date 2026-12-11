import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/drama_adult_channel.dart';
import 'package:fqapp/services/drama_feed_adult_mix.dart';
import 'package:fqapp/services/midnight_gate.dart';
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

  test('关闭时成人档位不解锁、短剧成人池与混入池为空、影视站表为空', () {
    MidnightGate.activated.value = false;
    expect(adultTierUnlocked(0, 999999), isFalse);
    expect(adultDramaPool(xp: 999999, sites: const []), isEmpty);
    expect(adultMixPool(const []), isEmpty);
    expect(visibleVideoZoneSites(const [], 999999), isEmpty);
  });

  test('开启时恢复分档解锁口径', () {
    MidnightGate.activated.value = true;
    expect(adultTierUnlocked(0, 999999), isTrue);
  });
}
