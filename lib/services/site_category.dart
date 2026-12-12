import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'site_library.dart';

/// 内置站自动分类（2026-11-28 用户令「639 站点列表分类」）。
///
/// 分类不靠人工逐个排：每个站按登记元数据（分区 zone + 成人标记
/// adult）自动归类，今后站点增减只改登记数据、分类自动跟着变。
/// 主分类按内容形态分（影视 / 成人类按形态拆开 / 短剧 / 小说 /
/// 漫画 / 听书 / 直播），归不进已知分区的落 [SiteCategory.other]
/// 并由对账测试点名；大类（超过 [siteCategoryKindSplitThreshold]）
/// 再按来源形态（kind）二级分组：Python 站 / Jar 站 / 书源站 /
/// 原生站 / 直播源。
///
/// 本模块只做分类与分组，不决定可见性：门禁已删（空壳版去游戏，
/// 2026-12-10），全部站都可见，分类只管排版。
enum SiteCategory {
  film,
  adultFilm,
  drama,
  novel,
  adultNovel,
  comic,
  adultComic,
  audio,
  adultAudio,
  live,
  other,
}

extension SiteCategoryLabel on SiteCategory {
  String get label => switch (this) {
    SiteCategory.film => '影视',
    SiteCategory.adultFilm => '成人影视',
    SiteCategory.drama => '短剧',
    SiteCategory.novel => '小说',
    SiteCategory.adultNovel => '成人小说',
    SiteCategory.comic => '漫画',
    SiteCategory.adultComic => '成人漫画',
    SiteCategory.audio => '听书',
    SiteCategory.adultAudio => '成人听书',
    SiteCategory.live => '直播',
    SiteCategory.other => '其他',
  };
}

/// 一个站的分类元数据（从登记行抽出的最小集）。
typedef SiteCategoryMeta = ({String zone, bool adult, String kind});

/// 分类判定（纯函数）：只看分区与成人标记。
///
/// - video：非成人 → 影视，成人 → 成人影视；
/// - drama：短剧（短剧区自有分档，不按成人拆）；
/// - novel / comic / audio：按成人标记拆普通 / 成人两类；
/// - live：直播（直播站的成人标记在登记里恒为真，单成一类，
///   可见性仍归直播页与境界门禁原有逻辑管）；
/// - 未知分区 → 其他（对账时点名，不许静默吞掉）。
SiteCategory siteCategoryOf({required String zone, required bool adult}) {
  switch (zone) {
    case 'video':
      return adult ? SiteCategory.adultFilm : SiteCategory.film;
    case 'drama':
      return SiteCategory.drama;
    case 'novel':
      return adult ? SiteCategory.adultNovel : SiteCategory.novel;
    case 'comic':
      return adult ? SiteCategory.adultComic : SiteCategory.comic;
    case 'audio':
      return adult ? SiteCategory.adultAudio : SiteCategory.audio;
    case 'live':
      return SiteCategory.live;
    default:
      return SiteCategory.other;
  }
}

/// 来源形态（kind）的显示名与排序：二级分组用。
const siteKindOrder = <String>[
  'pyImport',
  'jarImport',
  'legadoImport',
  'nativeGate',
  'livePlatform',
  'liveM3u',
];

String siteKindLabel(String kind) => switch (kind) {
  'pyImport' => 'Python 站',
  'jarImport' => 'Jar 站',
  'legadoImport' => '书源站',
  'nativeGate' => '原生站',
  'livePlatform' => '直播平台',
  'liveM3u' => '直播源',
  _ => '其他来源',
};

int _kindRank(String kind) {
  final index = siteKindOrder.indexOf(kind);
  return index >= 0 ? index : siteKindOrder.length;
}

/// 大类二级拆分门槛：类内站数超过这个数才按来源形态再分组，
/// 小类保持一整组（避免几个站也拆出三四个空壳小标题）。现行
/// 639 站里只有成人影视（433）超过此线；小说（86）整组保留。
const siteCategoryKindSplitThreshold = 100;

/// 分类分组结果一段：类 + 类内站（保持输入原序）。
class SiteCategorySection<T> {
  const SiteCategorySection(this.category, this.items);

  final SiteCategory category;
  final List<T> items;

  int get count => items.length;
}

/// 按分类分组：段按 [SiteCategory] 声明顺序出，类内保持输入原序；
/// 空类不出段。分组是输入的一个划分——每项恰好进一段，不丢不重。
List<SiteCategorySection<T>> groupStationsByCategory<T>(
  Iterable<T> items,
  SiteCategoryMeta Function(T item) metaOf,
) {
  final byCategory = <SiteCategory, List<T>>{};
  for (final item in items) {
    final meta = metaOf(item);
    byCategory
        .putIfAbsent(
          siteCategoryOf(zone: meta.zone, adult: meta.adult),
          () => <T>[],
        )
        .add(item);
  }
  return [
    for (final category in SiteCategory.values)
      if ((byCategory[category] ?? const []).isNotEmpty)
        SiteCategorySection(category, byCategory[category]!),
  ];
}

/// 来源形态分组结果一段：kind + 显示名 + 段内站（保持输入原序）。
class SiteKindSection<T> {
  const SiteKindSection(this.kind, this.items);

  final String kind;
  final List<T> items;

  String get label => siteKindLabel(kind);
  int get count => items.length;
}

/// 按来源形态分组：段按 [siteKindOrder] 出，未知 kind 落最后一段
/// 「其他来源」；类内保持输入原序。
List<SiteKindSection<T>> groupStationsByKind<T>(
  Iterable<T> items,
  String Function(T item) kindOf,
) {
  final byKind = <String, List<T>>{};
  for (final item in items) {
    byKind.putIfAbsent(kindOf(item), () => <T>[]).add(item);
  }
  final kinds = byKind.keys.toList()
    ..sort((a, b) => _kindRank(a).compareTo(_kindRank(b)));
  return [for (final kind in kinds) SiteKindSection(kind, byKind[kind]!)];
}

/// 站点库行 → 分类元数据。
SiteCategoryMeta siteCategoryMetaOfStation(SiteLibraryStation station) =>
    (zone: station.zone, adult: station.isAdult, kind: station.kind);

/// 随包名单行 → 分类元数据。
SiteCategoryMeta siteCategoryMetaOfRoster(SiteLibraryRosterEntry entry) =>
    (zone: entry.zone, adult: entry.adult, kind: entry.kind);

// ---------------------------------------------------------------------------
// 站点列表成人区/普通影视区（2026-12-12 用户令）
// ---------------------------------------------------------------------------

/// 成人关键词（站名命中判成人区）。判定不了归普通区，
/// 用户长按手动改区后记住（手动优先于自动判定）。
const siteGridAdultKeywords = <String>[
  '🔞',
  '成人',
  '午夜',
  'av',
  'jav',
  'porn',
  'xxx',
  'hentai',
  '里番',
  '性爱',
  '做爱',
  '番号',
  '女优',
  '优优',
  '蜜桃',
  '草莓视频',
  '香蕉视频',
  '吃瓜',
  '91吃瓜',
  '51吃瓜',
  '51黑料',
  '51暗网',
  '黄色',
  '色情',
  '情色',
  '黑料',
  '暗网',
  '暗网禁区',
  '萝莉',
  '御姐',
  '少妇',
  '熟女',
  '人妻',
  '学生妹',
  '制服',
  '丝袜',
  '调教',
  'bdsm',
  '国产传媒',
  '麻豆',
  '糖心',
  '天美传媒',
  '果冻传媒',
  '星空传媒',
  '皇家华人',
  '杏吧',
  '榴莲',
  '秋葵',
  '丝瓜视频',
  '茄子视频',
  '西瓜视频成人',
  '懂色',
  '欲火',
  '乱伦',
  '约炮',
  '有码',
  '无码',
  '探花',
  '学生合集',
  '無碼',
  '有碼',
  '群交',
  '淫',
  '換臉',
  '偷拍',
  '屌',
];

/// 已知成人站名片段（无 🔞 前缀也判成人）。
const siteGridKnownAdultNames = <String>[
  '黄色仓库',
  '帝皇影视',
  '鉴黄师',
  '91三级',
  '三级',
  '伦理',
  '午夜剧场',
  '深夜',
  '夜色',
  '花魁',
  '春宫',
  '肉蒲团',
  '金瓶梅',
  '低端影视',
  'whos识图',
  'tg片库',
  '秀果',
  '百年直播',
];

/// 自动判定：分组已是成人组（调用方传 groupIsAdult）或站名
/// 命中关键词/已知名单 → 成人区；其余普通影视区。
bool siteGridAutoAdult({required String name, required bool groupIsAdult}) {
  if (groupIsAdult) return true;
  final lower = name.toLowerCase();
  for (final keyword in siteGridAdultKeywords) {
    if (lower.contains(keyword)) return true;
  }
  for (final known in siteGridKnownAdultNames) {
    if (name.contains(known)) return true;
  }
  return false;
}

/// 站点列表布局持久化：手动改区覆盖、拖动顺序、一键整理
/// 隐藏的重复站。全部存 SharedPreferences，本机生效。
class SiteGridLayout {
  SiteGridLayout({
    Map<String, bool>? adultOverrides,
    Set<String>? manualIds,
    List<String>? order,
    Set<String>? hiddenDuplicates,
  }) : adultOverrides = adultOverrides ?? {},
       manualIds = manualIds ?? {},
       order = order ?? [],
       hiddenDuplicates = hiddenDuplicates ?? {};

  /// id → 是否成人区（手动改区与一键整理归区都写这里）。
  final Map<String, bool> adultOverrides;

  /// 手动改过区的 id（一键整理不覆盖这些）。
  final Set<String> manualIds;

  /// 全局顺序 id 列表（拖动排序落位；两区各自按此序排）。
  final List<String> order;

  /// 一键整理去重隐藏的同名重复站 id（不删源，只不在列表显示）。
  final Set<String> hiddenDuplicates;

  bool isAdult({
    required String id,
    required String name,
    required bool groupIsAdult,
  }) {
    final override = adultOverrides[id];
    if (override != null) return override;
    return siteGridAutoAdult(name: name, groupIsAdult: groupIsAdult);
  }

  /// 按拖动顺序排序（没排过的保原序排后面）。
  List<T> sorted<T>(List<T> entries, String Function(T entry) idOf) {
    if (order.isEmpty) return entries;
    final index = <String, int>{
      for (var i = 0; i < order.length; i++) order[i]: i,
    };
    final decorated = entries.asMap().entries.toList()
      ..sort((a, b) {
        final ai = index[idOf(a.value)] ?? (1 << 30) + a.key;
        final bi = index[idOf(b.value)] ?? (1 << 30) + b.key;
        return ai.compareTo(bi);
      });
    return [for (final entry in decorated) entry.value];
  }

  /// 拖动落位：把 [zoneIds] 的新顺序并回全局顺序
  /// （只替换这些 id 在全局表中的位置序列，其余不动）。
  void applyZoneOrder(List<String> zoneIds) {
    final zoneSet = zoneIds.toSet();
    final merged = <String>[];
    var cursor = 0;
    for (final id in order) {
      if (zoneSet.contains(id)) {
        if (cursor < zoneIds.length) merged.add(zoneIds[cursor++]);
      } else {
        merged.add(id);
      }
    }
    while (cursor < zoneIds.length) {
      merged.add(zoneIds[cursor++]);
    }
    order
      ..clear()
      ..addAll(merged);
  }

  Map<String, dynamic> toJson() => {
    'adultOverrides': adultOverrides,
    'manualIds': manualIds.toList(),
    'order': order,
    'hiddenDuplicates': hiddenDuplicates.toList(),
  };

  factory SiteGridLayout.fromJson(Map<String, dynamic> json) {
    final overrides = <String, bool>{};
    final rawOverrides = json['adultOverrides'];
    if (rawOverrides is Map) {
      rawOverrides.forEach((key, value) {
        if (value is bool) overrides['$key'] = value;
      });
    }
    List<String> strings(String key) {
      final raw = json[key];
      return raw is List ? [for (final item in raw) '$item'] : [];
    }

    return SiteGridLayout(
      adultOverrides: overrides,
      manualIds: strings('manualIds').toSet(),
      order: strings('order'),
      hiddenDuplicates: strings('hiddenDuplicates').toSet(),
    );
  }
}

/// 一键整理结果清单。
class SiteGridOrganizeResult {
  const SiteGridOrganizeResult({
    required this.total,
    required this.adultCount,
    required this.normalCount,
    required this.moved,
    required this.duplicateNames,
    required this.deadCount,
  });

  final int total;
  final int adultCount;
  final int normalCount;

  /// 本次归区移动的站数（手动改区的不动、不计）。
  final int moved;

  /// 去重隐藏的同名重复站名。
  final List<String> duplicateNames;

  /// 检测判死标记的站数（只标记不删，删除走源检测/长按卸载）。
  final int deadCount;

  String get summaryText =>
      '共 $total 站：成人区 $adultCount、普通影视区 $normalCount；'
      '本次归区移动 $moved 站；同名重复隐藏 ${duplicateNames.length} 站'
      '${duplicateNames.isEmpty ? '' : '（${duplicateNames.take(8).join('、')}${duplicateNames.length > 8 ? '…' : ''}）'}；'
      '失效标记 $deadCount 站（未删除）。手动改区与拖动顺序未被覆盖。';
}

/// 一键整理（纯逻辑，改 layout 后由调用方落盘）：
/// 自动判定归区（手动改区不覆盖）、同名去重隐藏（保第一个）、
/// 失效只计数标记。拖动顺序不动。
SiteGridOrganizeResult siteGridOrganize({
  required SiteGridLayout layout,
  required List<({String id, String name, bool groupIsAdult})> entries,
  required bool Function(String id) isDead,
}) {
  var moved = 0;
  var adultCount = 0;
  var deadCount = 0;
  final seenNames = <String>{};
  final duplicateNames = <String>[];
  final ordered = layout.sorted(entries, (entry) => entry.id);
  for (final entry in ordered) {
    final before = layout.isAdult(
      id: entry.id,
      name: entry.name,
      groupIsAdult: entry.groupIsAdult,
    );
    if (!layout.manualIds.contains(entry.id)) {
      final auto = siteGridAutoAdult(
        name: entry.name,
        groupIsAdult: entry.groupIsAdult,
      );
      if (auto != before) moved++;
      layout.adultOverrides[entry.id] = auto;
    }
    final after = layout.isAdult(
      id: entry.id,
      name: entry.name,
      groupIsAdult: entry.groupIsAdult,
    );
    if (after) adultCount++;
    if (isDead(entry.id)) deadCount++;
    final nameKey = entry.name.trim().toLowerCase();
    if (nameKey.isNotEmpty && !seenNames.add(nameKey)) {
      if (layout.hiddenDuplicates.add(entry.id)) {
        duplicateNames.add(entry.name);
      }
    }
  }
  return SiteGridOrganizeResult(
    total: entries.length,
    adultCount: adultCount,
    normalCount: entries.length - adultCount,
    moved: moved,
    duplicateNames: duplicateNames,
    deadCount: deadCount,
  );
}

/// 布局落盘（SharedPreferences 单键 JSON）。
class SiteGridLayoutStore {
  static const _key = 'site_grid_layout_v1';

  static Future<SiteGridLayout> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return SiteGridLayout();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return SiteGridLayout.fromJson(decoded);
      }
    } catch (_) {}
    return SiteGridLayout();
  }

  static Future<void> save(SiteGridLayout layout) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(layout.toJson()));
    } catch (_) {}
  }
}
