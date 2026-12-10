import 'drama_site_content.dart';
import 'rule_skeleton_spec.dart';

/// 一条规则里的列表被拆成几段画：banner 通栏、n 列网格、单列横条、
/// 纯文字行。
///
/// 为什么需要:海阔的 `col_type` 官方语义是**条目级**的——同一次
/// 输出里可以既有 banner、又有三列网格、接着几条横条；以前的壳只
/// 取规则级 col_type 一股脑画成一个网格,于是混排的站全被压成
/// 一列列小卡,banner 也被裁成小方块。这里按「连续同版式归一段」
/// 分段,渲染层照段画(2026-12-07 补)。
enum MixedBlockKind {
  /// 通栏宽幅(单列、16:9 或 2:1),整段宽度。
  banner,

  /// n 列网格。
  grid,

  /// 单列横条:左封面右文字。
  row,

  /// 纯文字行:一行一条,没有封面也照样能看。
  text,

  /// 图标宫格:方形图标 + 标题,列数按 `icon_N`。
  icon,
}

/// 一段(连续同版式)条目。
class MixedBlock {
  const MixedBlock({
    required this.kind,
    required this.columns,
    required this.colType,
    required this.items,
    required this.startIndex,
  });

  final MixedBlockKind kind;

  /// 网格段用;banner/row/text 段固定为 1。
  final int columns;

  /// 这一段的原始 col_type(空串表示规则没声明)。
  final String colType;

  final List<DramaSiteItem> items;

  /// 这一段第一条在整份列表里的下标(点按跳转、排障定位用)。
  final int startIndex;

  int get length => items.length;

  @override
  String toString() =>
      'MixedBlock(${kind.name}, $columns 列, ${items.length} 条, '
      'col=$colType)';
}

/// 这类版式一条一段,不与邻居合并(banner 通栏、单列大图各占一整块)。
bool mixedBlockIsSingle(String colType) {
  final raw = colType.trim().toLowerCase();
  if (raw.isEmpty) return false;
  if (_isBannerCol(raw)) return true;
  if (raw == 'pic_1_full' || raw == 'pic_1_center') return true;
  return false;
}

bool _isBannerCol(String raw) {
  const bannerFamily = {
    'banner',
    'banner_1',
    'banner_2',
    'banner_3',
    'slide',
    'slide_1',
    'carousel',
    'swiper',
    'header',
  };
  if (bannerFamily.contains(raw)) return true;
  return raw.startsWith('banner') ||
      raw.startsWith('slide') ||
      raw.startsWith('carousel') ||
      raw.startsWith('swiper');
}

/// 一条条目的有效版式:条目自己声明的优先,没有再取规则级;
/// 都空时按 [fallbackColumns] 网格。
MixedBlockKind mixedKindOf(String colType, int columns) {
  final raw = colType.trim().toLowerCase();
  if (raw.isEmpty) return MixedBlockKind.grid;
  if (_isBannerCol(raw)) return MixedBlockKind.banner;
  // 单列影视卡的各种写法：尾部数字不一定是列数（movie_1_left_pic
  // 按"从尾部取数字"会被读成没列数），这些一律走横条。
  if (raw == 'movie_1' ||
      raw.contains('left_pic') ||
      raw.contains('vertical_pic') ||
      raw.startsWith('list_1') ||
      raw.startsWith('line_1')) {
    return MixedBlockKind.row;
  }
  // 图标宫格：icon_1_left_pic 含 left_pic，行判定在先，不会误进 icon 段。
  if (raw.startsWith('icon_')) return MixedBlockKind.icon;
  final spec = ruleSkeletonSpec(raw);
  switch (spec.family) {
    case RuleCardFamily.text:
      return MixedBlockKind.text;
    case RuleCardFamily.image:
      return spec.columns <= 1 ? MixedBlockKind.banner : MixedBlockKind.grid;
    case RuleCardFamily.poster:
    case RuleCardFamily.book:
    case RuleCardFamily.unknown:
      return spec.columns <= 1 ? MixedBlockKind.row : MixedBlockKind.grid;
  }
}

/// 把一份列表切成若干段。
///
/// [ruleColType] 是规则级版式,条目没声明时用它;[fallbackColumns]
/// 是两者都没声明时的列数(调用方传当前页面本来用的列数)。
List<MixedBlock> buildMixedBlocks(
  List<DramaSiteItem> items, {
  String ruleColType = '',
  int fallbackColumns = 3,
}) {
  final blocks = <MixedBlock>[];
  var i = 0;
  while (i < items.length) {
    final effectiveCol = items[i].colType.trim().isEmpty
        ? ruleColType.trim()
        : items[i].colType.trim();
    final spec = ruleSkeletonSpec(effectiveCol);
    final kind = mixedKindOf(effectiveCol, fallbackColumns);
    final columns = kind == MixedBlockKind.grid || kind == MixedBlockKind.icon
        ? (effectiveCol.trim().isEmpty
              ? fallbackColumns.clamp(1, 5)
              : spec.columns)
        : 1;
    final group = <DramaSiteItem>[items[i]];
    i++;
    if (!mixedBlockIsSingle(effectiveCol)) {
      while (i < items.length) {
        final nextCol = items[i].colType.trim().isEmpty
            ? ruleColType.trim()
            : items[i].colType.trim();
        if (nextCol != effectiveCol) break;
        final nextKind = mixedKindOf(nextCol, fallbackColumns);
        if (nextKind != kind) break;
        group.add(items[i]);
        i++;
      }
    }
    blocks.add(
      MixedBlock(
        kind: kind,
        columns: columns,
        colType: effectiveCol,
        items: List.unmodifiable(group),
        startIndex: i - group.length,
      ),
    );
  }
  return blocks;
}

/// 这份列表要不要按混排画:有任意一条自己声明了版式,或规则级声明
/// 的版式不是 n 列网格(单列横条、文字行、banner)时才有意义。
bool itemsNeedMixedLayout(
  List<DramaSiteItem> items, {
  String ruleColType = '',
}) {
  if (items.isEmpty) return false;
  if (items.any((item) => item.colType.trim().isNotEmpty)) return true;
  final raw = ruleColType.trim().toLowerCase();
  if (raw.isEmpty) return false;
  return mixedKindOf(raw, 3) != MixedBlockKind.grid;
}
