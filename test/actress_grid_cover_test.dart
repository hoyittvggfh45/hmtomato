import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_av_style.dart';
import 'package:fqapp/actress/actress_grid_cover.dart';

void main() {
  group('normalizeGridCover', () {
    test('空串回空', () {
      expect(normalizeGridCover('').url, '');
      expect(normalizeGridCover('   ').url, '');
    });

    test('https 原样', () {
      final out = normalizeGridCover('https://example.com/a.jpg');
      expect(out.url, 'https://example.com/a.jpg');
      expect(out.headers, isEmpty);
    });

    test('// 补 https:', () {
      expect(
        normalizeGridCover('//example.com/a.jpg').url,
        'https://example.com/a.jpg',
      );
    });

    test('老域名读时改写现域名', () {
      expect(
        normalizeGridCover(
          'https://v-proxy.imgcaches.cc/images/av/abc.jpg',
        ).url,
        'https://v.hersav.me/images/av/abc.jpg',
      );
    });

    test('@Referer= 剥离且 headers 带 Referer', () {
      final out = normalizeGridCover(
        'https://example.com/a.jpg@Referer=https://example.com/',
      );
      expect(out.url, 'https://example.com/a.jpg');
      expect(out.headers['Referer'], 'https://example.com/');
    });

    test('127.0.0.1 代理包解包', () {
      final packed = base64Url
          .encode(
            utf8.encode(
              jsonEncode({
                'u': 'https://example.com/b.jpg',
                'r': 'https://ref.example/',
              }),
            ),
          )
          .replaceAll('=', '');
      final out = normalizeGridCover(
        'http://127.0.0.1:9978/proxy?type=img&site=x&p=$packed',
      );
      expect(out.url, 'https://example.com/b.jpg');
      expect(out.headers['Referer'], 'https://ref.example/');
    });

    test('非 http(s) 回空', () {
      expect(normalizeGridCover('ftp://example.com/a.jpg').url, '');
      expect(normalizeGridCover('proxy://do=py&siteKey=x').url, '');
      expect(normalizeGridCover('/relative/a.jpg').url, '');
    });
  });

  group('hersavCoverForPlayUrl', () {
    const hash = '0123456789abcdef0123456789abcdef';

    test('32 位 hash 派生封面', () {
      expect(
        hersavCoverForPlayUrl('https://v.hersav.me/$hash/$hash.m3u8'),
        'https://v.hersav.me/images/av/$hash.jpg',
      );
    });

    test('带「正片\$」前缀的播放地址同样派生', () {
      expect(
        hersavCoverForPlayUrl('正片\$https://v.hersav.me/$hash/$hash.m3u8'),
        'https://v.hersav.me/images/av/$hash.jpg',
      );
    });

    test('大写 hash 归一小写', () {
      final upper = hash.toUpperCase();
      expect(
        hersavCoverForPlayUrl('https://v.hersav.me/$upper/$upper.m3u8'),
        'https://v.hersav.me/images/av/$hash.jpg',
      );
    });

    test('磁力/短 hash/非 hersav 不成', () {
      expect(
        hersavCoverForPlayUrl(
          'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
        ),
        isNull,
      );
      expect(
        hersavCoverForPlayUrl(
          'https://v.hersav.me/0123456789abcdef/0123456789abcdef.m3u8',
        ),
        isNull,
      );
      expect(
        hersavCoverForPlayUrl('https://example.com/$hash/$hash.m3u8'),
        isNull,
      );
      expect(hersavCoverForPlayUrl(''), isNull);
      expect(hersavCoverForPlayUrl(null), isNull);
    });
  });

  group('resolveGridCover', () {
    const hash = '0123456789abcdef0123456789abcdef';

    test('库封面优先', () {
      expect(
        resolveGridCover(
          dbCover: 'https://example.com/a.jpg',
          playUrl: 'https://v.hersav.me/$hash/$hash.m3u8',
        ),
        'https://example.com/a.jpg',
      );
    });

    test('库封面空则 hersav 派生', () {
      expect(
        resolveGridCover(
          dbCover: '',
          playUrl: 'https://v.hersav.me/$hash/$hash.m3u8',
        ),
        'https://v.hersav.me/images/av/$hash.jpg',
      );
    });

    test('两空回空', () {
      expect(resolveGridCover(dbCover: '', playUrl: ''), '');
      expect(
        resolveGridCover(
          dbCover: '',
          playUrl: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef',
        ),
        '',
      );
    });
  });

  group('coverlessGridCodes', () {
    test('跳过有图行、无番号行、哈希番号行', () {
      final codes = coverlessGridCodes([
        (cover: 'https://example.com/a.jpg', code: 'SSIS-123', title: 't1'),
        (cover: '', code: '', title: '无番号标题'),
        (cover: '', code: '0123456789abcdef0123456789abcdef', title: '哈希标题'),
        (cover: '', code: '001HMNF-071', title: 't4'),
        (cover: '  ', code: '016DHT-0282', title: 't5'),
      ]);
      expect(codes, ['001HMNF-071', '016DHT-0282']);
    });

    test('同番号去重（序号前缀形与裸形只留一次）', () {
      final codes = coverlessGridCodes([
        (cover: '', code: '001HMNF-071', title: 't1'),
        (cover: '', code: 'HMNF-071', title: 't2'),
      ]);
      expect(codes, hasLength(1));
    });

    test('上限默认 30', () {
      final codes = coverlessGridCodes([
        for (var i = 0; i < 35; i++)
          (cover: '', code: 'ABCD-${100 + i}', title: 't$i'),
      ]);
      expect(codes, hasLength(30));
      expect(codes.first, 'ABCD-100');
      expect(codes.last, 'ABCD-129');
    });
  });

  group('AvWorkCard 空封面', () {
    testWidgets('封面区无番号文字，只显中性占位图标', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // 网格里卡片是受宽的：定宽 200，3/4 封面高约 267，
            // 不定宽会按 800 宽撑出 1066 高溢出（与卡片无关）。
            body: SizedBox(
              width: 200,
              child: AvWorkCard(
                cover: '',
                title: '001HMNF-071 中文字幕',
                code: '001HMNF-071',
                date: '2026-01-01',
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 番号只在下方文字行出现 1 次（封面区不再印番号）。
      expect(find.text('001HMNF-071'), findsOneWidget);
      // 空封面显中性占位图标 1 个。
      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
    });
  });
}
