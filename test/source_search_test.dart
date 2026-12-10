import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/services/source_search.dart';

SourceEntry entry(
  String id,
  String name,
  SourceKind kind, {
  String address = '',
  String detail = '',
  String contentType = 'video',
}) {
  return SourceEntry(
    id: id,
    name: name,
    kind: kind,
    address: address,
    detail: detail,
    extra: {'contentType': contentType},
  );
}

void main() {
  test('空查询：原顺序全量返回', () {
    final entries = [
      entry('a', '站A', SourceKind.pyImport),
      entry('b', '站B', SourceKind.jsImport),
    ];
    expect(rankSourceEntries(entries, ''), entries);
    expect(rankSourceEntries(entries, '   '), entries);
  });

  test('搜索优先级：站名全等 ＞ 开头 ＞ 包含 ＞ 地址 ＞ 备注 ＞ 类型', () {
    final entries = [
      entry('type', '无关站', SourceKind.pyImport, contentType: 'novel'),
      entry('detail', '另一站', SourceKind.jsImport, detail: '测试站的备注'),
      entry(
        'addr',
        '地址站',
        SourceKind.jsImport,
        address: 'https://测试站.example.com',
      ),
      entry('contains', '我的测试站长', SourceKind.jsImport),
      entry('starts', '测试站分站', SourceKind.jsImport),
      entry('exact', '测试站', SourceKind.jsImport),
    ];
    final ranked = rankSourceEntries(entries, '测试站');
    // 类型命中（小说）不含“测试站”，不应入选；其余按优先级排。
    expect(ranked.map((e) => e.id), [
      'exact',
      'starts',
      'contains',
      'addr',
      'detail',
    ]);
    expect(scoreSourceEntry(entries[5], '测试站'), 100);
    expect(scoreSourceEntry(entries[4], '测试站'), 90);
    expect(scoreSourceEntry(entries[3], '测试站'), 80);
    expect(scoreSourceEntry(entries[2], '测试站'), 60);
    expect(scoreSourceEntry(entries[1], '测试站'), 50);
  });

  test('类型标命中：搜“小说”找到小说源，搜“Python”找到 py 源', () {
    final entries = [
      entry('v', '影视站', SourceKind.pyImport, contentType: 'video'),
      entry('n', '读书站', SourceKind.legadoImport, contentType: 'novel'),
    ];
    expect(rankSourceEntries(entries, '小说').map((e) => e.id), ['n']);
    expect(scoreSourceEntry(entries[0], 'Python'), 40);
    expect(scoreSourceEntry(entries[0], '小说'), 0);
  });

  test('多分词须全部命中：缺一词即不入选', () {
    final entries = [
      entry('a', '测试站', SourceKind.pyImport, contentType: 'novel'),
      entry('b', '测试站', SourceKind.pyImport, contentType: 'video'),
    ];
    expect(rankSourceEntries(entries, '测试 小说').map((e) => e.id), ['a']);
    expect(rankSourceEntries(entries, '测试 不存在'), isEmpty);
  });

  test('大小写不敏感：搜 EXAMPLE 命中 example.com 地址', () {
    final entries = [
      entry('a', '某站', SourceKind.jsImport, address: 'https://example.com/api'),
    ];
    expect(rankSourceEntries(entries, 'EXAMPLE'), hasLength(1));
  });

  test('无命中返回空，同分保持登记顺序', () {
    final entries = [
      entry('a', '站A', SourceKind.pyImport),
      entry('b', '站B', SourceKind.pyImport),
    ];
    expect(rankSourceEntries(entries, '不存在'), isEmpty);
    expect(rankSourceEntries(entries, '站').map((e) => e.id), ['a', 'b']);
  });
}
