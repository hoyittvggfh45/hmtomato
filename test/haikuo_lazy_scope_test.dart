// 声明式引用局部函数（1281 fill4）：lazy 求值时把规则顶层
// 作用域带进 lazy 上下文。
//
// - 抽取器只抽顶层声明：function 全文 + 字面量初始化的
//   var/let/const；含调用/副作用的初始化、嵌套声明一律跳过；
// - node 真跑复现：修前（无 scopeScript）ReferenceError，
//   修后回播放地址；
// - 客户端级：catalog 出条 → playSource 走 lazy 支路，全程
//   node 真跑组装脚本。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_js_prelude.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/services/drama_site_content.dart';

/// 在 node 里真跑一支组装脚本：桩 setResult/fetch/request/
/// pdfa/pdfh/pd，取最后一次 setResult 的信封；node 非零退出
/// 时把 stderr 带进异常（lazy 失败就是这条路）。
///
/// 注意：组装脚本必须以 `vm.runInThisContext` 跑在全局作用域，
/// 不能当 CommonJS 模块直接跑——模块顶层的 function/const
/// 是模块作用域，`(0, eval)` 的间接求值看不见它们；而 QuickJS
/// 桥与浏览器脚本一样跑全局作用域，顶层声明进全局词法环境，
/// 间接求值能解析。vm 形态与真机语义一致，CJS 形态会误报。
Map<String, dynamic> _nodeEval(String assembled) {
  final dir = Directory.systemTemp.createTempSync('hk_lazy_scope_');
  try {
    File('${dir.path}/assembled.js').writeAsStringSync(assembled);
    final file = File('${dir.path}/run.js')
      ..writeAsStringSync('''
const vm = require('vm');
const fs = require('fs');
globalThis.setResult = function (env) {
  process.stdout.write('__HK_ENVELOPE__' + JSON.stringify(env));
};
globalThis.fetch = function () { return ''; };
globalThis.request = function () { return ''; };
globalThis.pdfa = function () { return []; };
globalThis.pdfh = function () { return ''; };
globalThis.pd = function () { return ''; };
const code = fs.readFileSync(process.argv[2], 'utf8');
try {
  vm.runInThisContext(code, { filename: 'assembled.js' });
} catch (e) {
  console.error((e && e.stack) || e);
  process.exit(1);
}
''');
    final result = Process.runSync(
      'node',
      [file.path, '${dir.path}/assembled.js'],
    );
    final out = result.stdout as String;
    final err = result.stderr as String;
    final idx = out.lastIndexOf('__HK_ENVELOPE__');
    if (idx >= 0) {
      return Map<String, dynamic>.from(
        jsonDecode(out.substring(idx + '__HK_ENVELOPE__'.length)) as Map,
      );
    }
    throw StateError('node 执行失败 exit=${result.exitCode}: $err');
  } finally {
    dir.deleteSync(recursive: true);
  }
}

String _assemble({
  required String mainScript,
  String lazyCode = '',
  String lazyInput = '',
  String scopeScript = '',
  Map<String, dynamic> rule = const {},
}) =>
    buildHaikuoEvalScript(
      cryptoFactorySource: '',
      vars: const {},
      myUrl: 'https://play.example.com/x',
      page: 1,
      cls: '',
      rule: rule,
      mainScript: mainScript,
      lazyCode: lazyCode,
      lazyInput: lazyInput,
      scopeScript: scopeScript,
    );

/// 真规则合集目录（HK_REAL_RULES_DIR），未设时真规则组跳过。
final String _realRulesDir =
    Platform.environment['HK_REAL_RULES_DIR'] ?? '';

void main() {
  group('extractHaikuoTopLevelScope', () {
    test('顶层 function 全文抽出，嵌套/注释里的不抽', () {
      const script = '''
/* function fake() { return 1; } */
function getPlay(id) {
  const s = "} {";
  if (id) { return {x: [1, {y: 2}]}; }
  return s;
}
function outer() {
  function inner() {}
  const x = 1;
  return inner;
}
// function commented() {}
''';
      final scope = extractHaikuoTopLevelScope([script]);
      expect(scope, contains('function getPlay(id)'));
      expect(scope, contains('function outer()'));
      // inner 只在 outer 全文里出现一次，不是独立抽出的声明。
      expect('function inner'.allMatches(scope).length, 1);
      expect(scope, isNot(contains('function fake')));
      expect(scope, isNot(contains('function commented')));
    });

    test('字面量变量留，调用/箭头/无初始化/表达式初始化跳过', () {
      const script = '''
const A = 1, B = {x: 1}, C = fetch('/x'), D = 's', E, F = () => 1, G = 2 + 3;
let L = [1, {a: 'x}'}];
const T = `hello`;
const U = `hi \${name}`;
var V = -3.5;
const N = null;
''';
      final scope = extractHaikuoTopLevelScope([script]);
      expect(scope, contains('const A = 1;'));
      expect(scope, contains('const B = {x: 1};'));
      expect(scope, contains("const D = 's';"));
      expect(scope, contains('let L = [1, {a:'));
      expect(scope, contains('const T = `hello`;'));
      expect(scope, contains('var V = -3.5;'));
      expect(scope, contains('const N = null;'));
      expect(scope, isNot(contains('const C =')));
      expect(scope, isNot(contains('F =')));
      expect(scope, isNot(contains('const E')));
      expect(scope, isNot(contains('G =')));
      expect(scope, isNot(contains('const U =')));
    });

    test('字面量打头但后面还跟运算符的不算纯字面量', () {
      const script = '''
const CPATH = "/" + info.ruleName + "/" + info.bookName;
const S2 = "a" + "b";
const ARR2 = [1] + x;
const OBJ2 = {a: "(x)", b: [1, 2]};
const STR2 = "(call)";
''';
      final scope = extractHaikuoTopLevelScope([script]);
      expect(scope, isNot(contains('const CPATH')));
      expect(scope, isNot(contains('const S2')));
      expect(scope, isNot(contains('const ARR2')));
      expect(scope, contains('const OBJ2 = {a: "(x)", b: [1, 2]};'));
      expect(scope, contains('const STR2 = "(call)";'));
    });

    test('正则/除法里的花括号不干扰扫描，解构跳过', () {
      const script = '''
const R = /a{2,3}/;
const Q = 10 / 2;
const {a} = b;
function after() { return R; }
''';
      final scope = extractHaikuoTopLevelScope([script]);
      expect(scope, contains('function after()'));
      expect(scope, isNot(contains('const R =')));
      expect(scope, isNot(contains('const Q =')));
      expect(scope, isNot(contains('{a} = b')));
    });

    test('async 函数抽出；跨脚本同名先胜出；保留名跳过', () {
      final scope = extractHaikuoTopLevelScope([
        'async function load(u) { return u; }\n'
            'function fetch() { return 1; }\n'
            "const input = 'x';\n"
            'function dup() { return 1; }',
        'function dup() { return 2; }\nfunction second() { return 3; }',
      ]);
      expect(scope, contains('async function load(u)'));
      expect(scope, contains('function dup() { return 1; }'));
      expect(scope, isNot(contains('return 2;')));
      expect(scope, contains('function second()'));
      expect(scope, isNot(contains('function fetch')));
      expect(scope, isNot(contains("const input = 'x'")));
    });

    test('解析期毒声明跳过：形参与体内 let 重名、var+let 重名', () {
      const script = '''
function fromAppGetToken(qr) { let qr = getQRCode(); return qr; }
function badVarLet() { var x = 1; let x = 2; return x; }
function badDupLet() { let y = 1; let y = 2; return y; }
function okNestedLet() { let z = 1; if (true) { let z = 2; } return z; }
function okFnParam(f) { function f() {} return f; }
function good(id) { return id; }
''';
      final scope = extractHaikuoTopLevelScope([script]);
      expect(scope, isNot(contains('function fromAppGetToken')));
      expect(scope, isNot(contains('function badVarLet')));
      // 同一块里 let 重名是毒声明；不同嵌套块里同名合法。
      expect(scope, isNot(contains('function badDupLet')));
      expect(scope, contains('function okNestedLet'));
      expect(scope, contains('function okFnParam'));
      expect(scope, contains('function good('));
    });

    test('组装脚本自身全局名跳过：config/MY_TYPE/UA 系/__HK_ 系', () {
      // 1283 补：组装脚本头里已有 var config / var MY_TYPE /
      // var MY_UA / var MOBILE_UA / var PC_UA / var __HK_MY_VARS /
      // var __HK_MOBILE_UA / var __HK_PC_UA——子页再抽出同名 let
      // 会与头拼进同一支脚本报重声明（首评 SyntaxError，靠兜底
      // 重跑才播得出）。按抽取器自有口径（与自身全局重名即跳过），
      // 这些名一律不进作用域；config 由头里的 require(config 子页)
      // 绑定，规则侧拿到的仍是正牌 config。
      final scope = extractHaikuoTopLevelScope([
        'let config = {a: 1};',
        'let MY_TYPE = "home";',
        'let MY_UA = {};',
        'let MOBILE_UA = "x";',
        'let PC_UA = "x";',
        'let __HK_MY_VARS = {};',
        'let __HK_MOBILE_UA = "x";',
        'let __HK_PC_UA = "x";',
        'let DUP = 2;',
      ]);
      expect(scope, isNot(contains('config')));
      expect(scope, isNot(contains('MY_TYPE')));
      expect(scope, isNot(contains('MY_UA')));
      expect(scope, isNot(contains('MOBILE_UA')));
      expect(scope, isNot(contains('PC_UA')));
      expect(scope, isNot(contains('__HK_MY_VARS')));
      expect(scope, isNot(contains('__HK_MOBILE_UA')));
      expect(scope, isNot(contains('__HK_PC_UA')));
      expect(scope, contains('let DUP = 2;'));
    });

    test('选择器链与空脚本抽不到东西', () {
      expect(extractHaikuoTopLevelScope(['body&&.vod-list&&a']), isEmpty);
      expect(extractHaikuoTopLevelScope(['', 'js:']), isEmpty);
      expect(
        extractHaikuoTopLevelScope(['js:const H = "https://a.test/";']),
        contains('const H = "https://a.test/";'),
      );
    });
  });

  group('buildHaikuoEvalScript scopeScript', () {
    test('scope 只拼在 lazy 形态、input 之前', () {
      final lazy = _assemble(
        mainScript: '',
        lazyCode: '(function(){ return 1; })()',
        lazyInput: 'https://play.example.com/x',
        scopeScript: 'function f() { return 1; }',
      );
      expect(lazy.indexOf('function f()'), lessThan(lazy.indexOf('var input')));
      expect(lazy, contains('__HK_LAZY_SET = false'));
      final plain = _assemble(
        mainScript: 'setResult([]);',
        scopeScript: 'function f() { return 1; }',
      );
      expect(plain, isNot(contains('function f()')));
      expect(plain, isNot(contains('__HK_LAZY_SET = false')));
    });
  });

  group('node 端到端：修前 ReferenceError，修后回播放地址', () {
    const ruleScript = '''
const HOST = 'https://cdn.example.com';
const CFG = {suffix: '.m3u8'};
function sign(p) { return HOST + '/s/' + p; }
function getPlay(id) { return sign(id) + CFG.suffix; }
''';
    const lazyCode =
        '(function(){ return getPlay("ep1"); })()';

    test('无 scopeScript 时 lazy 重放报 getPlay 未定义', () {
      final assembled = _assemble(
        mainScript: ruleScript,
        lazyCode: lazyCode,
        lazyInput: 'https://play.example.com/x',
      );
      expect(
        () => _nodeEval(assembled),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('getPlay is not defined'),
          ),
        ),
      );
    });

    test('有 scopeScript 时 lazy 重放回播放地址，input 仍可用', () {
      final scope = extractHaikuoTopLevelScope([ruleScript]);
      expect(scope, contains('function getPlay'));
      expect(scope, contains("const HOST = 'https://cdn.example.com';"));
      final assembled = _assemble(
        mainScript: ruleScript,
        lazyCode: lazyCode,
        lazyInput: 'https://play.example.com/x',
        scopeScript: scope,
      );
      final env = _nodeEval(assembled);
      expect(env['lazy'], 'https://cdn.example.com/s/ep1.m3u8');

      final inputAssembled = _assemble(
        mainScript: ruleScript,
        lazyCode: '(function(){ return input; })()',
        lazyInput: 'https://play.example.com/x',
        scopeScript: scope,
      );
      expect(
        _nodeEval(inputAssembled)['lazy'],
        'https://play.example.com/x',
      );
    });

    test('自包含内联 lazy 不受 scope 影响', () {
      final assembled = _assemble(
        mainScript: ruleScript,
        lazyCode: '(function(){ return "https://cdn.example.com/self.m3u8"; })()',
        lazyInput: 'https://play.example.com/x',
        scopeScript: extractHaikuoTopLevelScope([ruleScript]),
      );
      expect(
        _nodeEval(assembled)['lazy'],
        'https://cdn.example.com/self.m3u8',
      );
    });
  });

  group('真规则实测：本地资源管理 / 云盘君.简', skip: _realRulesDir.isEmpty
      ? '未设 HK_REAL_RULES_DIR，跳过真规则实测'
      : false, () {
    late List<Map<String, dynamic>> rules;

    Map<String, dynamic> ruleOf(String title) => rules.firstWhere(
      (r) => r['title'] == title,
      orElse: () => throw StateError('合集里没有 $title'),
    );

    HaikuoSiteContentClient clientOf(
      Map<String, dynamic> raw,
      List<String> captured,
    ) {
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      Future<dynamic> eval(String script, {int timeoutMs = 30000}) async {
        captured.add(script);
        return _nodeEval(script);
      }

      return HaikuoSiteContentClient(
        program: program,
        rule: HaikuoRuleData.tryParse(program)!,
        evalFn: eval,
        varsStore: HaikuoVarsStore(),
      );
    }

    /// 规则顶层声明的行首判定：抽取器每条声明从行首起，
    /// 函数全文内的嵌套同名不算。
    bool hasTopDecl(String scope, String declStart) =>
        scope.split('\n').any((l) => l.startsWith(declStart));

    setUpAll(() {
      final dir = Directory(_realRulesDir);
      final file = dir
          .listSync()
          .whereType<File>()
          .firstWhere((f) => f.path.contains('38') && f.path.endsWith('.json'));
      final decoded = jsonDecode(file.readAsStringSync());
      rules = [
        for (final r in decoded as List)
          Map<String, dynamic>.from(r as Map),
      ];
    });

    test('本地资源管理：顶层函数进作用域，嵌套的不进', () {
      final raw = ruleOf('本地资源管理');
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      final rule = HaikuoRuleData.tryParse(program)!;
      final scope = extractHaikuoTopLevelScope([
        rule.findRule,
        rule.searchFind,
        rule.detailFindRule,
        rule.sdetailFindRule,
        ...rule.pages.values,
      ]);
      expect(scope, contains('function clickDownload('));
      expect(scope, contains('function clickChoose('));
      // operation 在 NovelCollected.view 顶层，调用点在
      // externalimportTxt.view——跨页，抽取器全量候选才抓得到。
      expect(scope, contains('function operation('));
      // set 是 setType() 内的 let 箭头、setDefaultPic 在
      // Setting/More.view 的 switch 块内：都不在顶层，本项
      // 修法覆盖不到，如实留作已知局限。
      expect(hasTopDecl(scope, 'function set('), isFalse);
      expect(hasTopDecl(scope, 'let set ='), isFalse);
      expect(hasTopDecl(scope, 'function setDefaultPic('), isFalse);
    });

    test('云盘君.简：toRedirect 系进作用域，嵌套箭头不进', () {
      final raw = ruleOf('云盘君.简');
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      final rule = HaikuoRuleData.tryParse(program)!;
      final scope = extractHaikuoTopLevelScope([
        rule.findRule,
        rule.searchFind,
        rule.detailFindRule,
        rule.sdetailFindRule,
        ...rule.pages.values,
      ]);
      expect(scope, contains('function toRedirect('));
      expect(scope, contains('function toRedirectTreating('));
      // setSearchKey 是 sou 页函数内的 let 箭头，不在顶层。
      expect(hasTopDecl(scope, 'let setSearchKey ='), isFalse);
      expect(hasTopDecl(scope, 'function setSearchKey('), isFalse);
    });

    test('本地资源管理 clickDownload/clickChoose：函数解析成功，卡在 updateItem', () async {
      final captured = <String>[];
      final client = clientOf(ruleOf('本地资源管理'), captured);
      for (final fn in ['clickDownload', 'clickChoose']) {
        captured.clear();
        final args = fn == 'clickDownload'
            ? '({title: "t", CID: "c1"}, {}, "MYID", "c1")'
            : '("t", "MYID", "c1")';
        final videoId =
            'hiker://empty@lazyRule=.js:(function(){ return $fn$args; })()';
        await expectLater(
          client.playSource(
            DramaSiteEpisode(videoId: videoId, title: 't'),
          ),
          throwsA(isA<StateError>()),
        );
        final lazyScripts = captured
            .where((s) => s.contains('__HK_LAZY_SET = false'))
            .toList();
        expect(lazyScripts, hasLength(1));
        // 作用域以独立行拼入；MY_RULE 的 JSON 里也有这段
        // 文本，断言须按行首匹配，不能只含子串。
        expect(lazyScripts.first, contains('\nfunction $fn('));
        // 直接跑组装脚本看底层错：函数已解析、跑到宿主
        // 未提供的 updateItem 才停，不是 ReferenceError。
        expect(
          () => _nodeEval(lazyScripts.first),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('updateItem is not defined'),
            ),
          ),
        );
      }
    });

    test('本地资源管理 operation：switch(input) 按 base 分支回 share://', () async {
      final captured = <String>[];
      final client = clientOf(ruleOf('本地资源管理'), captured);
      final videoId =
          '分享@lazyRule=.js:(function(){ return operation("/x.txt"); })()';
      await expectLater(
        client.playSource(
          DramaSiteEpisode(videoId: videoId, title: 't'),
        ),
        // operation 本身已回 share:///x.txt，壳再判
        // share:// 不是可播地址而报无法解析——函数解析没问题。
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('无法解析播放'),
          ),
        ),
      );
      final lazy = captured.firstWhere(
        (s) => s.contains('__HK_LAZY_SET = false'),
      );
      // 作用域以独立行拼入；MY_RULE 的 JSON 里也有这段
      // 文本，断言须按行首匹配，不能只含子串。
      expect(lazy, contains('\nfunction operation('));
      expect(_nodeEval(lazy)['lazy'], 'share:///x.txt');
    });

    test('云盘君.简 toRedirect/toRedirectTreating：函数解析成功', () async {
      final captured = <String>[];
      final client = clientOf(ruleOf('云盘君.简'), captured);
      final cases = {
        // toRedirect：分享页地址原样回（离线无真网，播放页
        // 二次解析找不到直链，客户端报播放页无地址）。
        'toRedirect': (
          args: '("https://example.com/s/abc", "")',
          lazy: 'https://example.com/s/abc',
        ),
        // toRedirectTreating：findAliUrl 是规则给的代码片段，
        // 这里用 return input; 走 new Function 分支回地址。
        'toRedirectTreating': (
          args:
              '({findAliUrl: "return input;", aliUrl: "https://example.com/s/abc"})',
          lazy: 'https://example.com/s/abc',
        ),
      };
      for (final entry in cases.entries) {
        captured.clear();
        final videoId = 'hiker://empty@lazyRule=.js:'
            '(function(){ return ${entry.key}${entry.value.args}; })()';
        await expectLater(
          client.playSource(
            DramaSiteEpisode(videoId: videoId, title: 't'),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('播放页里没找到能播的地址'),
            ),
          ),
        );
        final lazy = captured.firstWhere(
          (s) => s.contains('__HK_LAZY_SET = false'),
        );
        // 作用域以独立行拼入；MY_RULE 的 JSON 里也有这段
        // 文本，断言须按行首匹配，不能只含子串。
        expect(lazy, contains('\nfunction ${entry.key}('));
        expect(_nodeEval(lazy)['lazy'], entry.value.lazy);
      }
    });

    test('嵌套声明反向对照：set/setSearchKey 即便有 scope 仍未定义', () async {
      final captured = <String>[];
      final local = clientOf(ruleOf('本地资源管理'), captured);
      final videoId =
          'hiker://empty@lazyRule=.js:(function(){ return set(0, "x"); })()';
      await expectLater(
        local.playSource(
          DramaSiteEpisode(videoId: videoId, title: 't'),
        ),
        throwsA(isA<StateError>()),
      );
      final lazy = captured.firstWhere(
        (s) => s.contains('__HK_LAZY_SET = false'),
      );
      expect(
        () => _nodeEval(lazy),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('set is not defined'),
          ),
        ),
      );
    });
  });

  group('客户端级 node 真跑', () {
    const listScript = '''
const HOST = 'https://cdn.example.com';
function sign(p) { return HOST + '/s/' + p; }
function getPlay(id) { return sign(id) + '.m3u8'; }
setResult([{title: '第1集', url: 'https://play.example.com/x@lazyRule=.js:(function(){return getPlay("ep1");})()', col_type: 'text_2'}]);
''';

    HaikuoSiteContentClient clientWithNodeEval(
      List<String> captured,
    ) {
      final raw = {
        'title': '作用域测试',
        'url': 'https://play.example.com/',
        'find_rule': 'js:$listScript',
        'class_name': '全部',
        'class_url': '全部',
      };
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      Future<dynamic> eval(String script, {int timeoutMs = 30000}) async {
        captured.add(script);
        return _nodeEval(script);
      }

      return HaikuoSiteContentClient(
        program: program,
        rule: HaikuoRuleData.tryParse(program)!,
        evalFn: eval,
        varsStore: HaikuoVarsStore(),
      );
    }

    test('catalog 出条后 playSource 经 lazy 支路回播放地址', () async {
      final captured = <String>[];
      final client = clientWithNodeEval(captured);
      final page = await client.catalog('all', 1);
      expect(page.items, hasLength(1));
      final episode = DramaSiteEpisode(
        videoId: page.items.first.id,
        title: '第1集',
      );
      final source = await client.playSource(episode);
      expect(source.url, 'https://cdn.example.com/s/ep1.m3u8');
      final lazyScripts = captured
          .where((s) => s.contains('__HK_LAZY_SET = false'))
          .toList();
      expect(lazyScripts, hasLength(1));
      // 作用域以独立行拼入；MY_RULE 的 JSON 里也有这段
      // 文本，断言须按行首匹配，不能只含子串。
      expect(lazyScripts.first, contains('\nfunction getPlay'));
      expect(
        lazyScripts.first,
        contains("\nconst HOST = 'https://cdn.example.com';"),
      );
    });

    test('preRule 隔离后不再中毒：preRule 的 let 与子页的 let 不再撞名', () async {
      // 1283 回归：preRule 改成单独间接 eval 后，preRule 的顶层 let
      // 活在本次 eval 的词法环境里，不再与子页抽出的作用域拼进同一支
      // 脚本——旧口径下这里首评 SyntaxError、靠兜底重跑；新口径下
      // 一次求值即回地址，不再触发兜底。断言一次 lazy 求值、作用域仍在。
      const listScript = '''
setResult([{title: '第1集', url: 'https://play.example.com/x@lazyRule=.js:(function(){ return "https://cdn.example.com/self.m3u8"; })()', col_type: 'text_2'}]);
''';
      final raw = {
        'title': '隔离测试',
        'url': 'https://play.example.com/',
        'find_rule': 'js:$listScript',
        'preRule': 'let DUP = 1;',
        'pages': jsonEncode([
          {'path': 'Other.js', 'rule': 'let DUP = 2;'},
        ]),
        'class_name': '全部',
        'class_url': '全部',
      };
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      final captured = <String>[];
      Future<dynamic> eval(String script, {int timeoutMs = 30000}) async {
        captured.add(script);
        return _nodeEval(script);
      }

      final client = HaikuoSiteContentClient(
        program: program,
        rule: HaikuoRuleData.tryParse(program)!,
        evalFn: eval,
        varsStore: HaikuoVarsStore(),
      );
      final page = await client.catalog('all', 1);
      expect(page.items, hasLength(1));
      final source = await client.playSource(
        DramaSiteEpisode(videoId: page.items.first.id, title: '第1集'),
      );
      expect(source.url, 'https://cdn.example.com/self.m3u8');
      final lazyScripts = captured
          .where((s) => s.contains('__HK_LAZY_SET = false'))
          .toList();
      expect(lazyScripts, hasLength(1));
      expect(lazyScripts.first, contains('\nlet DUP = 2;\n'));
    });

    test('作用域中毒兜底：首评报解析错时退回无作用域重跑', () async {
      // 兜底机制本身的钉死（与具体毒声明解耦）：首评 lazy 脚本抛
      // SyntaxError（模拟抽取器漏网的解析期冲突），客户端须退回
      // 无作用域重跑一次、自包含 lazy 仍回地址；断言跑了两次 lazy
      // 求值、第二次不带作用域。首评抛错不经过 node（脚本本身无毒，
      // 是注入的错），重跑走 node 真跑。
      const listScript = '''
setResult([{title: '第1集', url: 'https://play.example.com/x@lazyRule=.js:(function(){ return "https://cdn.example.com/self.m3u8"; })()', col_type: 'text_2'}]);
''';
      final raw = {
        'title': '兜底测试',
        'url': 'https://play.example.com/',
        'find_rule': 'js:$listScript',
        'pages': jsonEncode([
          {'path': 'Other.js', 'rule': 'let DUP = 2;'},
        ]),
        'class_name': '全部',
        'class_url': '全部',
      };
      final program = HaikuoCodec.parseText(jsonEncode(raw)).single;
      final captured = <String>[];
      var lazyCalls = 0;
      Future<dynamic> eval(String script, {int timeoutMs = 30000}) async {
        captured.add(script);
        if (script.contains('__HK_LAZY_SET = false')) {
          lazyCalls++;
          if (lazyCalls == 1) {
            throw Exception(
              "SyntaxError: Identifier 'DUP' has already been declared",
            );
          }
        }
        return _nodeEval(script);
      }

      final client = HaikuoSiteContentClient(
        program: program,
        rule: HaikuoRuleData.tryParse(program)!,
        evalFn: eval,
        varsStore: HaikuoVarsStore(),
      );
      final page = await client.catalog('all', 1);
      expect(page.items, hasLength(1));
      final source = await client.playSource(
        DramaSiteEpisode(videoId: page.items.first.id, title: '第1集'),
      );
      expect(source.url, 'https://cdn.example.com/self.m3u8');
      final lazyScripts = captured
          .where((s) => s.contains('__HK_LAZY_SET = false'))
          .toList();
      expect(lazyScripts, hasLength(2));
      // 作用域以独立行拼入；__HK_PAGES 的 JSON 里也有这段
      // 文本，断言须按行首匹配，不能只含子串。
      expect(lazyScripts.first, contains('\nlet DUP = 2;\n'));
      expect(lazyScripts.last, isNot(contains('\nlet DUP = 2;\n')));
    });
  });
}
