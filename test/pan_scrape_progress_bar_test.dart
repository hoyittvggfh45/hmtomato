/// 网盘页顶部细进度条验收（2026-11-29 后台自动批）：
/// 无任务不出现、发现/刮削两阶段文案与真计数、跑完闪现
/// 「刮削完成」后自动收起。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_progress_bar.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this.handler);
  final Future<PanScrapedMeta?> Function(PanScrapeContext) handler;

  @override
  PanScrapeSiteSpec get spec => const PanScrapeSiteSpec(
    id: 'fake',
    name: '假站',
    kinds: {PanScrapeKind.coded, PanScrapeKind.film},
    fields: {'title', 'cover'},
    method: 'api',
  );

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) => handler(ctx);
}

PanScrapeAutoQueue _queue({
  required Completer<void> listerGate,
  required Completer<PanScrapedMeta?> scrapeGate,
  Future<({List<CloudDriveFile> files, bool hasMore})> Function()? listerImpl,
}) {
  final d = PanScrapeDefaults.settings;
  final settings = PanScrapeSettings(
    // 进度条试验台明确开刮削：生产默认是关（2026-12-11 手动
    // 启动批），试验台不跟默认走。
    autoScrape: true,
    adultChainEnabled: d.adultChainEnabled,
    chains: const {
      'coded': ['fake'],
      'uncensored': ['fake'],
      'fc2': ['fake'],
      'cid': ['fake'],
      'film': ['fake'],
      'domestic': ['fake'],
    },
    enabledSites: const {'fake'},
    fieldPriority: d.fieldPriority,
    siteRate: const {
      'fake': (minInterval: Duration.zero, maxRetries: 0),
    },
    successNeedsCoverAndTitle: d.successNeedsCoverAndTitle,
    preferHdCover: d.preferHdCover,
    preferVerticalPoster: d.preferVerticalPoster,
    cacheTtl: d.cacheTtl,
    negativeCacheTtl: d.negativeCacheTtl,
    maxCacheEntries: d.maxCacheEntries,
    concurrency: d.concurrency,
    perPageCap: d.perPageCap,
    tmdbLanguage: d.tmdbLanguage,
    javdbCookie: d.javdbCookie,
    javdbImageCdnRewrite: d.javdbImageCdnRewrite,
    enabledCategories: d.enabledCategories,
    archiveViewEnabled: d.archiveViewEnabled,
    realMoveEnabled: d.realMoveEnabled,
  );
  return PanScrapeAutoQueue(
    service: PanScrapeService(
      settings: settings,
      adapters: {'fake': _FakeAdapter((_) => scrapeGate.future)},
      cache: PanScrapeMemoryCache(),
      sleeper: (_) async {},
    ),
    lister: (_, _, page) async {
      await listerGate.future;
      if (listerImpl != null) return listerImpl();
      return (
        files: const [
          CloudDriveFile(
            id: 'v1',
            name: 'IPX-001.mp4',
            isFolder: false,
            kind: CloudFileKind.video,
            sizeBytes: 100,
            modifiedMs: 1,
          ),
        ],
        hasMore: false,
      );
    },
    rootFolderIdOf: (_) => 'root',
    disposalStore: PanAdDisposalMemoryStore(),
    stateStore: PanAutoQueueMemoryStore(),
    adMover: ({required providerId, required fileId}) async => true,
    adRestorer:
        ({required providerId, required fileId, required targetFolderId}) async =>
            true,
    sleeper: (_) async {},
    nowMs: () => 3000000,
    pageDelay: Duration.zero,
    pageRetryDelay: Duration.zero,
  );
}

void main() {
  testWidgets('无任务不出现；发现→刮削→完成闪现→自动收起', (tester) async {
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    final queue = _queue(listerGate: listerGate, scrapeGate: scrapeGate);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: ''),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);

    // 登录起发现轮：列取被门卡住 → 发现阶段文案
    queue.onLoggedInProviders({'pan115'});
    await tester.pump();
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsOneWidget);
    expect(find.textContaining('正在翻页查找'), findsOneWidget);

    // 列取放行、刮削被门卡住 → 刮削阶段文案与计数
    listerGate.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.textContaining('正在刮削'), findsOneWidget);
    expect(find.text('0/1'), findsOneWidget);

    // 刮完 → 完成闪现
    scrapeGate.complete(
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        sourceSite: 'fake',
      ),
    );
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.textContaining('刮削完成'), findsOneWidget);
    expect(find.text('1/1'), findsOneWidget);

    // 3 秒后自动收起
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);
  });

  testWidgets('③聚焦单家跑完：完成闪现仍是那家名字、不跳「全部网盘」', (
    tester,
  ) async {
    // 竞态自查探针（2026-11-30，对火蚁定性第 3 点）：火蚁原病是
    // 快照 primary 在单家跑完瞬间从那家跳成汇总，条上名字乱跳。
    // 凡人条上的名字只来自聚焦 id（_focusName），不来自快照——
    // 本例钉死聚焦 pan115 时从发现→刮削→完成闪现全程同名。
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    final queue = _queue(listerGate: listerGate, scrapeGate: scrapeGate);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: 'pan115'),
        ),
      ),
    );
    queue.onLoggedInProviders({'pan115'});
    await tester.pump();
    expect(find.textContaining('115网盘'), findsOneWidget);
    expect(find.textContaining('全部网盘'), findsNothing);

    listerGate.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.textContaining('115网盘 正在刮削'), findsOneWidget);

    scrapeGate.complete(
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        sourceSite: 'fake',
      ),
    );
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    // 跑完瞬间：完成闪现的名字必须还是「115网盘」，不许跳汇总名。
    expect(find.textContaining('115网盘 刮削完成'), findsOneWidget);
    expect(find.textContaining('全部网盘'), findsNothing);
    expect(find.text('1/1'), findsOneWidget);
  });

  testWidgets('限流停下：显停下文案＋已完成计数、点「继续」手动续跑', (tester) async {
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    var listCalls = 0;
    final queue = _queue(
      listerGate: listerGate,
      scrapeGate: scrapeGate,
      listerImpl: () async {
        listCalls++;
        if (listCalls == 1) throw Exception('请求太频繁，请稍后再试');
        return (
          files: const [
            CloudDriveFile(
              id: 'v1',
              name: 'IPX-001.mp4',
              isFolder: false,
              kind: CloudFileKind.video,
              sizeBytes: 100,
              modifiedMs: 1,
            ),
          ],
          hasMore: false,
        );
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: 'pan115'),
        ),
      ),
    );
    // 真实队列撞限流：首列抛 429，停下报错、不自动重试。
    queue.onLoggedInProviders({'pan115'});
    listerGate.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(listCalls, 1);
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsOneWidget);
    expect(find.text('115网盘 请求太频繁，已停下'), findsOneWidget);
    expect(find.text('已完成 0/0'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget);
    // 不是故障：文案颜色是普通副文字色，不是报错色。
    final context = tester.element(find.byKey(const ValueKey('pan-scrape-progress-bar')));
    final theme = Theme.of(context);
    final label = tester.widget<Text>(find.text('115网盘 请求太频繁，已停下'));
    expect(label.style?.color, theme.colorScheme.onSurfaceVariant);
    expect(label.style?.color, isNot(theme.colorScheme.error));
    // 点「继续」：重列同一页、停下文案消失、进入刮削中。
    await tester.tap(find.text('继续'));
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(listCalls, 2);
    expect(find.text('115网盘 请求太频繁，已停下'), findsNothing);
    expect(find.textContaining('115网盘 正在刮削'), findsOneWidget);
    scrapeGate.complete(null);
  });

  testWidgets('聚焦某家时只报那家', (tester) async {
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    final queue = _queue(listerGate: listerGate, scrapeGate: scrapeGate);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: 'quark'),
        ),
      ),
    );
    queue.onLoggedInProviders({'pan115'});
    await tester.pump();
    // 活动在 pan115，聚焦 quark → 不显示
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);
    listerGate.complete();
    scrapeGate.complete(null);
  });
}
