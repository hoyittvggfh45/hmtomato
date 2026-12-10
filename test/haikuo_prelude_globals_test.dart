import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_js_prelude.dart';

/// 指南 3.17/3.18 里那批「运行页有、原生 prelude 没有」的全局，本批补了
/// 一批纯函数与 myVar 族。这个测试把 prelude 原文丢进 node 真跑一遍：
/// 既防语法写坏（整个原生路就是被这一份 prelude 撑起来的），也钉住返回
/// 值形态，免得「补了但对不上官方语义」。
void main() {
  test('prelude 在 node 里可执行，补的全局返回形态正确', () {
    final prelude = haikuoJsPrelude;
    const tail = '''
const out = {
  joinRel: joinUrl('https://a.test/dir/page.html', 'x.mp4'),
  joinAbs: joinUrl('https://a.test/dir/page.html', '/root/x.mp4'),
  joinScheme: joinUrl('https://a.test/dir/page.html', '//cdn.test/x.mp4'),
  joinFull: joinUrl('https://a.test/dir/page.html', 'http://b.test/y'),
  hexB64: hexToBase64('48656c6c6f'),
  bytes: hexToBytes('48 65 6c'),
  jsonFixed: toCorrectJSONString("{'a':1,}"),
  jsonKept: toCorrectJSONString('{"b":2}'),
  jsonBroken: toCorrectJSONString('not json at all'),
  vars: (function () {
    putVar('alpha', '1');
    putVar('beta', '2');
    putMyVar('m1', 'x');
    putMyVar('m2', 'y');
    putVar('__hk_internal', 'x');
    const before = listMyVarKeys().sort();
    clearMyVar('m1');
    const after = listMyVarKeys().sort();
    clearMyVar();
    return { before: before, after: after, cleared: listMyVarKeys(), varKept: getVar('alpha') };
  })(),
};
process.stdout.write(JSON.stringify(out));
''';
    final dir = Directory.systemTemp.createTempSync('hk_prelude_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/run.js')
      ..writeAsStringSync('globalThis.window = globalThis;\n$prelude\n$tail');
    final result = Process.runSync('node', [file.path]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final out = result.stdout as String;
    expect(out, isNotEmpty, reason: '${result.stderr}');
    final decoded = Map<String, dynamic>.from(jsonDecode(out) as Map);

    expect(decoded['joinRel'], 'https://a.test/dir/x.mp4');
    expect(decoded['joinAbs'], 'https://a.test/root/x.mp4');
    expect(decoded['joinScheme'], 'https://cdn.test/x.mp4');
    expect(decoded['joinFull'], 'http://b.test/y');
    expect(decoded['hexB64'], 'SGVsbG8=');
    expect(decoded['bytes'], [72, 101, 108]);
    expect(decoded['jsonFixed'], '{"a":1}');
    expect(decoded['jsonKept'], '{"b":2}');
    expect(decoded['jsonBroken'], 'not json at all');

    final vars = Map<String, dynamic>.from(decoded['vars'] as Map);
    // myVar 与 var 分仓（官方口径）：listMyVarKeys 只列 myVar 键，
    // putVar 的键不进清单；clearMyVar 只清 myVar，不动 putVar。
    expect(vars['before'], ['m1', 'm2']);
    expect(vars['after'], ['m2']);
    expect(vars['cleared'], isEmpty);
    expect(vars['varKept'], '1');
  });

  test('be 是 batchExecute 的别名，顺序执行 + listener + successCount + break', () {
    final prelude = haikuoJsPrelude;
    const tail = r'''
const calls = [];
const listener = {
  param: 'L',
  func: function (param, id, err, res) {
    calls.push([param, id, err, res]);
    if (id === 'stop-here') return 'break';
    return undefined;
  },
};
const out = {
  sameFn: be === batchExecute,
  basic: be(
    [
      { id: 'a', func: function (p) { return p * 2; }, param: 3 },
      { id: 'b', func: function (p) { return p + 1; }, param: 10 },
    ],
    listener,
  ),
  calls: calls.slice(),
  limited: batchExecute(
    [
      { id: 'x', func: function () { return 'one'; } },
      { id: 'y', func: function () { return 'two'; } },
    ],
    null,
    1,
  ),
  broken: (function () {
    calls.length = 0;
    return batchExecute(
      [
        { id: 'stop-here', func: function () { return 's'; } },
        { id: 'never', func: function () { return 'n'; } },
      ],
      listener,
    );
  })(),
  failed: batchExecute(
    [
      {
        id: 'boom',
        func: function () { throw new Error('炸了'); },
      },
      { id: 'after', func: function () { return 'ok'; } },
    ],
    { func: function (param, id, err, res) { calls.push([id, err !== '', res]); } },
  ),
  sync: syncExecute({ func: function (p) { return p + '!'; }, param: 'hi' }),
};
process.stdout.write(JSON.stringify(out));
''';
    final dir = Directory.systemTemp.createTempSync('hk_be_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/run.js')
      ..writeAsStringSync('globalThis.window = globalThis;\n$prelude\n$tail');
    final result = Process.runSync('node', [file.path]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final decoded = Map<String, dynamic>.from(
      jsonDecode(result.stdout as String) as Map,
    );
    expect(decoded['sameFn'], isTrue);
    expect(decoded['basic'], [6, 11]);
    expect(decoded['calls'], [
      ['L', 'a', '', 6],
      ['L', 'b', '', 11],
    ]);
    // successCount=1：只跑第一条。
    expect(decoded['limited'], ['one']);
    // listener 回 'break'：第二条不再执行。
    expect(decoded['broken'], ['s']);
    // 某条抛错：err 非空、结果记 null，后续照常跑。
    expect(decoded['failed'], [null, 'ok']);
    expect(decoded['sync'], 'hi!');
  });
}
