// pdfh 单值回空串兜底（1281）：第四轮重跑第一小说 FAIL 的归因复核单测。
//
// 背景：第四轮报告把第一小说的 TypeError（.replace of undefined）
// 归因于 `pdfh('') 回 undefined`，并建议 pdfh 无匹配/空输入回 ''。
// 复核结论（见 REPORT_HIKER_PDFH_EMPTY_1281.md）：真实引擎里 pdfh
// 早就回 ''——WebView 路 haikuo_runtime_html.dart 的 valueOf 有
// `!node → ''` 守卫，原生路 Kotlin pdfhJson 无匹配/异常回 ""、
// C js_pdfh 遇 NULL 回 ""。本单测用第四轮同款 node 运行器
// （hiker_ticket_verify/run.js，pdfh 系为本仓抽取的真实 JS 引擎）
// 真跑 pdfh/pd/parseDomForHtml，钉死该口径，防止以后再误归因。
// 真正让第一小说 FAIL 的是规则自身两处死站不安全写法
// （`.split('文章')[1]`、`lists[index].length`），不在引擎口径内。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_js_prelude.dart';

/// 组装脚本 → 第四轮同款 node 运行器 → 回信封 Map。
/// 与 fill5c 单测的迷你桩不同：这里不桩 pdfh/pd，跑 run.js 提供的
/// 真实抽取引擎（与第四轮重跑同一条 pdfh 实现）。
Map<String, dynamic> _runReal(String assembled) {
  const runJs =
      '/home/hatch/workspace/hongmeng/hiker_ticket_verify/run.js';
  final dir = Directory.systemTemp.createTempSync('hk_pdfh_empty_');
  try {
    final file = File('${dir.path}/script.js')
      ..writeAsStringSync(assembled);
    final result = Process.runSync('node', [runJs, file.path]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final out = (result.stdout as String).trim();
    expect(out, isNotEmpty, reason: '${result.stderr}');
    return Map<String, dynamic>.from(jsonDecode(out) as Map);
  } finally {
    dir.deleteSync(recursive: true);
  }
}

String _assemble(String mainScript) {
  return buildHaikuoEvalScript(
    cryptoFactorySource: haikuoCryptoFactorySource(),
    vars: {},
    myUrl: 'hiker://empty##fypage',
    page: 1,
    cls: '',
    rule: {'title': 'pdfh-empty-probe'},
    ua: 'pc',
    mainScript: mainScript,
  );
}

/// 每例一个条目：title 为 `用例名=JSON(值)`，断言时整串比对。
Map<String, String> _probe() {
  final env = _runReal(_assemble(r'''
var cases = {};
// 第一小说原文选择器：空输入
cases.pdfh_empty = pdfh('', '.articleinfo&&img&&alt');
cases.pdfh_empty_text = pdfh('', '.articleinfo&&.p3&&Text');
// 无匹配（有 HTML 但无该节点）
cases.pdfh_no_match = pdfh('<div><p>hi</p></div>', '.articleinfo&&img&&alt');
// 有匹配：行为不变
cases.pdfh_match = pdfh('<div class="articleinfo"><img alt="斗罗大陆"></div>', '.articleinfo&&img&&alt');
cases.pdfh_match_text = pdfh('<div class="articleinfo"><p class="p3">简介文字</p></div>', '.articleinfo&&.p3&&Text');
// 空输入 undefined/null 同口径
cases.pdfh_undef = pdfh(undefined, 'a&&Text');
cases.pdfh_null = pdfh(null, 'a&&Text');
// pd 同族：空输入回 ''，有匹配行为不变
cases.pd_empty = pd('', '.articleinfo&&img&&src');
cases.pd_match_attr = pd('<div class="articleinfo"><img data-x="1080p"></div>', '.articleinfo&&img&&data-x');
cases.pd_match_src = pd('<div class="articleinfo"><img src="/a.jpg"></div>', '.articleinfo&&img&&src', 'https://m.01xs.com/');
// parseDomForHtml 同族口径对照
cases.parseDomForHtml_empty = parseDomForHtml('', '.articleinfo&&img&&alt');
// pdfa 列表形态对照：空输入回空数组
cases.pdfa_empty = pdfa('', '.articleinfo&&img');
// 第一小说同款链式调用：pdfh(...) 后直接 .replace 不得抛错
cases.pdfh_replace_chain = pdfh('', '.articleinfo&&img&&alt').replace('x', '');
var items = [];
Object.keys(cases).forEach(function (k) {
  items.push({title: k + '=' + JSON.stringify(cases[k]), url: 'x', col_type: 'text_1'});
});
setResult(items);
'''));
  expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
  final out = <String, String>{};
  for (final item in env['items'] as List) {
    final title = (item as Map)['title'] as String;
    final eq = title.indexOf('=');
    out[title.substring(0, eq)] = title.substring(eq + 1);
  }
  return out;
}

void main() {
  test('pdfh 空输入/无匹配回空串，有匹配行为不变', () {
    final r = _probe();
    expect(r['pdfh_empty'], '""');
    expect(r['pdfh_empty_text'], '""');
    expect(r['pdfh_no_match'], '""');
    expect(r['pdfh_match'], '"斗罗大陆"');
    expect(r['pdfh_match_text'], '"简介文字"');
    expect(r['pdfh_undef'], '""');
    expect(r['pdfh_null'], '""');
  });

  test('pd 同族：空输入回空串，有匹配行为不变', () {
    final r = _probe();
    expect(r['pd_empty'], '""');
    expect(r['pd_match_attr'], '"1080p"');
    expect(r['pd_match_src'], '"https://m.01xs.com/a.jpg"');
  });

  test('parseDomForHtml/pdfa 对照口径与第一小说链式调用', () {
    final r = _probe();
    expect(r['parseDomForHtml_empty'], '""');
    expect(r['pdfa_empty'], '[]');
    expect(r['pdfh_replace_chain'], '""');
  });
}
