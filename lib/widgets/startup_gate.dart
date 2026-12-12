import 'dart:async';

import 'package:flutter/material.dart';

/// 启动兜底门（2026-12-12 12.95 白屏定根后新增）。
///
/// 根因：旧版 main() 在 runApp 之前串行 await 鉴权拉取
/// （仓库 3 次×8 秒 + CF 3 次×8 秒），源站被删/限流时首帧
/// 迟迟不绘，用户只看到白屏约 30~50 秒。12.96 已删 feed
/// 鉴权，但「首帧前死等异步」这个形态必须根除：先 runApp
/// 画启动页，装配在门后跑，失败显错误与重试，永不白屏。
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.boot, required this.child});

  /// 启动装配（鉴权/运行时准备）。抛错进错误页可重试。
  final Future<void> Function() boot;

  /// 装配成功后显示的主界面。
  final Widget child;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  bool _ready = false;
  Object? _error;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    if (mounted) {
      setState(() {
        _error = null;
        _ready = false;
      });
    }
    try {
      await widget.boot();
      if (mounted) setState(() => _ready = true);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      _running = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    final error = _error;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '鸿蒙视界',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 20),
                  if (error == null) ...[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    const Text('正在启动…'),
                  ] else ...[
                    const Icon(Icons.error_outline, size: 36),
                    const SizedBox(height: 16),
                    const Text('启动失败，请重试。', textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    Text(
                      '$error',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton(onPressed: _run, child: const Text('重试')),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 全局构建异常兜底：release 下默认 ErrorWidget 是灰白空块，
/// 看起来就是白屏。换成中文错误页（不吞异常，日志照常记）。
Widget startupErrorWidget(FlutterErrorDetails details) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 36),
                const SizedBox(height: 16),
                const Text('界面加载失败，请重启应用。', textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                  '${details.exception}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
