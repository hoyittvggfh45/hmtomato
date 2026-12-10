import 'dart:async';

import 'package:flutter/material.dart';

import '../services/content_filter.dart';

/// 内容过滤管理页（设置→内容→内容过滤）：关键词/番号前缀/女优
/// 黑名单（逗号或换行分隔）、最短时长、已看隐藏、弱化模式。
/// 保存即时生效（列表监听配置重绘）。
class ContentFilterPage extends StatefulWidget {
  const ContentFilterPage({super.key});

  @override
  State<ContentFilterPage> createState() => _ContentFilterPageState();
}

class _ContentFilterPageState extends State<ContentFilterPage> {
  late ContentFilterConfig _config;
  late final TextEditingController _keywords;
  late final TextEditingController _prefixes;
  late final TextEditingController _actresses;
  late final TextEditingController _minDuration;

  @override
  void initState() {
    super.initState();
    unawaited(ContentFilterPreferences.instance.load());
    _config = ContentFilterPreferences.instance.config.value;
    _keywords = TextEditingController(text: _config.keywords.join('\n'));
    _prefixes = TextEditingController(text: _config.codePrefixes.join('\n'));
    _actresses = TextEditingController(text: _config.actresses.join('\n'));
    _minDuration = TextEditingController(
      text: _config.minDurationMinutes > 0
          ? '${_config.minDurationMinutes}'
          : '',
    );
  }

  @override
  void dispose() {
    _keywords.dispose();
    _prefixes.dispose();
    _actresses.dispose();
    _minDuration.dispose();
    super.dispose();
  }

  List<String> _parseList(String text) => [
    for (final part in text.split(RegExp(r'[\n,，、;；]+')))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  void _save() {
    final next = _config.copyWith(
      keywords: _parseList(_keywords.text),
      codePrefixes: _parseList(_prefixes.text),
      actresses: _parseList(_actresses.text),
      minDurationMinutes: int.tryParse(_minDuration.text.trim()) ?? 0,
    );
    setState(() => _config = next);
    unawaited(ContentFilterPreferences.instance.set(next));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('内容过滤已保存，列表即时生效')));
  }

  void _toggle(ContentFilterConfig next) {
    setState(() => _config = next);
    unawaited(ContentFilterPreferences.instance.set(next));
  }

  Widget _listField(
    String title,
    String hint,
    TextEditingController controller,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: TextField(
      controller: controller,
      maxLines: 4,
      minLines: 2,
      decoration: InputDecoration(
        labelText: title,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('内容过滤')),
      body: ListView(
        children: [
          SwitchListTile(
            title: const Text('启用内容过滤'),
            subtitle: const Text('关掉全部名单不生效'),
            value: _config.enabled,
            onChanged: (v) => _toggle(_config.copyWith(enabled: v)),
          ),
          SwitchListTile(
            title: const Text('弱化模式'),
            subtitle: const Text('命中不隐藏，卡片半透明灰度保留占位'),
            value: _config.weaken,
            onChanged: (v) => _toggle(_config.copyWith(weaken: v)),
          ),
          SwitchListTile(
            title: const Text('已看隐藏'),
            subtitle: const Text('历史里看过的条目不再出现在列表'),
            value: _config.hideWatched,
            onChanged: (v) => _toggle(_config.copyWith(hideWatched: v)),
          ),
          _listField('关键词黑名单', '一行一个，标题/分类/备注含即命中', _keywords),
          _listField('番号前缀黑名单', '一行一个，如 FC2、SIRO 整厂牌屏蔽', _prefixes),
          _listField('女优黑名单', '一行一个，简繁日异体字自动归一匹配', _actresses),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: TextField(
              controller: _minDuration,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '最短时长（分钟）',
                hintText: '空或 0 不限，时长解析不到不误伤',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton(onPressed: _save, child: const Text('保存名单')),
          ),
        ],
      ),
    );
  }
}
