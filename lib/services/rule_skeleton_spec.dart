/// 海阔规则自带 UI → 本壳骨架参数。
///
/// 海阔小程序规则的 `col_type` 就是它自己的版式声明，官方命名是
/// `<族>_<列数>`（例如 `movie_3`、`video_2`、`text_1`、`novel_2`）：
/// - 族决定「卡片长什么样」（影视卡 / 视频卡 / 图集 / 纯文字列表 / 书卡）；
/// - 列数决定「一排放几个」。
///
/// 这一层只做映射，不碰取数：规则声明了什么版式，壳就用什么骨架去画，
/// 而不是所有站都套同一个三列网格。
library;

/// 卡片族：决定列表项的形态。
enum RuleCardFamily {
  /// 纯文字列表（`text_*`）：一行一条，左侧小图或没有图。
  text,

  /// 影视 / 视频卡（`movie_*`、`video_*`）：竖版海报 + 标题。
  poster,

  /// 图集 / 图片（`pic_*`、`image_*`）：方图或竖图，偏图片浏览。
  image,

  /// 书卡（`novel_*`、`read_*`、`book_*`）：竖版封面 + 书名作者。
  book,

  /// 规则没声明或认不出来：按影视卡三列兜底。
  unknown,
}

class RuleSkeletonSpec {
  const RuleSkeletonSpec({
    required this.family,
    required this.columns,
    required this.rawColType,
  });

  final RuleCardFamily family;

  /// 一排放几个（已钳在 1–5：再多封面就看不清了）。
  final int columns;

  /// 规则里原始的 col_type 文本，用于日志与排障。
  final String rawColType;

  /// 纯文字列表：一行一条，不按网格排。
  bool get listMode => family == RuleCardFamily.text;

  /// 卡片宽高比：影视 / 书卡竖版 3:4，图集接近方图，文字列表无所谓。
  double get cardAspect {
    switch (family) {
      case RuleCardFamily.image:
        return 1;
      case RuleCardFamily.text:
        return 16 / 9;
      case RuleCardFamily.poster:
      case RuleCardFamily.book:
      case RuleCardFamily.unknown:
        return 3 / 4;
    }
  }

  @override
  String toString() => 'RuleSkeletonSpec($rawColType → $family, $columns 列)';
}

/// 解析一条规则的 col_type。
///
/// 认不出的形态一律按「影视卡三列」兜底——这是壳里最常用的版式，
/// 也最接近海阔对未知 col_type 的处理（照默认卡片画，不丢弃内容）。
RuleSkeletonSpec ruleSkeletonSpec(String? colType) {
  final raw = (colType ?? '').trim().toLowerCase();
  if (raw.isEmpty) {
    return const RuleSkeletonSpec(
      family: RuleCardFamily.unknown,
      columns: 3,
      rawColType: '',
    );
  }
  // icon_N：尾部数字就是列数（icon_5_no_crop 的尾段是 crop，
  // 从尾部取数字会读成默认 3 列，必须按 icon_ 前缀先认）。
  final iconMatch = RegExp(r'^icon_(\d+)').firstMatch(raw);
  if (iconMatch != null) {
    return RuleSkeletonSpec(
      family: RuleCardFamily.unknown,
      columns: int.parse(iconMatch.group(1)!).clamp(1, 5),
      rawColType: raw,
    );
  }
  // 拆 `<族>_<n>`：族名里可能还有下划线（如 `movie_h_3`），所以从尾部
  // 取纯数字段，剩下的整段都算族名。
  final parts = raw.split('_');
  var columns = 3;
  if (parts.length >= 2) {
    final tail = int.tryParse(parts.last);
    if (tail != null && tail >= 1 && tail <= 12) {
      columns = tail.clamp(1, 5);
      parts.removeLast();
    }
  }
  final family = parts.join('_');
  return RuleSkeletonSpec(
    family: _familyOf(family),
    columns: columns,
    rawColType: raw,
  );
}

RuleCardFamily _familyOf(String family) {
  if (family.contains('text')) return RuleCardFamily.text;
  if (family.contains('pic') ||
      family.contains('image') ||
      family.contains('photo') ||
      family.contains('gallery')) {
    return RuleCardFamily.image;
  }
  if (family.contains('novel') ||
      family.contains('read') ||
      family.contains('book')) {
    return RuleCardFamily.book;
  }
  if (family.contains('movie') ||
      family.contains('video') ||
      family.contains('tv') ||
      family.contains('drama')) {
    return RuleCardFamily.poster;
  }
  return RuleCardFamily.unknown;
}
