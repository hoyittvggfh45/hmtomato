import 'source_registry.dart';

/// 站源管理搜索：按“搜索优先级”给线路（站源登记行）排 relevance。
///
/// 匹配优先级（分词后每词取其命中字段的最高分，分词间须全部命中，
/// 总分相加；同分保持登记顺序）：
///   站名全等 100 ＞ 站名开头 90 ＞ 站名包含 80 ＞
///   地址包含 60 ＞ 备注包含 50 ＞ 类型标包含 40。
/// 空查询返回原顺序全量；任一分词无命中即不入选。
/// 纯逻辑，不碰登记表与 SharedPreferences，可单测。
int scoreSourceEntry(SourceEntry entry, String query) {
  final tokens = query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return 0;
  final name = entry.name.toLowerCase();
  final address = entry.address.toLowerCase();
  final detail = entry.detail.toLowerCase();
  final kindLabel = entry.kind.label.toLowerCase();
  final typeLabel = entry.contentType.label.toLowerCase();
  var total = 0;
  for (final token in tokens) {
    var best = 0;
    if (name == token) {
      best = 100;
    } else if (name.startsWith(token)) {
      best = 90;
    } else if (name.contains(token)) {
      best = 80;
    } else if (address.contains(token)) {
      best = 60;
    } else if (detail.contains(token)) {
      best = 50;
    } else if (kindLabel.contains(token) || typeLabel.contains(token)) {
      best = 40;
    }
    if (best == 0) return 0;
    total += best;
  }
  return total;
}

/// 按搜索优先级给登记行排序：空查询原样返回；有查询只留命中行，
/// 站名命中排在地址命中之前，地址命中排在类型命中之前。
List<SourceEntry> rankSourceEntries(List<SourceEntry> entries, String query) {
  if (query.trim().isEmpty) return List.of(entries);
  final scored = <({SourceEntry entry, int score, int index})>[];
  for (var i = 0; i < entries.length; i++) {
    final score = scoreSourceEntry(entries[i], query);
    if (score > 0) scored.add((entry: entries[i], score: score, index: i));
  }
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : a.index.compareTo(b.index);
  });
  return scored.map((hit) => hit.entry).toList();
}
