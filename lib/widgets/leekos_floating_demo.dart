/// LeekOS 悬浮小窗演示（fanqie-leekos-1280）：应用内可拖动小窗。
///
/// 复用现有能力，不另起悬浮实现：
/// - 应用外悬浮权限：走现有 [NativePlayer.canDrawOverlays] /
///   [NativePlayer.requestOverlayPermission]；未授予时 SnackBar 明示
///   “应用外小窗不可用”，不静默失败；
/// - 真正的应用外悬浮播放仍走播放页切后台（[PlayerPreferences.
///   floatingWindow]）与系统画中画（[PipWindowService]），这里只做
///   应用内演示窗：可拖动、可关，画面是示例占位，不是真实播放。
library;

import 'package:flutter/material.dart';

import '../services/leekos_player_prefs.dart';
import '../services/leekos_structure.dart';
import '../services/native_player.dart';

/// 悬浮演示控制器：页内持有，按钮调 [requestShow]，宿主监听显隐。
class LeekosFloatingDemoController extends ChangeNotifier {
  LeekosFloatingDemoController({
    Future<bool> Function()? canDrawOverlays,
    Future<bool> Function()? requestOverlayPermission,
  }) : _canDrawOverlays = canDrawOverlays ?? NativePlayer.canDrawOverlays,
       _requestOverlayPermission =
           requestOverlayPermission ?? NativePlayer.requestOverlayPermission;

  final Future<bool> Function() _canDrawOverlays;
  final Future<bool> Function() _requestOverlayPermission;

  bool _visible = false;

  bool get visible => _visible;

  /// 演示入口：先走现有权限申请路；未授予也照常打开应用内演示窗，
  /// 但用 SnackBar 明示“应用外小窗不可用”，不静默失败。
  Future<void> requestShow(BuildContext context) async {
    var granted = await _canDrawOverlays();
    if (!granted) {
      await _requestOverlayPermission();
      granted = await _canDrawOverlays();
    }
    if (!context.mounted) return;
    if (!granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未授予悬浮窗权限：应用外小窗不可用，当前仅应用内演示')),
      );
    }
    show();
  }

  void show() {
    if (_visible) return;
    _visible = true;
    notifyListeners();
  }

  void hide() {
    if (!_visible) return;
    _visible = false;
    notifyListeners();
  }
}

/// 悬浮演示宿主：包住页面内容，显隐时在右下角叠一个可拖动小窗。
class LeekosFloatingDemoHost extends StatefulWidget {
  const LeekosFloatingDemoHost({
    super.key,
    required this.controller,
    required this.child,
  });

  final LeekosFloatingDemoController controller;
  final Widget child;

  @override
  State<LeekosFloatingDemoHost> createState() => _LeekosFloatingDemoHostState();
}

class _LeekosFloatingDemoHostState extends State<LeekosFloatingDemoHost> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (widget.controller.visible)
          _LeekosDemoWindow(onClose: widget.controller.hide),
      ],
    );
  }
}

/// 可拖动演示小窗：大小跟播放设置页的形态/大小偏好走（立即生效），
/// 悬浮球形态画成圆形。
class _LeekosDemoWindow extends StatefulWidget {
  const _LeekosDemoWindow({required this.onClose});

  final VoidCallback onClose;

  @override
  State<_LeekosDemoWindow> createState() => _LeekosDemoWindowState();
}

class _LeekosDemoWindowState extends State<_LeekosDemoWindow> {
  Offset _offset = const Offset(16, 120);

  double _widthFor(LeekosFloatSize size) => switch (size) {
    LeekosFloatSize.small => 160,
    LeekosFloatSize.medium => 200,
    LeekosFloatSize.large => 240,
  };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LeekosFloatShape>(
      valueListenable: LeekosPlayerPrefs.floatShape,
      builder: (context, shape, _) {
        return ValueListenableBuilder<LeekosFloatSize>(
          valueListenable: LeekosPlayerPrefs.floatSize,
          builder: (context, size, _) {
            final width = _widthFor(size);
            final height = shape == LeekosFloatShape.ball
                ? width
                : width * 9 / 16 + 36;
            return Positioned(
              right: _offset.dx,
              top: _offset.dy,
              child: GestureDetector(
                onPanUpdate: (details) {
                  setState(() {
                    _offset = Offset(
                      (_offset.dx - details.delta.dx).clamp(
                        0,
                        MediaQuery.sizeOf(context).width - 80,
                      ),
                      (_offset.dy + details.delta.dy).clamp(
                        0,
                        MediaQuery.sizeOf(context).height - 80,
                      ),
                    );
                  });
                },
                child: Material(
                  elevation: 8,
                  color: const Color(0xFF141021),
                  shape: shape == LeekosFloatShape.ball
                      ? const CircleBorder()
                      : RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                  clipBehavior: Clip.antiAlias,
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: Stack(
                      children: [
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.play_circle_fill,
                                size: 36,
                                color: Colors.white70,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                shape == LeekosFloatShape.ball
                                    ? '悬浮球演示'
                                    : '小窗演示 · 示例画面',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                              if (shape != LeekosFloatShape.ball)
                                const Text(
                                  '拖动可移动 · 非真实播放',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 10,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Positioned(
                          top: 2,
                          right: 2,
                          child: IconButton(
                            icon: const Icon(
                              Icons.close,
                              size: 18,
                              color: Colors.white,
                            ),
                            tooltip: '关闭小窗',
                            onPressed: widget.onClose,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
