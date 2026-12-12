import 'package:flutter/material.dart';

import 'tg_group_auth.dart';

/// TG 频道鉴权绑定页（2026-12-12 用户令）：机器人发注册 ID、软件填。
///
/// 分步说明 + 注册 ID 输入框 + 2 分钟退出倒计时明示。未验证通过时
/// 倒计时走完 App 直接退出，验证通过倒计时消失。
class TgGroupAuthPage extends StatefulWidget {
  const TgGroupAuthPage({super.key});

  @override
  State<TgGroupAuthPage> createState() => _TgGroupAuthPageState();
}

class _TgGroupAuthPageState extends State<TgGroupAuthPage> {
  final _regIdController = TextEditingController();
  bool _busy = false;
  String? _hint;

  @override
  void dispose() {
    _regIdController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    setState(() => _busy = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _countdownText(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final auth = TgGroupAuth.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('TG 频道鉴权')),
      body: ValueListenableBuilder<TgAuthState>(
        valueListenable: auth.state,
        builder: (context, state, _) {
          final statusText = switch (state) {
            TgAuthState.dormant => '未启用（空壳版不鉴权）',
            TgAuthState.unlocked => '已验证通过（TG ${auth.tgId ?? ''} 在频道内）',
            TgAuthState.unbound => '未验证，内置源已锁定',
            TgAuthState.locked => '不在频道内或凭证过期，内置源已锁定',
          };
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(statusText, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              // 2 分钟退出倒计时明示（用户令）：未验证时常驻显示。
              ValueListenableBuilder<int?>(
                valueListenable: auth.remainingSeconds,
                builder: (context, remaining, _) {
                  if (remaining == null) return const SizedBox.shrink();
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '未验证通过，${_countdownText(remaining)} 后自动退出软件。'
                      '请在倒计时结束前完成下面三步验证。',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 16),
              const Text(
                '绑定说明（照着做，一次即可）：\n'
                '1. 打开 Telegram，私聊机器人 $kTgAuthBotUsername，'
                '点「要注册 ID」（先关注皇帝频道，机器人才会发）；\n'
                '2. 机器人会发一串注册 ID，复制回来填到下面输入框；\n'
                '3. 点「填好注册 ID，验证」，验证通过即可正常使用。\n\n'
                '之后每次启动自动查在不在频道：在频道正常用，'
                '退频道内置源锁死；凭证 24 小时过期，过期联网自动续期，'
                '没续上同样 2 分钟后退出。',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _regIdController,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '注册 ID',
                  hintText: '把机器人发的注册 ID 粘贴到这里',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_hint != null) ...[const SizedBox(height: 8), Text(_hint!)],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy || !auth.enforced
                    ? null
                    : () => _run(() async {
                        final result = await auth.claimRegId(
                          _regIdController.text,
                        );
                        setState(() => _hint = result.message);
                      }),
                child: const Text('填好注册 ID，验证'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _busy || !auth.enforced
                    ? null
                    : () => _run(() async {
                        await auth.checkNow();
                        setState(
                          () => _hint = auth.state.value == TgAuthState.unlocked
                              ? '验证通过，内置源已解锁'
                              : '还没通过：确认已关注频道，并填机器人刚发的注册 ID',
                        );
                      }),
                child: const Text('重新检查验证状态'),
              ),
              if (state == TgAuthState.unlocked) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          await auth.unbindLocal();
                          setState(() => _hint = '已解绑本机，2 分钟内重新验证');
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
