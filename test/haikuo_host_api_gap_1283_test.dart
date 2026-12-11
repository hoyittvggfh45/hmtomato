// 1283 批：客户端 prelude 缺失宿主 API（18AV/吾爱破解/某聚合/海角网
// 开页即炸）+ 运行页 fetchCache 同名撞车（海角网/蘑菇视频）的回归单测。
//
// 全部走 node 真跑组装脚本（buildHaikuoEvalScript 产物），执行器与
// haikuo_fill5c_1281_test.dart 同款迷你版 run.js：只提供真桥会提供的
// 原生全局（fetch 一律回空串——不走网）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_js_prelude.dart';

/// 组装脚本 + 迷你原生桩 → 跑 node → 回信封 Map。
Map<String, dynamic> _runAssembled(String assembled) {
  const harness = r'''
let __envelope = null;
global.setResult = (env) => { __envelope = env; };
global.fetch = (url, options) => '';
global.request = (arg, options) => { global.__req = arg; return ''; };
global.pdfa = (html, rule) => '[]';
global.pdfh = (html, rule) => '';
global.pd = (html, rule, baseUrl) => '';
const __script = __SCRIPT_JSON__;
try { (0, eval)(__script); } catch (e) {
  console.log(JSON.stringify({ __hkEnvelope: 0, __hkNodeError: String((e && e.stack) || e) }));
  process.exit(0);
}
if (__envelope == null) {
  console.log(JSON.stringify({ __hkEnvelope: 0, __hkNodeError: 'setResult 未被调用' }));
} else {
  console.log(JSON.stringify(__envelope));
}
''';
  final dir = Directory.systemTemp.createTempSync('hk_gap1283_');
  try {
    final file = File('${dir.path}/run.js')
      ..writeAsStringSync(
        harness.replaceAll('__SCRIPT_JSON__', jsonEncode(assembled)),
      );
    final result = Process.runSync('node', [file.path]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final out = (result.stdout as String).trim();
    expect(out, isNotEmpty, reason: '${result.stderr}');
    return Map<String, dynamic>.from(jsonDecode(out) as Map);
  } finally {
    dir.deleteSync(recursive: true);
  }
}

String _assemble({
  required Map<String, dynamic> rule,
  String mainScript = '',
  String preRule = '',
  Map<String, String> pages = const {},
  Map<String, dynamic> vars = const {},
  String ua = '',
  String type = 'home',
  String myUrl = 'hiker://empty##fypage',
}) {
  return buildHaikuoEvalScript(
    cryptoFactorySource: haikuoCryptoFactorySource(),
    vars: vars,
    myUrl: myUrl,
    page: 1,
    cls: '',
    type: type,
    rule: rule,
    ua: ua,
    preRule: preRule,
    mainScript: mainScript,
    pages: pages,
  );
}

void main() {
  group('1283：prelude 缺失宿主 API（开页即炸）', () {
    test('showLoading/hideLoading：18AV preRule 首行即调，不炸', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript: "showLoading('正在获取域名，请稍候'); hideLoading(); setResult([]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
    });

    test('fetchCodeByWebView/fcbw：海角网(新)即用，退化成普通 fetch', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "var a = fetchCodeByWebView(''); var b = fcbw(''); setResult([{title: a + '|' + b}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
    });

    test('getResCode：吾爱破解 find_rule 首行即用，取 MY_URL 当页', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript: "var html = getResCode(); setResult([{title: typeof html}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'string');
    });

    test('fetchCache/requireCache：海角网(新)/蘑菇视频即用，不炸', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "var a = fetchCache('', 1); var b = requireCache('', 1); var c = fc('', 1); var d = rc('', 1); setResult([{title: typeof a + '/' + typeof b + '/' + typeof c + '/' + typeof d}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
    });

    test('buildUrl：Av大聚合 find_rule 即用，拼查询串', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "var u = buildUrl('https://x.test/list', {orderby: 'new', page: 2}); setResult([{title: u}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'],
          'https://x.test/list?orderby=new&page=2');
    });

    test('MY_TYPE：Hanime1 子页规则读它分 home/search，缺省 home', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript: "setResult([{title: MY_TYPE}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'home');
      final envSearch = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        type: 'search',
        mainScript: "setResult([{title: MY_TYPE}]);",
      ));
      expect((envSearch['items'] as List).first['title'], 'search');
    });

    test('\$().select：某聚合即用，回 select://{options, js}', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript: r'''
var tag = ['a', 'b'];
var url = $(tag.map(function (v) { return v; })).select(function (name) {
  return 'hiker://page/search?kw=' + input;
});
setResult([{title: url}]);
''',
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      final url = (env['items'] as List).first['title'] as String;
      expect(url.startsWith('select://'), isTrue, reason: url);
      final cfg = jsonDecode(url.substring('select://'.length)) as Map;
      expect(cfg['options'], ['a', 'b']);
      expect((cfg['js'] as String).contains('hiker://page/search'), isTrue);
    });
  });

  group('1283：桥接缺口二批（preRule 隔离 / 取数链 / Cookie / 睡眠 / 列表 / 存储）', () {
    test('preRule 与主脚本顶层 let 同名不再 SyntaxError（聚BT）', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        preRule: "let datas = [1]; var shared = 7;",
        mainScript: "let datas = [2]; setResult([{title: datas[0] + '/' + shared}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], '2/7');
    });

    test(';get;UTF-8;{...} 取数链解析：方法/头进原生请求，URL 剥干净', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "fetch('https://example.com/a;get;UTF-8;{Referer@https://example.com/}'); setResult([{title: JSON.stringify(__req)}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      final req =
          jsonDecode((env['items'] as List).first['title'] as String) as Map;
      expect(req['url'], 'https://example.com/a');
      expect(req['method'], 'GET');
      expect((req['headers'] as Map)['Referer'], 'https://example.com/');
    });

    test('setCookie/getCookie 往返，请求自动带 Cookie', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "setCookie('https://example.com/', 'sid=abc123; Path=/'); var c = getCookie('https://example.com/x'); fetch('https://example.com/y'); setResult([{title: c + '|' + JSON.stringify(__req)}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      final title = (env['items'] as List).first['title'] as String;
      expect(title.startsWith('sid=abc123|'), isTrue, reason: title);
      final req = jsonDecode(title.split('|')[1]) as Map;
      expect((req['headers'] as Map)['Cookie'], contains('sid=abc123'));
    });

    test('sleep 与 java.lang.Thread.sleep 不抛错', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "sleep(5); java.lang.Thread.sleep(5); setResult([{title: 'ok'}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'ok');
    });

    test('setTimeout 同步执行回调', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "var hit = 0; setTimeout(function () { hit = 1; }, 5); setResult([{title: String(hit)}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], '1');
    });

    test('列表动态操作：add/update/delete 按 extra.id 生效', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript: r'''
setResult([
  { title: 'a', extra: { id: 'a' } },
  { title: 'b', extra: { id: 'b' } },
  { title: 'c', extra: { id: 'c' } },
]);
addItemBefore('b', { title: 'x', extra: { id: 'x' } });
updateItem('c', { title: 'C' });
deleteItem(['a']);
setResult(__HK_RESULT);
''',
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      final titles = (env['items'] as List)
          .map((e) => (e as Map)['title'] as String)
          .toList();
      expect(titles, ['x', 'b', 'C']);
    });

    test('getSearchMode/setSearchMode 往返', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "setSearchMode(1); setResult([{title: String(getSearchMode())}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], '1');
    });

    test('setItem 512KB 上限抛错，clearItem 清得掉', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "setItem('k', 'v'); clearItem('k'); var threw = false; try { setItem('big', new Array(600 * 1024).join('x')); } catch (e) { threw = true; } setResult([{title: getItem('k', 'gone') + '/' + String(threw)}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'gone/true');
    });

    test('getPublicItem/setPublicItem 往返', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "setPublicItem('pk', 'pv'); setResult([{title: getPublicItem('pk')}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'pv');
    });

    test('downloadFile/writeHexFile 不抛错', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        mainScript:
            "var d = downloadFile('https://example.com/x', 'a.bin'); writeHexFile('b.bin', '6869'); setResult([{title: d + '/' + readFile('b.bin', 0)}]);",
      ));
      expect(env['__hkNodeError'], isNull, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).first['title'], 'a.bin/hi');
    });
  });

  group('1283：运行页 fetchCache 同名撞车', () {
    test('缓存对象与远程取数函数不再同名', () {
      // 运行页曾在 405 行 var fetchCache = {}（GET 缓存对象），5716 行
      // function fetchCache(url, hours)（远程模块取数）：对象赋值盖掉函数，
      // requireCache 调它即报 fetchCache is not a function。
      final src = File('lib/hiker/haikuo_runtime_html.dart').readAsStringSync();
      expect(src.contains('function fetchCache('), isFalse,
          reason: '远程取数函数仍叫 fetchCache，会被缓存对象盖掉');
      expect(src.contains('function fetchRemoteCache('), isTrue);
      expect(src.contains('fetchCache: fetchRemoteCache'), isTrue);
      expect(src.contains('fc: fetchRemoteCache'), isTrue);
      expect(src.contains('var fetchCache = {};'), isTrue,
          reason: 'GET 缓存对象保留原名');
    });

    test('运行页补齐 relyfile 初值与 getUaObject（桥接缺口 15）', () {
      final src = File('lib/hiker/haikuo_runtime_html.dart').readAsStringSync();
      expect(src.contains("relyfile = '';"), isTrue,
          reason: '聚影√/聚阅√ 走运行页时 \$.require 前 relyfile 未定义');
      expect(src.contains('function getUaObject()'), isTrue);
      expect(src.contains('getUaObject: getUaObject'), isTrue);
    });
  });
}
