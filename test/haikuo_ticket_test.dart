// 防串页票据：快速切分类/翻页/搜索时，旧请求的结果回来直接丢弃，
// 不覆盖新内容（官方 validTicket 等价物）。
//
// 延迟罐头执行器：按组装脚本里的 MY_URL 分段判别请求，慢请求延迟
// 约 80ms、快请求立即回，各回不同标题的条目；信封形态与
// hiker_phase3_client_test.dart 的夹具一致。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';

String _read(String name) => File('test/fixtures/$name').readAsStringSync();

class _DelayedEval {
  Map<String, dynamic> _envelope(List<dynamic> items) => {
    '__hkEnvelope': 1,
    'vars': <String, dynamic>{},
    'items': items,
  };

  List<dynamic> _card(String title) => [
    {
      'title': title,
      'pic': 'https://img.example.com/t1.jpg',
      'desc': '全20集',
      'url': 'https://api.tangyuan.example/detail/1',
      'col_type': 'movie_3',
    },
  ];

  Future<dynamic> call(String script, {int timeoutMs = 30000}) async {
    // 慢请求：第一分类第 1 页、搜索慢词。
    if (script.contains('hiker://empty##duanju##1')) {
      await Future.delayed(const Duration(milliseconds: 80));
      return _envelope(_card('A片'));
    }
    if (script.contains('https://api.tangyuan.example/search/%E6%85%A2%E8%AF%8D') ||
        script.contains('https://api.tangyuan.example/search/慢词')) {
      await Future.delayed(const Duration(milliseconds: 80));
      return _envelope(_card('慢词片'));
    }
    // 快请求：都市分类、第一分类第 2 页、搜索快词。
    if (script.contains('hiker://empty##duanju/dushi##')) {
      return _envelope(_card('B片'));
    }
    if (script.contains('hiker://empty##duanju##2')) {
      return _envelope(_card('第2页片'));
    }
    if (script.contains('https://api.tangyuan.example/search/%E5%BF%AB%E8%AF%8D') ||
        script.contains('https://api.tangyuan.example/search/快词')) {
      return _envelope(_card('快词片'));
    }
    return _envelope(const []);
  }
}

HaikuoSiteContentClient _clientOf(_DelayedEval fake) {
  final program =
      HaikuoCodec.parseText(_read('hiker_phase3_tangyuan.json')).single;
  return HaikuoSiteContentClient(
    program: program,
    rule: HaikuoRuleData.tryParse(program)!,
    evalFn: fake.call,
    varsStore: HaikuoVarsStore(),
  );
}

void main() {
  group('防串页票据', () {
    test('快速切分类：慢的旧分类抛 HaikuoStaleResult，快的正常返回', () async {
      final client = _clientOf(_DelayedEval());
      final slow = client.catalogFiltered('duanju', 1, const {});
      final fast = client.catalogFiltered('duanju/dushi', 1, const {});
      await expectLater(slow, throwsA(isA<HaikuoStaleResult>()));
      final page = await fast;
      expect(page.items.map((i) => i.title), ['B片']);
    });

    test('翻页：慢的旧页抛 HaikuoStaleResult，快的正常返回第 2 页', () async {
      final client = _clientOf(_DelayedEval());
      final slow = client.catalogFiltered('duanju', 1, const {});
      final fast = client.catalogFiltered('duanju', 2, const {});
      await expectLater(slow, throwsA(isA<HaikuoStaleResult>()));
      final page = await fast;
      expect(page.items.map((i) => i.title), ['第2页片']);
    });

    test('搜索竞态：先发的抛 HaikuoStaleResult，后发的正常返回', () async {
      final client = _clientOf(_DelayedEval());
      final slow = client.search('慢词');
      final fast = client.search('快词');
      await expectLater(slow, throwsA(isA<HaikuoStaleResult>()));
      final items = await fast;
      expect(items.map((i) => i.title), ['快词片']);
    });

    test('顺序请求不误伤：先后两次 await 都正常返回', () async {
      final client = _clientOf(_DelayedEval());
      final first = await client.catalogFiltered('duanju', 1, const {});
      expect(first.items.map((i) => i.title), ['A片']);
      final second = await client.catalogFiltered('duanju', 1, const {});
      expect(second.items.map((i) => i.title), ['A片']);
    });

    test('分类与搜索票据独立：搜索不作废正在飞的列表请求', () async {
      final client = _clientOf(_DelayedEval());
      final catalog = client.catalogFiltered('duanju', 1, const {});
      // 搜索发新票据（搜索计数器），不应影响列表票据。
      final hits = await client.search('快词');
      expect(hits.map((i) => i.title), ['快词片']);
      final page = await catalog;
      expect(page.items.map((i) => i.title), ['A片']);
    });
  });
}
