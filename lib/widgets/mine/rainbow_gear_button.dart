import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/app_theme.dart';

/// 设置齿轮的七彩祥云色带（红橙黄绿青蓝紫，首尾同色闭环）。
const List<Color> rainbowGearColors = [
  Color(0xFFFF3B30),
  Color(0xFFFF9500),
  Color(0xFFFFCC00),
  Color(0xFF34C759),
  Color(0xFF22D3EE),
  Color(0xFF3B82F6),
  Color(0xFFAF52DE),
  Color(0xFFFF3B30),
];

/// 伽马射线式放射光芒画笔：长短交错的七彩光线从齿轮中心
/// 向外射出（用户 2026-12-12 补形态：「要旋转像伽马射线一样
/// 旋转射出七彩光晕」），随光圈一起旋转，带柔光模糊。
class RainbowGammaRaysPainter extends CustomPainter {
  const RainbowGammaRaysPainter({this.rayCount = 14});

  /// 光线条数（长短交错，七彩循环上色）。
  final int rayCount;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = size.width / 2;
    for (var i = 0; i < rayCount; i++) {
      final long = i.isEven;
      final inner = maxRadius * 0.34;
      final outer = maxRadius * (long ? 1.0 : 0.72);
      final angle = i * 2 * math.pi / rayCount;
      final color = rainbowGearColors[i % (rainbowGearColors.length - 1)];
      final paint = Paint()
        ..color = color.withValues(alpha: long ? 0.85 : 0.55)
        ..strokeWidth = long ? 2.6 : 1.8
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6);
      canvas.drawLine(
        center + Offset(math.cos(angle), math.sin(angle)) * inner,
        center + Offset(math.cos(angle), math.sin(angle)) * outer,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(RainbowGammaRaysPainter oldDelegate) =>
      oldDelegate.rayCount != rayCount;
}

/// 右上角设置齿轮：旋转发光、七彩祥云光圈＋伽马射线式放射
/// 光芒缓慢转动射出。
///
/// 定根（2026-12-12 用户报障）：刚装好默认原始主题下齿轮看不见——
/// 默认色板为空时齿轮取白色、标题栏透明，浅色外观下白压浅底撞色。
/// 修法不靠主题色：深色圆盘垫底 + 七彩光圈描边发光 + 白齿轮，
/// 浅底深底都看得见；光圈与齿轮缓慢旋转（8 秒一圈，耗电克制），
/// 跟设置「背景动效」开关同口径：关了退静态七彩圈（仍看得见），
/// 系统关动画/切后台/页签隐藏时停转。
class RainbowGearButton extends StatefulWidget {
  const RainbowGearButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<RainbowGearButton> createState() => _RainbowGearButtonState();
}

class _RainbowGearButtonState extends State<RainbowGearButton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );

  bool get _motionAllowed =>
      backgroundAnimationNotifier.value &&
      !(MediaQuery.maybeOf(context)?.disableAnimations ?? false) &&
      TickerMode.valuesOf(context).enabled;

  void _sync() {
    if (!mounted) return;
    if (_motionAllowed) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    backgroundAnimationNotifier.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _sync();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    backgroundAnimationNotifier.removeListener(_sync);
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '应用设置',
      child: Semantics(
        button: true,
        label: '应用设置',
        child: InkWell(
          key: const ValueKey('rainbow-gear-button'),
          customBorder: const CircleBorder(),
          onTap: widget.onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final angle = _controller.value * 2 * math.pi;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    // 伽马射线式七彩光芒：长短交错光线向外射出，
                    // 与光圈同速旋转（静态时光芒仍在、仍看得见）。
                    Transform.rotate(
                      key: const ValueKey('rainbow-gear-rays'),
                      angle: angle,
                      child: const CustomPaint(
                        size: Size(44, 44),
                        painter: RainbowGammaRaysPainter(),
                      ),
                    ),
                    // 七彩祥云光圈：整圈扫掠渐变旋转 + 外发光，
                    // 任何主题背景上都立得住。
                    Transform.rotate(
                      key: const ValueKey('rainbow-gear-ring'),
                      angle: angle,
                      child: Container(
                        width: 33,
                        height: 33,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: SweepGradient(colors: rainbowGearColors),
                          boxShadow: [
                            BoxShadow(
                              color: Color(0x66EC4899),
                              blurRadius: 10,
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: Color(0x5522D3EE),
                              blurRadius: 14,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                      ),
                    ),
                    // 深色圆盘垫底：浅色默认主题下齿轮不撞色。
                    Container(
                      key: const ValueKey('rainbow-gear-disc'),
                      width: 27,
                      height: 27,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xE61A0F3C),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                    // 齿轮本体反向慢转，白齿金芯感靠描边光晕。
                    Transform.rotate(
                      key: const ValueKey('rainbow-gear-icon'),
                      angle: -angle / 2,
                      child: const Icon(
                        LucideIcons.settings,
                        size: 17,
                        color: Colors.white,
                        shadows: [
                          Shadow(color: Color(0xFFF2C14E), blurRadius: 6),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
