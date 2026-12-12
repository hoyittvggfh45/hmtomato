import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/mine/rainbow_gear_button.dart';

void main() {
  tearDown(() => backgroundAnimationNotifier.value = true);

  Widget host(VoidCallback onPressed) => MaterialApp(
    home: Scaffold(
      // 默认原始主题浅底：齿轮必须靠深盘+七彩圈立住，不靠主题色。
      backgroundColor: const Color(0xFFFCFAF7),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        actions: [RainbowGearButton(onPressed: onPressed)],
      ),
    ),
  );

  testWidgets('浅底下七彩光圈+深盘垫底+白齿轮齐全，点按进设置', (tester) async {
    backgroundAnimationNotifier.value = false;
    var taps = 0;
    await tester.pumpWidget(host(() => taps++));

    final ring = tester.widget<Container>(
      find.descendant(
        of: find.byKey(const ValueKey('rainbow-gear-ring')),
        matching: find.byType(Container),
      ),
    );
    final ringDecoration = ring.decoration! as BoxDecoration;
    final gradient = ringDecoration.gradient! as SweepGradient;
    expect(gradient.colors, rainbowGearColors);
    expect(gradient.colors.first, gradient.colors.last); // 首尾闭环
    expect(ringDecoration.boxShadow, isNotEmpty); // 发光

    // 伽马射线式七彩光芒层在场（长短交错光线向外射出）。
    final rays = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const ValueKey('rainbow-gear-rays')),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(rays.painter, isA<RainbowGammaRaysPainter>());
    expect((rays.painter! as RainbowGammaRaysPainter).rayCount, 14);

    final disc = tester.widget<Container>(
      find.byKey(const ValueKey('rainbow-gear-disc')),
    );
    final discColor = (disc.decoration! as BoxDecoration).color!;
    expect(discColor.computeLuminance(), lessThan(0.05)); // 深盘垫底

    await tester.tap(find.byKey(const ValueKey('rainbow-gear-button')));
    expect(taps, 1);
  });

  testWidgets('背景动效开时光圈旋转，关时停转', (tester) async {
    backgroundAnimationNotifier.value = true;
    await tester.pumpWidget(host(() {}));

    double ringAngle() {
      final transform = tester.widget<Transform>(
        find.byKey(const ValueKey('rainbow-gear-ring')),
      );
      return transform.transform.getTranslation().x +
          transform.transform.storage[0];
    }

    final before = ringAngle();
    await tester.pump(const Duration(seconds: 2));
    expect(ringAngle(), isNot(before));

    backgroundAnimationNotifier.value = false;
    await tester.pump();
    final stopped = ringAngle();
    await tester.pump(const Duration(seconds: 2));
    expect(ringAngle(), stopped);
  });
}
