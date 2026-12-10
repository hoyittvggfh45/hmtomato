import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/ai_source_page.dart';
import 'package:fqapp/services/onekey_py_service.dart';
import 'package:fqapp/services/source_registry.dart';

const _entries = [
  SourceEntry(
    id: 'p1',
    name: '站A',
    kind: SourceKind.pyImport,
    extra: {'contentType': 'video'},
  ),
  SourceEntry(
    id: 'p2',
    name: '站B',
    kind: SourceKind.pyImport,
    extra: {'contentType': 'video'},
  ),
];

Future<List<SourceEntry>> _fakeEntries() async => _entries;

Future<String?> _fakeMatch(String url) async => 'generic_html';

Future<OneKeyPyResult> _fakeGenerate(String url, {String name = ''}) async {
  return OneKeyPyResult(
    ok: true,
    siteName: name,
    templateId: 'generic_html',
    entryId: 'p1',
    message: '已更新同名站',
  );
}

void main() {
  testWidgets('AI 写源 / 改源页：未接模型横幅 + 写源入口', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AiSourcePage(
          entriesLoader: _fakeEntries,
          generate: _fakeGenerate,
          matchTemplate: _fakeMatch,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI 写源 / 改源'), findsOneWidget);
    expect(find.text('壳内未接入 AI 模型'), findsOneWidget);
    expect(find.textContaining('不调用任何模型'), findsOneWidget);
    // 写源模式默认在位：去一键写PY。
    expect(find.byKey(const ValueKey('ai-source-goto-onekey')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-source-goto-onekey')));
    await tester.pumpAndSettle();
    expect(find.text('一键写PY'), findsOneWidget);
  });

  testWidgets('AI 改源：选站 + 新地址生成，同名站就地更新', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AiSourcePage(
          entriesLoader: _fakeEntries,
          generate: _fakeGenerate,
          matchTemplate: _fakeMatch,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-source-mode-modify')));
    await tester.pumpAndSettle();
    // 默认选中第一站。
    expect(find.text('站A'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('ai-source-modify-url')),
      'https://new.example.com',
    );
    await tester.tap(find.byKey(const ValueKey('ai-source-modify-submit')));
    await tester.pumpAndSettle();
    expect(find.text('域名已匹配模板：通用网页嗅探'), findsOneWidget);
    expect(find.textContaining('已就地更新'), findsOneWidget);
    expect(find.text('站名：站A'), findsOneWidget);
  });

  testWidgets('AI 改源：无可改源时明说，先去写一个', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: AiSourcePage(entriesLoader: _emptyEntries)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-source-mode-modify')));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无 Python 源可改'), findsOneWidget);
  });
}

Future<List<SourceEntry>> _emptyEntries() async => const [];
