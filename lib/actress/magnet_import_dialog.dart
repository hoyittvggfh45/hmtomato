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

import '../cloud_drive/cloud_115_offline.dart' show pan115InfoHashOf;
import '../cloud_drive/cloud_credential_store.dart';
import '../cloud_drive/magnet_cloud_play.dart'
    show
        kMagnetCloudFallbackFailedMessage,
        kMagnetCloudNoSourceMessage,
        normalizeMagnetLink,
        resolveMagnetViaParseCenter;
import '../cloud_drive/tg_bot_magnet.dart';
import 'actress_adapter_player.dart' show pushPlayer;
import 'actress_adapter_repository.dart' show XiuxianAppRepository;
import 'actress_adapter_store.dart' show LocalStore;
import 'actress_magnet_import.dart';
import 'actress_magnet_play.dart' show MagnetPlayOutcome;
import 'actress_online_detail.dart' show actressPan115GatewayOf;
import 'push_play.dart'
    show
        PushPlayKind,
        PushPlayLinkKind,
        PushPlayResolver,
        classifyPushPlayLink,
        firstPushableLink,
        pushPlayDetailFor;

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
  var _pushing = false;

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

  /// 推送播放输入框里的第一条可推送链接（磁力或 m3u8）：
  /// 点一下推给播放器播，播不了在弹层里写明原因。
  ///
  /// 磁力腿说明（诚实口径）：粘贴的磁力本身没有番号，115
  /// 腿没法按番号查盘/提交离线，所以这里只走通用云播解析
  /// 兜底；已登录 115 但解析不出时明说「先入库再从详情页
  /// 播」，不谎称已走 115。要走 115 离线请先点「入库」，
  /// 入库后从作品详情页播（那里的磁力带番号）。
  Future<MagnetPlayOutcome> _playDialogMagnet(String magnet) async {
    final fallback = await resolveMagnetViaParseCenter(
      normalizeMagnetLink(magnet),
    );
    if (fallback.resolved) {
      return MagnetPlayOutcome.playable(url: fallback.url);
    }
    final gateway = actressPan115GatewayOf(XiuxianAppRepository.shared);
    var loggedIn = false;
    try {
      loggedIn = gateway == null ? false : await gateway.isLoggedIn();
    } catch (_) {
      loggedIn = false;
    }
    if (loggedIn) {
      return MagnetPlayOutcome.failed(
        '这条磁力没有番号，没法去 115 网盘里找：请先点「入库」，'
        '入库后从详情页播，或在设置里添加解析源走通用云播',
      );
    }
    return MagnetPlayOutcome.needsLogin(
      fallback.hadSources
          ? kMagnetCloudFallbackFailedMessage
          : kMagnetCloudNoSourceMessage,
    );
  }

  /// 播放器里显示的标题：磁力取 dn 参数名，m3u8 取路径末段
  /// 文件名，都没有就给通用名，不编造。
  String _pushTitle(String link) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null) return '推送播放';
    if (classifyPushPlayLink(link) == PushPlayLinkKind.magnet) {
      final dn = uri.queryParameters['dn']?.trim() ?? '';
      return dn.isNotEmpty ? dn : '磁力推送';
    }
    final segments = uri.pathSegments;
    return segments.isNotEmpty ? segments.last : 'm3u8 推送';
  }

  Future<void> _pushFirstLink() async {
    if (_pushing) return;
    final link = firstPushableLink(_controller.text);
    if (link == null) {
      setState(() => _status = '输入框里没有可推送的磁力或 m3u8 链接');
      return;
    }
    final kind = classifyPushPlayLink(link);
    setState(() {
      _pushing = true;
      _status = kind == PushPlayLinkKind.m3u8 ? '正在验播…' : '正在解析…';
    });
    try {
      final resolver = PushPlayResolver(
        playMagnet: ({required String code, required List<String> magnetUrls}) =>
            _playDialogMagnet(magnetUrls.first),
      );
      final outcome = await resolver.resolve(link: link);
      if (!mounted) return;
      switch (outcome.kind) {
        case PushPlayKind.ready:
          final isM3u8 = kind == PushPlayLinkKind.m3u8;
          setState(() => _status = '播放中');
          final hash = pan115InfoHashOf(link);
          final detail = pushPlayDetailFor(
            outcome: outcome,
            title: _pushTitle(link),
            dramaId: isM3u8
                ? 'm3u8:${link.trim()}'
                : 'magnet:${hash.isNotEmpty ? hash : link.trim()}',
            source: isM3u8 ? 'm3u8' : 'magnet',
          );
          await pushPlayer<void>(
            context,
            detail: detail,
            initialIndex: 0,
            repository: XiuxianAppRepository.shared,
            store: LocalStore.instance,
          );
          if (!mounted) return;
          setState(() => _status = '已推送到播放器');
        case PushPlayKind.submitted:
        case PushPlayKind.downloading:
          setState(() => _status = outcome.message);
        case PushPlayKind.failed:
          setState(() => _status = outcome.statusText);
        case PushPlayKind.cancelled:
          setState(() => _status = '已取消');
      }
    } finally {
      if (mounted) setState(() => _pushing = false);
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
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('nvku-magnet-import-push-play'),
              onPressed: _pushing ? null : _pushFirstLink,
              icon: _pushing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow),
              label: const Text('推送播放第一条（磁力/m3u8）'),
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
