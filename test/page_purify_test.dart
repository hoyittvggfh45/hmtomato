import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import 'package:fqapp/services/page_purify.dart';

void main() {
  group('PagePurify.classifyElement', () {
    dom(String html) => html_parser.parse(html).body!;

    test('广告关键词节点移除，正文节点保留', () {
      final doc = dom(
        '<div class="ad-banner">买一送一</div>'
        '<div class="content">正文正文正文正文正文</div>',
      );
      final ad = doc.querySelector('.ad-banner')!;
      final content = doc.querySelector('.content')!;
      expect(
        PagePurify.classifyElement(ad).reason,
        PurifyReason.adKeyword,
      );
      expect(PagePurify.classifyElement(content).keep, isTrue);
    });

    test('短词 ad 只按 token 命中，不误伤 header/load', () {
      final doc = dom(
        '<div class="header">头部</div><div class="download">下载区</div>',
      );
      expect(
        PagePurify.classifyElement(doc.querySelector('.header')!).keep,
        isTrue,
      );
      expect(
        PagePurify.classifyElement(doc.querySelector('.download')!).keep,
        isTrue,
      );
    });

    test('白名单优先：article 标签与正文类名即使带可疑词也不删', () {
      final doc = dom(
        '<article class="ad-banner">正文正文</article>'
        '<div class="ad article-body">正文正文正文</div>',
      );
      expect(
        PagePurify.classifyElement(doc.querySelector('article')!).keep,
        isTrue,
      );
      expect(
        PagePurify.classifyElement(
          doc.querySelector('.article-body')!,
        ).keep,
        isTrue,
      );
    });

    test('隐藏节点只删广告类：无广告信号的隐藏节点保留（C-B10）', () {
      final doc = dom(
        '<div style="display:none">藏起来的选集区</div>'
        '<div class="ad-banner" style="display:none">隐藏广告</div>'
        '<div class="episode-list" style="display:none">第1集 第2集</div>'
        '<iframe style="display:none" src="https://googleads.g.doubleclick.net/x"></iframe>',
      );
      final divs = doc.querySelectorAll('div');
      expect(PagePurify.classifyElement(divs[0]).keep, isTrue);
      expect(
        PagePurify.classifyElement(divs[1]).reason,
        PurifyReason.adKeyword,
      );
      expect(PagePurify.classifyElement(divs[2]).keep, isTrue);
      final iframes = doc.querySelectorAll('iframe');
      expect(
        PagePurify.classifyElement(iframes[0]).reason,
        PurifyReason.adNetwork,
      );
    });

    test('广告投放域名 iframe 移除，播放器 iframe 保留', () {
      final doc = dom(
        '<iframe src="https://googleads.g.doubleclick.net/page"></iframe>'
        '<iframe src="https://player.example.com/embed/1"></iframe>',
      );
      final iframes = doc.querySelectorAll('iframe');
      expect(
        PagePurify.classifyElement(iframes[0]).reason,
        PurifyReason.adNetwork,
      );
      expect(PagePurify.classifyElement(iframes[1]).keep, isTrue);
    });

    test('fixed 悬浮层无正文移除，有正文保留', () {
      final doc = dom(
        '<div style="position:fixed;top:0">点我</div>'
        '<div style="position:fixed;top:0">这是一段超过四十字的悬浮正文内容，用来验证有正文的悬浮层不会被净化删掉的情形，请保留这一段不要删掉</div>',
      );
      final divs = doc.querySelectorAll('div');
      expect(
        PagePurify.classifyElement(divs[0]).reason,
        PurifyReason.overlay,
      );
      expect(PagePurify.classifyElement(divs[1]).keep, isTrue);
    });

    test('空壳 div 移除，带图 div 保留', () {
      final doc = dom(
        '<div class="spacer"></div>'
        '<div><img src="https://example.com/a.jpg"></div>',
      );
      final divs = doc.querySelectorAll('div');
      expect(
        PagePurify.classifyElement(divs[0]).reason,
        PurifyReason.empty,
      );
      expect(PagePurify.classifyElement(divs[1]).keep, isTrue);
    });

    test('链接农场只在激进档移除', () {
      const html =
          '<div><a href="/a">链接一</a><a href="/b">链接二</a></div>';
      final doc = dom(html);
      final el = doc.querySelector('div')!;
      expect(PagePurify.classifyElement(el).keep, isTrue);
      expect(
        PagePurify.classifyElement(
          el,
          config: PagePurifyConfig.aggressiveDefaults,
        ).reason,
        PurifyReason.linkFarm,
      );
    });

    test('小横幅图只在激进档移除', () {
      const html =
          '<img width="728" height="90" src="https://example.com/b.jpg">';
      final doc = dom(html);
      final el = doc.querySelector('img')!;
      expect(PagePurify.classifyElement(el).keep, isTrue);
      expect(
        PagePurify.classifyElement(
          el,
          config: PagePurifyConfig.aggressiveDefaults,
        ).reason,
        PurifyReason.tinyBanner,
      );
    });

    test('开关关闭时全部保留', () {
      final doc = dom('<div class="ad-banner">买一送一</div>');
      final el = doc.querySelector('div')!;
      expect(
        PagePurify.classifyElement(
          el,
          config: const PagePurifyConfig(enabled: false),
        ).keep,
        isTrue,
      );
    });
  });

  group('PagePurify.purifyDocument / purifyHtml', () {
    test('端到端：广告 div 消失，正文与无广告信号隐藏节点保留', () {
      const html =
          '<html><body>'
          '<div class="ad-banner">买一送一</div>'
          '<article>正文正文正文正文</article>'
          '<div style="display:none">藏起来的</div>'
          '</body></html>';
      final doc = html_parser.parse(html);
      final report = PagePurify.purifyDocument(doc);
      expect(report.removed, 1);
      expect(report.removedFor(PurifyReason.adKeyword), 1);
      expect(report.removedFor(PurifyReason.hidden), 0);
      expect(doc.body!.text, contains('正文正文'));
      expect(doc.body!.text, contains('藏起来的'));
      expect(doc.body!.text, isNot(contains('买一送一')));
    });

    test('purifyHtml 返回净化后的 body 内层 HTML', () {
      const html =
          '<div class="popup">弹窗广告</div><p>正文段落</p>';
      final cleaned = PagePurify.purifyHtml(html);
      expect(cleaned, isNot(contains('弹窗广告')));
      expect(cleaned, contains('正文段落'));
    });

    test('开关关闭时 purifyDocument 不删节点', () {
      final doc = html_parser.parse(
        '<div class="ad-banner">买一送一</div>',
      );
      final report = PagePurify.purifyDocument(
        doc,
        config: const PagePurifyConfig(enabled: false),
      );
      expect(report.removed, 0);
      expect(doc.body!.text, contains('买一送一'));
    });
  });

  group('C-B10 白名单/隐藏/祖先链豁免', () {
    dom(String html) => html_parser.parse(html).body!;

    test('hero 横幅与轮播保留，裸 banner 仍按广告删', () {
      final doc = dom(
        '<div class="hero-banner"><img src="https://example.com/hero.jpg"></div>'
        '<div class="slider">轮播图轮播图轮播图</div>'
        '<div class="banner">横幅广告横幅广告</div>',
      );
      final divs = doc.querySelectorAll('div');
      expect(PagePurify.classifyElement(divs[0]).keep, isTrue);
      expect(PagePurify.classifyElement(divs[1]).keep, isTrue);
      expect(
        PagePurify.classifyElement(divs[2]).reason,
        PurifyReason.adKeyword,
      );
    });

    test('cover 白名单不救 discover-banner（token 匹配）', () {
      final doc = dom('<div class="discover-banner">发现横幅广告</div>');
      expect(
        PagePurify.classifyElement(doc.querySelector('div')!).reason,
        PurifyReason.adKeyword,
      );
    });

    test('选集弹层与播放器控件层保留（modal/overlay 白名单）', () {
      final doc = dom(
        '<div class="modal-dialog"><div class="episode-list">第1集 第2集</div></div>'
        '<div class="player-overlay" style="position:fixed;top:0">播</div>'
        '<div class="modal">弹窗广告弹窗广告</div>',
      );
      final divs = doc.querySelectorAll('div');
      expect(PagePurify.classifyElement(divs[0]).keep, isTrue);
      expect(PagePurify.classifyElement(divs[1]).keep, isTrue);
      expect(
        PagePurify.classifyElement(divs[3]).reason,
        PurifyReason.adKeyword,
      );
    });

    test('video 祖先链豁免：包 video 的容器不删', () {
      final doc = dom(
        '<div class="player-wrap"><video src="https://example.com/v.mp4"></video></div>',
      );
      final wrap = doc.querySelector('.player-wrap')!;
      expect(PagePurify.classifyElement(wrap).keep, isTrue);
    });

    test('purifyDocument：modal 包 episode-list 时选集不随 modal 消失', () {
      const html =
          '<html><body>'
          '<div class="modal"><div class="episode-list">第1集 第2集 第3集</div></div>'
          '<div class="ad-banner">买一送一</div>'
          '</body></html>';
      final doc = html_parser.parse(html);
      final report = PagePurify.purifyDocument(doc);
      expect(report.removed, 1);
      expect(doc.body!.text, contains('第1集'));
      expect(doc.body!.text, isNot(contains('买一送一')));
    });
  });

  group('C-B1 影子模式 shadowReport', () {
    // 拟真站页：hero 横幅、隐藏选集区、播放器、广告 iframe/弹窗/
    // 悬浮层、懒加载图区各一份。
    const fixture =
        '<html><head><title>示例视频站</title></head><body>'
        '<div class="hero-banner"><img src="https://cdn.example.com/hero.jpg"></div>'
        '<div class="player-container"><video src="https://cdn.example.com/v.mp4"></video></div>'
        '<div class="episode-list" style="display:none">第1集 第2集 第3集</div>'
        '<div class="detail-content">剧情简介剧情简介剧情简介剧情简介</div>'
        '<div class="ad-banner">买一送一买一送一</div>'
        '<div class="popup">弹窗广告弹窗广告</div>'
        '<iframe src="https://googleads.g.doubleclick.net/page"></iframe>'
        '<div style="position:fixed;bottom:0">下载App</div>'
        '<div class="lazy-zone"><img data-src="https://cdn.example.com/lazy.jpg"></div>'
        '</body></html>';

    test('受保护内容零丢失，广告节点全删', () {
      final shadow = PagePurify.shadowReport(fixture);
      expect(shadow.hasLoss, isFalse);
      expect(shadow.protectedLost, isEmpty);
      expect(shadow.purify.removed, 4);
      expect(shadow.purify.removedFor(PurifyReason.adKeyword), 2);
      expect(shadow.purify.removedFor(PurifyReason.adNetwork), 1);
      expect(shadow.purify.removedFor(PurifyReason.overlay), 1);
    });

    test('影子模式不改开关、不落盘，只读', () {
      PagePurify.shadowReport(fixture);
      expect(PagePurifyPreferences.enabled.value, isTrue);
    });
  });

  group('PagePurifyPreferences', () {
    tearDown(PagePurifyPreferences.resetForTest);

    test('默认开；applyStored(false) 关；reset 回默认', () {
      expect(PagePurifyPreferences.enabled.value, isTrue);
      PagePurifyPreferences.applyStored(false);
      expect(PagePurifyPreferences.enabled.value, isFalse);
      PagePurifyPreferences.resetForTest();
      expect(PagePurifyPreferences.enabled.value, isTrue);
    });
  });
}
