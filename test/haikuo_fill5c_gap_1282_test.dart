// C 组补口批（1282）：relyfile 垫片 + 青豆 #/TAB 点选路由。
//
// ① relyfile：官方 require 在调用方作用域求值，远端 require.js 往
//    调用方作用域写 relyfile（本次加载到的依赖地址）；取不到依赖时
//    它从未被赋值，规则读它抛 `relyfile is not defined`（第四轮
//    聚影√/聚阅√ 即卡在这里）。垫片先给它初值 ''：拿不到依赖时
//    干净失败、不抛未定义错；远端脚本随后赋值照常生效；子页
//    `let relyfile` 重声明不受影响（不用 var，见垫片注释）。
// ② 青豆 #/TAB：首页 tab 项（icon_2 / card_pic_1，地址
//    `hiker://empty$page{fypage}/#/TAB#noHistory#`）以前在列表
//    映射里整行丢弃，详情侧 `hiker://empty` 一律抛「没有详情页」。
//    现在 tab 项进网格可点选，点选跑详情脚本（erji），规则按
//    MY_URL 的 `/#/` 段分发到对应 tab。
//
// node 部分走 fill5c 同款迷你桩（fetch 一律回空串＝代理全死；
// 活代理一例用可配 fetch 桩回远端脚本——真网未验，见报告）。
// 客户端部分纯 Dart，用 fake evalFn 断言路由，不走网。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_js_prelude.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';

/// 组装脚本 + 迷你原生桩 → 跑 node → 回信封 Map。
/// [liveProxy] 为 false 时 fetch 一律回空串（代理全死）；为 true 时
/// 命中 require.js 的 fetch 回远端脚本（活代理的替身）。
Map<String, dynamic> _runAssembled(
  String assembled, {
  bool liveProxy = false,
}) {
  final harness = '''
let __envelope = null;
global.setResult = (env) => { __envelope = env; };
__FETCH_STUB__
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
  // 注意：垫片的 fetch/request 一律走 __hkRequest → 原生 request
  // （对象参数 {url, method, headers, body}），迷你桩的 fetch
  // 原生引用基本不用；活代理桩必须挂在 request 上才生效。
  final stub = !liveProxy
      ? "global.fetch = (url, options) => '';\n"
          "global.request = (arg, options) => '';"
      : r'''
global.fetch = (url, options) => {
  if (String(url).indexOf('require.js') >= 0) {
    return "relyfile = 'https://ghproxy.net/https://raw.githubusercontent.com/src48597962/hk/Ju/require.js'; var depMark = 1;";
  }
  return '';
};
global.request = (arg, options) => {
  var u = (arg && typeof arg === 'object') ? String(arg.url || '') : String(arg || '');
  if (u.indexOf('require.js') >= 0) {
    return "relyfile = 'https://ghproxy.net/https://raw.githubusercontent.com/src48597962/hk/Ju/require.js'; var depMark = 1;";
  }
  return '';
};
''';
  final dir = Directory.systemTemp.createTempSync('hk_gap1282_');
  try {
    final file = File('${dir.path}/run.js')
      ..writeAsStringSync(
        harness
            .replaceAll('__FETCH_STUB__', stub)
            .replaceAll('__SCRIPT_JSON__', jsonEncode(assembled)),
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
  String myUrl = 'hiker://empty##fypage',
}) {
  return buildHaikuoEvalScript(
    cryptoFactorySource: haikuoCryptoFactorySource(),
    vars: {},
    myUrl: myUrl,
    page: 1,
    cls: '',
    rule: rule,
    ua: 'pc',
    preRule: preRule,
    mainScript: mainScript,
    pages: pages,
  );
}

/// 聚影√/聚阅√ preRule 原文结构（代理列表缩成两项，逻辑同款）：
/// 循环 require 远端 require.js，`if (relyfile) break`，随后
/// `initConfig({依赖: relyfile})`。
const _juPreRule = r'''
if (!config.依赖) {
    let requirelist = [{ url: 'https://ghproxy.net/https://raw.githubusercontent.com/', sort: 0 }, { url: 'https://raw.githubusercontent.com/', sort: 10 }];
    let requirefile = "hiker://files/rules/Src/require.json";
    if (fetch(requirefile)) {
        try {
            eval("requirelist=" + fetch(requirefile) + ";");
        } catch (e) { }
    }
    requirelist.sort(function (x, y) {
        return x.sort-y.sort;
    });
    for (let i = 0; i < requirelist.length; i++) {
        try {
            require(requirelist[i].url + 'src48597962/hk/Ju/require.js', { timeout: 2000 });
            if (relyfile) {
                break;
            }
        } catch (e) {
            requirelist[i].sort++;
            log(e.message);
        }
    }
    writeFile(requirefile, JSON.stringify(requirelist));
    initConfig({
        依赖: relyfile
    });
}
''';

void main() {
  group('① relyfile 垫片', () {
    test('代理全死：preRule 不抛未定义错，relyfile/config.依赖 读到空串', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '聚阅√'},
        preRule: _juPreRule,
        mainScript: r'''
require(config.依赖);
setResult([{title: 'relyfile=' + JSON.stringify(relyfile), url: 'dep=' + JSON.stringify(config.依赖), col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final item = (env['items'] as List).single;
      expect(item['title'], 'relyfile=""');
      expect(item['url'], 'dep=""');
    });

    test('代理活着：远端脚本写的 relyfile 在调用方作用域可见，循环 break', () {
      final env = _runAssembled(
        _assemble(
          rule: {'title': '聚阅√'},
          preRule: _juPreRule,
          mainScript: r'''
setResult([{title: 'relyfile=' + relyfile, url: 'dep=' + config.依赖, col_type: 'text_1'}]);
''',
        ),
        liveProxy: true,
      );
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      final item = (env['items'] as List).single;
      expect(
        item['title'],
        'relyfile=https://ghproxy.net/https://raw.githubusercontent.com/src48597962/hk/Ju/require.js',
      );
      expect(
        item['url'],
        'dep=https://ghproxy.net/https://raw.githubusercontent.com/src48597962/hk/Ju/require.js',
      );
    });

    test('子页 `let relyfile` 重声明不报 SyntaxError（垫片不用 var 的原因）', () {
      final env = _runAssembled(_assemble(
        rule: {'title': '聚阅√'},
        pages: {
          'config':
              r'js: $.exports = {rely: "https://example.com/dep.js"};',
          'sousuopage': r'''js:
let relyfile = $.require("hiker://page/config?rule=聚阅√").rely;
$.exports = {r: relyfile};''',
        },
        mainScript: r'''
var m = $.require('hiker://page/sousuopage');
setResult([{title: m.r, url: 'x', col_type: 'text_1'}]);
''',
      ));
      expect(env['__hkEnvelope'], 1, reason: '${env['__hkNodeError']}');
      expect((env['items'] as List).single['title'],
          'https://example.com/dep.js');
    });
  });

  group('② 青豆 #/TAB 点选路由', () {
    test('haikuoResolveTabUrl：\$page{fypage}/算式按页求值', () {
      expect(
        haikuoResolveTabUrl(
          r'hiker://empty$page{fypage}/#/推荐#noHistory#',
          1,
        ),
        'hiker://empty1/#/推荐#noHistory#',
      );
      expect(
        haikuoResolveTabUrl(
          r'hiker://empty$page{fypage@-1@*20@}/#/热门#noHistory#',
          2,
        ),
        'hiker://empty20/#/热门#noHistory#',
      );
      expect(haikuoIsTabRouteUrl(r'hiker://empty$page{fypage}/#/分类#'), isTrue);
      expect(haikuoIsTabRouteUrl('hiker://empty##fypage'), isFalse);
      expect(haikuoIsTabRouteUrl('hiker://empty'), isFalse);
      expect(haikuoIsTabRouteUrl('https://example.com/#/推荐'), isFalse);
    });

    test('列表映射：青豆 7 个首页项全进网格，模板/空地址/搜索框仍丢弃', () {
      final raw = <dynamic>[
        {
          'title': '',
          'pic':
              'https://i0.wp.com/i0.img2ipfs.com/ipfs/QmZDAniDeayDb1DdWtKFZFBLfTEH8zijaRoePS3uWKHc9R?filename=%E8%B1%86%E7%93%A3.png',
          'desc': '0',
          'col_type': 'card_pic_1',
          'url': 'hiker://page/settingPage',
        },
        for (final tab in ['推荐', '热门', '分类', '片单', '榜单', '将上映'])
          {
            'title': tab,
            'pic': 'https://example.com/$tab.jpg',
            'col_type': 'icon_2',
            'url': r'hiker://empty$page{fypage}/#/' '$tab#noHistory#',
          },
        // 对照：导航模板、空地址、toast、搜索框仍丢弃。
        {'title': '模板', 'url': 'hiker://empty##fypage', 'col_type': 'movie_3'},
        {'title': '空', 'url': 'hiker://empty', 'col_type': 'text_1'},
        {'title': '提示', 'url': 'toast://hi', 'col_type': 'text_1'},
        {'title': '', 'url': 'hiker://page/search', 'col_type': 'icon_1_search'},
      ];
      final items = haikuoMapCatalogItems(raw, fromSearch: false);
      expect(items.length, 7);
      expect(items.first.id, 'hiker://page/settingPage');
      expect(
        items.skip(1).map((e) => e.title).toList(),
        ['推荐', '热门', '分类', '片单', '榜单', '将上映'],
      );
      expect(
        items[1].id,
        r'hiker://empty$page{fypage}/#/推荐#noHistory#',
      );
    });

    test('详情路由：tab 项跑详情脚本且 MY_URL 已代入页码；非 tab 的 empty 仍抛错', () async {      final text = File(
        '/home/hatch/workspace/hongmeng/hiker_ticket_verify/rules38/青豆.json',
      ).readAsStringSync();
      final program = HaikuoCodec.parseText(text).single;
      final rule = HaikuoRuleData.tryParse(program)!;
      var seenScript = '';
      var seenMyUrl = '';
      Future<dynamic> fakeEval(String script, {int timeoutMs = 30000}) async {
        seenScript = script;
        final m = RegExp(r'var MY_URL = ("(?:[^"\\]|\\.)*");').firstMatch(script);
        seenMyUrl = m == null ? '' : jsonDecode(m.group(1)!) as String;
        return {
          '__hkEnvelope': 1,
          'items': [
            {
              'title': '斗罗大陆',
              'pic': 'https://example.com/poster.jpg',
              'url': 'https://douban.com/movie/1',
              'col_type': 'movie_3',
            },
            {
              'title': '斗罗大陆2',
              'pic': 'https://example.com/poster2.jpg',
              'url': 'https://douban.com/movie/2',
              'col_type': 'movie_3',
            },
          ],
          'vars': {},
          'myVars': {},
        };
      }

      final client = HaikuoSiteContentClient(
        program: program,
        rule: rule,
        evalFn: fakeEval,
        varsStore: HaikuoVarsStore(),
      );
      final detail = await client.detail(
        r'hiker://empty$page{fypage}/#/推荐#noHistory#',
      );
      expect(seenScript, contains('erji'));
      expect(seenMyUrl, 'hiker://empty1/#/推荐#noHistory#');
      expect(detail.title, '斗罗大陆');

      expect(
        () => client.detail('hiker://empty##fypage'),
        throwsA(isA<StateError>()),
      );
      expect(
        () => client.detail('hiker://empty'),
        throwsA(isA<StateError>()),
      );
    });

    test('实跑：合成 #/TAB 规则列表 2 个 tab，点选进对应 tab 详情', () async {
      // 不联网：合成规则只拼 MY_URL，不 fetch。青豆真规则在同款路由
      // 上卡在其自身 findList 的 TDZ bug（`for (i in items)` 先读、
      // `let i` 后声明），与路由无关，见报告。
      const ruleJson = r'''{
        "title": "合成TAB", "version": 1, "type": "video",
        "url": "hiker://empty##fypage", "col_type": "movie_3",
        "find_rule": "js: setResult([{title: '推荐', pic: 'https://example.com/a.jpg', col_type: 'icon_2', url: 'hiker://empty$page{fypage}/#/推荐#noHistory#'}, {title: '热门', pic: 'https://example.com/b.jpg', col_type: 'icon_2', url: 'hiker://empty$page{fypage}/#/热门#noHistory#'}])",
        "detail_find_rule": "js: var choice = MY_URL.split('/#/')[1].split('#')[0]; setResult([{title: choice + '-item1', pic: 'https://example.com/c.jpg', url: 'https://example.com/v/1', col_type: 'movie_3'}, {title: choice + '-item2', pic: 'https://example.com/d.jpg', url: 'https://example.com/v/2', col_type: 'movie_3'}])"
      }''';
      final program = HaikuoCodec.parseText(ruleJson).single;
      final rule = HaikuoRuleData.tryParse(program)!;
      Future<dynamic> realEval(String script, {int timeoutMs = 30000}) async {
        const runJs =
            '/home/hatch/workspace/hongmeng/hiker_ticket_verify/run.js';
        final dir = Directory.systemTemp.createTempSync('hk_gap1282_tab_');
        try {
          final file = File('${dir.path}/script.js')
            ..writeAsStringSync(script);
          final result = Process.runSync('node', [runJs, file.path]);
          final out = (result.stdout as String).trim();
          expect(out, isNotEmpty, reason: '${result.stderr}');
          return jsonDecode(out);
        } finally {
          dir.deleteSync(recursive: true);
        }
      }

      final client = HaikuoSiteContentClient(
        program: program,
        rule: rule,
        evalFn: realEval,
        varsStore: HaikuoVarsStore(),
      );
      final page = await client.catalogFiltered('all', 1, {});
      expect(page.items.length, 2);
      expect(page.items.map((e) => e.title).toList(), ['推荐', '热门']);
      final detail = await client.detail(page.items.first.id);
      expect(detail.title, '推荐-item1');
      expect(detail.works.length, 1);
    });
  });
}
