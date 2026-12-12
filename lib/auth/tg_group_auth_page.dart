import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tg_group_auth.dart';

/// TG 群/频道鉴权绑定页：生成绑定码 → 私聊机器人发码 → 检查绑定解锁。
class TgGroupAuthPage extends StatefulWidget {
  const TgGroupAuthPage({super.key});

  @override
  State<TgGroupAuthPage> createState() => _TgGroupAuthPageState();
}

class _TgGroupAuthPageState extends State<TgGroupAuthPage> {
  String? _code;
  bool _busy = false;
  String? _hint;

  Future<void> _run(Future<void> Function() task) async {
    setState(() => _busy = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = TgGroupAuth.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('TG 频道鉴权')),
      body: ValueListenableBuilder<TgAuthState>(
        valueListenable: auth.state,
        builder: (context, state, _) {
          final statusText = switch (state) {
            TgAuthState.dormant => '未启用（服务器未配置，内置源不锁定）',
            TgAuthState.unlocked => '已解锁（TG ${auth.tgId ?? ''} 在频道内）',
            TgAuthState.unbound => '未绑定，内置源已锁定',
            TgAuthState.locked => '不在频道内或凭证过期，内置源已锁定',
          };
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(statusText, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text(
                '绑定一次即可：生成绑定码，私聊机器人发送，'
                '机器人确认是本人后绑定本机。之后每次启动查在不在频道，'
                '在频道解锁内置源，退频道锁死；断网 24 小时内凭凭证继续用。'
                '其余功能不受影响。',
              ),
              const SizedBox(height: 16),
              if (kTgAuthBotUsername.isNotEmpty)
                Text('机器人：$kTgAuthBotUsername'),
              if (_code != null) ...[
                const SizedBox(height: 12),
                SelectableText(
                  _code!,
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 4,
                  ),
                ),
                const Text('10 分钟内有效，私聊机器人发送这串码'),
                TextButton(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: _code!)),
                  child: const Text('复制绑定码'),
                ),
              ],
              if (_hint != null) ...[
                const SizedBox(height: 8),
                Text(_hint!),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy || !auth.configured
                    ? null
                    : () => _run(() async {
                          final code = await auth.startBind();
                          setState(() {
                            _code = code;
                            _hint = code == null
                                ? '生成失败，检查网络后重试'
                                : '已生成，把绑定码私聊发给机器人';
                          });
                        }),
                child: const Text('生成绑定码'),
              ),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: _busy || !auth.configured
                    ? null
                    : () => _run(() async {
                          final ok = await auth.pollBind();
                          setState(() => _hint = ok
                              ? '绑定成功，内置源已解锁'
                              : '还没绑上：确认已私聊机器人发码，且在频道内');
                        }),
                child: const Text('已发送，检查绑定'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _busy || !auth.configured
                    ? null
                    : () => _run(() async {
                          await auth.checkNow();
                          setState(() => _hint = '已重新检查');
                        }),
                child: const Text('重新检查在频道状态'),
              ),
              if (state == TgAuthState.unlocked) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                            await auth.unbindLocal();
                            setState(() => _hint = '已解绑本机，内置源锁定');
                          }),
                  child: const Text('解绑本机'),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
