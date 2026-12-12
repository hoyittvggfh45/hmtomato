import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/site_recycle_bin.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 切换站点弹窗测试：成人/普通两区、区签切区、左右滑切区、
/// 搜索跨区、长按编辑态卸载进回收站、当前站回落纯函数。

const _entries = <SiteGridEntry>[
  (
    id: 'b-drama',
    name: '红果短剧',
    zone: SiteGridZone.builtin,
    group: SiteGridGroup.shortDrama,
  ),
  (
    id: 'b-video',
    name: '内置影视',
    zone: SiteGridZone.builtin,
    group: SiteGridGroup.video,
  ),
  (
    id: 'b-mid',
    name: '午夜内置',
    zone: SiteGridZone.builtin,
    group: SiteGridGroup.midnight,
  ),
  (
    id: 'i-drama',
    name: '导入短剧站',
    zone: SiteGridZone.import,
    group: SiteGridGroup.shortDrama,
  ),
  (
    id: 'i-video',
    name: '导入影视站',
    zone: SiteGridZone.import,
    group: SiteGridGroup.video,
  ),
];

class _Host extends StatefulWidget {
  const _Host({
    this.entries = _entries,
    this.initialZone = SiteGridZone.builtin,
    this.onDeleteSite,
  });

  final List<SiteGridEntry> entries;
  final SiteGridZone initialZone;
  final Future<bool> Function(SiteGridEntry entry)? onDeleteSite;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  String? picked;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: Center(
          // showDialog 要的 context 必须在 MaterialApp 之下：直接用
          // State 的 context 会找不到 MaterialLocalizations，
          // 用 Builder 取按钮处的内层 context。
          child: Builder(
            builder: (buttonContext) => TextButton(
              onPressed: () async {
                final result = await showSiteGridDialog(
                  context: buttonContext,
                  sites: widget.entries,
                  initialZone: widget.initialZone,
                  onDeleteSite: widget.onDeleteSite,
                );
                setState(() => picked = result);
              },
              child: const Text('打开切换站点'),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.text('打开切换站点'));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
}

/// 手机尺寸视口：弹窗列表是懒加载的 ListView，默认 800x600 测试窗
/// 下第三组在可视区外建不出来；用 390x844 真机尺寸让三组一次建全。
Future<void> _pumpHost(WidgetTester tester, _Host host) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(host);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SiteRecycleBin.instance.entries.value = const [];
  });
  group('区签与切区', () {
    testWidgets('区签带站数，点签切区', (tester) async {
      await _pumpHost(tester, const _Host());
      await _openDialog(tester);

      expect(find.text('普通影视区（4）'), findsOneWidget);
      expect(find.text('成人区（1）'), findsOneWidget);
      expect(find.text('内置区（2）'), findsOneWidget);
      expect(find.text('导入区（2）'), findsOneWidget);
      expect(find.text('红果短剧'), findsOneWidget);
      expect(find.text('导入影视站'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('site-grid-zone-import')));
      await tester.pumpAndSettle();
      expect(find.text('红果短剧'), findsNothing);
      expect(find.text('导入影视站'), findsOneWidget);
      expect(find.text('导入短剧站'), findsOneWidget);
    });

    testWidgets('左右滑切区', (tester) async {
      await _pumpHost(tester, const _Host());
      await _openDialog(tester);

      await tester.fling(
        find.byKey(const ValueKey('site-grid-dialog')),
        const Offset(-300, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('导入影视站'), findsOneWidget);
      expect(find.text('红果短剧'), findsNothing);

      await tester.fling(
        find.byKey(const ValueKey('site-grid-dialog')),
        const Offset(300, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('红果短剧'), findsOneWidget);
      expect(find.text('导入影视站'), findsNothing);
    });

    testWidgets('区内分组标题「名 + 空格 + 数」', (tester) async {
      await _pumpHost(tester, const _Host());
      await _openDialog(tester);

      expect(find.text('短剧 1'), findsOneWidget);
      expect(find.text('视频 1'), findsOneWidget);
      // 午夜组是成人区，普通影视区不显示；切成人区才有。
      expect(find.text('午夜 1'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('site-grid-adult-adult')));
      await tester.pumpAndSettle();
      expect(find.text('午夜内置'), findsOneWidget);
    });

    testWidgets('导入区空时给去处提示', (tester) async {
      await _pumpHost(
        tester,
        const _Host(
          entries: [
            (
              id: 'b-drama',
              name: '红果短剧',
              zone: SiteGridZone.builtin,
              group: SiteGridGroup.shortDrama,
            ),
          ],
          initialZone: SiteGridZone.import,
        ),
      );
      await _openDialog(tester);

      expect(find.text('导入区还没有站，去「站源管理」导入一个'), findsOneWidget);
    });
  });

  group('搜索', () {
    testWidgets('搜索跨成人/普通与来源区', (tester) async {
      await _pumpHost(tester, const _Host());
      await _openDialog(tester);

      // 当前在普通影视区+内置区，搜导入区的站也能命中。
      await tester.enterText(
        find.byKey(const ValueKey('site-grid-search')),
        '导入影视站',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-grid-row-i-video')),
        findsOneWidget,
      );
      // 搜成人区的站也跨区命中。
      await tester.enterText(
        find.byKey(const ValueKey('site-grid-search')),
        '午夜内置',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('site-grid-row-b-mid')), findsOneWidget);
    });
  });

  group('长按编辑态与回收站', () {
    testWidgets('长按进编辑态，点卸载角标进回收站，可恢复', (tester) async {
      final deleted = <SiteGridEntry>[];
      await _pumpHost(
        tester,
        _Host(
          initialZone: SiteGridZone.import,
          onDeleteSite: (entry) async {
            deleted.add(entry);
            return true;
          },
        ),
      );
      await _openDialog(tester);

      await tester.ensureVisible(find.text('导入影视站'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('导入影视站'));
      await tester.pump();
      // 编辑态：卸载角标出现。
      expect(
        find.byKey(const ValueKey('site-grid-uninstall-i-video')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('site-grid-uninstall-i-video')),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('删除导入站'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('site-grid-delete-confirm-ok')),
      );
      await tester.pump(const Duration(milliseconds: 400));
      // 进回收站软删：真删回调还没调，列表消失。
      expect(deleted, isEmpty);
      expect(find.text('导入影视站'), findsNothing);
      expect(SiteRecycleBin.instance.count, 1);

      // 点回收站弹窗口，恢复回原位置。
      await tester.tap(find.byKey(const ValueKey('site-grid-edit-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('site-grid-recycle-bin')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-recycle-bin-dialog')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('site-recycle-restore-i-video')),
      );
      await tester.pumpAndSettle();
      expect(SiteRecycleBin.instance.count, 0);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('导入影视站'), findsOneWidget);
    });

    testWidgets('确认框点取消不进回收站、不摘行', (tester) async {
      await _pumpHost(
        tester,
        _Host(
          initialZone: SiteGridZone.import,
          onDeleteSite: (_) async => true,
        ),
      );
      await _openDialog(tester);

      await tester.ensureVisible(find.text('导入影视站'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('导入影视站'));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('site-grid-uninstall-i-video')),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(
        find.byKey(const ValueKey('site-grid-delete-confirm-cancel')),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(SiteRecycleBin.instance.count, 0);
      expect(find.text('导入影视站'), findsOneWidget);
    });

    testWidgets('点站名选中并关闭，返回站 id', (tester) async {
      await _pumpHost(tester, const _Host());
      await _openDialog(tester);

      await tester.tap(find.byKey(const ValueKey('site-grid-adult-adult')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('午夜内置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('午夜内置'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('site-grid-dialog')), findsNothing);
      final state = tester.state<_HostState>(find.byType(_Host));
      expect(state.picked, 'b-mid');
    });
  });

  group('resolveCurrentSiteId', () {
    test('当前站在表里就留着', () {
      expect(resolveCurrentSiteId('b', ['a', 'b', 'c']), 'b');
    });

    test('当前站不在表里就回落首站', () {
      expect(resolveCurrentSiteId('gone', ['a', 'b']), 'a');
    });

    test('表空了回 null，调用方保留旧站', () {
      expect(resolveCurrentSiteId('gone', []), isNull);
    });

    test('当前站为空也回落首站', () {
      expect(resolveCurrentSiteId(null, ['a', 'b']), 'a');
    });
  });
}
