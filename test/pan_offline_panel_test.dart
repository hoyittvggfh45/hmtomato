// 网盘离线弹窗组件测试（2026-12-12 用户令）：头像弹窗形态
// 与站点列表同款、内容是离线输入框——115/PikPak 按登录态
// 切换、剪贴板自动填、提交清框、种子扫描状态、配额/任务、
// 长按删任务（失败/等待/已完成同口径、删不成留行）。
// 全部注入假件，不碰真网真账号。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_offline_panel.dart';
import 'package:fqapp/cloud_drive/cloud_pan115_offline_page.dart';
import 'package:fqapp/cloud_drive/torrent_scan.dart';

const _h1 = '0123456789abcdef0123456789abcdef01234567';
const _h2 = '89abcdef0123456789abcdef0123456789abcdef';

Pan115OfflineTask _task(
  String name, {
  String hash = _h1,
  double percent = 0,
  bool done = false,
  bool failed = false,
}) => Pan115OfflineTask(
  infoHash: hash,
  name: name,
  percent: percent,
  done: done,
  failed: failed,
);

Future<void> _openPanel(
  WidgetTester tester, {
  Set<PanOfflineTarget> targets = const {
    PanOfflineTarget.pan115,
    PanOfflineTarget.pikpak,
  },
  PanOfflineTarget? initialTarget,
  String? clipboard,
  List<Pan115OfflineTask> tasks = const [],
  Future<Pan115SubmitResult> Function(String)? submit115,
  Future<Pan115SubmitResult> Function(String)? submitPikpak,
  Future<bool> Function(Pan115OfflineTask)? deleteTask,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showPanOfflineDialog(
                context,
                initialTarget: initialTarget,
                loadTargets: () async => targets,
                loadTasks: () async => tasks,
                loadQuota: () async => (total: 1426, used: 3),
                searchFiles: (_) async => const [],
                readClipboard: () async => clipboard,
                submitMagnet:
                    submit115 ??
                    (_) async => const Pan115SubmitResult(ok: true),
                pikpakSubmit:
                    submitPikpak ??
                    (_) async => const Pan115SubmitResult(ok: true),
                deleteTask: deleteTask ?? (_) async => true,
                scanTorrents: () async => const TorrentDirScan(
                  directoryPath: '/storage/emulated/0/MYTV/种子',
                  directoryExists: true,
                  hasAccess: true,
                  files: [],
                  skippedProcessed: 2,
                ),
              ),
              child: const Text('开弹窗'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('开弹窗'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('状态推导：failed → 离线失败（不再显等待中）', () {
    expect(
      pan115OfflineTaskStatusLabel(_task('a', failed: true)),
      '离线失败',
    );
    expect(
      pan115OfflineTaskStatusLabel(_task('b', percent: 0.5, failed: true)),
      '离线失败',
    );
  });

  test('删任务响应解析：state 真才算删成，其余不假装', () {
    expect(pan115DeleteTaskResultOf('{"state":true}'), isTrue);
    expect(pan115DeleteTaskResultOf('{"state":1}'), isTrue);
    expect(pan115DeleteTaskResultOf('{"state":false}'), isFalse);
    expect(pan115DeleteTaskResultOf('{"state":0}'), isFalse);
    expect(pan115DeleteTaskResultOf('不是JSON'), isFalse);
    expect(pan115DeleteTaskResultOf(''), isFalse);
  });

  testWidgets('弹窗是离线面板：输入框/一键离线/种子扫描/配额/任务都在', (
    tester,
  ) async {
    await _openPanel(
      tester,
      clipboard: 'magnet:?xt=urn:btih:$_h1',
      tasks: [_task('失败片.mkv', failed: true), _task('排队.mkv', hash: _h2)],
    );
    expect(find.byKey(const ValueKey('pan-offline-panel')), findsOneWidget);
    expect(find.text('网盘离线'), findsOneWidget);
    // 115/PikPak 两家都登录出切换。
    expect(
      find.byKey(const ValueKey('pan-offline-target-switch')),
      findsOneWidget,
    );
    // 剪贴板磁力自动填入。
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('pan115-magnet-input')),
    );
    expect(field.controller!.text, contains(_h1));
    expect(find.text('一键全部离线'), findsOneWidget);
    expect(find.text('导入种子文件'), findsOneWidget);
    // 种子扫描状态行。
    expect(
      find.byKey(const ValueKey('pan115-torrent-scan-note')),
      findsOneWidget,
    );
    // 配额与任务（含失败态如实显示）。
    expect(find.text('离线配额：已用 3 / 共 1426'), findsOneWidget);
    expect(find.text('失败片.mkv'), findsOneWidget);
    expect(find.text('离线失败'), findsOneWidget);
    // 第二条在弹窗折叠下方，滚一下再断言（面板内滚动）。
    await tester.drag(
      find.byKey(const ValueKey('pan-offline-panel')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.text('排队.mkv'), findsOneWidget);
    expect(find.text('等待中'), findsOneWidget);
  });

  testWidgets('提交成功自动清框（弹窗内同口径）', (tester) async {
    final submitted = <String>[];
    await _openPanel(
      tester,
      clipboard: 'magnet:?xt=urn:btih:$_h1',
      submit115: (url) async {
        submitted.add(url);
        return const Pan115SubmitResult(ok: true);
      },
    );
    await tester.tap(find.byKey(const ValueKey('pan115-magnet-submit')));
    await tester.pumpAndSettle();
    expect(submitted, hasLength(1));
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('pan115-magnet-input')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('切到 PikPak：提交走 PikPak，不显 115 配额/任务', (tester) async {
    final pikpakSubmitted = <String>[];
    await _openPanel(
      tester,
      tasks: [_task('115的任务.mkv')],
      submitPikpak: (url) async {
        pikpakSubmitted.add(url);
        return const Pan115SubmitResult(ok: true);
      },
    );
    expect(find.text('115的任务.mkv'), findsOneWidget);
    await tester.tap(find.text('PikPak 离线'));
    await tester.pumpAndSettle();
    expect(find.text('115的任务.mkv'), findsNothing);
    expect(find.textContaining('离线配额'), findsNothing);
    expect(
      find.byKey(const ValueKey('pan-offline-pikpak-note')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('pan115-magnet-input')),
      'magnet:?xt=urn:btih:$_h2',
    );
    await tester.tap(find.byKey(const ValueKey('pan115-magnet-submit')));
    await tester.pumpAndSettle();
    expect(pikpakSubmitted, ['magnet:?xt=urn:btih:$_h2']);
  });

  testWidgets('只登录一家固定那家；都没登录出提示不出输入框', (tester) async {
    await _openPanel(tester, targets: const {PanOfflineTarget.pikpak});
    expect(
      find.byKey(const ValueKey('pan-offline-target-single')),
      findsOneWidget,
    );
    expect(find.text('离线到 PikPak'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pan115-magnet-input')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('pan-offline-panel-close')));
    await tester.pumpAndSettle();

    await _openPanel(tester, targets: const {});
    expect(find.byKey(const ValueKey('pan-offline-no-login')), findsOneWidget);
    expect(find.byKey(const ValueKey('pan115-magnet-input')), findsNothing);
  });

  testWidgets('长按失败任务：轻确认后删除，行摘掉', (tester) async {
    Pan115OfflineTask? deleted;
    await _openPanel(
      tester,
      tasks: [_task('失败片.mkv', failed: true), _task('排队.mkv', hash: _h2)],
      deleteTask: (task) async {
        deleted = task;
        return true;
      },
    );
    await tester.longPress(find.text('失败片.mkv'));
    await tester.pumpAndSettle();
    expect(find.text('删除离线任务？'), findsOneWidget);
    expect(find.textContaining('当前状态：离线失败'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pan115-task-delete-confirm')));
    await tester.pumpAndSettle();
    expect(deleted?.infoHash, _h1);
    expect(find.text('失败片.mkv'), findsNothing);
    expect(find.text('排队.mkv'), findsOneWidget);
  });

  testWidgets('长按已完成任务：明示只删记录不删文件；删不成留行', (tester) async {
    await _openPanel(
      tester,
      tasks: [_task('已下完.mkv', percent: 1, done: true)],
      deleteTask: (_) async => false,
    );
    await tester.longPress(find.text('已下完.mkv'));
    await tester.pumpAndSettle();
    expect(find.textContaining('只删任务记录，不删已下载的文件'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pan115-task-delete-confirm')));
    await tester.pumpAndSettle();
    // 接口没确认删掉：行还在，不本地假删。
    expect(find.text('已下完.mkv'), findsOneWidget);
  });

  testWidgets('长按等待中任务可删；取消确认不删', (tester) async {
    var deleteCalls = 0;
    await _openPanel(
      tester,
      tasks: [_task('排队.mkv')],
      deleteTask: (_) async {
        deleteCalls++;
        return true;
      },
    );
    await tester.longPress(find.text('排队.mkv'));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除后这条任务不再继续下载'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(deleteCalls, 0);
    expect(find.text('排队.mkv'), findsOneWidget);
  });

  testWidgets('档位自动扩展：三家都登录出三档含光鸭', (tester) async {
    await _openPanel(
      tester,
      targets: const {
        PanOfflineTarget.pan115,
        PanOfflineTarget.pikpak,
        PanOfflineTarget.guangya,
      },
    );
    expect(find.text('115 离线'), findsOneWidget);
    expect(find.text('PikPak 离线'), findsOneWidget);
    expect(find.text('光鸭 离线'), findsOneWidget);
  });

  testWidgets('只登录光鸭：单档光鸭并注明无离线接口', (tester) async {
    await _openPanel(tester, targets: const {PanOfflineTarget.guangya});
    expect(find.text('离线到 光鸭'), findsOneWidget);
    expect(find.textContaining('暂未提供离线下载接口'), findsOneWidget);
  });
}
