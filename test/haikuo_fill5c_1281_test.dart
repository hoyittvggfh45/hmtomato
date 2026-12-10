// C 组（FILL5C）：全链实测 5 个缺口的落码单测。
//
// 全部走 node 真跑组装脚本（buildHaikuoEvalScript 产物），执行器是
// 本文件的迷你版 run.js：只提供真桥会提供的原生全局
// （setResult/fetch/request/pdfa/pdfh/pd，fetch 一律回空串——
// 不走网），组装脚本间接 eval 全局求值，与真桥 JS_Eval 一致。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_js_prelude.dart';

/// 组装脚本 + 迷你原生桩 → 跑 node → 回信封 Map。
Map<String, dynamic> _runAssembled(String assembled) {
  const harness = r'''
let __envelope = null;
global.setResult = (env) => { __envelope = env; };
global.fetch = (url, options) => '';
global.request = (arg, options) => '';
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
  final dir = Directory.systemTemp.createTempSync('hk_fill5c_');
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
  String myUrl = 'hiker://empty##fypage',
}) {
  return buildHaikuoEvalScript(
    cryptoFactorySource: haikuoCryptoFactorySource(),
    vars: vars,
    myUrl: myUrl,
    page: 1,
    cls: '',
    rule: rule,
    ua: ua,
    preRule: preRule,
    mainScript: mainScript,
    pages: pages,
  );
}

void main() {
  group('① getRule/getUrl/MOBILE_UA/PC_UA 注入', () {
    test('getRule 回 JSON 串、getUrl 原样回 MY_URL、UA 三元组按规则 ua 解析', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成', 'version': 1},
        ua: 'pc',
        mainScript: r'''
setResult([{
  title: JSON.parse(getRule()).title,
  url: getUrl(),
  col_type: 'text_1',
  desc: MOBILE_UA.indexOf('Android') >= 0 ? 'mobile-ok' : 'mobile-bad',
  pic: PC_UA.indexOf('Windows NT') >= 0 ? 'pc-ok' : 'pc-bad'
}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final items = env['items'] as List;
      expect(items.single['title'], '合成');
      expect(items.single['url'], 'hiker://empty##fypage');
      expect(items.single['desc'], 'mobile-ok');
      expect(items.single['pic'], 'pc-ok');
    });

    test('ua=mobile 时当前 UA 取移动端；getUaObject 回 {mobileUa, pcUa} 串', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        ua: 'mobile',
        mainScript: r'''
var uo = JSON.parse(getUaObject());
setResult([{
  title: uo.mobileUa.indexOf('Android') >= 0 ? 'm-ok' : 'm-bad',
  url: uo.pcUa.indexOf('Windows NT') >= 0 ? 'p-ok' : 'p-bad',
  col_type: 'text_1'
}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'], 'm-ok');
      expect((env['items'] as List).single['url'], 'p-ok');
    });
  });

  group('② __hkRequest 查本地 __HK_PAGES', () {
    test('request/fetch("hiker://page/main") 回子页对象 JSON，eval 后可调 home()', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        pages: {
          'main': r'js: function home() { setResult([{title: "main-ok", url: "x", col_type: "text_1"}]); }',
          'utils': r'js: $.exports = { mark: 42 };',
        },
        mainScript: r'''
var page = JSON.parse(request("hiker://page/main"));
eval(page.rule);
home();
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'], 'main-ok');
    });

    test('带 ?rule= 查询串的 hiker://page 地址同样命中；本地没有回空串不发网', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        pages: {
          'defaultConfigs': r'js: $.exports = { v: 9 };',
        },
        mainScript: r'''
var hit = $.require("hiker://page/defaultConfigs?rule=合成");
var miss = fetch("hiker://page/no-such-page");
var other = fetch("hiker://home");
setResult([{title: String(hit.v), url: miss === '' && other === '' ? 'empty-ok' : 'not-empty', col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'], '9');
      expect((env['items'] as List).single['url'], 'empty-ok');
    });
  });

  group('③ readFile/writeFile/saveFile 文件 API', () {
    test('纯文件名 saveFile(mode=1) 加密存、readFile(mode=1) 解回；明文写读回原值', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        mainScript: r'''
saveFile('secret.txt', 'hello-secret', 1);
var dec = readFile('secret.txt', 1);
var raw = readFile('secret.txt', 0);
writeFile('plain.txt', 'abc');
var plain = readFile('plain.txt');
setResult([{
  title: dec,
  url: raw === 'hello-secret' ? 'raw-leak' : 'raw-hidden',
  desc: plain,
  col_type: 'text_1'
}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final item = (env['items'] as List).single;
      expect(item['title'], 'hello-secret');
      expect(item['url'], 'raw-hidden');
      expect(item['desc'], 'abc');
    });

    test('黑名单扩展名与 /backup/ 静默拦截；不存在回空串；文件仓随变量信封跨次可见', () {
      final first = _runAssembled(_assemble(
        rule: {'title': '合成'},
        mainScript: r'''
var blockedPng = writeFile('x.png', 'x');
var blockedBak = writeFile('/backup/y.txt', 'z');
var missing = readFile('no-such.txt');
writeFile('keep.txt', 'kept');
saveFile('hiker://files/rules/Src/require.json', '["a"]');
var viaFetch = fetch('hiker://files/rules/Src/require.json');
var path = getPath('hiker://files/keep.txt');
setResult([{
  title: String(blockedPng) + '/' + String(blockedBak),
  url: viaFetch,
  desc: path + '|' + (missing === '' ? 'miss-empty' : 'miss-nonempty'),
  col_type: 'text_1'
}]);
''',
      ));
      expect(first['__hkEnvelope'], 1, reason: '${first['__hkNodeError']}');
      final item = (first['items'] as List).single;
      expect(item['title'], 'false/false');
      expect(item['url'], '["a"]');
      expect(item['desc'], 'file://keep.txt|miss-empty');
      // 第二次求值带上第一次的变量（含 __hk_files__），文件还在。
      final vars = Map<String, dynamic>.from(first['vars'] as Map);
      final second = _runAssembled(_assemble(
        rule: {'title': '合成'},
        vars: vars,
        mainScript: r'''
setResult([{title: readFile('keep.txt'), url: fileExist('keep.txt') ? 'exists' : 'gone', col_type: 'text_1'}]);
''',
      ));
      expect(second['__hkEnvelope'], 1, reason: '${second['__hkNodeError']}');
      expect((second['items'] as List).single['title'], 'kept');
      expect((second['items'] as List).single['url'], 'exists');
    });
  });

  group('④ 全局 require + config 绑定', () {
    test('驱动预绑 config：find_rule 首行 require(config.依赖) 后 yiji() 可调', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        pages: {
          'config': r'js: $.exports = {依赖: "hiker://page/dep"};',
          'dep': r'js: function yiji() { return "YIJI"; }',
        },
        mainScript: r'''
require(config.依赖);
setResult([{title: yiji(), url: 'x', col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'], 'YIJI');
    });

    test('preRule 里能读 config.依赖；initConfig 改写 config 后 find_rule 跟上', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        pages: {
          'config': r'js: $.exports = {依赖: "hiker://page/dep"};',
          'dep': r'js: function yiji() { return "YIJI2"; }',
        },
        preRule: r'''
if (!config.依赖) { initConfig({依赖: "hiker://page/dep"}); }
''',
        mainScript: r'''
require(config.依赖);
setResult([{title: yiji(), url: 'x', col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'], 'YIJI2');
    });

    test('require 未知协议抛错；require 本地缺页回空对象；裸名查本地子页', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        pages: {
          'uixs': r'js: $.exports = { mark: "bare-ok" };',
        },
        mainScript: r'''
var bare = $.require('uixs');
var miss = require('hiker://page/no-such');
var bad = '';
try { require('ftp://example.com/x.js'); } catch (e) { bad = String(e.message || e); }
setResult([{title: bare.mark, url: JSON.stringify(miss), desc: bad.indexOf('require地址必须为http地址') >= 0 ? 'throw-ok' : 'no-throw', col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final item = (env['items'] as List).single;
      expect(item['title'], 'bare-ok');
      expect(item['url'], '{}');
      expect(item['desc'], 'throw-ok');
    });
  });

  group('重跑挖出：parseDom 系 + log/print 兜底', () {
    test('parseDomForArray 把原生 pdfa 的 JSON 串解析成数组；log 缺失时垫片兜底不炸', () {
      // 迷你原生桩：pdfa 回 JSON 数组串（真桥口径），pdfh/pd 回串；
      // 故意不给 log/print，验垫片的 typeof 兜底。
      const harness = r'''
global.pdfa = (html, rule) => '["<tr>1</tr>","<tr>2</tr>"]';
global.pdfh = (html, rule) => 'Hello';
global.pd = (html, rule, baseUrl) => 'Hello2';
global.setResult = (env) => {};
global.fetch = (url, options) => '';
global.request = (arg, options) => '';
var __HK_VARS = {};
var __HK_PAGES = {};
var __HK_MOBILE_UA = 'mobile-ua';
var __HK_PC_UA = 'pc-ua';
var __HK_UA = 'mobile-ua';
''';
      const tail = r'''
const out = {
  arr: parseDomForArray('<x/>', 'body&&tbody'),
  html: parseDomForHtml('<x/>', 'a&&Text'),
  dom: parseDom('<x/>', 'a&&Text'),
  logOk: (function () { try { log('hi'); print('hi'); return true; } catch (e) { return false; } })()
};
process.stdout.write(JSON.stringify(out));
''';
      final dir = Directory.systemTemp.createTempSync('hk_fill5c_dom_');
      try {
        final file = File('${dir.path}/run.js')
          ..writeAsStringSync(
            '$harness\n$haikuoJsPrelude\n$tail',
          );
        final result = Process.runSync('node', [file.path]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final decoded = Map<String, dynamic>.from(
          jsonDecode((result.stdout as String).trim()) as Map,
        );
        expect(decoded['arr'], ['<tr>1</tr>', '<tr>2</tr>']);
        expect(decoded['html'], 'Hello');
        expect(decoded['dom'], 'Hello2');
        expect(decoded['logOk'], true);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('getPastes 回官方常量 6 项云剪贴板名数组', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '合成'},
        mainScript: r'''
var names = getPastes();
var ok = confirm({title: 't', content: 'c', confirm: '', cancel: ''});
addListener('onClose', 'clearMyVar("x")');
$.addListener('onRefresh', 'clearMyVar("y")');
var inputUrl = $('https://example.com/s', 'hint').input(function () { return input; });
setPageTitle('合成页');
setResult([{title: String(names.length), url: inputUrl, desc: names.join('/') + '|' + String(ok) + '|' + getPageTitle(), col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final item = (env['items'] as List).single;
      expect(item['title'], '6');
      expect(item['url'], startsWith('input://'));
      expect(
        (jsonDecode((item['url'] as String).substring('input://'.length)) as Map)['value'],
        'https://example.com/s',
      );
      expect(
        item['desc'],
        '云剪贴板2/云剪贴板5/云剪贴板6/云剪贴板7/云剪贴板9/云剪贴板10|false|合成页',
      );
    });

    test('pdfh 回 undefined 时 parseDomForHtml 回空串；base64Encode/Decode 往返', () {
      const harness = r'''
global.pdfa = (html, rule) => undefined;
global.pdfh = (html, rule) => undefined;
global.pd = (html, rule, baseUrl) => undefined;
global.setResult = (env) => {};
global.fetch = (url, options) => '';
global.request = (arg, options) => '';
var __HK_VARS = {};
var __HK_PAGES = {};
var __HK_MOBILE_UA = 'mobile-ua';
var __HK_PC_UA = 'pc-ua';
var __HK_UA = 'mobile-ua';
''';
      const tail = r'''
const out = {
  html: parseDomForHtml('', 'a&&Text'),
  dom: parseDom('', 'a&&Text'),
  arr: parseDomForArray('', 'body&&tbody'),
  b64: base64Decode(base64Encode('你好abc'))
};
process.stdout.write(JSON.stringify(out));
''';
      final dir = Directory.systemTemp.createTempSync('hk_fill5c_dom2_');
      try {
        final file = File('${dir.path}/run.js')
          ..writeAsStringSync(
            '$harness\n$haikuoJsPrelude\n$tail',
          );
        final result = Process.runSync('node', [file.path]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final decoded = Map<String, dynamic>.from(
          jsonDecode((result.stdout as String).trim()) as Map,
        );
        expect(decoded['html'], '');
        expect(decoded['dom'], '');
        expect(decoded['arr'], isEmpty);
        expect(decoded['b64'], '你好abc');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('⑤ rule:// 口令剥前缀', () {
    test('中文前缀 + ￥ 分段的口令文本直接解析出规则', () {
      const inner =
          '{"title":"合成仓库","find_rule":"js:setResult([])"}';
      final programs = HaikuoCodec.parseText(
        '海阔视界规则分享，当前分享的是：首页频道，Reborn￥home_rule￥$inner',
      );
      expect(programs.length, 1);
      expect(programs.single.name, '合成仓库');
    });

    test('rule://<整段口令的 base64> 同样解析出规则', () {
      const inner =
          '{"title":"合成仓库","find_rule":"js:setResult([])"}';
      final text =
          '海阔视界规则分享，当前分享的是：首页频道，Reborn￥home_rule￥$inner';
      final encoded = base64.encode(utf8.encode(text));
      final programs = HaikuoCodec.parseText('rule://$encoded');
      expect(programs.length, 1);
      expect(programs.single.name, '合成仓库');
    });

    test('纯 JSON 与乱文本口径不变：前者照常认，后者仍报没认出格式', () {
      final ok = HaikuoCodec.parseText(
        '{"title":"合成","find_rule":"js:setResult([])"}',
      );
      expect(ok.length, 1);
      expect(
        () => HaikuoCodec.parseText('这是一段与规则无关的闲聊文本'),
        throwsA(isA<HaikuoFormatException>()),
      );
    });
  });
}
