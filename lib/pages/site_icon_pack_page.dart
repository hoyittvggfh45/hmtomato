import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:image_picker/image_picker.dart';

import '../services/site_icon_pack.dart';
import '../services/source_icon_store.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/site_icon_badge.dart';

/// 设置 → 站源 → 源图标包：徽章包切换、整包下载、单站自定义图标。
///
/// - 内置包手动切换：`默认`（规则 icon / favicon 联网取）与
///   `新版徽章`（本地渐变 + 首字，零联网）；
/// - 整包下载：给一个图标包清单地址（JSON），整包下载到本地，之后
///   渲染只读本地文件，不再每次联网取图标；
/// - 单站自定义图标：相册选图或 URL 导入（下载到本地登记），优先
///   于图标包；清掉即回落。
class SiteIconPackPage extends StatefulWidget {
  const SiteIconPackPage({super.key});

  @override
  State<SiteIconPackPage> createState() => _SiteIconPackPageState();
}

class _SiteIconPackPageState extends State<SiteIconPackPage> {
  final _packUrlController = TextEditingController();
  final _siteKeyController = TextEditingController();
  final _iconUrlController = TextEditingController();
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    await SiteIconPackService.instance.load();
    await SourceIconStore.instance.load();
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _packUrlController.dispose();
    _siteKeyController.dispose();
    _iconUrlController.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _downloadPack() async {
    final url = _packUrlController.text.trim();
    if (url.isEmpty) {
      _snack('先填图标包地址');
      return;
    }
    setState(() => _busy = true);
    try {
      final pack = await SiteIconPackService.instance.downloadPack(url);
      if (pack == null) {
        _snack('图标包下载失败：清单拉不到，或里面没有可用图标');
        return;
      }
      await SiteIconPackService.instance.setActivePack('downloaded');
      _snack('已下载「${pack.name}」，${pack.icons.length} 个图标已存本地');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromGallery() async {
    final siteKey = _siteKeyController.text.trim();
    if (siteKey.isEmpty) {
      _snack('先填站点键');
      return;
    }
    XFile? file;
    try {
      file = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (e) {
      _snack('选图失败：$e');
      return;
    }
    if (file == null) return;
    final saved = await SourceIconStore.instance.importFromFile(
      siteKey,
      file.path,
    );
    _snack(
      saved == null
          ? '图标导入失败：只认 jpg / png / webp / gif / ico'
          : '已给「$siteKey」换上自定义图标',
    );
  }

  Future<void> _importFromUrl() async {
    final siteKey = _siteKeyController.text.trim();
    final url = _iconUrlController.text.trim();
    if (siteKey.isEmpty || url.isEmpty) {
      _snack('站点键和图片地址都要填');
      return;
    }
    setState(() => _busy = true);
    try {
      final saved = await SourceIconStore.instance.importFromUrl(siteKey, url);
      _snack(
        saved == null ? 'URL 导入失败：地址打不开，或不是图片' : '已给「$siteKey」换上自定义图标（已存本地）',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = SiteIconPackService.instance;
    final downloaded = service.downloadedPack;
    return SettingsScaffold(
      title: '源图标包',
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: [
                SettingsGroupCard(
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: Text(
                        '图标包',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        '下载包与新版徽章都在本地画，不每次联网取图标',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                    ValueListenableBuilder<String>(
                      valueListenable: service.activePackId,
                      builder: (context, active, _) {
                        final packs = <({String id, String name, String sub})>[
                          (
                            id: SiteIconPackService.builtinDefaultId,
                            name: '默认',
                            sub: '规则 icon / favicon，取不到回首字',
                          ),
                          (
                            id: SiteIconPackService.builtinBadgeV2Id,
                            name: '新版徽章',
                            sub: '内置：本地渐变 + 首字，零联网',
                          ),
                          if (downloaded != null)
                            (
                              id: 'downloaded',
                              name: downloaded.name,
                              sub: '已下载到本地：${downloaded.icons.length} 个图标',
                            ),
                        ];
                        return Column(
                          children: [
                            for (final pack in packs)
                              RadioListTile<String>(
                                key: ValueKey('site-icon-pack-${pack.id}'),
                                title: Text(pack.name),
                                subtitle: Text(pack.sub),
                                value: pack.id,
                                groupValue: active,
                                onChanged: (value) {
                                  if (value != null) {
                                    unawaited(service.setActivePack(value));
                                  }
                                },
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SettingsGroupCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: TextField(
                        key: const ValueKey('site-icon-pack-url-field'),
                        controller: _packUrlController,
                        decoration: const InputDecoration(
                          labelText: '图标包地址',
                          hintText: 'https://…/icons.json',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    SettingsRow(
                      icon: LucideIcons.download,
                      title: '下载图标包到本地',
                      subtitle: '清单里的图标逐个存本地，之后不联网',
                      trailing: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : null,
                      onTap: () => unawaited(_downloadPack()),
                    ),
                    if (downloaded != null)
                      SettingsRow(
                        icon: LucideIcons.trash,
                        title: '删除已下载包',
                        subtitle: '删登记，不删已换的单站自定义图标',
                        onTap: () async {
                          await service.clearDownloadedPack();
                          setState(() {});
                          _snack('已删除下载包，已切回默认');
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                SettingsGroupCard(
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: Text(
                        '单站自定义图标',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        '站点键见站源管理里的站 id（如 host:example.com）；导入后只存本地',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: TextField(
                        key: const ValueKey('site-icon-site-key-field'),
                        controller: _siteKeyController,
                        decoration: const InputDecoration(
                          labelText: '站点键',
                          hintText: 'host:example.com 或 id:xxx',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: TextField(
                        key: const ValueKey('site-icon-url-field'),
                        controller: _iconUrlController,
                        decoration: const InputDecoration(
                          labelText: '图片地址（URL 导入）',
                          hintText: 'https://…/icon.png',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    SettingsRow(
                      icon: LucideIcons.image,
                      title: '从相册选图',
                      subtitle: '复制进本地登记',
                      onTap: () => unawaited(_importFromGallery()),
                    ),
                    SettingsRow(
                      icon: LucideIcons.link,
                      title: '从 URL 导入',
                      subtitle: '下载到本地登记，之后不联网',
                      onTap: () => unawaited(_importFromUrl()),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable: SourceIconStore.instance.version,
                      builder: (context, _, _) {
                        final customs = SourceIconStore.instance.allCustomIcons;
                        if (customs.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.fromLTRB(16, 8, 16, 14),
                            child: Text(
                              '还没有自定义图标',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                              ),
                            ),
                          );
                        }
                        return Column(
                          children: [
                            for (final entry in customs.entries)
                              ListTile(
                                key: ValueKey('site-icon-custom-${entry.key}'),
                                leading: SizedBox(
                                  width: 36,
                                  height: 36,
                                  child: SiteIconBadge(
                                    siteKey: entry.key,
                                    name: entry.key,
                                    fallback: const SizedBox.shrink(),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                title: Text(
                                  entry.key,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  key: ValueKey(
                                    'site-icon-custom-clear-${entry.key}',
                                  ),
                                  tooltip: '清除',
                                  icon: const Icon(LucideIcons.x, size: 18),
                                  onPressed: () async {
                                    await SourceIconStore.instance
                                        .clearCustomIcon(entry.key);
                                  },
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}
