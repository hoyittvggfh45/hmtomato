import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';

/// 「开启所有文件访问权限」入口的决策级测试。
///
/// 按钮本体在管理页外置库区、与两个 SAF 授权按钮同 Wrap，且整组
/// 按钮被 `Platform.isAndroid` 门住——flutter test 宿主不是安卓，
/// widget 层断言不到（既有的 dual-grant-folder/file 同样没有
/// widget 断言，同一原因）。这里测按钮背后的两段决策：
/// 1. 点击走的 ActressMytvBind.requestPermission 的回值口径；
/// 2. 回值 → 反馈文案的分支（不许点了没反应）。
void main() {
  group('ActressMytvBind.requestPermission 回值口径', () {
    test('设置页打开了 → true', () async {
      final bind = ActressMytvBind(
        requestAllFilesAccess: () async => true,
        isIOS: () => false,
      );
      expect(await bind.requestPermission(), isTrue);
    });

    test('设置页打不开 → false', () async {
      final bind = ActressMytvBind(
        requestAllFilesAccess: () async => false,
        isIOS: () => false,
      );
      expect(await bind.requestPermission(), isFalse);
    });

    test('通道抛错 → false，不把异常抛给界面', () async {
      final bind = ActressMytvBind(
        requestAllFilesAccess: () async => throw StateError('no channel'),
        isIOS: () => false,
      );
      expect(await bind.requestPermission(), isFalse);
    });

    test('iOS 恒 false 且不调通道', () async {
      var called = false;
      final bind = ActressMytvBind(
        requestAllFilesAccess: () async {
          called = true;
          return true;
        },
        isIOS: () => true,
      );
      expect(await bind.requestPermission(), isFalse);
      expect(called, isFalse);
    });
  });

  group('allFilesAccessFeedback 反馈分支', () {
    test('打开了：给设置页内的引导文案', () {
      final text = allFilesAccessFeedback(opened: true);
      expect(text, contains('已打开系统设置页'));
      expect(text, contains('所有文件访问权限'));
    });

    test('打不开：给手动路径文案，带应用名与路径', () {
      final text = allFilesAccessFeedback(opened: false);
      expect(text, contains('手动前往'));
      expect(text, contains('系统设置 → 应用 → 鸿蒙视界 → 权限'));
    });
  });
}
