// XP 弹窗深色主题字看不见回归（2026-12-05 用户 12.27 真机实报）：
//
// 现象：深色主题下「导入站点」窗与剪贴板「温馨提示」窗，窗体是 XP 壳
// 的米白底，文字却是按深紫底写的白字 / 跟了 App 深色主题的浅字，
// 白字落米白底几乎看不见；次级小字更淡。
//
// 根因：弹窗内容当年按深底 moyiSheetFill 写死浅字，迁进米底 XP 壳后
// 深底没跟来；没写色的控件则从 App 主题漏进浅色。写死的 color 壳层
// 压不过（子 widget 样式优先于一切祖先机制），修法＝壳层给内容区立
// 自己的文字环境（XpSurfaceScope）＋调用点清掉写死浅色。
//
// 本文件把「看得清」写成具体断言：取每个 Text 的有效色（祖先
// DefaultTextStyle 与自身 style 合并后的 color，半透明色先合成到
// 底色上），与内容底（米色 / 按钮银面 / 深底）算 WCAG 对比度，
// 标题 / 正文 / 小字 / 按钮字一律要求 ≥ 4.5。

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_clipboard.dart';
import 'package:fqapp/hiker/hiker_sites.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/site_import_flow.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_dialog_shell.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

final _beige = XpPalette.beige; // 主题动态色板后非 const
const _silverFace = Color(0xFFD6D0C4); // xp_dialog 动作行 TextButton 底
const _darkSheet = Color(0xFF1A0F3C); // moyiSheetFill：深底调用点自带底

/// 取 [finder] 命中的 Text 的有效色：DefaultTextStyle 链与自身 style
/// 合并后的 color（与 Flutter 实际绘制口径一致）。
Color _effectiveTextColor(WidgetTester tester, Finder finder) {
  final element = tester.element(finder);
  final widget = element.widget as Text;
  var style = DefaultTextStyle.of(element).style;
  if (widget.style != null) style = style.merge(widget.style);
  return style.color ?? Colors.black;
}

/// WCAG 对比度：前景半透明时先合成到底色上再算。
double _contrastOn(Color fg, Color bg) {
  final flat = Color.alphaBlend(fg, bg);
  final l1 = flat.computeLuminance();
  final l2 = bg.computeLuminance();
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

void _expectReadable(
  WidgetTester tester,
  Finder finder,
  Color bg, {
  required String what,
}) {
  final color = _effectiveTextColor(tester, finder);
  final ratio = _contrastOn(color, bg);
  expect(
    ratio,
    greaterThanOrEqualTo(4.5),
    reason: '$what 有效色 $color 在底色 $bg 上对比度 ${ratio.toStringAsFixed(2)}，不足 4.5',
  );
}

String _shareCode() {
  final rule = {
    'title': '测试规则',
    'author': '作者',
    'type': 'video',
    'url': 'hiker://empty##https://example.com/list',
    'col_type': 'movie_3',
    'find_rule': 'js:\nsetResult([]);',
    'searchFind': '',
  };
  final payload = base64Encode(utf8.encode(jsonEncode(rule)));
  return '海阔视界规则分享，当前分享的是：小程序￥home_rule￥$payload￥';
}

Widget _host({
  required ThemeData theme,
  required void Function(BuildContext) onOpen,
}) {
  return MaterialApp(
    theme: theme,
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => onOpen(context),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('实报面 1：导入站点分流框', () {
    for (final brightness in [Brightness.dark, Brightness.light]) {
      testWidgets('${brightness.name} 主题下三行标题/小字/取消都可读', (tester) async {
        await tester.pumpWidget(
          _host(
            theme: AppTheme.createTheme(brightness),
            onOpen: (context) =>
                runSiteImportFlow(context, includeHikerRoute: true),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('site-import-route-dialog')),
          findsOneWidget,
        );
        for (final title in ['导入本地文件', '导入海阔规则', '添加远程配置']) {
          _expectReadable(
            tester,
            find.text(title),
            _beige,
            what: '行标题「$title」',
          );
        }
        for (final sub in [
          '从手机里选 .py/.json/.html 文件，可多选批量导入',
          '海阔小程序规则：选文件、粘贴口令或填链接，导入后进「小程序」页签',
          '填 TVBox 配置或猫源 js 地址，也能选本地文件',
        ]) {
          _expectReadable(tester, find.text(sub), _beige, what: '行小字「$sub」');
        }
        _expectReadable(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('site-import-route-cancel')),
            matching: find.byType(Text),
          ),
          _silverFace,
          what: '取消按钮字',
        );

        await tester.tap(
          find.byKey(const ValueKey('site-import-route-cancel')),
        );
        await tester.pumpAndSettle();
      });
    }
  });

  group('实报面 2：剪贴板海阔口令「温馨提示」框', () {
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return {'text': _shareCode()};
            }
            return null;
          });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    for (final brightness in [Brightness.dark, Brightness.light]) {
      testWidgets('${brightness.name} 主题下正文与两个按钮都可读', (tester) async {
        await tester.pumpWidget(
          _host(
            theme: AppTheme.createTheme(brightness),
            onOpen: (context) => maybePromptHaikuoClipboardImport(
              context,
              seenStore: InMemoryHaikuoClipboardSeenStore(),
              autoImport: false,
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('hiker-clipboard-confirm')),
          findsOneWidget,
        );
        _expectReadable(
          tester,
          find.textContaining('剪贴板检测到小程序规则'),
          _beige,
          what: '温馨提示正文',
        );
        for (final key in [
          'hiker-clipboard-confirm-cancel',
          'hiker-clipboard-confirm-ok',
        ]) {
          _expectReadable(
            tester,
            find.descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(Text),
            ),
            _silverFace,
            what: '按钮「$key」',
          );
        }

        await tester.tap(
          find.byKey(const ValueKey('hiker-clipboard-confirm-cancel')),
        );
        await tester.pumpAndSettle();
      });
    }
  });

  group('壳层环境兜底', () {
    testWidgets('XpAlertDialog 里没写色的 Text/ListTile/TextField 在深色主题下也可读', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.dark),
          home: const Scaffold(
            body: Center(
              child: XpAlertDialog(
                title: Text('标题'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('纯文本一行'),
                    ListTile(title: Text('列表标题'), subtitle: Text('列表小字')),
                    TextField(
                      decoration: InputDecoration(
                        labelText: '字段标签',
                        hintText: '字段提示',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final text in ['纯文本一行', '列表标题', '列表小字', '字段标签', '字段提示']) {
        _expectReadable(tester, find.text(text), _beige, what: '无色控件「$text」');
      }
    });

    testWidgets('XpDialogShell 深底配浅字、米底配深字', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.dark),
          home: Scaffold(
            body: Column(
              children: [
                XpDialogShell(
                  title: '深底窗',
                  contentColor: _darkSheet,
                  child: Text('深底无色字'),
                ),
                XpDialogShell(
                  title: '米底窗',
                  contentColor: _beige,
                  child: Text('米底无色字'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _expectReadable(tester, find.text('深底无色字'), _darkSheet, what: '深底窗无色字');
      _expectReadable(tester, find.text('米底无色字'), _beige, what: '米底窗无色字');
    });
  });
}
