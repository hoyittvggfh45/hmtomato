// 更换播放源码链接（一键换域名，2026-12-05 定版口径）验收：
// 1. 纯函数：新域名归一（裸域名/带端口/粘完整地址只取
//    host/非法回 null）；host 抽取（多链接格、磁力不抽、
//    去重）；单格换 host（只换目标域名、scheme/路径/参数
//    不动、端口随新域名走、前缀假域名不误伤）。
// 2. 引擎（假 sqflite 后端）：盘点全表全列出域名清单与按
//    列条数；执行只换 who's 老域名 v-proxy.imgcaches.cc
//    （播放列＋封面列＋头像列全覆盖、按列报数）、别家域名
//    一字不动、先备份；换完再换回 needed=false 不动笔。
// 3. 管理页接线：挂载条目与导入库卡都有入口；弹窗里别家
//    域名只展示、老域名可换、默认新域名 v.hersav.me、换
//    完不关窗出按列结果并就地重盘；没有老域名时明示「这
//    个库不用换」、没有执行钮。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_link_rewrite.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/link_swap_memory.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports, depend_on_referenced_packages
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

void main() {
  group('新域名归一 parseNewHostInput', () {
    test('裸域名；带端口也只取 host（新域名不带端口）', () {
      expect(parseNewHostInput('v.hersav.me'), 'v.hersav.me');
      expect(parseNewHostInput(' example.com:8080 '), 'example.com');
    });

    test('粘完整地址只取 host（路径/查询/端口丢弃）', () {
      expect(
        parseNewHostInput('https://v.hersav.me/v/list?x=1#f'),
        'v.hersav.me',
      );
      expect(parseNewHostInput('http://a.com:9000/'), 'a.com');
    });

    test('非法输入回 null', () {
      expect(parseNewHostInput(''), isNull);
      expect(parseNewHostInput('a b.com'), isNull);
      expect(parseNewHostInput('ftp://a.com'), isNull);
      expect(parseNewHostInput('localhost'), isNull);
      expect(parseNewHostInput('a.com:notaport'), isNull);
      expect(parseNewHostInput('a.com:99999'), isNull);
      expect(parseNewHostInput('-bad.com'), isNull);
    });
  });

  group('host 抽取 extractHttpHosts', () {
    test('单链接、多链接格、去重保序', () {
      expect(
        extractHttpHosts('https://v-proxy.imgcaches.cc/a/b.m3u8?x=1'),
        ['v-proxy.imgcaches.cc'],
      );
      expect(
        extractHttpHosts(
          '第1集\$https://cdn1.example.com/1.m3u8#第2集\$http://cdn2.example.com/2.m3u8',
        ),
        ['cdn1.example.com', 'cdn2.example.com'],
      );
      expect(
        extractHttpHosts(
          'https://a.com/1 https://a.com/2 https://b.com/3',
        ),
        ['a.com', 'b.com'],
      );
    });

    test('磁力/相对地址/纯文本抽不出', () {
      expect(extractHttpHosts('magnet:?xt=urn:btih:abc'), isEmpty);
      expect(extractHttpHosts('/relative/path'), isEmpty);
      expect(extractHttpHosts('标题里没有链接'), isEmpty);
      expect(extractHttpHosts(''), isEmpty);
    });

    test('大写 scheme/host 归小写、带端口只取 host', () {
      expect(extractHttpHosts('HTTPS://V-PROXY.IMGCACHES.CC:8443/a'), [
        'v-proxy.imgcaches.cc',
      ]);
    });

    test('带 userinfo 的链接抽出真 host', () {
      expect(extractHttpHosts('http://user:pass@v-proxy.imgcaches.cc/a'), [
        'v-proxy.imgcaches.cc',
      ]);
      // 路径里的 @ 不是 userinfo：host 仍是第一个域名。
      expect(extractHttpHosts('http://a.com/x@y.com'), ['a.com']);
    });
  });

  group('单格换 host rewriteCellLinkHost', () {
    const old = kWhosLegacyLinkHost;

    test('只换 host：scheme/路径/查询/片段原样', () {
      expect(
        rewriteCellLinkHost(
          'http://v-proxy.imgcaches.cc/v/1.m3u8?token=abc#t=3',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'http://v.hersav.me/v/1.m3u8?token=abc#t=3',
      );
    });

    test('多链接格只换目标域名，别家域名一字不动', () {
      expect(
        rewriteCellLinkHost(
          '第1集\$https://v-proxy.imgcaches.cc/1.m3u8'
          '#第2集\$https://streamfastpro.example.com/2.m3u8',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        '第1集\$https://v.hersav.me/1.m3u8'
        '#第2集\$https://streamfastpro.example.com/2.m3u8',
      );
    });

    test('端口：命中后整段 authority 换新、老端口不保留', () {
      expect(
        rewriteCellLinkHost(
          'https://v-proxy.imgcaches.cc:8443/a',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'https://v.hersav.me/a',
      );
    });

    test('变体形态照样命中（残留 1 条的根因形态）', () {
      // 大写 host：scheme 大小写原样、host 换新。
      expect(
        rewriteCellLinkHost(
          'HTTPS://V-PROXY.IMGCACHES.CC/A',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'HTTPS://v.hersav.me/A',
      );
      // 域名后带空格。
      expect(
        rewriteCellLinkHost(
          'https://v-proxy.imgcaches.cc /v/1.m3u8',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'https://v.hersav.me /v/1.m3u8',
      );
      // 无路径、整段就是域名。
      expect(
        rewriteCellLinkHost(
          'https://v-proxy.imgcaches.cc',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'https://v.hersav.me',
      );
      // userinfo 保留、老端口去掉。
      expect(
        rewriteCellLinkHost(
          'http://user:pass@v-proxy.imgcaches.cc:8443/a',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        'http://user:pass@v.hersav.me/a',
      );
    });

    test('不误伤：前缀假域名、磁力、无目标域名回 null', () {
      expect(
        rewriteCellLinkHost(
          'https://v-proxy.imgcaches.cc.evil.com/a',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        isNull,
      );
      expect(
        rewriteCellLinkHost(
          'https://notv-proxy.imgcaches.cc/a',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        isNull,
      );
      expect(
        rewriteCellLinkHost(
          'magnet:?xt=urn:btih:abc',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        isNull,
      );
      expect(
        rewriteCellLinkHost(
          'https://eemmhh01.example.com/a',
          oldHost: old,
          newHost: 'v.hersav.me',
        ),
        isNull,
      );
    });
  });

  group('引擎 ActressDbLinkRewriter（假后端）', () {
    late _SwapFakeBackend backend;
    late Directory tempDir;
    late File dbFile;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('host_swap_');
      dbFile = File('${tempDir.path}/lib.db')
        ..writeAsBytesSync(List.filled(64, 7));
      backend = _SwapFakeBackend();
      databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
    });

    tearDown(() {
      databaseFactory = null;
      // 换域名的记忆是单例：这一组跑完把它清干净，别把域名带到
      // 后面的弹窗测试（默认新域名会被记忆覆盖）。
      LinkSwapMemory.instance = LinkSwapMemory();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('盘点：全表全列、按列条数（含变体行）、老域名排第一', () async {
      final stats = await const ActressDbLinkRewriter().scanByPath(
        dbFile.path,
      );
      expect(stats.first.host, kWhosLegacyLinkHost);
      final legacy = stats.first;
      expect(legacy.rowsByColumn, {
        'results.url': 5,
        'results.video_url': 2,
        'videos.pic_url': 1,
        'actresses.avatar': 1,
      });
      expect(legacy.totalRows, 9);
      final other = stats.singleWhere((s) => s.host == 'cdn.example.net');
      expect(other.rowsByColumn, {'results.video_url': 1, 'videos.m3u8_url': 1});
    });

    test('执行：只换老域名（含全部变体行）、按列报数、先备份、别家一字不动', () async {
      final outcome = await const ActressDbLinkRewriter()
          .swapWhosLegacyHost(
            dbPath: dbFile.path,
            newHostInput: 'v.hersav.me',
          );
      expect(outcome.needed, isTrue);
      expect(outcome.changedByColumn, {
        'results.url': 5,
        'results.video_url': 2,
        'videos.pic_url': 1,
        'actresses.avatar': 1,
      });
      expect(outcome.totalChanged, 9);
      expect(File(outcome.backupPath!).existsSync(), isTrue);
      // 老域名行已换、路径保留。
      expect(
        backend.value('results', 1, 'url'),
        'https://v.hersav.me/detail/1',
      );
      expect(
        backend.value('results', 1, 'video_url'),
        'https://v.hersav.me/v/1.m3u8',
      );
      expect(
        backend.value('videos', 1, 'pic_url'),
        'https://v.hersav.me/pic/1.jpg',
      );
      expect(
        backend.value('actresses', 1, 'avatar'),
        'https://v.hersav.me/avatar/1.jpg',
      );
      // 变体行全部换到位：大写 host（scheme 大小写保留）、
      // 域名后带空格、无路径整段域名、userinfo＋老端口。
      expect(
        backend.value('results', 4, 'url'),
        'HTTPS://v.hersav.me/detail/4',
      );
      expect(
        backend.value('results', 5, 'video_url'),
        'https://v.hersav.me /v/5.m3u8',
      );
      expect(backend.value('results', 6, 'url'), 'https://v.hersav.me');
      expect(
        backend.value('results', 7, 'url'),
        'http://user:pass@v.hersav.me/detail/7',
      );
      // 别家域名与磁力一字不动。
      expect(
        backend.value('results', 2, 'video_url'),
        'https://cdn.example.net/v/2.m3u8',
      );
      expect(
        backend.value('videos', 1, 'm3u8_url'),
        'https://cdn.example.net/v/9.m3u8',
      );
      expect(
        backend.value('results', 2, 'magnet_list'),
        'magnet:?xt=urn:btih:abc',
      );
    });

    test('换完再换：needed=false、不备份不动笔', () async {
      const rewriter = ActressDbLinkRewriter();
      await rewriter.swapWhosLegacyHost(
        dbPath: dbFile.path,
        newHostInput: 'v.hersav.me',
      );
      final bakCount = tempDir
          .listSync()
          .where((f) => f.path.contains('.bak'))
          .length;
      final second = await rewriter.swapWhosLegacyHost(
        dbPath: dbFile.path,
        newHostInput: 'other.example.com',
      );
      expect(second.needed, isFalse);
      expect(second.totalChanged, 0);
      expect(second.backupPath, isNull);
      expect(
        tempDir.listSync().where((f) => f.path.contains('.bak')).length,
        bakCount,
      );
    });

    test('点名别家域名：数据层中文拒绝、一行不动、不备份', () async {
      await expectLater(
        const ActressDbLinkRewriter().swapHost(
          dbPath: dbFile.path,
          oldHost: 'cdn.example.net',
          newHostInput: 'v.hersav.me',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('只换'),
          ),
        ),
      );
      expect(
        backend.value('results', 2, 'video_url'),
        'https://cdn.example.net/v/2.m3u8',
      );
      expect(
        backend.value('results', 1, 'url'),
        'https://v-proxy.imgcaches.cc/detail/1',
      );
      expect(
        tempDir.listSync().where((f) => f.path.contains('.bak')),
        isEmpty,
      );
    });

    test('新域名非法/与旧同名：抛中文 FormatException、不动笔', () async {
      const rewriter = ActressDbLinkRewriter();
      await expectLater(
        rewriter.swapWhosLegacyHost(
          dbPath: dbFile.path,
          newHostInput: 'not a domain',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        rewriter.swapWhosLegacyHost(
          dbPath: dbFile.path,
          newHostInput: kWhosLegacyLinkHost,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        backend.value('results', 1, 'url'),
        'https://v-proxy.imgcaches.cc/detail/1',
      );
    });
  });

  group('管理页接线（换域名弹窗）', () {
    late Directory tempDir;
    late Directory storeDir;
    late File libFile;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('host_swap_page_');
      storeDir = Directory('${tempDir.path}/store')..createSync();
      libFile = File('${tempDir.path}/全球丽影库.db')
        ..writeAsBytesSync(List.filled(128, 3));
      File('${storeDir.path}/mounted_libraries.json').writeAsStringSync(
        jsonEncode([
          {'p': libFile.path, 'n': '全球丽影库.db', 's': 128, 'at': 1},
        ]),
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      required Future<List<LinkDomainStat>> Function(String) scanner,
      Future<LinkHostSwapOutcome> Function({
        required String dbPath,
        required String newHostInput,
      })? runner,
    }) async {
      tester.view.physicalSize = const Size(800, 2800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final externalDb = File('${tempDir.path}/external.db')
        ..writeAsStringSync('EXTDB');
      final importedDb = File('${tempDir.path}/imported.db')
        ..writeAsStringSync('IMPDB');
      final source = ActressDbSource(
        externalPath: () async => externalDb.path,
        importedPath: () async => importedDb.path,
        worksCounter: (_) async => 42,
        isIOS: () => false,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: ActressDbManagePage(
              source: source,
              importService: ActressDbImportService(
                source: source,
                dbValidator: (_) async =>
                    const ActressDbValidation(ok: true, works: 1),
                dbVersionChecker: (_) async => (
                  info: const ActressLibraryVersionInfo(
                    format: 'actress_library',
                    formatVersion: '1',
                    coreVersion: '2026.11.27',
                    libraryVersion: '20261127v5',
                  ),
                  error: null,
                ),
              ),
              magnetLibrariesLoader: () async => [],
              mountStore: MountedLibraryStore(
                directoryResolver: () async => storeDir,
              ),
              onLibraryChanged: () async {},
              linkRewriteScanner: scanner,
              linkRewriteFormatProbe: (_) async => '爬虫成果库',
              linkRewriteRunner: runner,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 800));
      });
      await tester.pump();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find
            .byKey(ValueKey('mount-rewrite-host-${libFile.path}'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
    }

    testWidgets('有老域名：别家只展示、默认新域名、换完不关窗出按列结果并重盘', (
      tester,
    ) async {
      var scanCalls = 0;
      await pumpPage(
        tester,
        scanner: (_) async {
          scanCalls++;
          if (scanCalls == 1) {
            return const [
              LinkDomainStat(
                host: kWhosLegacyLinkHost,
                rowsByColumn: {'results.url': 10, 'results.video_url': 8},
              ),
              LinkDomainStat(
                host: 'streamfastpro.example.com',
                rowsByColumn: {'videos.m3u8_url': 99},
              ),
            ];
          }
          return const [
            LinkDomainStat(
              host: kWhosCurrentLinkHost,
              rowsByColumn: {'results.url': 10, 'results.video_url': 8},
            ),
            LinkDomainStat(
              host: 'streamfastpro.example.com',
              rowsByColumn: {'videos.m3u8_url': 99},
            ),
          ];
        },
        runner: ({required dbPath, required newHostInput}) async =>
            const LinkHostSwapOutcome(
              oldHost: kWhosLegacyLinkHost,
              newHost: kWhosCurrentLinkHost,
              changedByColumn: {'results.url': 10, 'results.video_url': 8},
              backupPath: '/tmp/lib.db.bak',
              needed: true,
            ),
      );
      final button = find.byKey(
        ValueKey('mount-rewrite-host-${libFile.path}'),
      );
      expect(button, findsOneWidget);
      await tester.scrollUntilVisible(button, 200);
      await tester.tap(button);
      await tester.pumpAndSettle();

      // 别家域名只展示、老域名在列、新域名默认 v.hersav.me。
      expect(find.text('streamfastpro.example.com'), findsOneWidget);
      expect(find.text('别家来源，不换'), findsOneWidget);
      expect(find.text("who's 老域名，可换"), findsOneWidget);
      expect(find.text(kWhosLegacyLinkHost), findsWidgets);
      final input = tester.widget<TextField>(
        find.byKey(const ValueKey('link-rewrite-input')),
      );
      expect(input.controller!.text, kWhosCurrentLinkHost);

      await tester.tap(find.byKey(const ValueKey('link-rewrite-confirm')));
      await tester.pumpAndSettle();

      // 弹窗没关、结果按列报数、清单已就地重盘（老域名消失）。
      expect(find.byKey(const ValueKey('link-rewrite-result')), findsOneWidget);
      expect(find.textContaining('共改 18 行'), findsOneWidget);
      expect(find.textContaining('results.url 10 行'), findsOneWidget);
      expect(scanCalls, 2);
      expect(find.text(kWhosCurrentLinkHost), findsWidgets);
    });

    testWidgets('没有老域名：明示不用换、没有执行钮', (tester) async {
      await pumpPage(
        tester,
        scanner: (_) async => const [
          LinkDomainStat(
            host: 'streamfastpro.example.com',
            rowsByColumn: {'videos.m3u8_url': 99},
          ),
        ],
      );
      final button = find.byKey(
        ValueKey('mount-rewrite-host-${libFile.path}'),
      );
      await tester.scrollUntilVisible(button, 200);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('link-rewrite-not-needed')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('link-rewrite-confirm')), findsNothing);
      expect(find.byKey(const ValueKey('link-rewrite-input')), findsNothing);
    });

    testWidgets('导入库卡也有入口、能打开弹窗', (tester) async {
      await pumpPage(
        tester,
        scanner: (_) async => const [
          LinkDomainStat(
            host: kWhosLegacyLinkHost,
            rowsByColumn: {'videos.pic_url': 3},
          ),
        ],
      );
      final button = find.byKey(
        const ValueKey('dual-rewrite-host-imported'),
      );
      expect(button, findsOneWidget);
      await tester.scrollUntilVisible(button, 200);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('link-rewrite-input')), findsOneWidget);
    });
  });

  // 2026-12-07 用户令「替换成功、db 文件没保存新域名；版本更新/卸载
  // 重做重新挂载又要换」的验收：换完要留下戳记，重挂一份老库时要
  // 照记忆的域名自动补换，不用用户再点一次。
  group('换完不白换：戳记 + 重新挂载自动补换', () {
    late _SwapFakeBackend backend;
    late Directory tempDir;
    late File dbFile;
    late Directory memoryDir;
    late Directory mirrorDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('host_swap_auto_');
      memoryDir = Directory.systemTemp.createTempSync('host_swap_mem_');
      mirrorDir = Directory.systemTemp.createTempSync('host_swap_mirror_');
      dbFile = File('${tempDir.path}/lib.db')
        ..writeAsBytesSync(List.filled(64, 7));
      backend = _SwapFakeBackend();
      databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
      // 镜像目录也注入临时目录：单测绝不碰真机 MYTV 路径，
      // 各例之间也不靠残留镜像串味。
      LinkSwapMemory.instance = LinkSwapMemory(
        directoryResolver: () async => memoryDir,
        mirrorDirectoryResolver: () async => mirrorDir,
      );
    });

    tearDown(() {
      databaseFactory = null;
      LinkSwapMemory.instance = LinkSwapMemory();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      if (memoryDir.existsSync()) memoryDir.deleteSync(recursive: true);
      if (mirrorDir.existsSync()) mirrorDir.deleteSync(recursive: true);
    });

    test('换完记戳记：同一份、没改动的文件不再重复扫/重复换', () async {
      const rewriter = ActressDbLinkRewriter();
      final first = await rewriter.swapWhosLegacyHost(
        dbPath: dbFile.path,
        newHostInput: 'v.hersav.me',
      );
      expect(first.residualRows, 0);
      final remembered = await LinkSwapMemory.instance.defaultNewHost();
      expect(remembered, 'v.hersav.me');
      // 文件没变：自动补换直接跳过（返回 null＝不用动）。
      expect(
        await rewriter.autoReapplyIfNeeded(dbPath: dbFile.path),
        isNull,
      );
    });

    test('文件被换回老库（重新挂载/覆盖安装）：按记忆的域名自动再换一次', () async {
      const rewriter = ActressDbLinkRewriter();
      await rewriter.swapWhosLegacyHost(
        dbPath: dbFile.path,
        newHostInput: 'v.hersav.me',
      );
      // 模拟「用户重装后又把 MYTV/db 里那份老库拷回来」：库内容回到
      // 老域名、文件戳记也变了。
      backend = _SwapFakeBackend();
      databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
      dbFile.writeAsStringSync(
        'x https://v-proxy.imgcaches.cc/v/1.m3u8 y',
        mode: FileMode.append,
      );
      expect(backend.value('results', 1, 'url'),
          'https://v-proxy.imgcaches.cc/detail/1');

      final healed = await rewriter.autoReapplyIfNeeded(dbPath: dbFile.path);
      expect(healed, isNotNull);
      expect(healed!.oldHost, kWhosLegacyLinkHost);
      expect(healed.newHost, 'v.hersav.me');
      expect(healed.residualRows, 0);
      expect(
        backend.value('results', 1, 'url'),
        'https://v.hersav.me/detail/1',
      );
    });

    test('没有记忆的新域名：自动补换什么都不动', () async {
      const rewriter = ActressDbLinkRewriter();
      dbFile.writeAsStringSync(
        'x https://v-proxy.imgcaches.cc/v/1.m3u8 y',
        mode: FileMode.append,
      );
      expect(
        await rewriter.autoReapplyIfNeeded(dbPath: dbFile.path),
        isNull,
      );
      expect(
        backend.value('results', 1, 'url'),
        'https://v-proxy.imgcaches.cc/detail/1',
      );
    });

    test('文件里没有老域名：记一笔戳记后直接返回，不开写连接', () async {
      final file = File('${tempDir.path}/clean.db')
        ..writeAsBytesSync(List.filled(32, 1));
      await LinkSwapMemory.instance.rememberDefaultHost('v.hersav.me');
      expect(
        await const ActressDbLinkRewriter().autoReapplyIfNeeded(
          dbPath: file.path,
        ),
        isNull,
      );
      expect(
        await const ActressDbLinkRewriter().fileHasLegacyHost(file.path),
        isFalse,
      );
    });

    test('卸载重装模拟：私有记忆被清后，MYTV 镜像把域名接回来并自动补换', () async {
      const rewriter = ActressDbLinkRewriter();
      await rewriter.swapWhosLegacyHost(
        dbPath: dbFile.path,
        newHostInput: 'v.hersav.me',
      );
      // 换完两份记忆都要落盘：私有 JSON ＋ MYTV 镜像。
      expect(
        File('${memoryDir.path}/link_swap_memory.json').existsSync(),
        isTrue,
      );
      expect(
        File('${mirrorDir.path}/.wanyuan-tongguan_link_swap.json').existsSync(),
        isTrue,
      );
      // 模拟卸载重装：私有目录被清（全新空目录），镜像目录不变。
      final freshMemoryDir = Directory.systemTemp.createTempSync(
        'host_swap_mem_fresh_',
      );
      addTearDown(() {
        if (freshMemoryDir.existsSync()) {
          freshMemoryDir.deleteSync(recursive: true);
        }
      });
      LinkSwapMemory.instance = LinkSwapMemory(
        directoryResolver: () async => freshMemoryDir,
        mirrorDirectoryResolver: () async => mirrorDir,
      );
      // 私有文件不在，域名必须从镜像接回来（修前这里是 null）。
      expect(
        await LinkSwapMemory.instance.defaultNewHost(),
        'v.hersav.me',
      );
      // 模拟「重装后从 MYTV/db 重新挂载一份老库」：库内容回到
      // 老域名、文件戳记也变了。
      backend = _SwapFakeBackend();
      databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
      dbFile.writeAsStringSync(
        'x https://v-proxy.imgcaches.cc/v/1.m3u8 y',
        mode: FileMode.append,
      );
      final healed = await rewriter.autoReapplyIfNeeded(dbPath: dbFile.path);
      expect(healed, isNotNull);
      expect(healed!.oldHost, kWhosLegacyLinkHost);
      expect(healed.newHost, 'v.hersav.me');
      expect(healed.residualRows, 0);
      expect(
        backend.value('results', 1, 'url'),
        'https://v.hersav.me/detail/1',
      );
    });

    test('镜像目录不存在：recordSwap 时尽力建出目录并落盘镜像', () async {
      final missingMirrorDir = Directory(
        '${tempDir.path}/not_created_yet/MYTV',
      );
      expect(missingMirrorDir.existsSync(), isFalse);
      LinkSwapMemory.instance = LinkSwapMemory(
        directoryResolver: () async => memoryDir,
        mirrorDirectoryResolver: () async => missingMirrorDir,
      );
      await LinkSwapMemory.instance.recordSwap(
        dbPath: dbFile.path,
        oldHost: kWhosLegacyLinkHost,
        newHost: 'v.hersav.me',
      );
      expect(missingMirrorDir.existsSync(), isTrue);
      expect(
        File('${missingMirrorDir.path}/.wanyuan-tongguan_link_swap.json')
            .existsSync(),
        isTrue,
      );
    });
  });
  // 批量查找老域名批量替换（2026-12-10 用户令）：自动扫全部
  // 库列命中、手动输入域名查；逐库换、失败从 .bak 还原。
  group('批量 ActressDbLinkRewriter.scanAllWhosLegacy / swapAllWhosLegacyBatch（假后端）', () {
    late _SwapFakeBackend backend;
    late Directory tempDir;
    late File libA;
    late File libB;
    late List<int> libAOriginalBytes;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('host_swap_batch_');
      // 真实文件里要有老域名字节，批量扫描的字节预筛才会开库全扫。
      libAOriginalBytes = [
        ...utf8.encode('x https://v-proxy.imgcaches.cc/v/1.m3u8 y'),
        ...List.filled(64, 7),
      ];
      libA = File('${tempDir.path}/a.db')
        ..writeAsBytesSync(libAOriginalBytes);
      libB = File('${tempDir.path}/b.db')
        ..writeAsBytesSync(List.filled(64, 7));
      backend = _SwapFakeBackend();
      databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
    });

    tearDown(() {
      databaseFactory = null;
      LinkSwapMemory.instance = LinkSwapMemory();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    List<({String name, String dbPath, bool isImported})> libs(
      File a,
      File b,
    ) => [
      (name: '库A', dbPath: a.path, isImported: false),
      (name: '库B', dbPath: b.path, isImported: false),
    ];

    test('自动扫描：有老域名的库数出按列分布、无老域名的库记 0 行且不开全扫', () async {
      const rewriter = ActressDbLinkRewriter();
      final entries = await rewriter.scanAllWhosLegacy(libs(libA, libB));
      expect(entries.length, 2);
      expect(entries[0].legacyRows, 9);
      expect(entries[0].rowsByColumn, {
        'results.url': 5,
        'results.video_url': 2,
        'videos.pic_url': 1,
        'actresses.avatar': 1,
      });
      expect(entries[1].legacyRows, 0);
      expect(entries[1].rowsByColumn, isEmpty);
      // 无老域名库只走字节预筛：假后端一次 SELECT 都没被调到。
      final callsBefore = backend.selectCalls;
      await rewriter.scanAllWhosLegacy([
        (name: '库B', dbPath: libB.path, isImported: false),
      ]);
      expect(backend.selectCalls, callsBefore);
    });

    test('手动查找：输入别家域名只数命中、不影响自动口径', () async {
      const rewriter = ActressDbLinkRewriter();
      final entries = await rewriter.scanAllWhosLegacy(
        libs(libA, libB),
        searchHost: 'cdn.example.net',
      );
      expect(entries[0].legacyRows, 2);
      expect(entries[0].rowsByColumn, {
        'results.video_url': 1,
        'videos.m3u8_url': 1,
      });
      // 假后端是共享内存表（不分库），第二份库同数；真库各扫各的。
      expect(entries[1].legacyRows, 2);
    });

    test('批量执行：逐库换、按列报数、每库有 .bak、残留 0、不用换的库不动笔', () async {
      const rewriter = ActressDbLinkRewriter();
      final results = await rewriter.swapAllWhosLegacyBatch(
        dbPaths: [libA.path, libB.path],
        newHostInput: 'v.hersav.me',
      );
      expect(results.length, 2);
      expect(results[0].restored, isFalse);
      expect(results[0].outcome.needed, isTrue);
      expect(results[0].outcome.totalChanged, 9);
      expect(results[0].outcome.residualRows, 0);
      expect(File(results[0].outcome.backupPath!).existsSync(), isTrue);
      expect(results[1].outcome.needed, isFalse);
      expect(results[1].outcome.backupPath, isNull);
      expect(
        await LinkSwapMemory.instance.defaultNewHost(),
        'v.hersav.me',
      );
    });

    test('回滚：库中途抛错，该库内容一字未动、已从备份还原、其他库不受影响', () async {
      backend.failUpdate = true;
      const rewriter = ActressDbLinkRewriter();
      final results = await rewriter.swapAllWhosLegacyBatch(
        dbPaths: [libA.path],
        newHostInput: 'v.hersav.me',
      );
      expect(results.length, 1);
      expect(results[0].restored, isTrue);
      expect(results[0].outcome.errorZh, contains('已从备份还原'));
      expect(libA.readAsBytesSync(), libAOriginalBytes);
      expect(
        tempDir.listSync().where((f) => f.path.contains('.bak')),
        isNotEmpty,
      );
    });

    test('回滚：复核残留 > 0 同样走还原分支', () async {
      backend.countLegacyPositive = true;
      const rewriter = ActressDbLinkRewriter();
      final results = await rewriter.swapAllWhosLegacyBatch(
        dbPaths: [libA.path],
        newHostInput: 'v.hersav.me',
      );
      expect(results[0].restored, isTrue);
      expect(results[0].outcome.errorZh, contains('复核残留'));
      expect(results[0].outcome.errorZh, contains('已从备份还原'));
    });
  });

  group('管理页接线（批量更换老域名弹窗）', () {
    late Directory tempDir;
    late Directory storeDir;
    late File libFile;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('host_swap_batch_page_');
      storeDir = Directory('${tempDir.path}/store')..createSync();
      libFile = File('${tempDir.path}/全球丽影库.db')
        ..writeAsBytesSync(List.filled(128, 3));
      File('${storeDir.path}/mounted_libraries.json').writeAsStringSync(
        jsonEncode([
          {'p': libFile.path, 'n': '全球丽影库.db', 's': 128, 'at': 1},
        ]),
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      Future<List<BatchLinkScanEntry>> Function(
        List<({String name, String dbPath, bool isImported})> libraries, {
        String? searchHost,
      })? batchScanner,
      Future<List<BatchLinkSwapEntry>> Function({
        required List<String> dbPaths,
        required String newHostInput,
        void Function(int done, int total, String dbPath)? onProgress,
        bool Function()? isCancelled,
      })? batchRunner,
    }) async {
      tester.view.physicalSize = const Size(800, 2800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final externalDb = File('${tempDir.path}/external.db')
        ..writeAsStringSync('EXTDB');
      final importedDb = File('${tempDir.path}/imported.db')
        ..writeAsStringSync('IMPDB');
      final source = ActressDbSource(
        externalPath: () async => externalDb.path,
        importedPath: () async => importedDb.path,
        worksCounter: (_) async => 42,
        isIOS: () => false,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: ActressDbManagePage(
              source: source,
              importService: ActressDbImportService(
                source: source,
                dbValidator: (_) async =>
                    const ActressDbValidation(ok: true, works: 1),
                dbVersionChecker: (_) async => (
                  info: const ActressLibraryVersionInfo(
                    format: 'actress_library',
                    formatVersion: '1',
                    coreVersion: '2026.11.27',
                    libraryVersion: '20261127v5',
                  ),
                  error: null,
                ),
              ),
              magnetLibrariesLoader: () async => [],
              mountStore: MountedLibraryStore(
                directoryResolver: () async => storeDir,
              ),
              onLibraryChanged: () async {},
              batchLinkRewriteScanner: batchScanner,
              batchLinkRewriteRunner: batchRunner,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 800));
      });
      await tester.pump();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find
            .byKey(const ValueKey('batch-link-rewrite-open'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
    }

    Future<List<BatchLinkScanEntry>> fakeScan(
      List<({String name, String dbPath, bool isImported})> libraries, {
      String? searchHost,
    }) async {
      if (searchHost != null && searchHost != kWhosLegacyLinkHost) {
        return [
          for (final lib in libraries)
            BatchLinkScanEntry(
              name: lib.name,
              dbPath: lib.dbPath,
              isImported: lib.isImported,
              legacyRows: lib.isImported ? 2 : 0,
              rowsByColumn: lib.isImported
                  ? {'videos.m3u8_url': 2}
                  : const {},
            ),
        ];
      }
      return [
        for (final lib in libraries)
          BatchLinkScanEntry(
            name: lib.name,
            dbPath: lib.dbPath,
            isImported: lib.isImported,
            legacyRows: lib.isImported ? 3 : 18,
            rowsByColumn: lib.isImported
                ? {'videos.pic_url': 3}
                : {'results.url': 10, 'results.video_url': 8},
          ),
      ];
    }

    testWidgets('自动扫描列出各库命中数：默认只勾有命中的库', (tester) async {
      await pumpPage(tester, batchScanner: fakeScan);
      await tester.tap(find.byKey(const ValueKey('batch-link-rewrite-open')));
      await tester.pumpAndSettle();
      expect(find.textContaining('共 18 条'), findsOneWidget);
      expect(find.textContaining('共 3 条'), findsOneWidget);
      expect(find.textContaining('results.url 10 条'), findsOneWidget);
      // 默认勾选：挂载库与导入库都勾上。
      final aBox = tester.widget<Checkbox>(
        find.byKey(ValueKey('batch-check-${libFile.path}')),
      );
      expect(aBox.value, isTrue);
    });

    testWidgets('勾选：取消勾选挂载库后执行只收到导入库；全不选时执行钮置灰', (
      tester,
    ) async {
      final received = <List<String>>[];
      await pumpPage(
        tester,
        batchScanner: fakeScan,
        batchRunner: ({
          required List<String> dbPaths,
          required String newHostInput,
          void Function(int done, int total, String dbPath)? onProgress,
          bool Function()? isCancelled,
        }) async {
          received.add(dbPaths);
          return [
            for (final p in dbPaths)
              BatchLinkSwapEntry(
                outcome: LinkHostSwapOutcome(
                  oldHost: kWhosLegacyLinkHost,
                  newHost: kWhosCurrentLinkHost,
                  changedByColumn: const {'videos.pic_url': 3},
                  backupPath: '$p.bak',
                  needed: true,
                ),
                restored: false,
              ),
          ];
        },
      );
      await tester.tap(find.byKey(const ValueKey('batch-link-rewrite-open')));
      await tester.pumpAndSettle();
      // 取消勾选挂载库，只留导入库。
      await tester.tap(find.byKey(ValueKey('batch-check-${libFile.path}')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('batch-link-rewrite-confirm')),
      );
      await tester.pumpAndSettle();
      expect(received.length, 1);
      expect(received.first, isNot(contains(libFile.path)));
      expect(received.first.length, 1);
      // 全不选：执行钮置灰。
      await tester.tap(find.byKey(const ValueKey('batch-select-none')));
      await tester.pump();
      final confirm = tester.widget<TextButton>(
        find.byKey(const ValueKey('batch-link-rewrite-confirm')),
      );
      expect(confirm.onPressed, isNull);
    });

    testWidgets('替换：执行后逐库报数、弹窗不关闭；失败库报已从备份还原', (
      tester,
    ) async {
      await pumpPage(
        tester,
        batchScanner: fakeScan,
        batchRunner: ({
          required List<String> dbPaths,
          required String newHostInput,
          void Function(int done, int total, String dbPath)? onProgress,
          bool Function()? isCancelled,
        }) async {
          return [
            for (final p in dbPaths)
              if (p == libFile.path)
                const BatchLinkSwapEntry(
                  outcome: LinkHostSwapOutcome(
                    oldHost: kWhosLegacyLinkHost,
                    newHost: kWhosCurrentLinkHost,
                    changedByColumn: {
                      'results.url': 10,
                      'results.video_url': 8,
                    },
                    backupPath: '/tmp/a.db.bak',
                    needed: true,
                    residualRows: 0,
                  ),
                  restored: false,
                )
              else
                const BatchLinkSwapEntry(
                  outcome: LinkHostSwapOutcome(
                    oldHost: kWhosLegacyLinkHost,
                    newHost: kWhosCurrentLinkHost,
                    changedByColumn: {},
                    backupPath: '/tmp/b.db.bak',
                    needed: false,
                    errorZh: '打开失败，已从备份还原',
                  ),
                  restored: true,
                ),
          ];
        },
      );
      await tester.tap(find.byKey(const ValueKey('batch-link-rewrite-open')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('batch-link-rewrite-confirm')),
      );
      await tester.pumpAndSettle();
      // 弹窗没关（执行钮还在）、逐库报数行出现。
      expect(
        find.byKey(const ValueKey('batch-link-rewrite-confirm')),
        findsOneWidget,
      );
      expect(find.textContaining('共改 18 行'), findsOneWidget);
      expect(find.textContaining('备份在'), findsOneWidget);
      expect(find.textContaining('残留 0 条'), findsOneWidget);
      expect(find.textContaining('已从备份还原'), findsOneWidget);
    });

    testWidgets('手动查找：输入别家域名只展示命中、不给替换入口', (
      tester,
    ) async {
      String? seenHost;
      await pumpPage(
        tester,
        batchScanner: (
          libraries, {
          String? searchHost,
        }) async {
          seenHost = searchHost;
          return fakeScan(libraries, searchHost: searchHost);
        },
      );
      await tester.tap(find.byKey(const ValueKey('batch-link-rewrite-open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('batch-mode-manual')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('batch-manual-host-input')),
        'cdn.example.net',
      );
      await tester.tap(find.byKey(const ValueKey('batch-manual-search')));
      await tester.pumpAndSettle();
      expect(seenHost, 'cdn.example.net');
      expect(find.textContaining('共 2 条'), findsOneWidget);
      // 别家域名只展示：没有执行钮。
      expect(
        find.byKey(const ValueKey('batch-link-rewrite-confirm')),
        findsNothing,
      );
    });
  });
}


/// 假 sqflite 后端：在内存行集上执行引擎发出的 SQL 形状
/// （sqlite_master/PRAGMA 指纹、分批 SELECT rowid+列、
/// 按 rowid UPDATE）。形状对不上回空/0，测试会以计数不符
/// 暴露，不假绿。
class _SwapFakeBackend {
  _SwapFakeBackend() {
    tables = {
      'results': _Table(
        ['id', 'url', 'title', 'fanhao', 'magnet_list', 'video_url'],
        [
          {
            'id': 1,
            'url': 'https://v-proxy.imgcaches.cc/detail/1',
            'title': 't1',
            'fanhao': 'ABC-001',
            'magnet_list': '[]',
            'video_url': 'https://v-proxy.imgcaches.cc/v/1.m3u8',
          },
          {
            'id': 2,
            'url': 'https://v-proxy.imgcaches.cc/detail/2',
            'title': 't2',
            'fanhao': 'ABC-002',
            'magnet_list': 'magnet:?xt=urn:btih:abc',
            'video_url': 'https://cdn.example.net/v/2.m3u8',
          },
          {'id': 3, 'url': '', 'title': 't3', 'fanhao': '', 'magnet_list': null, 'video_url': null},
          // 变体形态行（用户实测残留的根因形态）：大写 host、
          // 域名后带空格、无路径整段域名、userinfo＋老端口。
          {
            'id': 4,
            'url': 'HTTPS://V-PROXY.IMGCACHES.CC/detail/4',
            'title': 't4',
            'fanhao': 'ABC-004',
            'magnet_list': '[]',
            'video_url': null,
          },
          {
            'id': 5,
            'url': '',
            'title': 't5',
            'fanhao': 'ABC-005',
            'magnet_list': '[]',
            'video_url': 'https://v-proxy.imgcaches.cc /v/5.m3u8',
          },
          {
            'id': 6,
            'url': 'https://v-proxy.imgcaches.cc',
            'title': 't6',
            'fanhao': 'ABC-006',
            'magnet_list': '[]',
            'video_url': null,
          },
          {
            'id': 7,
            'url': 'http://user:pass@v-proxy.imgcaches.cc:8443/detail/7',
            'title': 't7',
            'fanhao': 'ABC-007',
            'magnet_list': '[]',
            'video_url': null,
          },
        ],
      ),
      'videos': _Table(
        ['vod_id', 'pic_url', 'm3u8_url'],
        [
          {
            'vod_id': 'v1',
            'pic_url': 'https://v-proxy.imgcaches.cc/pic/1.jpg',
            'm3u8_url': 'https://cdn.example.net/v/9.m3u8',
          },
        ],
      ),
      'actresses': _Table(
        ['cate_id', 'avatar'],
        [
          {'cate_id': 'a1', 'avatar': 'https://v-proxy.imgcaches.cc/avatar/1.jpg'},
        ],
      ),
    };
  }

  late final Map<String, _Table> tables;

  /// 批量测试注入：update 一律抛错（模拟事务中途失败，验回滚）；
  /// 复核计数对老域名恒回正数（模拟补刀后仍残留，验还原分支）。
  var failUpdate = false;
  var countLegacyPositive = false;

  /// 假后端收到的 SELECT 次数（验「无老域名库不开全扫」）。
  var selectCalls = 0;

  Object? value(String table, int rowIndex, String column) =>
      tables[table]!.rows[rowIndex - 1][column];

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        return 1;
      case 'closeDatabase':
        return null;
      case 'query':
        final sql = (args['sql'] as String?) ?? '';
        final sqlArgs = (args['arguments'] as List?)?.cast<Object?>() ?? [];
        return _respond(sql, sqlArgs);
      case 'update':
        if (failUpdate) throw Exception('fake update failure');
        final sql = (args['sql'] as String?) ?? '';
        final sqlArgs = (args['arguments'] as List?)?.cast<Object?>() ?? [];
        // 快路径（set-based）：整列 REPLACE，只数真改了字面的行
        // （大小写变体留给慢路径，与引擎「按列报数」口径一致）。
        final bulk = RegExp(
          r'UPDATE "([^"]+)" SET "([^"]+)" = REPLACE',
        ).firstMatch(sql);
        if (bulk != null && sqlArgs.length >= 3) {
          final table = tables[bulk.group(1)!];
          if (table == null) return 0;
          final column = bulk.group(2)!;
          final from = sqlArgs[0] as String;
          final to = sqlArgs[1] as String;
          var changed = 0;
          for (final row in table.rows) {
            final value = row[column]?.toString();
            if (value == null ||
                !value.toLowerCase().contains(from.toLowerCase())) {
              continue;
            }
            // 带老端口的行由引擎的慢路径整段换（定版：老端口不保留），
            // 快路径的 SQL 里有 NOT LIKE，这里跟着模拟。
            if (value.toLowerCase().contains('${from.toLowerCase()}:')) {
              continue;
            }
            final next = value.replaceAll(from, to);
            if (next == value) continue;
            row[column] = next;
            changed++;
          }
          return changed;
        }
        final match = RegExp(
          r'UPDATE "([^"]+)" SET "([^"]+)" = \? WHERE rowid = \?',
        ).firstMatch(sql);
        if (match == null || sqlArgs.length < 2) return 0;
        final table = tables[match.group(1)!];
        if (table == null) return 0;
        final rid = (sqlArgs[1] as num).toInt();
        for (final row in table.rows) {
          if (row['__rid'] == rid) {
            row[match.group(2)!] = sqlArgs[0];
            return 1;
          }
        }
        return 0;
      case 'execute':
      case 'insert':
        return null;
      case 'batch':
        return const [];
      case 'getDatabasesPath':
        return Directory.systemTemp.path;
      case 'databaseExists':
        return true;
      default:
        return null;
    }
  }

  List<Map<String, Object?>> _respond(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': tables.length},
        ];
      }
      final names = tables.keys.toList()..sort();
      return [
        for (final name in names) {'name': name},
      ];
    }
    if (upper.startsWith('PRAGMA')) {
      final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final col in tables[table]?.columns ?? const <String>[])
          {'name': col, 'pk': 0, 'type': 'TEXT'},
      ];
    }
    // 复核计数：SELECT COUNT(*) AS __n FROM "t" WHERE "col" LIKE ?
    final count = RegExp(
      r'SELECT COUNT\(\*\) AS __n FROM "([^"]+)" WHERE "([^"]+)" LIKE',
    ).firstMatch(sql);
    if (count != null) {
      if (countLegacyPositive) return [{'__n': 1}];
      final table = tables[count.group(1)!];
      if (table == null) return [{'__n': 0}];
      final column = count.group(2)!;
      final needle = (args.isEmpty ? '' : args[0].toString())
          .replaceAll('%', '')
          .toLowerCase();
      final n = table.rows
          .where(
            (row) =>
                (row[column]?.toString() ?? '').toLowerCase().contains(needle),
          )
          .length;
      return [{'__n': n}];
    }
    // 引擎分批扫/改：SELECT rowid AS __rid, "col" AS __v FROM "t" …
    final select = RegExp(
      r'SELECT rowid AS __rid, "([^"]+)" AS __v FROM "([^"]+)"',
    ).firstMatch(sql);
    if (select != null) {
      selectCalls++;
      final column = select.group(1)!;
      final table = tables[select.group(2)!];
      if (table == null) return const [];
      // 参数形态有两种：盘点（[lastRowId, limit]，字面量 LIKE
      // '%://%'）与收尾（[pattern, lastRowId, limit]）。
      final parameterized = sql.contains('LIKE ?');
      final pattern = parameterized
          ? args[0].toString().replaceAll('%', '').toLowerCase()
          : '://';
      final cursorArg = parameterized ? args[1] : args[0];
      final limitArg = parameterized ? args[2] : args[1];
      final lastRowId = (cursorArg as num?)?.toInt() ?? 0;
      final limit = (limitArg as num?)?.toInt() ?? 2000;
      final matched = [
        for (final row in table.rows)
          if ((row['__rid'] as int) > lastRowId &&
              (row[column]?.toString() ?? '')
                  .toLowerCase()
                  .contains(pattern))
            {'__rid': row['__rid'], '__v': row[column]},
      ]..sort((a, b) => (a['__rid'] as int).compareTo(b['__rid'] as int));
      return matched.take(limit).toList();
    }
    return const [];
  }
}

class _Table {
  _Table(this.columns, List<Map<String, Object?>> rows)
    : rows = [
        for (var i = 0; i < rows.length; i++) {'__rid': i + 1, ...rows[i]},
      ];

  final List<String> columns;
  final List<Map<String, Object?>> rows;
}
