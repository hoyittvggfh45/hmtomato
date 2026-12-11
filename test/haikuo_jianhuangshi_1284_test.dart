import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/hiker/haikuo_runner_page.dart';

void main() {
  group('haikuoRetryAfterSeconds（鉴黄师 1284：429 按头等）', () {
    test('读到 retry-after 原值，夹在 1–10 秒', () {
      expect(
        haikuoRetryAfterSeconds({
          'Retry-After': ['3'],
        }),
        3,
      );
      expect(
        haikuoRetryAfterSeconds({
          'retry-after': ['120'],
        }),
        10,
      );
      expect(
        haikuoRetryAfterSeconds({
          'RETRY-AFTER': ['0'],
        }),
        1,
      );
    });

    test('没有头或不合法默认 2 秒', () {
      expect(haikuoRetryAfterSeconds(const {}), 2);
      expect(
        haikuoRetryAfterSeconds({
          'Retry-After': ['abc'],
        }),
        2,
      );
      expect(
        haikuoRetryAfterSeconds({
          'Content-Type': ['application/json'],
        }),
        2,
      );
    });
  });

  group('haikuoLooksLikeJinaMarkdown（鉴黄师 1284）', () {
    const headers = {'X-Return-Format': 'html'};
    // 真实 Jina markdown 回包是 KB 级（实测 47KB）；函数有 200 字下限，
    // 夹具须够长才进判定。
    const markdown =
        'Title: 正妹AV\n\nURL Source: https://www.javrate.com/\n\nMarkdown Content:\n[正妹作品](https://www.javrate.com/video/12345) 2026-12-11 更新，封面 https://example.com/cover.jpg，本页共收录 48 部作品，分类：无码、有码、素人、熟女、制服、剧情、VR、动漫。';

    test('要 HTML 却回 markdown 判真', () {
      expect(
        haikuoLooksLikeJinaMarkdown(
          'https://r.jina.ai/https://www.javrate.com/',
          headers,
          {'body': markdown},
        ),
        isTrue,
      );
    });

    test('真 HTML 不判', () {
      expect(
        haikuoLooksLikeJinaMarkdown(
          'https://r.jina.ai/https://www.javrate.com/',
          headers,
          {'body': '<html><div class="mgn-item">x</div></html>'},
        ),
        isFalse,
      );
    });

    test('没要 HTML、非 Jina 地址、短体都不判', () {
      expect(
        haikuoLooksLikeJinaMarkdown(
          'https://r.jina.ai/https://www.javrate.com/',
          const {},
          {'body': markdown},
        ),
        isFalse,
      );
      expect(
        haikuoLooksLikeJinaMarkdown(
          'https://www.javrate.com/',
          headers,
          {'body': markdown},
        ),
        isFalse,
      );
      expect(
        haikuoLooksLikeJinaMarkdown(
          'https://r.jina.ai/https://www.javrate.com/',
          headers,
          {'body': 'Title: x'},
        ),
        isFalse,
      );
    });
  });

  group('运行页空态与加载占位（鉴黄师 1284）', () {
    late String runtime;
    setUpAll(() async {
      runtime = await File(
        'lib/hiker/haikuo_runtime_html.dart',
      ).readAsString();
    });

    test('初始 main 带正在加载占位，不再全黑', () {
      expect(
        runtime,
        contains(
          '<main id="list"><div class="empty"><div class="big">⏳</div>正在加载…</div></main>',
        ),
      );
    });

    test('两处空态都带失败原因', () {
      expect(
        runtime,
        contains('这个页面没有返回内容\' + emptyCauseHtml() + \'</div>'),
      );
      expect(runtime, contains('function emptyCauseHtml()'));
      expect(runtime, contains('var lastFetchError = \'\';'));
      expect(runtime, contains('中转限流（429），稍后重试'));
    });
  });
}
