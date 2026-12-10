// MY_TICKET / MY_PRE_LINE 注入 + putMyVar 改回内存变量。
//
// 官方口径（JSEngine.java）：MY_TICKET 是 UUID 票据（票据缓存 3 分钟
// 未访问过期，查不到回落成票据本身）；putMyVar 键是 `<标题>@<键>`，
// 存进程内 varMap，重启即失；MY_PRE_LINE 是前导行数，报错行号按
// `N - MY_PRE_LINE - 1` 换算（仅 sourceName 不含 eval 且差值为正时）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_js_prelude.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_runtime_html.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/hiker/haikuo_ticket.dart';

String _ticketOf(String script) {
  final m = RegExp(r'''const MY_TICKET = ["']([^"']+)["'];''').firstMatch(script);
  return m?.group(1) ?? '';
}

int _preLineOf(String script) {
  final m = RegExp(r'^const MY_PRE_LINE = (\d+);').firstMatch(script);
  return int.tryParse(m?.group(1) ?? '') ?? -1;
}

Map<String, dynamic> _myVarsSeedOf(String script) {
  final m = RegExp(r'var __HK_MY_VARS = (\{.*?\});').firstMatch(script);
  if (m == null) return {};
  return Map<String, dynamic>.from(jsonDecode(m.group(1)!) as Map);
}

/// 回放罐头信封的假执行器：模拟真实 JS 侧行为——把注入的 myVar
/// 快照原样带回，并写一笔 `jb_cat`（规则 putMyVar 的效果）。
class _EchoEval {
  final List<String> scripts = [];

  Future<dynamic> call(String script, {int timeoutMs = 30000}) async {
    scripts.add(script);
    final table = _myVarsSeedOf(script);
    table['jb_cat'] ??= 'dushi';
    return {
      '__hkEnvelope': 1,
      'vars': <String, dynamic>{},
      'myVars': table,
      'items': [
        {
          'title': '狂龙出山',
          'pic': 'https://img.example.com/p1.jpg',
          'desc': '更新至12集',
          'url': 'https://api.example.com/detail/1',
          'col_type': 'movie_3',
        },
      ],
    };
  }
}

HaikuoProgram _program(String name, String body) {
  final rawJson = jsonEncode({
    'title': name,
    'type': 'video',
    'url': 'https://api.example.com/list/fyclass/fypage',
    'find_rule': 'js:setResult([])',
  });
  return HaikuoProgram(
    id: HaikuoProgram.makeId(name, body),
    name: name,
    rawJson: rawJson,
  );
}

HaikuoSiteContentClient _client(
  HaikuoProgram program,
  _EchoEval fake, {
  HaikuoVarsStore? varsStore,
  HaikuoMyVarStore? myVarsStore,
}) {
  return HaikuoSiteContentClient(
    program: program,
    rule: HaikuoRuleData.tryParse(program)!,
    evalFn: fake.call,
    varsStore: varsStore ?? HaikuoVarsStore(),
    myVarsStore: myVarsStore ?? HaikuoMyVarStore(),
  );
}

void main() {
  group('MY_TICKET 票据登记', () {
    test('同一 program 进程内票据稳定，同名不同体票据不同', () {
      final registry = HaikuoTicketRegistry.instance;
      registry.clearForTest();
      addTearDown(registry.clearForTest);
      final a1 = registry.ticketForProgram('id-a', '同名规则');
      final a2 = registry.ticketForProgram('id-a', '同名规则');
      final b = registry.ticketForProgram('id-b', '同名规则');
      expect(a1, a2);
      expect(a1, isNot(b));
      expect(a1, isNotEmpty);
      expect(b, isNotEmpty);
    });

    test('票据反查标题；未知票据回落成票据本身', () {
      final registry = HaikuoTicketRegistry.instance;
      registry.clearForTest();
      addTearDown(registry.clearForTest);
      final ticket = registry.ticketForProgram('id-a', '某规则');
      expect(registry.titleForTicket(ticket), '某规则');
      expect(registry.titleForTicket('not-a-ticket'), 'not-a-ticket');
    });

    test('票据 3 分钟未访问过期后反查回落', () {
      final registry = HaikuoTicketRegistry.instance;
      registry.clearForTest();
      addTearDown(registry.clearForTest);
      final ticket = registry.ticketForProgram('id-a', '某规则');
      registry.expireForTest(ticket);
      expect(registry.titleForTicket(ticket), ticket);
    });
  });

  group('MY_PRE_LINE 行号换算', () {
    test('官方公式：仅差值为正时换算，eval 场景原样', () {
      expect(haikuoRealLineNumber(105, 100), 4);
      expect(haikuoRealLineNumber(101, 100), 101);
      expect(haikuoRealLineNumber(100, 100), 100);
      expect(haikuoRealLineNumber(105, 100, sourceName: 'eval'), 105);
      expect(haikuoRealLineNumber(105, 0), 104);
    });

    test('报错文本里的行号换算；含 eval 的文本不动', () {
      expect(
        haikuoAdjustErrorLine('boom at foo.js:105:3', 100),
        'boom at foo.js:4:3',
      );
      expect(
        haikuoAdjustErrorLine('boom line 105', 100),
        'boom line 4',
      );
      expect(
        haikuoAdjustErrorLine('boom at eval:105:3', 100),
        'boom at eval:105:3',
      );
      expect(haikuoAdjustErrorLine('boom line 105', 0), 'boom line 105');
    });
  });

  group('组装脚本注入', () {
    test('MY_TICKET 与 MY_PRE_LINE 注入，行号可换算回用户行', () {
      final script = buildHaikuoEvalScript(
        cryptoFactorySource: '',
        vars: const {},
        myUrl: 'https://api.example.com/list/a/1',
        page: 1,
        cls: 'a',
        rule: {
          'title': '注入规则',
          'find_rule': 'js:setResult([])',
        },
        mainScript: 'line1;\n// HK_MARKER_LINE2\nline3;',
        programId: 'prog-1',
      );
      final preLine = _preLineOf(script);
      expect(preLine, greaterThan(0));
      expect(_ticketOf(script), isNotEmpty);
      // 标记行在组装脚本里的行号减去 MY_PRE_LINE 再减 1 = 用户脚本第 2 行。
      final lines = script.split('\n');
      final markerIndex = lines.indexWhere((l) => l.contains('HK_MARKER'));
      expect(markerIndex, greaterThanOrEqualTo(0));
      final reported = markerIndex + 1;
      expect(haikuoRealLineNumber(reported, preLine), 2);
    });

    test('同名不同 program 票据不同；显式 ticket 原样注入', () {
      final a = buildHaikuoEvalScript(
        cryptoFactorySource: '',
        vars: const {},
        myUrl: 'https://x.test/',
        page: 1,
        cls: '',
        rule: {'title': '同名'},
        programId: 'prog-a',
      );
      final b = buildHaikuoEvalScript(
        cryptoFactorySource: '',
        vars: const {},
        myUrl: 'https://x.test/',
        page: 1,
        cls: '',
        rule: {'title': '同名'},
        programId: 'prog-b',
      );
      expect(_ticketOf(a), isNot(_ticketOf(b)));
      final fixed = buildHaikuoEvalScript(
        cryptoFactorySource: '',
        vars: const {},
        myUrl: 'https://x.test/',
        page: 1,
        cls: '',
        rule: {'title': '同名'},
        ticket: 'fixed-ticket-1',
      );
      expect(_ticketOf(fixed), 'fixed-ticket-1');
    });

    test('信封回传 myVars 字段，myVar 快照随脚本注入', () {
      final script = buildHaikuoEvalScript(
        cryptoFactorySource: '',
        vars: const {},
        myVars: {'jb_cat': 'dushi'},
        myUrl: 'https://x.test/',
        page: 1,
        cls: '',
        rule: {'title': '种子规则'},
        ticket: 't-seed',
      );
      expect(_myVarsSeedOf(script), {'jb_cat': 'dushi'});
      expect(script, contains('myVars: __HK_MY_VARS'));
      expect(script, contains('const MY_TICKET = "t-seed"'));
    });
  });

  group('putMyVar 内存语义（node 真跑垫片）', () {
    test('myVar 与 var 分仓；clearMyVar 不动 putVar；setError 换算行号', () {
      const tail = '''
var MY_RULE = { title: '节点规则' };
var MY_PRE_LINE = 100;
const out = {
  myRead: (function () {
    putMyVar('k1', 'v1');
    putVar('k1', 'p1');
    const a = getMyVar('k1');
    const b = getVar('k1');
    const keys = listMyVarKeys().sort();
    clearMyVar('k1');
    const afterClear = getMyVar('k1', 'FB');
    const varKept = getVar('k1');
    clearMyVar();
    putMyVar('k2', 'v2');
    clearMyVar();
    return { a: a, b: b, keys: keys, afterClear: afterClear, varKept: varKept, cleared: listMyVarKeys() };
  })(),
  err: (function () {
    setError({ message: 'boom', lineNumber: 105 });
    return __HK_ERROR;
  })(),
  errStr: (function () {
    setError('plain boom');
    return __HK_ERROR;
  })(),
};
process.stdout.write(JSON.stringify(out));
''';
      final dir = Directory.systemTemp.createTempSync('hk_ticket_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/run.js')
        ..writeAsStringSync(
          'globalThis.window = globalThis;\n$haikuoJsPrelude\n$tail',
        );
      final result = Process.runSync('node', [file.path]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final decoded =
          Map<String, dynamic>.from(jsonDecode(result.stdout as String));
      final myRead = Map<String, dynamic>.from(decoded['myRead'] as Map);
      expect(myRead['a'], 'v1');
      expect(myRead['b'], 'p1');
      expect(myRead['keys'], ['k1']);
      expect(myRead['afterClear'], 'FB');
      expect(myRead['varKept'], 'p1');
      expect(myRead['cleared'], isEmpty);
      // 105 - 100 - 1 = 4：setError 行号换算回用户行。
      expect(decoded['err'], contains('节点规则解析失败！（第 4 行）boom'));
      expect(decoded['errStr'], contains('节点规则解析失败！plain boom'));
    });
  });

  group('客户端：同名隔离与进程内 myVar', () {
    test('同名不同体：票据不同，myVar 互不可见', () async {
      final fakeA = _EchoEval();
      final fakeB = _EchoEval();
      final myStore = HaikuoMyVarStore();
      final clientA = _client(
        _program('同名规则', 'body-a'),
        fakeA,
        myVarsStore: myStore,
      );
      final clientB = _client(
        _program('同名规则', 'body-b'),
        fakeB,
        myVarsStore: myStore,
      );
      await clientA.catalog('dushi', 1);
      await clientB.catalog('dushi', 1);
      final ticketA = _ticketOf(fakeA.scripts.single);
      final ticketB = _ticketOf(fakeB.scripts.single);
      expect(ticketA, isNot(ticketB));
      // A 的第二轮种子带上 A 的 myVar；B 的第一轮种子是空表。
      await clientA.catalog('dushi', 1);
      expect(_myVarsSeedOf(fakeA.scripts.last), {'jb_cat': 'dushi'});
      expect(_myVarsSeedOf(fakeB.scripts.single), isEmpty);
    });

    test('putMyVar 只活在进程内表：重启（新表）即空，且不进 vars 文件', () async {
      final dir = Directory.systemTemp.createTempSync('hk_ticket_vars_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final varsFile = File('${dir.path}/site_vars.json');
      final myStore = HaikuoMyVarStore();
      final fake = _EchoEval();
      final client = _client(
        _program('文件隔离规则', 'body-f'),
        fake,
        varsStore: HaikuoVarsStore(file: varsFile),
        myVarsStore: myStore,
      );
      await client.catalog('dushi', 1);
      // 进程内表有值；vars 文件里没有 myVar 的键。
      final ticket = _ticketOf(fake.scripts.single);
      expect(myStore.snapshot(ticket), {'jb_cat': 'dushi'});
      expect(await varsFile.exists(), isTrue);
      final persisted =
          jsonDecode(await varsFile.readAsString()) as Map<String, dynamic>;
      expect(persisted.containsKey('jb_cat'), isFalse);
      // 模拟重启：新的 myVar 表是空的。
      expect(HaikuoMyVarStore().snapshot(ticket), isEmpty);
    });

    test('setError 信封回传后客户端按错误抛', () async {
      // 假执行器回 error 字段（垫片 setError 的记账形态）。
      Future<dynamic> errEval(String script, {int timeoutMs = 30000}) async {
        return {
          '__hkEnvelope': 1,
          'vars': <String, dynamic>{},
          'myVars': <String, dynamic>{},
          'error': '报错规则解析失败！（第 4 行）boom',
          'items': [],
        };
      }

      final program = _program('报错规则', 'body-e');
      final errClient = HaikuoSiteContentClient(
        program: program,
        rule: HaikuoRuleData.tryParse(program)!,
        evalFn: errEval,
        varsStore: HaikuoVarsStore(),
        myVarsStore: HaikuoMyVarStore(),
      );
      await expectLater(
        errClient.catalog('dushi', 1),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('第 4 行'),
        )),
      );
    });
  });

  group('存量持久化变量迁移', () {
    test('无标记旧文件一次丢弃；带标记文件正常读、标记不进表', () async {
      final dir = Directory.systemTemp.createTempSync('hk_ticket_legacy_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final legacy = File('${dir.path}/legacy.json')
        ..writeAsStringSync(jsonEncode({'jb_cat': 'dushi', 'page': '2'}));
      expect(await HaikuoVarsStore(file: legacy).read(), isEmpty);
      final marked = File('${dir.path}/marked.json')
        ..writeAsStringSync(
          jsonEncode({'jb_cat': 'dushi', '__hk_myvar_split': 1}),
        );
      expect(
        await HaikuoVarsStore(file: marked).read(),
        {'jb_cat': 'dushi'},
      );
      // 写出后带标记，再读仍是原内容。
      final store = HaikuoVarsStore(file: marked);
      await store.write({'jb_cat': 'guzhuang'});
      expect(await HaikuoVarsStore(file: marked).read(), {
        'jb_cat': 'guzhuang',
      });
    });
  });

  group('一期运行页', () {
    test('myVar 不再读写 localStorage；旧 mv_ 键启动清扫', () {
      expect(haikuoRuntimeHtml, contains('var myVars = {};'));
      expect(haikuoRuntimeHtml, contains("k.indexOf('mv_') === 0"));
      expect(haikuoRuntimeHtml, contains('PROGRAM.ticket'));
      expect(haikuoRuntimeHtml, contains('var MY_PRE_LINE = 0;'));
      expect(haikuoRuntimeHtml, isNot(contains('myVarStorageKey')));
      expect(haikuoRuntimeHtml, isNot(contains('localStorage.getItem(myVar')));
      expect(haikuoRuntimeHtml, isNot(contains('localStorage.setItem(myVar')));
    });
  });
}
