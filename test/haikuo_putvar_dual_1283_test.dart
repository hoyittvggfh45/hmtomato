// putVar 口径（12.83「都要」）：内存 + 落盘双份。
//
// 三路统一：WebView 路（`HaikuoSessionVars`，`/__vars` 端点）与
// QuickJS/原生路（`HaikuoVarsStore`，客户端信封回传）都是 putVar
// 同时写内存与落盘；getVar 先读内存、内存没有读落盘；重启后落盘
// 值仍在，运行中内存口径不变。myVar 不在此列（进程内存，重启即失，
// 见 haikuo_ticket_myvar_test.dart）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_helpers.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/hiker/haikuo_ticket.dart';

Map<String, dynamic> _varsSeedOf(String script) {
  final m = RegExp(r'var __HK_VARS = (\{.*?\});').firstMatch(script);
  if (m == null) return {};
  return Map<String, dynamic>.from(jsonDecode(m.group(1)!) as Map);
}

/// 回放罐头信封的假执行器：模拟真实 JS 侧行为——把注入的 vars 快照
/// 原样带回，并写一笔 `session_token`（规则 putVar 的效果）。
class _VarsEchoEval {
  final List<String> scripts = [];

  Future<dynamic> call(String script, {int timeoutMs = 30000}) async {
    scripts.add(script);
    final table = _varsSeedOf(script);
    table['session_token'] ??= 'tok-1';
    return {
      '__hkEnvelope': 1,
      'vars': table,
      'myVars': <String, dynamic>{},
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
  _VarsEchoEval fake, {
  required HaikuoVarsStore varsStore,
}) {
  return HaikuoSiteContentClient(
    program: program,
    rule: HaikuoRuleData.tryParse(program)!,
    evalFn: fake.call,
    varsStore: varsStore,
    myVarsStore: HaikuoMyVarStore(),
  );
}

void main() {
  group('HaikuoSessionVars（WebView 路）：内存 + 落盘双份', () {
    test('put 后重启复活：新实例从落盘载入', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/_session.json');

      final a = HaikuoSessionVars(file: file);
      await a.ensureLoaded();
      a.apply({'op': 'set', 'key': 'token', 'value': 'tok-1'});
      await a.flush;
      expect(await file.exists(), isTrue);
      expect(
        jsonDecode(await file.readAsString()) as Map,
        containsPair('token', 'tok-1'),
      );

      // 模拟重启：全新实例只从落盘载入。
      final b = HaikuoSessionVars(file: file);
      await b.ensureLoaded();
      expect(b.snapshot(), containsPair('token', 'tok-1'));
    });

    test('getVar 内存优先：内存有值时落盘旧值不覆盖', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/_session.json');

      final a = HaikuoSessionVars(file: file);
      await a.ensureLoaded();
      a.apply({'op': 'set', 'key': 'token', 'value': 'new'});
      await a.flush;
      // 另一路把落盘改成旧值（模拟旧快照晚写回）。
      await file.writeAsString(jsonEncode({'token': 'old'}));
      // 内存面仍是新值，不被落盘旧值顶掉。
      expect(a.snapshot(), containsPair('token', 'new'));
      // 重启后（内存空）才读落盘旧值。
      final b = HaikuoSessionVars(file: file);
      await b.ensureLoaded();
      expect(b.snapshot(), containsPair('token', 'old'));
    });

    test('clear / clearAll 同时清内存与落盘', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/_session.json');

      final a = HaikuoSessionVars(file: file);
      await a.ensureLoaded();
      a.apply({'op': 'set', 'key': 'k1', 'value': 'v1'});
      a.apply({'op': 'set', 'key': 'k2', 'value': 'v2'});
      a.apply({'op': 'clear', 'key': 'k1'});
      await a.flush;
      expect(a.snapshot(), {'k2': 'v2'});
      expect(
        jsonDecode(await file.readAsString()) as Map,
        {'k2': 'v2'},
      );
      a.apply({'op': 'clearAll'});
      await a.flush;
      expect(a.snapshot(), isEmpty);
      final b = HaikuoSessionVars(file: file);
      await b.ensureLoaded();
      expect(b.snapshot(), isEmpty);
    });

    test('落盘文件损坏读作空表，不抛错；未知 op 忽略', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/_session.json')
        ..writeAsStringSync('not-json{{{');
      final a = HaikuoSessionVars(file: file);
      await a.ensureLoaded();
      expect(a.snapshot(), isEmpty);
      a.apply({'op': 'bogus', 'key': 'k', 'value': 'v'});
      expect(a.snapshot(), isEmpty);
    });

    test('绑定前写的内存值，绑定后刷盘不丢', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/_session.json');
      final a = HaikuoSessionVars();
      a.apply({'op': 'set', 'key': 'early', 'value': 'v'});
      a.bindFile(file);
      await a.flush;
      expect(
        jsonDecode(await file.readAsString()) as Map,
        containsPair('early', 'v'),
      );
    });
  });

  group('HaikuoVarsStore（QuickJS/原生路）：落盘重启复活', () {
    test('写后新实例读到同一份表；写空表清掉', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/site_vars.json');
      final a = HaikuoVarsStore(file: file);
      await a.write({'token': 'tok-1', 'page': '2'});
      final b = HaikuoVarsStore(file: file);
      expect(await b.read(), {'token': 'tok-1', 'page': '2'});
      await a.write({});
      // 模拟重启：全新实例（b 有实例级缓存，同一实例的第二次读
      // 不会重新读盘）只从落盘载入，应为空表。
      final c = HaikuoVarsStore(file: file);
      expect(await c.read(), isEmpty);
    });
  });

  group('客户端：putVar 落盘后重启（新 store）仍进下一轮种子', () {
    test('第一轮 put 的键落盘，第二轮求值种子带上', () async {
      final dir = Directory.systemTemp.createTempSync('hk_putvar_dual_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final varsFile = File('${dir.path}/site_vars.json');
      final fake1 = _VarsEchoEval();
      final client1 = _client(
        _program('双份规则', 'body-v'),
        fake1,
        varsStore: HaikuoVarsStore(file: varsFile),
      );
      await client1.catalog('dushi', 1);
      expect(await varsFile.exists(), isTrue);
      final persisted =
          jsonDecode(await varsFile.readAsString()) as Map<String, dynamic>;
      expect(persisted, containsPair('session_token', 'tok-1'));

      // 模拟重启：全新 store 只从落盘载入，下一轮种子仍带该键。
      final fake2 = _VarsEchoEval();
      final client2 = _client(
        _program('双份规则', 'body-v'),
        fake2,
        varsStore: HaikuoVarsStore(file: varsFile),
      );
      await client2.catalog('dushi', 1);
      expect(
        _varsSeedOf(fake2.scripts.single),
        containsPair('session_token', 'tok-1'),
      );
    });
  });
}
