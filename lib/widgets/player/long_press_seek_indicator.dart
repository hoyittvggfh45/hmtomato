import 'package:flutter/material.dart';

import '../../services/long_press_seek.dart';

/// 长按快进/快退屏显：对应半屏中央的大图标 + 秒数/倍速提示。
///
/// 只在长按期间由调用方挂载，松手即撤。快退挂左半屏、快进挂右半屏，
/// 与按下侧一致。纯展示，不吃指针。
class LongPressSeekIndicator extends StatelessWidget {
  const LongPressSeekIndicator({
    super.key,
    required this.state,
    this.forwardLabel,
    this.iconSize = 44,
  });

  final LongPressSeekState state;

  /// 快进文案覆盖（短剧官方口径「2倍速快进中」）；缺省「N× 快进中」。
  final String? forwardLabel;

  /// 大图标尺寸（默认 44）：调用方按屏显图标大小换算（默认档 22×2）。
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final rewind = state.isRewind;
    final label = rewind
        ? '快退 -${state.rewound.inSeconds}s'
        : forwardLabel ?? '${formatBoostRate(state.boostRate ?? 2)}× 快进中';
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: rewind
              ? const Alignment(-0.55, 0)
              : const Alignment(0.55, 0),
          child: Container(
            key: ValueKey(rewind ? 'long-press-rewind' : 'long-press-forward'),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: const Color(0xB3000000),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  rewind ? Icons.fast_rewind : Icons.fast_forward,
                  size: iconSize,
                  color: Colors.white,
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    shadows: [Shadow(blurRadius: 6)],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
