import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/poster_video_source_preferences.dart';
import '../tmdb/tmdb_config.dart';
import '../widgets/settings/settings_widgets.dart';

/// 设置 → 账号 → TMDB：TMDB key 与海报视频来源。
///
/// key 与网盘刮削共用同一支配置（`moyi_tmdb_api_key`，用户自填优先、
/// 内置 key 池兜底）；「海报视频来源」切详情页资源预览取哪家数据——
/// TMDB 刮削，或 B站搜索（封面、简介、BV 预告页）。成人与番号内容
/// 两路都不查。
class TmdbSettingsPage extends StatefulWidget {
  const TmdbSettingsPage({super.key});

  @override
  State<TmdbSettingsPage> createState() => _TmdbSettingsPageState();
}

class _TmdbSettingsPageState extends State<TmdbSettingsPage> {
  final _keyController = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  TmdbConfig _config = const TmdbConfig();
  PosterVideoSource _source = PosterVideoSource.tmdb;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final config = await TmdbConfig.load();
    await PosterVideoSourcePreferences.instance.load();
    if (!mounted) return;
    setState(() {
      _config = config;
      _keyController.text = config.apiKey;
      _source = PosterVideoSourcePreferences.instance.source.value;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _saveKey() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      _config = _config.copyWith(apiKey: _keyController.text.trim());
      await _config.save();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('TMDB key 已保存')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('TMDB key 保存失败')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setSource(PosterVideoSource value) async {
    setState(() => _source = value);
    await PosterVideoSourcePreferences.instance.setSource(value);
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: 'TMDB',
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: [
                SettingsGroupCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: TextField(
                        key: const ValueKey('tmdb-settings-key-field'),
                        controller: _keyController,
                        decoration: const InputDecoration(
                          labelText: 'TMDB key',
                          hintText: '不填走内置 key 池兜底',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    SettingsRow(
                      icon: LucideIcons.key_round,
                      title: '保存 key',
                      subtitle: '与网盘刮削共用同一支配置',
                      trailing: _saving
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : null,
                      onTap: () => unawaited(_saveKey()),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SettingsGroupCard(
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: Text(
                        '海报视频来源',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        '详情页资源预览（海报、简介、预告）取哪家数据',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                    for (final option in PosterVideoSource.values)
                      RadioListTile<PosterVideoSource>(
                        key: ValueKey('tmdb-poster-source-${option.name}'),
                        title: Text(
                          option == PosterVideoSource.tmdb ? 'TMDB' : 'B站',
                        ),
                        subtitle: Text(
                          option == PosterVideoSource.tmdb
                              ? 'TMDB 刮削海报、评分、简介与集剧照'
                              : 'B站搜索封面、简介与 BV 预告页',
                        ),
                        value: option,
                        groupValue: _source,
                        onChanged: (value) {
                          if (value != null) unawaited(_setSource(value));
                        },
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}
