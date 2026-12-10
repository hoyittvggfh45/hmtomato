import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/leekos_service_order.dart';
import 'package:fqapp/services/leekos_structure.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('无键时是默认顺序', () async {
    final prefs = LeekosServiceOrderPrefs();
    expect(await prefs.load(), kLeekosServiceCardIds);
  });

  test('存量缺卡时规整补齐，未知卡丢弃', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLeekosServiceOrderKey: ['source', '未知卡', 'tmdb'],
    });
    final prefs = LeekosServiceOrderPrefs();
    expect(await prefs.load(), [
      'source',
      'tmdb',
      'download',
      'toolbox',
      'material',
      'danmaku',
      'cloud',
      'local',
    ]);
  });

  test('move 落盘后新实例重载一致', () async {
    final prefs = LeekosServiceOrderPrefs();
    await prefs.load();
    await prefs.move('source', 0);
    expect(prefs.order.first, 'source');
    final raw = await SharedPreferences.getInstance();
    expect(raw.getStringList(kLeekosServiceOrderKey)?.first, 'source');

    final reloaded = LeekosServiceOrderPrefs();
    expect(await reloaded.load(), prefs.order);
  });

  test('move 未知 id 与原地移动不动', () async {
    final prefs = LeekosServiceOrderPrefs();
    final before = await prefs.load();
    await prefs.move('不存在', 0);
    await prefs.move('tmdb', 0);
    expect(prefs.order, before);
  });
}
