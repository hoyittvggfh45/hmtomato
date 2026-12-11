import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../hiker/haikuo_backup_import.dart';
import '../hiker/haikuo_clipboard.dart';
import '../hiker/haikuo_codec.dart';
import '../hiker/haikuo_program.dart';
import '../hiker/haikuo_store.dart';
import '../hiker/hiker_sites.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../actress/all_files_access_prompt.dart';
import '../services/file_text_picker.dart';
import '../services/js_interface_install.dart';
import '../services/local_file_import.dart';
import '../services/source_registry.dart';
import '../services/sql_text_stream.dart' show importFailureZh;

import 'package:fqapp/widgets/hiker_import_progress_dialog.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

/// 切站弹窗 + 钮的导入分流（2026-11-29 用户令，照魔蚁站点列表
/// 同位钮的形态）：点 + 先关切站弹窗 → 本框选路（本地多选 /
/// 远程配置）→ 导完由调用方重开切站弹窗、落到新站所在区并
/// 滚动定位。全程不跳任何管理页。
///
/// 机器全是现行已有件，不另造解析器：
/// - 本地多选走 [LocalFileImportService]（与站源管理页「批量
///   导入本地文件」同一条链：按扩展名 + 内容嗅探分流到登记表
///   既有解析器、逐个登记、单个失败不中断、最后汇总）；
/// - 远程配置走登记表的 TVBox 配置导入器：地址 →
///   [SourceRegistry.addRemoteJson]（拉取后按站整批展开），
///   本地文件 → [SourceRegistry.addLocalTvboxConfig]（同一套
///   展开循环，来源换成文件文本）。
/// 失败一律给中文原因（[importFailureZh] 清洗），不露英文原文。

/// 一次导入流的结果：新登记的站 id（按登记顺序）。
/// 调用方拿它在重算的弹窗条目表里找第一个命中的站，落区定位。
class SiteImportFlowResult {
  const SiteImportFlowResult(this.importedSiteIds);

  final List<String> importedSiteIds;

  bool get hasImported => importedSiteIds.isNotEmpty;
}

/// 只走导入海阔规则一路：直接弹「导入海阔规则」子选框（选文件 /
/// 粘贴口令 / 填链接），不经过「导入站点」分流框。只在「小程序」
/// 页签的「＋」调用点用——用户令：小程序页签的导入口不要带
/// 影视区站点列表那套（导入本地文件、绑定文件夹批量导入、
/// 添加远程配置只留在影视区那边）。
Future<SiteImportFlowResult> runHikerOnlyImportFlow(
  BuildContext context, {
  HaikuoStore? storeOverride,
}) {
  return _importHikerFlow(context, storeOverride: storeOverride);
}

/// 跑完整条分流：分流框 → 本地多选或远程配置（含各自的进度 /
/// 汇总 / 成功提示框）。用户取消或没导成任何站时返回空结果。
/// [includeHikerRoute] 只在影视区站点列表调用点传 true：分流框多出
/// 「导入海阔规则」一路（文件/口令/链接），导完的海阔规则 id 带
/// `hiker:` 前缀回给调用方在小程序页签里刷新；其余区不传、行为不变。
/// 「小程序」页签的「＋」不走这里，走 [runHikerOnlyImportFlow]。
Future<SiteImportFlowResult> runSiteImportFlow(
  BuildContext context, {
  bool includeHikerRoute = false,
  HaikuoStore? haikuoStoreOverride,
}) async {
  final route = await showDialog<String>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      key: const ValueKey('site-import-route-dialog'),
      title: const Text(
        '导入站点',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const ValueKey('site-import-route-local'),
            leading: Icon(Icons.folder_open, color: XpPalette.iconAccent),
            title: const Text('导入本地文件', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '从手机里选 .py/.json/.html 文件，可多选批量导入',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'local'),
          ),
          ListTile(
            key: const ValueKey('site-import-route-pyfolder'),
            leading: Icon(
              Icons.folder_copy_outlined,
              color: XpPalette.iconAccent,
            ),
            title: const Text('绑定文件夹批量导入', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '扫描绑定文件夹里的 .py 批量注册站点，同名替换（默认 $kDefaultPyFolderPath）',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'pyfolder'),
          ),
          if (includeHikerRoute)
            ListTile(
              key: const ValueKey('site-import-route-hiker'),
              leading: Icon(Icons.waves_outlined, color: XpPalette.iconAccent),
              title: const Text('导入海阔规则', style: TextStyle(fontSize: 15)),
              subtitle: const Text(
                '海阔小程序规则：选文件、粘贴口令或填链接，导入后进「小程序」页签',
                style: TextStyle(fontSize: 12),
              ),
              onTap: () => Navigator.pop(dialogContext, 'hiker'),
            ),
          ListTile(
            key: const ValueKey('site-import-route-remote'),
            leading: Icon(
              Icons.cloud_download_outlined,
              color: XpPalette.iconAccent,
            ),
            title: const Text('添加远程配置', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '填 TVBox 配置或猫源 js 地址，也能选本地文件',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'remote'),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('site-import-route-cancel'),
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (route == null || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  if (route == 'local') return _importLocalFilesFlow(context);
  if (route == 'pyfolder') return _importPyFolderFlow(context);
  if (route == 'hiker') {
    return _importHikerFlow(context, storeOverride: haikuoStoreOverride);
  }
  return _importRemoteConfigFlow(context);
}

/// 海阔规则支路：子选（选文件 / 粘贴口令 / 填链接）→ 海阔仓库
/// 同一条导入链 → 汇总框。导成的站 id 带 `hiker:` 前缀返回，
/// 调用方重开弹窗时落插件区定位。storeOverride 仅测试注入用。
Future<SiteImportFlowResult> _importHikerFlow(
  BuildContext context, {
  HaikuoStore? storeOverride,
}) async {
  final store = storeOverride ?? haikuoStore;
  final sub = await showDialog<String>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      key: const ValueKey('hiker-import-route-dialog'),
      title: const Text(
        '导入海阔规则',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const ValueKey('hiker-import-route-file'),
            leading: Icon(Icons.folder_open, color: XpPalette.iconAccent),
            title: const Text('选文件', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '规则 JSON / 口令文本 / zip 备份包 / hiker_*.db 数据库',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'file'),
          ),
          ListTile(
            key: const ValueKey('hiker-import-route-code'),
            leading: Icon(Icons.content_paste, color: XpPalette.iconAccent),
            title: const Text('粘贴口令', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '海阔 ￥ 口令、rule:// 或规则 JSON 文本',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'code'),
          ),
          ListTile(
            key: const ValueKey('hiker-import-route-url'),
            leading: Icon(Icons.link, color: XpPalette.iconAccent),
            title: const Text('填链接', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '规则文件的 http(s) 地址',
              style: TextStyle(fontSize: 12),
            ),
            onTap: () => Navigator.pop(dialogContext, 'url'),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('hiker-import-route-cancel'),
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (sub == null || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  final importedIds = <String>[];
  final failures = <String>[];
  final replacedNames = <String>[];
  final batchSummaries = <String>[];
  var importedCount = 0;

  void collect(HaikuoImportResult result) {
    importedCount += result.total;
    for (final program in [...result.added, ...result.updated]) {
      importedIds.add(hikerSiteIdOf(program));
    }
    replacedNames.addAll(result.replacedNames);
    failures.addAll(result.notes);
  }

  void collectBatch(HaikuoBatchImportReport report) {
    importedCount += report.importedPrograms.length;
    for (final program in report.importedPrograms) {
      importedIds.add(hikerSiteIdOf(program));
    }
    replacedNames.addAll(report.replacedNames);
    batchSummaries.add(report.summaryText);
  }

  try {
    switch (sub) {
      case 'file':
        // 选文件不过滤类型：`.db` 在安卓 MIME 表里没有对应项，按扩展名
        // 过滤会让备份库整片灰掉、根本选不中；也不在这里读字节，
        // 一百多 MB 的备份包一读就闪退（只回路径，下面流式导入）。
        final picked = await pickRawFiles(label: '海阔规则 / 备份包');
        if (picked.isEmpty) break;
        final progress = ValueNotifier<HikerImportProgress>(
          const HikerImportProgress(),
        );
        var cancelRequested = false;
        final navigator = Navigator.of(context);
        unawaited(
          showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => HikerImportProgressDialog(
              progress: progress,
              fileName: picked.length == 1 ? picked.first.name : null,
              onCancel: () {
                cancelRequested = true;
                progress.value = progress.value.copyWith(
                  stage: '正在取消…',
                  cancelling: true,
                );
              },
            ),
          ),
        );
        final importer = HaikuoBackupImporter(store: store);
        try {
          for (final file in picked) {
            if (cancelRequested) break;
            try {
              final result = await importer.importPath(
                file.path,
                origin: '文件：${file.name}',
                onProgress: (stage, done, total) {
                  progress.value = progress.value.copyWith(
                    stage: stage,
                    done: done,
                    total: total,
                  );
                },
                cancelled: () => cancelRequested,
              );
              collect(result);
            } on HaikuoImportCancelled {
              cancelRequested = true;
            } on HaikuoFormatException catch (e) {
              // 整文件解析不成时再试成段口令批量：文本里有多条口令
              // （小程序：名称＋口令成段）就逐条导，一条失败不挡其余。
              var handled = false;
              try {
                final size = await File(file.path).length();
                if (size <= 8 * 1024 * 1024) {
                  final bytes = await File(file.path).readAsBytes();
                  final candidates = HaikuoClipboardScan.extract(
                    HaikuoCodec.decodeText(bytes),
                  );
                  if (candidates.isNotEmpty) {
                    collectBatch(
                      await importHaikuoCandidates(
                        store,
                        candidates,
                        origin: '文件',
                      ),
                    );
                    handled = true;
                  }
                }
              } catch (_) {
                // 读不动就当整文件导入失败处理
              }
              if (!handled) failures.add('「${file.name}」${e.message}');
            } catch (e) {
              failures.add('「${file.name}」导入失败');
            }
          }
        } finally {
          navigator.pop();
          progress.dispose();
        }
        if (cancelRequested && importedCount == 0) {
          failures.add('已取消导入');
        }
      case 'code':
        final text = await _promptHikerText(
          context,
          title: '粘贴海阔口令',
          hint: '把 ￥ 口令、rule:// 或规则 JSON 粘贴到这里',
          actionLabel: '导入',
        );
        if (text != null && text.trim().isNotEmpty) {
          // 粘贴里有多条口令（成段格式）时走批量：逐条同名替换、
          // 一条失败不挡其余、完事中文汇总；单条仍走老路整段导入。
          final candidates = HaikuoClipboardScan.extract(text);
          if (candidates.length >= 2) {
            collectBatch(
              await importHaikuoCandidates(store, candidates, origin: '口令'),
            );
          } else {
            collect(await store.importText(text, origin: '口令'));
          }
        }
      case 'url':
        final url = await _promptHikerText(
          context,
          title: '填规则链接',
          hint: 'https://… 规则文件地址',
          actionLabel: '导入',
        );
        if (url != null && url.trim().isNotEmpty) {
          collect(await store.importUrl(url.trim()));
        }
    }
  } on HaikuoFormatException catch (e) {
    failures.add(e.message);
  } catch (_) {
    failures.add('导入失败，请换个文件或口令再试');
  }
  if (!context.mounted) return SiteImportFlowResult(importedIds);
  if (importedCount > 0) {
    await _showImportMessageDialog(
      context,
      '导入完成',
      '已导入 $importedCount 个小程序规则，在「小程序」页签里'
          '${replacedNames.isEmpty || batchSummaries.isNotEmpty ? '' : '\n已替换同名规则 ${replacedNames.join('、')}'}'
          '${batchSummaries.isEmpty ? '' : '\n${batchSummaries.join('\n')}'}'
          '${failures.isEmpty ? '' : '\n另有 ${failures.length} 条没导成：${failures.first}'}',
    );
  } else if (batchSummaries.isNotEmpty) {
    await _showImportMessageDialog(context, '没导成', batchSummaries.join('\n'));
  } else if (failures.isNotEmpty) {
    await _showImportMessageDialog(context, '没导成', failures.first);
  }
  return SiteImportFlowResult(importedIds);
}

/// 口令/链接共用的单行（口令多行）输入框：确认回文本、取消回 null。
Future<String?> _promptHikerText(
  BuildContext context, {
  required String title,
  required String hint,
  required String actionLabel,
}) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      key: const ValueKey('hiker-import-text-dialog'),
      title: Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: TextField(
        key: const ValueKey('hiker-import-text-field'),
        controller: controller,
        maxLines: 5,
        minLines: 1,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(fontSize: 13),
          border: const OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('hiker-import-text-cancel'),
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('hiker-import-text-ok'),
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child: Text(actionLabel),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
}

/// 本地多选支路：选文件（多选）→ 进度框（第 i/N 个：文件名）→
/// 逐个登记 → 汇总框（成功/失败计数 + 未成功文件名与原因）。
Future<SiteImportFlowResult> _importLocalFilesFlow(BuildContext context) async {
  List<PickedTextFile> files;
  try {
    files = await pickTextFiles(
      label: '本地源文件',
      extensions: const ['py', 'json', 'html', 'htm', 'js', 'xbpq'],
    );
  } catch (e) {
    if (context.mounted) {
      await _showImportMessageDialog(context, '选文件失败', importFailureZh(e));
    }
    return const SiteImportFlowResult([]);
  }
  if (files.isEmpty || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  final progressLabel = ValueNotifier<String>(
    '正在导入 第 1/${files.length} 个：${files.first.name}',
  );
  final navigator = Navigator.of(context);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => XpAlertDialog(
        key: const ValueKey('site-import-progress-dialog'),
        content: Row(
          children: [
            CircularProgressIndicator(color: XpPalette.iconAccent),
            const SizedBox(width: 16),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: progressLabel,
                builder: (_, label, _) =>
                    Text(label, style: const TextStyle(fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  LocalImportBatchResult batch;
  try {
    batch = await LocalFileImportService.instance.importPickedFiles(
      files,
      onProgress: (index, total, fileName) {
        progressLabel.value = '正在导入 第 ${index + 1}/$total 个：$fileName';
      },
    );
  } finally {
    // 关进度框（它在导航栈顶）。
    navigator.pop();
  }
  if (!context.mounted) return SiteImportFlowResult(batch.importedSiteIds);
  await _showImportMessageDialog(context, '批量导入结果', batch.summaryText);
  return SiteImportFlowResult(batch.importedSiteIds);
}

/// 绑定文件夹支路：路径框（预填上次绑定、默认 MYTV/py）→
/// 扫描 .py 批量导入（进度框第 i/N 个）→ 汇总框。读不到
/// 文件夹时先弹既有全部文件访问权限提醒，再报原因。
Future<SiteImportFlowResult> _importPyFolderFlow(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return const SiteImportFlowResult([]);
  final controller = TextEditingController(
    text: prefs.getString(kPyFolderImportPathKey) ?? kDefaultPyFolderPath,
  );
  final folderPath = await showDialog<String>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      key: const ValueKey('site-import-pyfolder-dialog'),
      title: const Text(
        '绑定文件夹批量导入',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: TextField(
        key: const ValueKey('site-import-pyfolder-path'),
        controller: controller,
        style: const TextStyle(fontSize: 14),
        decoration: const InputDecoration(
          labelText: 'py 文件夹路径',
          hintText: kDefaultPyFolderPath,
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('site-import-pyfolder-cancel'),
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('site-import-pyfolder-ok'),
          onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('导入'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (folderPath == null || folderPath.isEmpty || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  await prefs.setString(kPyFolderImportPathKey, folderPath);
  // 先扫描出文件列表勾选（默认全选，可全选/反选），再导入选中。
  List<String> scanned;
  try {
    scanned = await LocalFileImportService.instance.scanPyFolder(folderPath);
  } catch (e) {
    if (context.mounted && isAllFilesAccessDeniedError(e)) {
      await AllFilesAccessPromptCoordinator.instance.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.externalLibrary,
      );
    }
    if (context.mounted) {
      await _showImportMessageDialog(
        context,
        '导入失败',
        e is StateError ? e.message : importFailureZh(e),
      );
    }
    return const SiteImportFlowResult([]);
  }
  if (!context.mounted) return const SiteImportFlowResult([]);
  final selected = await showDialog<List<String>>(
    context: context,
    builder: (_) => _PyFolderPickDialog(paths: scanned),
  );
  if (selected == null || selected.isEmpty || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  final progressLabel = ValueNotifier<String>('正在导入…');
  final navigator = Navigator.of(context);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => XpAlertDialog(
        key: const ValueKey('site-import-pyfolder-progress'),
        content: Row(
          children: [
            CircularProgressIndicator(color: XpPalette.iconAccent),
            const SizedBox(width: 16),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: progressLabel,
                builder: (_, label, _) =>
                    Text(label, style: const TextStyle(fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  LocalImportBatchResult? batch;
  Object? failure;
  try {
    batch = await LocalFileImportService.instance.importPyFiles(
      selected,
      onProgress: (index, total, fileName) {
        progressLabel.value = '正在导入 第 ${index + 1}/$total 个：$fileName';
      },
    );
  } catch (e) {
    failure = e;
  } finally {
    navigator.pop();
  }
  if (!context.mounted) {
    return SiteImportFlowResult(batch?.importedSiteIds ?? const []);
  }
  if (failure != null) {
    if (isAllFilesAccessDeniedError(failure)) {
      await AllFilesAccessPromptCoordinator.instance.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.externalLibrary,
      );
    }
    if (context.mounted) {
      await _showImportMessageDialog(
        context,
        '导入失败',
        failure is StateError ? failure.message : importFailureZh(failure),
      );
    }
    return const SiteImportFlowResult([]);
  }
  await _showImportMessageDialog(context, '批量导入结果', batch!.summaryText);
  return SiteImportFlowResult(batch.importedSiteIds);
}

/// py 文件列表勾选框：默认全选，全选/反选一键切换，确认回
/// 选中路径列表、取消回 null。
class _PyFolderPickDialog extends StatefulWidget {
  const _PyFolderPickDialog({required this.paths});

  final List<String> paths;

  @override
  State<_PyFolderPickDialog> createState() => _PyFolderPickDialogState();
}

class _PyFolderPickDialogState extends State<_PyFolderPickDialog> {
  late final Set<String> _selected = {...widget.paths};

  @override
  Widget build(BuildContext context) {
    return XpAlertDialog(
      key: const ValueKey('site-import-pyfolder-pick-dialog'),
      title: Text(
        '选择要导入的 py（已选 ${_selected.length}/${widget.paths.length}）',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                TextButton(
                  key: const ValueKey('site-import-pyfolder-select-all'),
                  onPressed: () =>
                      setState(() => _selected.addAll(widget.paths)),
                  child: const Text('全选'),
                ),
                TextButton(
                  key: const ValueKey('site-import-pyfolder-invert'),
                  onPressed: () => setState(() {
                    final inverted = widget.paths
                        .where((p) => !_selected.contains(p))
                        .toSet();
                    _selected
                      ..clear()
                      ..addAll(inverted);
                  }),
                  child: const Text('反选'),
                ),
              ],
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.paths.length,
                itemBuilder: (_, i) {
                  final path = widget.paths[i];
                  return CheckboxListTile(
                    key: ValueKey('site-import-pyfolder-item-$i'),
                    dense: true,
                    value: _selected.contains(path),
                    title: Text(
                      path.split('/').last,
                      style: const TextStyle(fontSize: 14),
                    ),
                    subtitle: Text(
                      path,
                      style: const TextStyle(fontSize: 11),
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: (checked) => setState(() {
                      if (checked ?? false) {
                        _selected.add(path);
                      } else {
                        _selected.remove(path);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('site-import-pyfolder-pick-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('site-import-pyfolder-pick-ok'),
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, [
                  for (final path in widget.paths)
                    if (_selected.contains(path)) path,
                ]),
          child: const Text('导入选中'),
        ),
      ],
    );
  }
}

/// 远程配置支路：「添加接口」框（配置名称选填 + 接口地址 +
/// 选择本地文件二选一）→ 整批登记 → 成功弹「已导入「{名}」」；
/// 失败原因写回框内（弹窗层级上 SnackBar 会被盖住），不关框、
/// 可改了重试。
Future<SiteImportFlowResult> _importRemoteConfigFlow(
  BuildContext context,
) async {
  final outcome =
      await showDialog<
        ({List<String> ids, String name, String summary, List<String> warnings})
      >(context: context, builder: (_) => const _RemoteConfigDialog());
  if (outcome == null || !context.mounted) {
    return const SiteImportFlowResult([]);
  }
  final lines = <String>[
    '已导入「${outcome.name}」',
    if (outcome.summary.isNotEmpty) outcome.summary,
    for (final warning in outcome.warnings) '· $warning',
  ];
  await _showImportMessageDialog(context, '导入完成', lines.join('\n'));
  return SiteImportFlowResult(outcome.ids);
}

Future<void> _showImportMessageDialog(
  BuildContext context,
  String title,
  String message,
) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => XpAlertDialog(
      key: const ValueKey('site-import-message-dialog'),
      title: Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: Text(message, style: const TextStyle(fontSize: 14)),
      actions: [
        TextButton(
          key: const ValueKey('site-import-message-ok'),
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

/// 「添加接口」专用的失败原因：接口这条链抛的 FormatException /
/// StateError 里带的就是给人看的中文（「接口文件下载失败」「md5 校验
/// 不通过」…），不能过 [importFailureZh]——那个对 FormatException 一律
/// 回「文件内容有损坏或编码不对」，用户贴个网址看到这句只会更懵。
String _interfaceFailureZh(Object error) {
  if (error is FormatException) {
    final message = error.message.toString().trim();
    if (message.isNotEmpty) return message;
  }
  if (error is StateError) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
  }
  return importFailureZh(error);
}

/// 「添加接口」框（远程配置）：三口——配置名称（选填）、接口
/// 地址、选择本地文件（与地址二选一，选后显示文件名）；底部
/// 说明同时讲清四种能用的地址（JSON 配置 / 猫源 js / .js.md5 /
/// 本地 JSON 与 js 文件）。提交走 [installInterfaceAddress] /
/// [installInterfaceLocalFile] 自动认形态：JSON 配置按站展开，
/// js 猫源按 `meta.key` 逐站登记，不再一律按 JSON 解析。
class _RemoteConfigDialog extends StatefulWidget {
  const _RemoteConfigDialog();

  @override
  State<_RemoteConfigDialog> createState() => _RemoteConfigDialogState();
}

class _RemoteConfigDialogState extends State<_RemoteConfigDialog> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();

  /// 选到的本地文件（与接口地址二选一，选了文件就用文件）。
  ({String name, String content})? _pickedFile;
  String _error = '';
  bool _submitting = false;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _pickLocalFile() async {
    try {
      final picked = await pickTextFile(
        label: '配置文件或接口文件',
        extensions: const ['json', 'txt', 'js', 'md5'],
      );
      if (picked == null || !mounted) return;
      setState(() {
        _pickedFile = picked;
        _urlController.clear();
        _error = '';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '选文件失败：${_interfaceFailureZh(e)}');
      }
    }
  }

  Future<void> _submit() async {
    final url = _urlController.text.trim();
    final picked = _pickedFile;
    if (picked == null && url.isEmpty) {
      setState(() => _error = '填一个配置地址，或选一个本地配置文件');
      return;
    }
    setState(() {
      _submitting = true;
      _error = '';
    });
    try {
      final registry = SourceRegistry.instance;
      final name = _nameController.text.trim();
      final result = picked != null
          ? await installInterfaceLocalFile(
              registry: registry,
              name: name,
              content: picked.content,
              fileName: picked.name,
            )
          : await installInterfaceAddress(
              registry: registry,
              name: name,
              rawUrl: url,
            );
      if (!mounted) return;
      Navigator.pop(context, (
        ids: result.ids,
        name: result.name,
        summary: result.summary,
        warnings: result.warnings,
      ));
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = _interfaceFailureZh(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final picked = _pickedFile;
    return XpAlertDialog(
      key: const ValueKey('site-import-remote-dialog'),
      title: const Text(
        '添加接口',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('site-import-remote-name'),
              controller: _nameController,
              style: const TextStyle(fontSize: 14),
              decoration: const InputDecoration(labelText: '配置名称（选填）'),
            ),
            TextField(
              key: const ValueKey('site-import-remote-url'),
              controller: _urlController,
              style: const TextStyle(fontSize: 14),
              decoration: const InputDecoration(
                labelText: '接口地址',
                hintText: '配置地址 / 猫源 js 地址',
              ),
              onChanged: (value) {
                // 地址与本地文件二选一：手填地址后清掉已选文件。
                if (value.trim().isNotEmpty && _pickedFile != null) {
                  setState(() => _pickedFile = null);
                }
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                OutlinedButton(
                  key: const ValueKey('site-import-remote-pick'),
                  onPressed: _submitting ? null : _pickLocalFile,
                  child: const Text('选择本地文件'),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    picked?.name ?? '',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '在线可填 TVBox 配置（config.json）、猫源 js 地址（index.js）、'
              '校验地址（index.js.md5）或整包 .zip；也能选本地 JSON、js 文件。',
              style: TextStyle(fontSize: 12),
            ),
            if (_error.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _error,
                key: const ValueKey('site-import-remote-error'),
                style: TextStyle(color: XpPalette.destructiveInk, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('site-import-remote-cancel'),
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('site-import-remote-submit'),
          onPressed: _submitting ? null : _submit,
          child: Text(_submitting ? '添加中…' : '添加'),
        ),
      ],
    );
  }
}
