import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/ai_source_options.dart';
import '../services/onekey_py_service.dart';
import '../services/source_registry.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/xp/xp_window_kit.dart';
import 'onekey_py_page.dart';
import 'source_management_page.dart';

/// 设置 → 站源 → AI 写源 / 改源：壳内入口，调已有写源能力。
///
/// 写源：跳一键写PY（域名模板匹配 → CMS 特征探测 → 通用网页嗅探，
/// 生成完自动导进站源管理）。
/// 改源：选一个已登记的 Python 源，用新地址重新探测生成；同名站
/// 就地更新（站号不变），不同名则落为新站、旧站不动。
/// 壳内未接入任何 AI 模型：本页不设模型选择、不填密钥、不调模型
/// 接口（见 [AiSourceAvailability.unconfigured]）。
class AiSourcePage extends StatefulWidget {
  const AiSourcePage({
    super.key,
    this.entriesLoader,
    this.generate,
    this.matchTemplate,
  });

  /// 可改源列表来源；缺省读登记表（测试注入假件）。
  final Future<List<SourceEntry>> Function()? entriesLoader;

  /// 改源生成函数；缺省走一键写PY（测试注入假件）。
  final AiSourceGenerateFn? generate;

  /// 域名模板匹配；缺省走一键写PY模板库（测试注入假件）。
  final Future<String?> Function(String url)? matchTemplate;

  @override
  State<AiSourcePage> createState() => _AiSourcePageState();
}

class _AiSourcePageState extends State<AiSourcePage> {
  bool _modifyMode = false;
  bool _loadingEntries = false;
  List<SourceEntry> _entries = [];
  String? _selectedId;
  final _urlController = TextEditingController();
  bool _generating = false;
  String? _matchedTemplate;
  AiSourceModifyResult? _result;

  @override
  void initState() {
    super.initState();
    _loadEntries();
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<List<SourceEntry>> _defaultEntriesLoader() async {
    await SourceRegistry.instance.load();
    return aiSourceModifiableEntries(SourceRegistry.instance.custom);
  }

  Future<void> _loadEntries() async {
    setState(() => _loadingEntries = true);
    final entries = await (widget.entriesLoader ?? _defaultEntriesLoader)();
    if (!mounted) return;
    setState(() {
      _loadingEntries = false;
      _entries = entries;
      _selectedId = entries.isEmpty ? null : entries.first.id;
    });
  }

  SourceEntry? get _selected {
    final id = _selectedId;
    if (id == null) return null;
    for (final entry in _entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  Future<void> _modify() async {
    final entry = _selected;
    if (entry == null) return;
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      setState(
        () => _result = const AiSourceModifyResult(
          ok: false,
          updatedInPlace: false,
          message: '请先输入新地址',
        ),
      );
      return;
    }
    setState(() {
      _generating = true;
      _result = null;
      _matchedTemplate = null;
    });
    final match =
        widget.matchTemplate ?? OneKeyPyService.instance.matchDomainTemplate;
    final matched = await match(url);
    if (!mounted) return;
    setState(() => _matchedTemplate = matched);
    final generate = widget.generate ?? OneKeyPyService.instance.generate;
    final result = await modifyAiSource(
      entry: entry,
      newUrl: url,
      generate: generate,
    );
    if (!mounted) return;
    setState(() {
      _generating = false;
      _result = result;
    });
  }

  InputDecoration _moyiField({required String labelText, String? hintText}) =>
      InputDecoration(
        labelText: labelText,
        hintText: hintText,
        labelStyle: TextStyle(color: moyiMutedOnDark),
        hintStyle: TextStyle(color: moyiMutedOnDark),
        filled: true,
        fillColor: moyiDarkCardFill,
        border: OutlineInputBorder(
          borderSide: BorderSide(color: moyiDarkCardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: moyiDarkCardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: moyiGold, width: 1.5),
        ),
      );

  @override
  Widget build(BuildContext context) {
    const availability = AiSourceAvailability.unconfigured;
    final result = _result;
    return MoyiPageBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('AI 写源 / 改源'),
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          foregroundColor: Colors.white,
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              key: const ValueKey('ai-source-availability'),
              color: moyiDarkCardFill,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: moyiDarkCardBorder),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          LucideIcons.circle_alert,
                          color: moyiGold,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            '壳内未接入 AI 模型',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      availability.reason,
                      style: TextStyle(color: moyiBodyOnDark),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('ai-source-mode-write'),
                    onPressed: _modifyMode
                        ? () => setState(() => _modifyMode = false)
                        : null,
                    child: const Text('写源'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('ai-source-mode-modify'),
                    onPressed: _modifyMode
                        ? null
                        : () => setState(() => _modifyMode = true),
                    child: const Text('改源'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (!_modifyMode) ...[
              Text(
                '写新源走一键写PY：输网址，域名模板匹配 → CMS 特征探测 → '
                '通用网页嗅探，生成完自动导进站源管理。',
                style: TextStyle(color: moyiBodyOnDark),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('ai-source-goto-onekey'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const OneKeyPyPage()),
                  );
                },
                icon: const Icon(LucideIcons.wand_sparkles),
                label: const Text('去一键写PY写新源'),
              ),
            ] else ...[
              if (_loadingEntries)
                const Center(child: CircularProgressIndicator())
              else if (_entries.isEmpty)
                Text(
                  '暂无 Python 源可改，先去一键写PY写一个。',
                  style: TextStyle(color: moyiBodyOnDark),
                )
              else ...[
                DropdownButton<String>(
                  key: const ValueKey('ai-source-modify-entry'),
                  value: _selectedId,
                  isExpanded: true,
                  dropdownColor: XpPalette.beige,
                  items: [
                    for (final entry in _entries)
                      DropdownMenuItem(
                        value: entry.id,
                        child: Text(entry.name),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _selectedId = value;
                        _result = null;
                        _matchedTemplate = null;
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('ai-source-modify-url'),
                  controller: _urlController,
                  style: const TextStyle(color: Colors.white),
                  decoration: _moyiField(
                    labelText: '新地址',
                    hintText: '例如 https://example.com',
                  ),
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _modify(),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const ValueKey('ai-source-modify-submit'),
                  onPressed: _generating ? null : _modify,
                  icon: _generating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(LucideIcons.wand_sparkles),
                  label: Text(_generating ? '正在探测生成…' : '改源并更新'),
                ),
                if (_matchedTemplate != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    '域名已匹配模板：${aiSourceTemplateLabel(_matchedTemplate!)}',
                    style: TextStyle(color: moyiBodyOnDark),
                  ),
                ],
                if (result != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    color: moyiDarkCardFill,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: moyiDarkCardBorder),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                result.ok
                                    ? LucideIcons.circle_check
                                    : LucideIcons.circle_alert,
                                color: result.ok ? Colors.green : Colors.red,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  result.ok ? result.message : '改源失败',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (result.ok) ...[
                            const SizedBox(height: 8),
                            Text(
                              '站名：${result.siteName}',
                              style: TextStyle(color: moyiBodyOnDark),
                            ),
                            Text(
                              '匹配模板：${aiSourceTemplateLabel(result.templateId)}',
                              style: TextStyle(color: moyiBodyOnDark),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const SourceManagementPage(),
                                  ),
                                );
                              },
                              icon: const Icon(LucideIcons.list),
                              label: const Text('去站源管理查看'),
                            ),
                          ] else ...[
                            const SizedBox(height: 8),
                            Text(
                              result.message,
                              style: TextStyle(color: moyiBodyOnDark),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              Text(
                '说明：改源仅支持 Python 源（可就地更新，站号不变）；'
                'JS / Jar / XBPQ / MacCMS 源请在站源管理里删除后重新导入。'
                '生成与一键写PY同一条能力：先按域名匹配已知站模板，'
                '匹配不上再按苹果 CMS → TVBox 接口 → MacCMS → '
                'WordPress → Next.js 的顺序探测，都没中走通用网页嗅探。',
                style: TextStyle(color: moyiBodyOnDark),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
