import 'onekey_py_service.dart';
import 'source_registry.dart';

/// AI 写源 / 改源（设置 → 站源 → AI 写源 / 改源）。
///
/// 诚实口径：壳内没有接入任何 AI 模型——不编造模型名、不设模型
/// 选择、不填密钥、不调任何模型接口。生成走已有的写源能力
/// [OneKeyPyService]：域名模板精确匹配 → CMS 特征探测 →
/// 通用网页嗅探，生成完自动导进站源管理。
/// 本文件只放可单测的纯逻辑与改源编排；页面见 ai_source_page.dart。

/// 壳内 AI 模型接入状态：当前恒为“未接入”。
class AiSourceAvailability {
  const AiSourceAvailability({
    required this.modelAvailable,
    this.modelName,
    required this.reason,
  });

  /// 壳内未接入 AI 模型，生成走已有模板探测，不调用任何模型。
  static const unconfigured = AiSourceAvailability(
    modelAvailable: false,
    reason: '壳内未接入 AI 模型，生成走已有模板探测，不调用任何模型。',
  );

  final bool modelAvailable;

  /// 已接入的模型名；未接入时为 null——不编造。
  final String? modelName;
  final String reason;
}

/// 模板代号 → 中文名（与一键写PY页同款文案，单点维护）。
String aiSourceTemplateLabel(String templateId) {
  return switch (templateId) {
    'apple_cms_v10' => '苹果 CMS JSON',
    'tvbox_api' => 'TVBox 共享接口',
    'maccms_html' => 'MacCMS 网页',
    'wordpress' => 'WordPress',
    'nextjs' => 'Next.js',
    'generic_html' => '通用网页嗅探',
    _ => templateId.isEmpty ? '自动探测' : templateId,
  };
}

/// 改源只支持 Python 源：只有 py 站有就地更新接口
/// （[SourceRegistry.updatePyImportContent]，站号不变）。
/// 其余类型请在站源管理里删除后重新导入。
bool aiSourceCanModify(SourceEntry entry) => entry.kind == SourceKind.pyImport;

/// 可改源的已登记站：Python 导入站（不含内置）。
List<SourceEntry> aiSourceModifiableEntries(List<SourceEntry> custom) {
  return custom
      .where(
        (entry) =>
            entry.kind == SourceKind.pyImport && entry.extra['builtin'] != true,
      )
      .toList();
}

/// 改源生成函数（生产走 [OneKeyPyService.generate]，测试注入假件）。
typedef AiSourceGenerateFn =
    Future<OneKeyPyResult> Function(String url, {String name});

/// 改源结果：[updatedInPlace] 为真表示旧站已就地更新（站号不变）；
/// 为假表示生成了新站（生成出的站名与旧站名不同），旧站未动，
/// 用户可在站源管理里删除旧站。
class AiSourceModifyResult {
  const AiSourceModifyResult({
    required this.ok,
    required this.updatedInPlace,
    this.entryId = '',
    this.siteName = '',
    this.templateId = '',
    this.message = '',
  });

  final bool ok;
  final bool updatedInPlace;
  final String entryId;
  final String siteName;
  final String templateId;
  final String message;
}

/// 改源编排：选一个已登记的 Python 源 → 新地址重新探测生成 →
/// 同名即就地更新，不同名则落为新站（旧站不动，如实上报）。
Future<AiSourceModifyResult> modifyAiSource({
  required SourceEntry entry,
  required String newUrl,
  required AiSourceGenerateFn generate,
}) async {
  if (!aiSourceCanModify(entry)) {
    return const AiSourceModifyResult(
      ok: false,
      updatedInPlace: false,
      message: '改源仅支持 Python 源，其他类型请在站源管理里删除后重新导入',
    );
  }
  final url = newUrl.trim();
  if (url.isEmpty) {
    return const AiSourceModifyResult(
      ok: false,
      updatedInPlace: false,
      message: '请先输入新地址',
    );
  }
  final result = await generate(url, name: entry.name);
  if (!result.ok) {
    return AiSourceModifyResult(
      ok: false,
      updatedInPlace: false,
      message: result.message,
    );
  }
  final updatedInPlace = result.entryId == entry.id;
  return AiSourceModifyResult(
    ok: true,
    updatedInPlace: updatedInPlace,
    entryId: result.entryId,
    siteName: result.siteName,
    templateId: result.templateId,
    message: updatedInPlace
        ? '已就地更新：${result.siteName}'
        : '已生成新站：${result.siteName}，旧站 ${entry.name} 未动，'
              '可在站源管理里删除旧站',
  );
}
