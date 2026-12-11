// 切换站点失败批（2026-12-11）：规则执行失败要带原因上屏，不能
// 只给一句「规则执行失败，请稍后重试」——否则用户截图上永远看不
// 出是站死了、网断了、超时了还是规则本身写错，下一轮定根只能靠猜。
// 覆盖：海阔 JS 报错 / 网络异常 / 超时三类原因、HGhubX 报错与
// 规则自带的信封错误。全部注入假执行器，不真连网、不碰真桥。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_program.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/hiker/hghubx_site_client.dart';

HaikuoProgram _hongguoProgram() => HaikuoCodec.parseText(
  File(
    'test/fixtures/hiker_phase2_hongguo.json',
  ).readAsStringSync(),
).single;

HaikuoProgram _huangguoProgram() => HaikuoCodec.parseText(
  File(
    'test/fixtures/hiker_hghubx_huangguo.json',
  ).readAsStringSync(),
).single;

/// 一律抛错的假执行器：按给定的报错文本抛。
class _ThrowingEval {
  _ThrowingEval(this.errorText);
  final String errorText;

  Future<dynamic> call(String script, {int timeoutMs = 30000}) async {
    throw StateError(errorText);
  }
}

/// 信封报错的假执行器（HGhubX）：规则自己报的错。
class _EnvelopeErrorEval {
  Future<dynamic> call(String script, {int timeoutMs = 30000}) async {
    return <String, dynamic>{
      '__hgEnvelope': 1,
      'ok': false,
      'errorCode': 'RULE_ERROR',
      'error': 'getRule 拿到的规则为空',
      'storage': <String, dynamic>{},
    };
  }
}

HaikuoSiteContentClient _haikuoClient(String errorText) {
  final program = _hongguoProgram();
  return HaikuoSiteContentClient(
    program: program,
    rule: HaikuoRuleData.tryParse(program)!,
    evalFn: _ThrowingEval(errorText).call,
    varsStore: HaikuoVarsStore(),
  );
}

HghubxSiteContentClient _hghubxClient(Object eval) {
  final program = _huangguoProgram();
  return HghubxSiteContentClient(
    program: program,
    manifest: HghubxManifest.tryParse(program)!,
    evalFn: (eval as dynamic).call as HaikuoEvalFn,
    varsStore: HaikuoVarsStore(),
  );
}

void main() {
  group('haikuoShortFailureCause（纯函数）', () {
    test('JS TypeError：去外壳、留首行', () {
      expect(
        haikuoShortFailureCause(
          "TypeError: Cannot read properties of null (reading 'split')\n"
          '  at eval (line 12)',
        ),
        "Cannot read properties of null (reading 'split')",
      );
    });

    test('双层外壳：Bad state: TypeError: 循环剥净', () {
      expect(
        haikuoShortFailureCause(
          "Bad state: TypeError: Cannot read properties of null "
          "(reading 'split')",
        ),
        "Cannot read properties of null (reading 'split')",
      );
    });

    test('网络异常：SocketException 归一成人话', () {
      expect(
        haikuoShortFailureCause(
          'SocketException: Failed host lookup: www.xhy11.cc',
        ),
        '网络异常，站方可能暂时不可达',
      );
    });

    test('网络异常：Connection refused 归一成人话', () {
      expect(
        haikuoShortFailureCause(
          'ClientException: Connection refused, uri=https://www.xhy11.cc/',
        ),
        '网络异常，站方可能暂时不可达',
      );
    });

    test('超时：TimeoutException 归一成加载超时', () {
      expect(
        haikuoShortFailureCause(
          'TimeoutException after 0:00:30.000000: Future not completed',
        ),
        '加载超时',
      );
    });

    test('拿不到原因：空串回空串，调用方回落通用说法', () {
      expect(haikuoShortFailureCause(''), '');
      expect(haikuoShortFailureCause('   \n  '), '');
    });

    test('超长报错：截断到 100 字加省略号', () {
      final long = 'x' * 200;
      final cause = haikuoShortFailureCause(long);
      expect(cause.length, 101);
      expect(cause.endsWith('…'), isTrue);
    });
  });

  group('海阔客户端：列表失败带原因', () {
    test('JS 报错：文案里有真实报错行', () async {
      final client = _haikuoClient(
        "TypeError: Cannot read properties of null (reading 'split')",
      );
      await expectLater(
        client.catalog('all', 1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('规则执行失败'),
              contains("Cannot read properties of null"),
            ),
          ),
        ),
      );
    });

    test('网络异常：文案归一成网络异常', () async {
      final client = _haikuoClient(
        'SocketException: Failed host lookup: www.xhy11.cc',
      );
      await expectLater(
        client.catalog('all', 1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('网络异常，站方可能暂时不可达'),
          ),
        ),
      );
    });

    test('超时：文案归一成加载超时', () async {
      final client = _haikuoClient(
        'TimeoutException after 0:00:30.000000: Future not completed',
      );
      await expectLater(
        client.catalog('all', 1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('加载超时'),
          ),
        ),
      );
    });
  });

  group('HGhubX 客户端：失败带原因', () {
    test('执行器抛错：文案里有真实报错行', () async {
      final client = _hghubxClient(
        _ThrowingEval("TypeError: Cannot read properties of undefined"),
      );
      await expectLater(
        client.catalog('all', 1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('规则执行失败'),
              contains('Cannot read properties of undefined'),
            ),
          ),
        ),
      );
    });

    test('规则自带信封错误：文案里有规则报的错', () async {
      final client = _hghubxClient(_EnvelopeErrorEval());
      await expectLater(
        client.catalog('all', 1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('规则执行失败'),
              contains('getRule 拿到的规则为空'),
            ),
          ),
        ),
      );
    });
  });
}
