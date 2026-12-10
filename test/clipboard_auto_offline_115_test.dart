// 剪贴板自动离线：多条提取/去重（与 TG 轮询共用指纹表）/
// 同一剪贴板内容不重复触发/开关关不提交/无磁力不动作/
// 失败提示/未登录提示/开关持久化默认开 + 离线页接线。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/cloud_drive/auto_offline.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_drive_settings.dart';
import 'package:fqapp/cloud_drive/cloud_pan115_offline_page.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/clipboard_auto_offline.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _h1 = '0123456789ABCDEF0123456789ABCDEF01234567';
const _h2 = 'FEDCBA9876543210FEDCBA9876543210FEDCBA98';
const _m1 = 'magnet:?xt=urn:btih:$_h1';
const _m2 = 'magnet:?xt=urn:btih:$_h2';

/// 内存假件：开关/剪贴板/登录/指纹表/提交/已处理指纹全在内存，
// 与生产共用同一套判定（extractMagnetLinks、指纹算法）。
class _FakeClipboard {
  _FakeClipboard({
    this.enabled = true,
    this.loggedIn = true,
    this.clipboardText,
    this.failWith,
  });

  bool enabled;
  bool loggedIn;
  String? clipboardText;
  Object? failWith;
  final submitted = <String>[];
  final submittedFingerprints = <String>{};
  String? lastSeen;
  var readClipboardCalls = 0;
  var submitCalls = 0;

  ClipboardAutoOffline build() => ClipboardAutoOffline(
    readClipboard: () async {
      readClipboardCalls++;
      return clipboardText;
    },
    isEnabled: () async => enabled,
    setEnabled: (v) async {
      enabled = v;
    },
    isLoggedIn: () async => loggedIn,
    wasSubmitted: (fp) async => submittedFingerprints.contains(fp),
    markSubmitted: (fp) async {
      submittedFingerprints.add(fp);
    },
    submit: (url) async {
      submitCalls++;
      submitted.add(url);
      if (failWith != null) throw failWith!;
      return const Pan115SubmitResult(ok: true);
    },
    loadLastSeen: () async => lastSeen,
    saveLastSeen: (v) async {
      lastSeen = v;
    },
    throttle: Duration.zero,
  );
}

void main() {
  test('多条提取+提交：混合文本两条都交，提示已提交 2 条', () async {
    final fake = _FakeClipboard(clipboardText: '看看这个 $_m1，还有\n$_m2。');
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.submitted);
    expect(result.message, '剪贴板磁力已提交 2 条到 115 离线下载');
    expect(result.submittedCount, 2);
    expect(fake.submitted, [_m1, _m2]);
    expect(fake.submittedFingerprints.length, 2);
    expect(fake.lastSeen, isNotNull);
  });

  test('去重：指纹表已有的不重交，提示已在离线中', () async {
    final fake = _FakeClipboard(clipboardText: _m1);
    fake.submittedFingerprints.add(offlineLinkFingerprint(_m1));
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.alreadySubmitted);
    expect(result.message, '剪贴板磁力已在离线中（1 条），未重复提交');
    expect(fake.submitCalls, 0);
  });

  test('去重：一条已在离线中、一条新提交，汇总提示', () async {
    final fake = _FakeClipboard(clipboardText: '$_m1 $_m2');
    fake.submittedFingerprints.add(offlineLinkFingerprint(_m1));
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.submitted);
    expect(result.message, '剪贴板磁力：已提交 1 条，已在离线中 1 条');
    expect(fake.submitted, [_m2]);
  });

  test('同一剪贴板内容不重复触发：第二轮静默，不重交', () async {
    final fake = _FakeClipboard(clipboardText: _m1);
    final checker = fake.build();
    final first = await checker.check();
    expect(first.outcome, ClipboardAutoOfflineOutcome.submitted);
    final second = await checker.check();
    expect(second.outcome, ClipboardAutoOfflineOutcome.alreadyHandled);
    expect(second.message, isNull);
    expect(fake.submitCalls, 1);
  });

  test('开关关不提交：不读剪贴板、不提交、静默', () async {
    final fake = _FakeClipboard(enabled: false, clipboardText: _m1);
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.disabled);
    expect(result.message, isNull);
    expect(fake.readClipboardCalls, 0);
    expect(fake.submitCalls, 0);
  });

  test('无磁力不动作：有文本无磁力、空剪贴板都静默', () async {
    final noMagnet = _FakeClipboard(clipboardText: '今天天气不错');
    final r1 = await noMagnet.build().check();
    expect(r1.outcome, ClipboardAutoOfflineOutcome.noMagnets);
    expect(r1.message, isNull);
    expect(noMagnet.submitCalls, 0);

    final empty = _FakeClipboard(clipboardText: null);
    final r2 = await empty.build().check();
    expect(r2.outcome, ClipboardAutoOfflineOutcome.noClipboard);
    expect(r2.message, isNull);
    expect(empty.submitCalls, 0);
  });

  test('失败提示：提交抛错带中文原因，不静默', () async {
    final fake = _FakeClipboard(
      clipboardText: _m1,
      failWith: CloudDriveException('配额不足'),
    );
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.failed);
    expect(result.message, contains('配额不足'));
    expect(result.links, [_m1]);
  });

  test('失败提示：一条成功一条失败，汇总已提交与失败', () async {
    final fake = _FakeClipboard(clipboardText: '$_m1 $_m2');
    var calls = 0;
    final checker = ClipboardAutoOffline(
      readClipboard: () async => fake.clipboardText,
      isEnabled: () async => true,
      isLoggedIn: () async => true,
      wasSubmitted: (_) async => false,
      markSubmitted: (_) async {},
      submit: (url) async {
        calls++;
        if (calls == 2) throw CloudDriveException('配额不足');
        return const Pan115SubmitResult(ok: true);
      },
      loadLastSeen: () async => null,
      saveLastSeen: (_) async {},
      throttle: Duration.zero,
    );
    final result = await checker.check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.submitted);
    expect(result.message, '剪贴板磁力：已提交 1 条，失败 1 条（提交失败：配额不足）');
    expect(result.submittedCount, 1);
    expect(result.failedCount, 1);
  });

  test('失败后可重试：失败的不记已处理，下次同内容再交', () async {
    final fake = _FakeClipboard(
      clipboardText: _m1,
      failWith: CloudDriveException('网络异常'),
    );
    final checker = fake.build();
    final first = await checker.check();
    expect(first.outcome, ClipboardAutoOfflineOutcome.failed);
    fake.failWith = null;
    final second = await checker.check();
    expect(second.outcome, ClipboardAutoOfflineOutcome.submitted);
    expect(fake.submitCalls, 2);
  });

  test('未登录不提交：提示未登录，磁力留在结果里供手动重试', () async {
    final fake = _FakeClipboard(loggedIn: false, clipboardText: '$_m1 $_m2');
    final result = await fake.build().check();
    expect(result.outcome, ClipboardAutoOfflineOutcome.notLoggedIn);
    expect(result.message, contains('未登录 115 网盘'));
    expect(result.links.length, 2);
    expect(fake.submitCalls, 0);
  });

  testWidgets('开关持久化：默认开，关掉落盘', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(() => SharedPreferences.getInstance());
    final settings = await tester.runAsync(() => CloudDriveSettings.load());
    expect(settings!.clipboardAutoOffline, isTrue);
    await settings.setClipboardAutoOffline(false);
    expect(settings.clipboardAutoOffline, isFalse);
    expect(prefs!.getBool(CloudDriveSettings.clipboardAutoOfflineKey), isFalse);
  });

  testWidgets('离线页：进页自动提交剪贴板磁力并弹提示', (tester) async {
    final fake = _FakeClipboard(clipboardText: '$_m1\n$_m2');
    await tester.pumpWidget(
      MaterialApp(
        home: CloudPan115OfflinePage(
          loadTasks: () async => const [],
          loadQuota: () async => null,
          searchFiles: (_) async => const [],
          readClipboard: () async => fake.clipboardText,
          clipboardAutoOffline: fake.build(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(fake.submitted.length, 2);
    expect(find.text('剪贴板磁力已提交 2 条到 115 离线下载'), findsOneWidget);
    final switchFinder = find.byKey(
      const ValueKey('pan115-clipboard-auto-offline-switch'),
    );
    expect(switchFinder, findsOneWidget);
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
  });

  testWidgets('离线页：开关关时不自动提交，磁力填入输入框，点开关可开', (tester) async {
    final fake = _FakeClipboard(enabled: false, clipboardText: '$_m1\n$_m2');
    await tester.pumpWidget(
      MaterialApp(
        home: CloudPan115OfflinePage(
          loadTasks: () async => const [],
          loadQuota: () async => null,
          searchFiles: (_) async => const [],
          readClipboard: () async => fake.clipboardText,
          submitMagnet: (url) async {
            fake.submitted.add(url);
            return const Pan115SubmitResult(ok: true);
          },
          clipboardAutoOffline: fake.build(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(fake.submitted, isEmpty);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('pan115-magnet-input')),
    );
    expect(field.controller!.text, contains(_h1));
    final switchFinder = find.byKey(
      const ValueKey('pan115-clipboard-auto-offline-switch'),
    );
    expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
    await tester.tap(switchFinder);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    expect(fake.enabled, isTrue);
  });

  testWidgets('离线页：指纹表已有的磁力不重交，提示已在离线中', (tester) async {
    final fake = _FakeClipboard(clipboardText: _m1);
    fake.submittedFingerprints.add(offlineLinkFingerprint(_m1));
    await tester.pumpWidget(
      MaterialApp(
        home: CloudPan115OfflinePage(
          loadTasks: () async => const [],
          loadQuota: () async => null,
          searchFiles: (_) async => const [],
          readClipboard: () async => fake.clipboardText,
          clipboardAutoOffline: fake.build(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(fake.submitCalls, 0);
    expect(find.text('剪贴板磁力已在离线中（1 条），未重复提交'), findsOneWidget);
  });
}
