import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/bottom_nav_prefs.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

void main() {
  test('默认顺序含服务页签，且在“我的”之前', () {
    expect(kBottomNavDefaultOrder.length, 8);
    expect(kBottomNavDefaultOrder[6], 'service');
    expect(kBottomNavDefaultOrder[7], 'mine');
    expect(kBottomNavDefaultOrder, [
      'game',
      'home',
      'drama',
      'actress',
      'live',
      'library',
      'service',
      'mine',
    ]);
  });

  test('存量顺序缺服务时补到末尾，不打乱存量顺序', () {
    final state = resolveBottomNavState([
      'game',
      'home',
      'drama',
      'actress',
      'live',
      'library',
      'mine',
    ], null);
    expect(state.order, [
      'game',
      'home',
      'drama',
      'actress',
      'live',
      'library',
      'mine',
      'service',
    ]);
  });

  test('存量顺序完整时原样保留', () {
    final state = resolveBottomNavState([
      'mine',
      'home',
      'service',
      'game',
      'drama',
      'actress',
      'live',
      'library',
    ], null);
    expect(state.order.first, 'mine');
    expect(state.order, contains('service'));
  });

  test('服务页签展示定义：图标 + 标签“服务”', () {
    final def = bottomNavTabDef('service', actressUnlocked: true);
    expect(def.id, 'service');
    expect(def.label, '服务');
  });
}
