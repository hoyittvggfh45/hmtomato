import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/startup_gate.dart';

void main() {
  testWidgets('装配未完先画启动页不白屏，完成后进主界面', (tester) async {
    final gate = Completer<void>();
    await tester.pumpWidget(
      StartupGate(
        boot: () => gate.future,
        child: const MaterialApp(home: Text('主界面')),
      ),
    );
    await tester.pump();
    expect(find.text('正在启动…'), findsOneWidget);
    expect(find.text('鸿蒙视界'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('主界面'), findsOneWidget);
  });

  testWidgets('装配失败显错误与重试，重试成功进主界面', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      StartupGate(
        boot: () async {
          attempts++;
          if (attempts == 1) throw StateError('boom');
        },
        child: const MaterialApp(home: Text('主界面')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('启动失败，请重试。'), findsOneWidget);
    expect(find.textContaining('boom'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('主界面'), findsOneWidget);
  });

  testWidgets('构建异常兜底页中文显错不白屏', (tester) async {
    await tester.pumpWidget(
      startupErrorWidget(
        FlutterErrorDetails(exception: StateError('build-boom')),
      ),
    );
    await tester.pump();
    expect(find.text('界面加载失败，请重启应用。'), findsOneWidget);
    expect(find.textContaining('build-boom'), findsOneWidget);
  });
}
