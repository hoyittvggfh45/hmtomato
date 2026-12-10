// 海阔引擎补齐第 4 项之 3：7 个缺失 col_type + INV-17（2026-12-10）。
//
// 纯函数 + 映射层单测，不启动引擎、不联网、不执行规则代码。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/hiker/haikuo_site_client.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/mixed_layout.dart';
import 'package:fqapp/services/rule_skeleton_spec.dart';

Map<String, dynamic> rawItem({
  required String col,
  String title = '标题',
  String url = 'https://example.com/1',
  String pic = 'https://img.example.com/1.jpg',
}) => {
  'title': title,
  'url': url,
  'pic': pic,
  'col_type': col,
};

void main() {
  group('haikuoNormalizeColType（INV-10）', () {
    test('7 个新码原样通过', () {
      for (final col in [
        'icon_3_round_fill',
        'icon_3_fill',
        'icon_5',
        'icon_5_no_crop',
        'icon_1_left_pic',
        'card_pic_3_center',
        'big_big_blank_block',
      ]) {
        expect(haikuoNormalizeColType(col), col);
      }
    });

    test('未知码回落 movie_3，空串保持空', () {
      expect(haikuoNormalizeColType('zzz_unknown'), 'movie_3');
      expect(haikuoNormalizeColType('video_9'), 'movie_3');
      expect(haikuoNormalizeColType('whatever'), 'movie_3');
      expect(haikuoNormalizeColType(''), '');
      expect(haikuoNormalizeColType('   '), '');
    });

    test('已知码原样通过', () {
      expect(haikuoNormalizeColType('movie_3'), 'movie_3');
      expect(haikuoNormalizeColType('text_1'), 'text_1');
      expect(haikuoNormalizeColType('text_5'), 'text_5');
      expect(haikuoNormalizeColType('icon_4'), 'icon_4');
      expect(haikuoNormalizeColType('card_pic_2'), 'card_pic_2');
      expect(haikuoNormalizeColType('banner_1'), 'banner_1');
    });
  });

  group('haikuoTitleSegments（INV-17）', () {
    List<(String, String?)> segs(String raw) =>
        haikuoTitleSegments(raw).map((s) => (s.text, s.color)).toList();

    test('双引号红标记：红优先，橙标记留在 plain 段里作原文', () {
      expect(segs('a““红””b'), [('a', null), ('红', 'red'), ('b', null)]);
      expect(
        segs('a““红””b‘‘橙’’c'),
        [('a', null), ('红', 'red'), ('b‘‘橙’’c', null)],
      );
    });

    test('单引号橙标记', () {
      expect(segs('a‘‘橙’’b'), [('a', null), ('橙', 'orange'), ('b', null)]);
    });

    test('无标记 → 单段 plain', () {
      expect(segs('普通标题'), [('普通标题', null)]);
      expect(segs(''), [('', null)]);
    });

    test('空橙标记开关：首段空段跳过，余下 plain 段保留文本', () {
      // 规则活例 ‘ ‘ ’ ’<font…>… 里的 font 标签上游已被 cleanHaikuoText
      // 剥掉，这里只验标记切分本身。
      expect(segs('‘‘’’绿'), [('绿', null)]);
    });

    test('未闭合标记：余下全当标记段', () {
      expect(segs('““红'), [('红', 'red')]);
      expect(segs('前““红'), [('前', null), ('红', 'red')]);
    });

    test('单引号（非双引号）不着色：旧口径修正的回归钉', () {
      expect(segs('“红”'), [('“红”', null)]);
      expect(segs('‘橙’'), [('‘橙’', null)]);
    });

    test('haikuoPlainTitle 只去标记不着色', () {
      expect(haikuoPlainTitle('a““红””b'), 'a红b');
      expect(haikuoPlainTitle('a‘‘橙’’b'), 'a橙b');
      expect(haikuoPlainTitle('‘‘’’绿'), '绿');
      expect(haikuoPlainTitle('普通标题'), '普通标题');
    });
  });

  group('ruleSkeletonSpec（icon_N 先认）', () {
    test('icon_5 / icon_5_no_crop 都是 5 列', () {
      expect(ruleSkeletonSpec('icon_5').columns, 5);
      expect(ruleSkeletonSpec('icon_5_no_crop').columns, 5);
    });

    test('icon_3_fill / icon_3_round_fill 都是 3 列', () {
      expect(ruleSkeletonSpec('icon_3_fill').columns, 3);
      expect(ruleSkeletonSpec('icon_3_round_fill').columns, 3);
    });

    test('icon_1_left_pic 1 列', () {
      expect(ruleSkeletonSpec('icon_1_left_pic').columns, 1);
    });

    test('card_pic_3_center 3 列 image 族', () {
      final spec = ruleSkeletonSpec('card_pic_3_center');
      expect(spec.columns, 3);
      expect(spec.family, RuleCardFamily.image);
    });

    test('未知码 unknown 族，尾部数字仍按既有口径取列数', () {
      // 注意：报告 §4 写 ‘zzz_9’ → 3 列，与实现不符——实现是尾部
      // 数字钳到 1–5（9 → 5），本批不改该口径，这里钉实际行为。
      final spec = ruleSkeletonSpec('zzz_9');
      expect(spec.family, RuleCardFamily.unknown);
      expect(spec.columns, 5);
      expect(ruleSkeletonSpec('').columns, 3);
      expect(ruleSkeletonSpec('').family, RuleCardFamily.unknown);
    });
  });

  group('buildMixedBlocks（icon 段）', () {
    DramaSiteItem item(String id, {required String col}) => DramaSiteItem(
      id: id,
      title: '标题$id',
      cover: 'http://img/$id',
      colType: col,
    );

    test('icon_5 × 2 → 一段 icon、5 列', () {
      final blocks = buildMixedBlocks([
        item('a', col: 'icon_5'),
        item('b', col: 'icon_5'),
      ]);
      expect(blocks.length, 1);
      expect(blocks.single.kind, MixedBlockKind.icon);
      expect(blocks.single.columns, 5);
      expect(blocks.single.items.length, 2);
    });

    test('icon_3_fill → 一段 icon、3 列', () {
      final blocks = buildMixedBlocks([item('a', col: 'icon_3_fill')]);
      expect(blocks.single.kind, MixedBlockKind.icon);
      expect(blocks.single.columns, 3);
    });

    test('icon_5_no_crop → 一段 icon、5 列', () {
      final blocks = buildMixedBlocks([item('a', col: 'icon_5_no_crop')]);
      expect(blocks.single.kind, MixedBlockKind.icon);
      expect(blocks.single.columns, 5);
    });

    test('icon_1_left_pic → row 段（行判定在先，不误进 icon 段）', () {
      final blocks = buildMixedBlocks([item('a', col: 'icon_1_left_pic')]);
      expect(blocks.single.kind, MixedBlockKind.row);
      expect(blocks.single.columns, 1);
    });

    test('card_pic_3_center → grid 段、3 列', () {
      final blocks = buildMixedBlocks([item('a', col: 'card_pic_3_center')]);
      expect(blocks.single.kind, MixedBlockKind.grid);
      expect(blocks.single.columns, 3);
    });

    test('icon_5 + movie_3 混排 → 两段', () {
      final blocks = buildMixedBlocks([
        item('a', col: 'icon_5'),
        item('b', col: 'movie_3'),
      ]);
      expect(blocks.length, 2);
      expect(blocks[0].kind, MixedBlockKind.icon);
      expect(blocks[1].kind, MixedBlockKind.grid);
      expect(blocks[1].columns, 3);
    });
  });

  group('haikuoMapCatalogItems（准入）', () {
    test('6 个内容码全部准入且 colType 保持原码', () {
      for (final col in [
        'icon_3_fill',
        'icon_3_round_fill',
        'icon_5',
        'icon_5_no_crop',
        'icon_1_left_pic',
        'card_pic_3_center',
      ]) {
        final items = haikuoMapCatalogItems(
          [rawItem(col: col)],
          fromSearch: false,
        );
        expect(items.length, 1, reason: col);
        expect(items.single.colType, col);
      }
    });

    test('big_big_blank_block 不准入（与 blank_block 同口径）', () {
      // 裸条目（Grab4k 活例：无标题、无 url、无图）与带地址的都丢。
      expect(
        haikuoMapCatalogItems([
          {'col_type': 'big_big_blank_block'},
        ], fromSearch: false),
        isEmpty,
      );
      expect(
        haikuoMapCatalogItems([
          rawItem(col: 'big_big_blank_block'),
        ], fromSearch: false),
        isEmpty,
      );
      expect(
        haikuoMapCatalogItems([
          rawItem(col: 'blank_block'),
        ], fromSearch: false),
        isEmpty,
      );
    });

    test('未知内容码仍不在白名单内', () {
      expect(
        haikuoMapCatalogItems([
          rawItem(col: 'zzz_unknown'),
        ], fromSearch: false),
        isEmpty,
      );
    });
  });

  group('haikuoMapDetailItems（详情标题只去标记）', () {
    test('头项标题与选集标题去标记，不留原文引号', () {
      final detail = haikuoMapDetailItems(
        [
          {
            'title': '片名““红””字',
            'pic': 'https://img.example.com/poster.jpg',
            'url': 'https://example.com/detail/1',
            'col_type': 'movie_3',
          },
          {
            'title': '第1集‘‘橙’’字',
            'url': 'https://example.com/play/1.m3u8',
            'col_type': 'text_2',
          },
        ],
        fallbackId: 'd1',
        fallbackTitle: '兜底',
        fallbackCover: '',
      );
      expect(detail.title, '片名红字');
      expect(detail.episodes.single.title, '第1集橙字');
    });
  });
}
