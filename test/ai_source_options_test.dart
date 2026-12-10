import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_source_options.dart';
import 'package:fqapp/services/onekey_py_service.dart';
import 'package:fqapp/services/source_registry.dart';

SourceEntry pyEntry(String id, String name) => SourceEntry(
  id: id,
  name: name,
  kind: SourceKind.pyImport,
  extra: const {'contentType': 'video'},
);

void main() {
  test('接入状态：壳内未接任何 AI 模型，不编造模型名', () {
    const availability = AiSourceAvailability.unconfigured;
    expect(availability.modelAvailable, isFalse);
    expect(availability.modelName, isNull);
    expect(availability.reason, contains('未接入'));
  });

  test('模板文案：已知代号有中文名，空代号是自动探测，未知代号原样回', () {
    expect(aiSourceTemplateLabel('apple_cms_v10'), '苹果 CMS JSON');
    expect(aiSourceTemplateLabel('tvbox_api'), 'TVBox 共享接口');
    expect(aiSourceTemplateLabel('generic_html'), '通用网页嗅探');
    expect(aiSourceTemplateLabel(''), '自动探测');
    expect(
      aiSourceTemplateLabel('some_future_template'),
      'some_future_template',
    );
  });

  test('改源范围：只支持 Python 源，内置 py 站也不进改源列表', () {
    expect(aiSourceCanModify(pyEntry('p1', '站A')), isTrue);
    expect(
      aiSourceCanModify(
        const SourceEntry(id: 'j1', name: '站B', kind: SourceKind.jsImport),
      ),
      isFalse,
    );
    expect(
      aiSourceCanModify(
        const SourceEntry(id: 'm1', name: '站C', kind: SourceKind.customMaccms),
      ),
      isFalse,
    );
    expect(
      aiSourceModifiableEntries([
        pyEntry('p1', '站A'),
        const SourceEntry(
          id: 'p2',
          name: '内置站',
          kind: SourceKind.pyImport,
          extra: {'builtin': true},
        ),
        const SourceEntry(id: 'j1', name: '站B', kind: SourceKind.jsImport),
      ]).map((e) => e.id),
      ['p1'],
    );
  });

  test('改源：非 py 源与空地址直接拒绝，不调生成', () async {
    var called = false;
    Future<OneKeyPyResult> neverCalled(String url, {String name = ''}) async {
      called = true;
      return const OneKeyPyResult(ok: false);
    }

    final nonPy = await modifyAiSource(
      entry: const SourceEntry(id: 'j1', name: '站B', kind: SourceKind.jsImport),
      newUrl: 'https://example.com',
      generate: neverCalled,
    );
    expect(nonPy.ok, isFalse);
    expect(nonPy.message, contains('仅支持 Python 源'));
    expect(called, isFalse);

    final empty = await modifyAiSource(
      entry: pyEntry('p1', '站A'),
      newUrl: '   ',
      generate: neverCalled,
    );
    expect(empty.ok, isFalse);
    expect(empty.message, contains('请先输入新地址'));
    expect(called, isFalse);
  });

  test('改源：生成回来的站号与旧站相同即就地更新', () async {
    Future<OneKeyPyResult> fake(String url, {String name = ''}) async {
      expect(url, 'https://new.example.com');
      expect(name, '站A');
      return const OneKeyPyResult(
        ok: true,
        siteName: '站A',
        templateId: 'generic_html',
        entryId: 'p1',
        message: '已更新同名站',
      );
    }

    final result = await modifyAiSource(
      entry: pyEntry('p1', '站A'),
      newUrl: 'https://new.example.com',
      generate: fake,
    );
    expect(result.ok, isTrue);
    expect(result.updatedInPlace, isTrue);
    expect(result.entryId, 'p1');
    expect(result.templateId, 'generic_html');
    expect(result.message, contains('就地更新'));
  });

  test('改源：生成出不同名新站时旧站不动，如实上报', () async {
    Future<OneKeyPyResult> fake(String url, {String name = ''}) async {
      return const OneKeyPyResult(
        ok: true,
        siteName: '新站名',
        templateId: 'apple_cms_v10',
        entryId: 'p99',
        message: '已生成并导入',
      );
    }

    final result = await modifyAiSource(
      entry: pyEntry('p1', '站A'),
      newUrl: 'https://other.example.com',
      generate: fake,
    );
    expect(result.ok, isTrue);
    expect(result.updatedInPlace, isFalse);
    expect(result.message, contains('旧站'));
    expect(result.message, contains('未动'));
  });

  test('改源：生成失败时原样透传失败原因', () async {
    Future<OneKeyPyResult> fake(String url, {String name = ''}) async {
      return const OneKeyPyResult(ok: false, message: '生成失败：探测超时');
    }

    final result = await modifyAiSource(
      entry: pyEntry('p1', '站A'),
      newUrl: 'https://down.example.com',
      generate: fake,
    );
    expect(result.ok, isFalse);
    expect(result.message, '生成失败：探测超时');
  });
}
