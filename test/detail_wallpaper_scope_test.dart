import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/detail_wallpaper_scope.dart';

/// 1.2.0 清单第 7 项：详情页压住全局图片壁纸，不跟海报割裂。
void main() {
  setUp(() {
    DetailWallpaperScope.instance.resetForTest();
  });

  test('计数制：进一次压住，出一次恢复，嵌套详情不中途漏出', () {
    final scope = DetailWallpaperScope.instance;
    expect(scope.suppressed, isFalse);
    scope.enter();
    expect(scope.suppressed, isTrue);
    scope.enter();
    scope.exit();
    expect(scope.suppressed, isTrue);
    scope.exit();
    expect(scope.suppressed, isFalse);
  });

  test('多余的 exit 不会把计数打成负数', () {
    final scope = DetailWallpaperScope.instance;
    scope.exit();
    expect(scope.depth.value, 0);
    expect(scope.suppressed, isFalse);
  });

  test('wallpaperImageVisible：有图 + 无详情才铺', () {
    expect(
      wallpaperImageVisible(backgroundIsImage: true, detailOpen: false),
      isTrue,
    );
    expect(
      wallpaperImageVisible(backgroundIsImage: true, detailOpen: true),
      isFalse,
    );
    expect(
      wallpaperImageVisible(backgroundIsImage: false, detailOpen: false),
      isFalse,
    );
    expect(
      wallpaperImageVisible(backgroundIsImage: false, detailOpen: true),
      isFalse,
    );
  });
}
