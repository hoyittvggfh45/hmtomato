// fypage 多步链式算式（2026-12-10 立项，海阔引擎补齐第 4 项之 2）：
// 官方 CommonParser/HttpParser 口径（规格《06-解析器规范》§3）：
// fypage@<op1>@<op2>@...@<后缀>，从当前页出发按 + - * / 顺序执行
// （整除向零取整），末段为字面后缀；无算符的段忽略。
// 与旧两形态不等价：fypage@-1@*20@ 旧值 -1,19,39，现 0,20,40；
// fypage@0@*20@ 旧值 0,20,40，现 20,40,60。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';

HaikuoRuleData _rule(Map<String, dynamic> map) {
  final program = HaikuoCodec.parseText(jsonEncode(map)).single;
  return HaikuoRuleData.tryParse(program)!;
}

void main() {
  group('haikuoExpandFypage：规格 §3 示例', () {
    test('裸 fypage：当前页号（经 haikuoSubstituteTemplate 全链）', () {
      expect(
        haikuoSubstituteTemplate('https://a.com/list/fypage.html',
            cls: '', page: 1),
        'https://a.com/list/1.html',
      );
      expect(
        haikuoSubstituteTemplate('https://a.com/list/fypage.html',
            cls: '', page: 3),
        'https://a.com/list/3.html',
      );
    });

    test('fypage@-1@*20@：页 1/2/3 → 0/20/40', () {
      const tpl = 'https://a.com/list?start=fypage@-1@*20@';
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/list?start=0');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/list?start=20');
      expect(haikuoExpandFypage(tpl, 3), 'https://a.com/list?start=40');
    });

    test('fypage@-1@：页 1/2/3 → 0/1/2', () {
      const tpl = 'https://a.com/p/fypage@-1@';
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/p/0');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/p/1');
      expect(haikuoExpandFypage(tpl, 3), 'https://a.com/p/2');
    });

    test('fypage@-1@*10@ 帶查询后缀：p=0/10/20，&t=0 保留', () {
      const tpl = 'https://a.com/x?p=fypage@-1@*10@&t=0';
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/x?p=0&t=0');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/x?p=10&t=0');
      expect(haikuoExpandFypage(tpl, 3), 'https://a.com/x?p=20&t=0');
    });
  });

  group('haikuoExpandFypage：四则与多步', () {
    test('加法 fypage@+5@', () {
      expect(haikuoExpandFypage('https://a.com/p/fypage@+5@', 1),
          'https://a.com/p/6');
      expect(haikuoExpandFypage('https://a.com/p/fypage@+5@', 3),
          'https://a.com/p/8');
    });

    test('除法 fypage@/2@：向零取整', () {
      expect(haikuoExpandFypage('https://a.com/p/fypage@/2@', 1),
          'https://a.com/p/0');
      expect(haikuoExpandFypage('https://a.com/p/fypage@/2@', 2),
          'https://a.com/p/1');
      expect(haikuoExpandFypage('https://a.com/p/fypage@/2@', 5),
          'https://a.com/p/2');
    });

    test('三步链 fypage@-1@*10@+5@：顺序执行', () {
      const tpl = 'https://a.com/p/fypage@-1@*10@+5@';
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/p/5');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/p/15');
      expect(haikuoExpandFypage(tpl, 3), 'https://a.com/p/25');
    });

    test('四步链 fypage@+1@*3@-2@/2@：顺序执行', () {
      const tpl = 'https://a.com/p/fypage@+1@*3@-2@/2@';
      // 页 2：(2+1)*3=9，9-2=7，7/2=3；页 1：(1+1)*3=6-2=4/2=2。
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/p/2');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/p/3');
    });

    test('首段无算符忽略：fypage@0@*20@ 是页*20 不是 (页-1)*20', () {
      const tpl = 'https://a.com/p/fypage@0@*20@';
      expect(haikuoExpandFypage(tpl, 1), 'https://a.com/p/20');
      expect(haikuoExpandFypage(tpl, 2), 'https://a.com/p/40');
      expect(haikuoExpandFypage(tpl, 3), 'https://a.com/p/60');
    });
  });

  group('haikuoExpandFypage：边界', () {
    test('无 @ 结尾的 fypage@N：N 是字面后缀（官方口径）', () {
      expect(haikuoExpandFypage('https://a.com/p/fypage@2.html', 3),
          'https://a.com/p/32.html');
    });

    test('除零跳过不算，其余步照常', () {
      expect(haikuoExpandFypage('https://a.com/p/fypage@/0@', 3),
          'https://a.com/p/3');
      expect(haikuoExpandFypage('https://a.com/p/fypage@-1@/0@*10@', 3),
          'https://a.com/p/20');
    });

    test('非数字段跳过不算', () {
      expect(haikuoExpandFypage('https://a.com/p/fypage@x@*10@', 3),
          'https://a.com/p/30');
      expect(haikuoExpandFypage('https://a.com/p/fypage@*a@+2@', 3),
          'https://a.com/p/5');
    });

    test('分号后是 UA 等参数尾巴，不进算式', () {
      expect(
        haikuoExpandFypage(
            'https://a.com/p/fypage@-1@*10@;User-Agent=HK', 2),
        'https://a.com/p/10;User-Agent=HK',
      );
    });

    test('同一地址两处 fypage@ 各自算', () {
      expect(
        haikuoExpandFypage('https://a.com/x?a=fypage@-1@&b=fypage@+2@', 3),
        'https://a.com/x?a=2&b=5',
      );
    });

    test('无 fypage@ 的地址原样返回（裸 fypage 由调用方的裸替换负责）', () {
      expect(haikuoExpandFypage('https://a.com/list/fypage.html', 2),
          'https://a.com/list/fypage.html');
      expect(haikuoExpandFypage('https://a.com/list/1.html', 2),
          'https://a.com/list/1.html');
    });
  });

  group('模板代入全链：链式算式进 MY_URL', () {
    test('haikuoSubstituteTemplate：链式 + fyclass 同代入', () {
      const tpl = 'https://site.example.com/list/fyclass/fypage@-1@*20@.html';
      expect(
        haikuoSubstituteTemplate(tpl, cls: 'dianying', page: 1),
        'https://site.example.com/list/dianying/0.html',
      );
      expect(
        haikuoSubstituteTemplate(tpl, cls: 'dianying', page: 3),
        'https://site.example.com/list/dianying/40.html',
      );
    });

    test('haikuoCatalogUrl：规则 url 带链式，页 1/2/3 出正确 MY_URL', () {
      final rule = _rule({
        'title': '链式站',
        'type': 'video',
        'url': 'https://site.example.com/api?c=fyclass&start=fypage@-1@*20@',
        'class_name': '电影&电视剧',
        'class_url': 'dianying&dianshiju',
        'find_rule': '.list&&a&&Text;a&&href',
      });
      expect(
        haikuoCatalogUrl(rule, 'dianying', 1),
        'https://site.example.com/api?c=dianying&start=0',
      );
      expect(
        haikuoCatalogUrl(rule, 'dianying', 2),
        'https://site.example.com/api?c=dianying&start=20',
      );
    });

    test('haikuoSubstituteTemplate：[firstPage=…] 仍优先于链式', () {
      const tpl =
          'https://site.example.com/list/fypage@-1@*20@.html[firstPage=https://site.example.com/]';
      expect(
        haikuoSubstituteTemplate(tpl, cls: '', page: 1),
        'https://site.example.com/',
      );
      expect(
        haikuoSubstituteTemplate(tpl, cls: '', page: 2),
        'https://site.example.com/list/20.html',
      );
    });

    test('haikuoSearchUrl：搜索地址链式算式', () {
      final rule = _rule({
        'title': '链式站',
        'type': 'video',
        'url': 'https://site.example.com/',
        'search_url': 'https://site.example.com/s?wd=**&start=fypage@-1@*10@',
        'find_rule': '.list&&a&&Text;a&&href',
      });
      expect(
        haikuoSearchUrl(rule, 'test', 1),
        'https://site.example.com/s?wd=test&start=0',
      );
      expect(
        haikuoSearchUrl(rule, 'test', 3),
        'https://site.example.com/s?wd=test&start=20',
      );
    });
  });
}
