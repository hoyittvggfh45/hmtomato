// 刮削结果重启丢失落码批（2026-12-11）：
// A. 墙冷启动 drives 迟到后补读缓存；B. 缓存落盘损坏后
// put 不覆盖旧表、写节流 trailing 必落、已办账与缓存
// 损坏联动失效（代际戳口径，见 kPanScrapeRecognitionEpoch）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_drive_client.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_multimedia_body.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/services/source_registry.dart';

PanScrapedMeta _meta(String title) => PanScrapedMeta(
  title: title,
  cover: '',
  poster: '',
  sourceSite: 'local',
);

String _seedJson() => jsonEncode({
  'items': {
    'pan115|old': PanScrapeCacheRecord(
      atMs: 1000,
      identityKey: 'code:OLD-001',
      meta: _meta('老记录'),
      fileName: 'OLD-001.mkv',
    ).toJson(),
  },
});

/// 截断 JSON：模拟写盘中途进程被杀留下的损坏落盘（有效
/// 种子从尾部截掉一段，jsonDecode 必抛错）。
String _truncatedSeed() {
  final full = _seedJson();
  return full.substring(0, full.length - 20);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PanScrapePrefsCache 损坏后不丢旧表', () {
    test('损坏后 put 不覆盖旧表：磁盘仍是截断前的值', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PanScrapePrefsCache.storageKey: _truncatedSeed(),
      });
      final cache = PanScrapePrefsCache(nowMs: () => 5000);
      await cache.put(
        'pan115|new',
        'code:NEW-001',
        _meta('新记录'),
        fileName: 'NEW-001.mkv',
      );
      // 内存里新记录在（墙本进程能显示），磁盘旧值一字未动。
      expect(cache.loadFailed, isTrue);
      expect((await cache.byItem('pan115|new'))?.meta?.title, '新记录');
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(PanScrapePrefsCache.storageKey),
        _truncatedSeed(),
      );
    });

    test('首载失败但重读可解析时合并写入：旧记录＋新记录都在盘', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PanScrapePrefsCache.storageKey: _seedJson(),
      });
      var providerCalls = 0;
      Future<SharedPreferences> gatedProvider() async {
        providerCalls++;
        // 只让第一次（首载本身）抛错：模拟读盘失败；之后
        // 的重读走正常 mock，磁盘表是好的。
        if (providerCalls == 1) throw StateError('首载读盘失败');
        return SharedPreferences.getInstance();
      }

      final cache = PanScrapePrefsCache(
        prefsProvider: gatedProvider,
        nowMs: () => 5000,
      );
      await cache.put(
        'pan115|new',
        'code:NEW-001',
        _meta('新记录'),
        fileName: 'NEW-001.mkv',
      );
      expect(cache.loadFailed, isFalse);
      // 新实例读盘：旧记录（磁盘底）＋新记录都在。
      final second = PanScrapePrefsCache();
      expect((await second.byItem('pan115|old'))?.meta?.title, '老记录');
      expect((await second.byItem('pan115|new'))?.meta?.title, '新记录');
      expect((await second.byIdentity('code:OLD-001'))?.meta?.title, '老记录');
    });

    test('写节流：连续 10 次 put 只落两次，且最终落盘含全部 10 条', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var providerCalls = 0;
      Future<SharedPreferences> countingProvider() async {
        providerCalls++;
        return SharedPreferences.getInstance();
      }
      final cache = PanScrapePrefsCache(prefsProvider: countingProvider);
      for (var i = 0; i < 10; i++) {
        await cache.put(
          'pan115|f$i',
          'code:NEW-00$i',
          _meta('新记录$i'),
          fileName: 'NEW-00$i.mkv',
        );
      }
      // 等 trailing 写落盘（节流窗 1 秒）。
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      // provider 调用＝1 次首载＋写盘次数：写盘 ≤ 2 次（首次
      // 立即落＋一次 trailing），最终落盘含全部 10 条。
      expect(providerCalls, lessThanOrEqualTo(3));
      final second = PanScrapePrefsCache();
      for (var i = 0; i < 10; i++) {
        expect(
          (await second.byItem('pan115|f$i'))?.meta?.title,
          '新记录$i',
        );
      }
    });

    test('flush：取消 trailing 写、立即落盘', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final cache = PanScrapePrefsCache(nowMs: () => 5000);
      await cache.put('pan115|f1', 'code:F-001', _meta('标题一'));
      await cache.put('pan115|f2', 'code:F-002', _meta('标题二'));
      // 第二条还在节流窗内（trailing 待落），flush 立即落盘。
      await cache.flush();
      final second = PanScrapePrefsCache();
      expect((await second.byItem('pan115|f1'))?.meta?.title, '标题一');
      expect((await second.byItem('pan115|f2'))?.meta?.title, '标题二');
    });
  });

  group('墙 drives 迟到后补读', () {
    testWidgets('先空 drives 建页 → 注入已登录 drives → 墙补读到缓存记录', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PanScrapePrefsCache.storageKey: jsonEncode({
          'items': {
            'pan115|f1': PanScrapeCacheRecord(
              atMs: 1000,
              identityKey: 'code:TEST-001',
              meta: _meta('重启测试标题'),
              fileName: 'TEST-001.mkv',
            ).toJson(),
          },
        }),
      });
      // 注册表刷新迟到：initState 那次同步为空，之后的同步都已登录。
      // （计数回调，与真机「冷启动后立刻进网盘、凭证刷新还没填表」
      // 同形；与 wall-clock 无关，不抖。）
      var syncCalls = 0;
      final drive = SourceEntry(
        id: 'cloud:pan115',
        name: '115网盘',
        kind: SourceKind.cloudDrive,
        extra: const {'contentType': 'video'},
      );
      final gateway = _FakeGateway();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // 真实管线（不传 coverFetcher/metadataFetcher）：_service
            // 才用落盘缓存实例；假管线用的是内存缓存，读不到种子。
            body: CloudMultimediaBody(
              driveEntries: () {
                syncCalls++;
                return syncCalls <= 1 ? const <SourceEntry>[] : [drive];
              },
              clientFactory: (id) =>
                  CloudDriveContentClient(providerId: id, gateway: gateway),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // initState 时 drives 为空，墙没读缓存；注册表刷新到位后，
      // _loadWall 开头的重同步把 drives 补回来，墙读到缓存记录。
      expect(syncCalls, greaterThan(1));
      // 同一条记录在主推与分组各出一张卡，标题出现两次。
      expect(find.text('重启测试标题'), findsWidgets);
      expect(find.text('还没有登录任何网盘'), findsNothing);
      // 把引擎 400ms 防抖写盘定时器也放完（复核那趟 _load 在
      // settle 末尾才跑，定时器没触发完就收尾会报残留），再停
      // 后台队列的 30 秒定时器。收尾检查跑在 tearDown 之前，
      // tearDown 里停来不及。
      await tester.pump(const Duration(seconds: 1));
      try {
        await PanScrapeAutoBootstrap.start();
      } catch (_) {
        // 队列装配失败不影响本用例的断言（墙已读到缓存记录）。
      }
      PanScrapeAutoBootstrap.resetForTest();
      // 再放 40 秒假时间，把期间待触发的一次性定时器（引擎
      // 防抖、缓存节流 trailing）都放完；队列 30 秒周期定时
      // 器到点会再跑一轮空转，再停一次表收尾。
      await tester.pump(const Duration(seconds: 40));
      PanScrapeAutoBootstrap.resetForTest();
    });
  });
}

/// 假网关：墙测试不走文件夹列表，只回空页。
class _FakeGateway implements CloudCatalogGateway {
  @override
  Future<CatalogPage> catalog({
    required String source,
    required int page,
    required String query,
    required String category,
  }) async => CatalogPage(const []);

  @override
  Future<DramaDetail> detail(Drama drama) => throw UnimplementedError();

  @override
  Future<PlaybackPlan> resolve(Drama drama, Episode episode) =>
      throw UnimplementedError();

  @override
  Future<bool> seedFileEntry({
    required String providerId,
    required CloudDriveFile file,
  }) async => false;
}
