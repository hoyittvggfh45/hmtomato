import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_nav_avatar.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

void main() {
  test('轮换下标循环、空名单回落', () {
    expect(actressNavAvatarIndex(0, 0), -1);
    expect(actressNavAvatarIndex(0, 3), 0);
    expect(actressNavAvatarIndex(4, 3), 1);
  });

  test('演员库常开，头像图标恒挂（门禁已删，2026-12-10）', () {
    Widget builder(Widget f) => const SizedBox(key: Key('avatar'));
    final def = bottomNavTabDef('actress', actressIconBuilder: builder);
    expect(def.iconBuilder, isNotNull);
  });

  testWidgets('无头像数据回落原图标', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ActressNavAvatarIcon(
          fallback: const Icon(Icons.people, key: Key('fb')),
          loader: () async => const [],
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('fb')), findsOneWidget);
  });
}
