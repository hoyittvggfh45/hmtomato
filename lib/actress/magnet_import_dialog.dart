/// 磁力入库弹层（2026-12-10）：粘贴磁力（可多条）→ 点
/// 「入库」走 MagnetImportStore.importText，自动提番号补全
/// 落增量覆盖层，导入库本体不动。
///
/// TG 机器人自动填充：应用启动/后台定时已把机器人里的磁
/// 力拉进 [TgBotMagnetInbox] 缓存，弹层打开时直接填入（已
/// 入库过的不重复填）；弹层里「从 TG 机器人拉取」可再手动
/// 拉一次。只填文本、可编辑，入库仍由用户点「入库」触发。
/// 拉取只读 getUpdates，不提交 115、不确认消息（不抢 115
/// 轮询器的 offset）；无新磁力时明示，不静默。
library;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_drive/cloud_credential_store.dart';
import '../cloud_drive/tg_bot_magnet.dart';
import 'actress_magnet_import.dart';

/// 打开磁力入库弹层：点「入库」回填入框的文本，点「取消」
/// 或关弹层回 null。入框文本仍由调用方拿去 importText。
Future<String?> showMagnetImportDialog({
  required BuildContext context,
  Future<List<String>> Function()? fetchTgBotMagnets,
  List<String>? initialBotMagnets,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _MagnetImportDialog(
      fetchTgBotMagnets: fetchTgBotMagnets,
      initialBotMagnets: initialBotMagnets,
    ),
  );
}

/// 生产拉取：读本机保存的机器人 key 直调 Bot API，只拉取
/// 不提交。没保存 key 抛 [StateError]（'no-token'），弹层
/// 据此提示去设置里保存 key。短轮询（timeout 0，毫秒级回
/// 来）：不占长连接，卡片轮询在跑时也不至于两路长轮询撞 409；
/// 409 到时生产拉取抛 [TgBotConflictException]，弹层按原样
/// 报原因（文案已讲清是别处在轮询或挂了 webhook）。
Future<List<String>> _defaultFetchTgBotMagnets() async {
  final prefs = await SharedPreferences.getInstance();
  final token = TgBotTokenStore(CloudCredentialStore(prefs)).loadToken();
  if (token == null) throw StateError('no-token');
  return fetchTgBotMagnetLinks(
    fetchUpdates: TgBotMagnetPoller.productionFetch(http.Client(), token),
    timeoutSeconds: 0,
  );
}

class _MagnetImportDialog extends StatefulWidget {
  const _MagnetImportDialog({
    this.fetchTgBotMagnets,
    this.initialBotMagnets,
  });

  /// 手动拉取函数（测试注入假件；为空走生产实现）。
  final Future<List<String>> Function()? fetchTgBotMagnets;

  /// 打开时预填的机器人磁力（测试注入；为空读收件箱缓存）。
  final List<String>? initialBotMagnets;

  @override
  State<_MagnetImportDialog> createState() => _MagnetImportDialogState();
}

class _MagnetImportDialogState extends State<_MagnetImportDialog> {
  final _controller = TextEditingController();
  var _status = '';
  var _fetching = false;

  @override
  void initState() {
    super.initState();
    final prefetched =
        widget.initialBotMagnets ?? TgBotMagnetInbox.instance.links;
    final fresh = _notImported(prefetched);
    if (fresh.isNotEmpty) {
      final merged = mergeNewMagnetLinks('', fresh);
      _controller.text = merged.text;
      _status = '已从 TG 机器人拉取 ${merged.added} 条，可编辑后点入库';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 滤掉已入库过的磁力（按 infohash 认），只留新磁力；
  /// 读库失败时不过滤（宁可多填一条，入库时去重）。
  List<String> _notImported(List<String> links) {
    if (links.isEmpty) return const [];
    try {
      final imported = MagnetImportStore.instance.records
          .map((r) => r.hash.toLowerCase())
          .toSet();
      if (imported.isEmpty) return links;
      return links
          .where((l) => !imported.contains(magnetHashOf(l)))
          .toList();
    } catch (_) {
      return links;
    }
  }

  Future<void> _pullFromBot() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _status = '正在从 TG 机器人拉取…';
    });
    try {
      final links = await (widget.fetchTgBotMagnets ??
          _defaultFetchTgBotMagnets)();
      if (!mounted) return;
      final fresh = _notImported(links);
      final merged = mergeNewMagnetLinks(_controller.text, fresh);
      setState(() {
        _fetching = false;
        if (merged.added > 0) {
          _controller.text = merged.text;
          _controller.selection = TextSelection.fromPosition(
            TextPosition(offset: _controller.text.length),
          );
          _status = '已填入 ${merged.added} 条新磁力，可编辑后点入库';
        } else if (links.isEmpty) {
          _status = '机器人里没有新磁力';
        } else {
          _status = '拉到的磁力都已在输入框里（或已入库）';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fetching = false;
        _status = e is StateError && e.message == 'no-token'
            ? '还没保存机器人 key：先去设置 → 数据 → 云服务（网盘登录）里保存 TG 机器人 key'
            : '拉取失败：${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('磁力入库'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('nvku-magnet-import-input'),
            controller: _controller,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: '粘贴磁力链接，可多条\n自动提番号补封面标题女优，增量入库',
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('nvku-magnet-import-pull'),
              onPressed: _fetching ? null : _pullFromBot,
              icon: _fetching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: const Text('从 TG 机器人拉取'),
            ),
          ),
          if (_status.isNotEmpty)
            Text(
              _status,
              key: const ValueKey('nvku-magnet-import-status'),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('入库'),
        ),
      ],
    );
  }
}
