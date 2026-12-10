import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_js_prelude.dart';
import 'package:fqapp/hiker/haikuo_runtime_html.dart';

/// _pdfh 第二选择器引擎 + be 别名（海阔引擎补齐第 2 项）的接线测试。
///
/// 语义本身由原生层单测钉住（android QuickJSHtmlParserTest：
/// Jsoup 真跑选择器，本机无 JDK 跑不了，见报告）；这里只钉三处
/// 接线不断：二期垫片有 be/batchExecute（行为见
/// haikuo_prelude_globals_test 的 node 真跑）、一期运行时有
/// _pdfh/_pd/_pdfa/_pdfl 定义与 API 导出、原生 C/JNI 注册了
/// _pdfh 系四个方法名。另钉空壳门控：lib/hiker 与 QuickJS 桥
/// 里没有任何 kShellOnly/SHELL_ONLY 引用，两版共用同一套引擎。
void main() {
  test('_pdfh 系在一期运行时里有定义并导出为全局', () {
    for (final name in ['_pdfh', '_pd', '_pdfa', '_pdfl']) {
      expect(haikuoRuntimeHtml.contains('function $name('), isTrue,
          reason: '缺 $name 定义');
      expect(haikuoRuntimeHtml.contains('$name: $name'), isTrue,
          reason: 'API 表缺 $name 导出');
    }
    expect(haikuoRuntimeHtml.contains('__hpToWords'), isTrue);
    expect(haikuoRuntimeHtml.contains('__hpSplitTail'), isTrue);
    expect(haikuoRuntimeHtml.contains('__hpParseDomForUrl'), isTrue);
    expect(haikuoRuntimeHtml.contains('__hpAppendEq0'), isTrue);
  });

  test('be/batchExecute 在一期与二期两路都在', () {
    expect(haikuoRuntimeHtml.contains('be: batchExecute'), isTrue);
    expect(haikuoJsPrelude.contains('batchExecute = function'), isTrue);
    expect(haikuoJsPrelude.contains('be = batchExecute;'), isTrue);
    expect(haikuoJsPrelude.contains('syncExecute = function'), isTrue);
  });

  test('原生层注册了 _pdfh 系四个方法', () {
    final wt = Directory.current;
    final bridge = File('${wt.path}/android/app/src/main/kotlin/'
            'com/wanyuan/tongguan/QuickJSBridge.kt')
        .readAsStringSync();
    for (final name in [
      'underscorePdfhJson',
      'underscorePdJson',
      'underscorePdfaJson',
      'underscorePdflJson',
    ]) {
      expect(bridge.contains('fun $name('), isTrue, reason: '缺 $name');
    }
    final c = File('${wt.path}/native/quickjs/huoyi_quickjs.c')
        .readAsStringSync();
    for (final name in ['"_pdfh"', '"_pd"', '"_pdfa"', '"_pdfl"']) {
      expect(c.contains(name), isTrue, reason: 'C 未注册全局 $name');
    }
    final jni = File('${wt.path}/native/quickjs/quickjs_jni.c')
        .readAsStringSync();
    for (final name in [
      'underscorePdfhJson',
      'underscorePdJson',
      'underscorePdfaJson',
      'underscorePdflJson',
    ]) {
      expect(jni.contains('"$name"'), isTrue, reason: 'JNI 未解析 $name');
    }
  });

  test('海阔引擎文件不受空壳门控影响', () {
    final wt = Directory.current;
    for (final path in [
      'lib/hiker/haikuo_js_prelude.dart',
      'lib/hiker/haikuo_runtime_html.dart',
      'lib/hiker/haikuo_site_client.dart',
      'lib/services/js_bridge.dart',
      'android/app/src/main/kotlin/com/wanyuan/tongguan/QuickJSBridge.kt',
    ]) {
      final text = File('${wt.path}/$path').readAsStringSync();
      expect(text.contains('kShellOnly'), isFalse, reason: '$path 含门控');
      expect(text.contains('SHELL_ONLY'), isFalse, reason: '$path 含门控');
    }
  });
}
