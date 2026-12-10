import 'package:flutter/foundation.dart';

/// 详情页打开期间压住全局图片壁纸：详情页自带海报/剧照背景，首页
/// 壁纸再铺一层会跟海报割裂（同屏两套底）。
///
/// 计数制：影视详情与通用详情页各在 initState 进、dispose 出，嵌套
/// 打开（详情里再进详情）时外层没关、内层计数仍在，不会中途漏出
/// 壁纸。`main.dart` 的全局壁纸层读 [suppressed] 决定是否铺图。
class DetailWallpaperScope {
  DetailWallpaperScope._();

  static final DetailWallpaperScope instance = DetailWallpaperScope._();

  /// 当前打开的详情页层数；>0 即压住壁纸。
  final ValueNotifier<int> depth = ValueNotifier<int>(0);

  bool get suppressed => depth.value > 0;

  void enter() {
    depth.value++;
  }

  void exit() {
    if (depth.value > 0) depth.value--;
  }

  /// 只为测试存在。
  @visibleForTesting
  void resetForTest() {
    depth.value = 0;
  }
}

/// 全局图片壁纸是否铺：只在「设了图片壁纸、且没有详情页压着」时铺。
bool wallpaperImageVisible({
  required bool backgroundIsImage,
  required bool detailOpen,
}) => backgroundIsImage && !detailOpen;
