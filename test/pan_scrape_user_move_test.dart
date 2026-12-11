// 用户手动移动编排器单测（2026-12-11 补入口批）。
//
// 验收口径：假执行器 + 内存缓存，走编排器——
// 成功：执行器被调、刮削记录位置同步到新夹（itemKey 不
// 变、身份/元数据/文件名不动、不产生新记录）；失败
// （接口回 false 或抛错）：报错、原记录一动不动、条目
// 不丢；同夹：不调执行器。真账号实移不在此列（待真机验）。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_user_move.dart';

/// 假移动执行：记录每次调用，可按需回失败或抛错。
class _FakeRunner {
  final calls = <({String providerId, String fileId, String targetFolderId})>[];
  bool fail = false;
  bool throwError = false;

  Future<({bool moved, String reason})> call({
    required String providerId,
    required String fileId,
    required String targetFolderId,
  }) async {
    calls.add((
      providerId: providerId,
      fileId: fileId,
      targetFolderId: targetFolderId,
    ));
    if (throwError) throw StateError('网盘接口 500');
    if (fail) return (moved: false, reason: '目标文件夹不存在');
    return (moved: true, reason: '已移入目标文件夹');
  }
}

const _meta = PanScrapedMeta(
  title: '某番号作品',
  cover: 'https://img/cover.jpg',
  poster: 'https://img/poster.jpg',
  stills: [],
  sourceSite: 'javdb',
);

Future<PanScrapeMemoryCache> _seededCache() async {
  final cache = PanScrapeMemoryCache(nowMs: () => 1000);
  await cache.put(
    'pan115|f1',
    'code:SSIS-001',
    _meta,
    fileName: 'SSIS-001 x.mp4',
  );
  await cache.markLocation('pan115|f1', 'fid-src', '旧文件夹');
  return cache;
}

void main() {
  group('用户手动移动成功', () {
    test('列表刷新口径：执行器被调、记录位置同步到新夹、其余字段不动', () async {
      final cache = await _seededCache();
      final runner = _FakeRunner();
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|f1',
        fileId: 'f1',
        targetFolderId: 'fid-dst',
        targetFolderPath: '媒体库/SSIS-001',
        sourceFolderId: 'fid-src',
      );

      expect(result.moved, isTrue);
      expect(runner.calls, hasLength(1));
      expect(runner.calls.single.providerId, 'pan115');
      expect(runner.calls.single.fileId, 'f1');
      expect(runner.calls.single.targetFolderId, 'fid-dst');
      // 位置同步到新夹：itemKey 不变（文件 id 不变），
      // 身份/元数据/文件名不动，不产生新记录、不留旧位置。
      final record = await cache.byItem('pan115|f1');
      expect(record, isNotNull);
      expect(record!.folderId, 'fid-dst');
      expect(record.folderPath, '媒体库/SSIS-001');
      expect(record.identityKey, 'code:SSIS-001');
      expect(record.meta?.title, '某番号作品');
      expect(record.fileName, 'SSIS-001 x.mp4');
      expect((await cache.allRecords()).length, 1);
    });

    test('移回根目录：folderId 记根 id、folderPath 为空串', () async {
      final cache = await _seededCache();
      final runner = _FakeRunner();
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|f1',
        fileId: 'f1',
        targetFolderId: '0',
        targetFolderPath: '',
        sourceFolderId: 'fid-src',
      );

      expect(result.moved, isTrue);
      final record = await cache.byItem('pan115|f1');
      expect(record?.folderId, '0');
      expect(record?.folderPath, isEmpty);
    });

    test('记录不存在：移动照常成功、不凭空造记录', () async {
      final cache = PanScrapeMemoryCache(nowMs: () => 1000);
      final runner = _FakeRunner();
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|ghost',
        fileId: 'ghost',
        targetFolderId: 'fid-dst',
        targetFolderPath: '媒体库',
      );

      expect(result.moved, isTrue);
      expect(await cache.byItem('pan115|ghost'), isNull);
    });
  });

  group('用户手动移动失败', () {
    test('接口回失败：报错、原记录不动、条目不丢', () async {
      final cache = await _seededCache();
      final runner = _FakeRunner()..fail = true;
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|f1',
        fileId: 'f1',
        targetFolderId: 'fid-dst',
        targetFolderPath: '媒体库/SSIS-001',
        sourceFolderId: 'fid-src',
      );

      expect(result.moved, isFalse);
      expect(result.reason, '目标文件夹不存在');
      expect(runner.calls, hasLength(1));
      // 原记录一动不动：位置还是旧夹，身份/元数据都在。
      final record = await cache.byItem('pan115|f1');
      expect(record, isNotNull);
      expect(record!.folderId, 'fid-src');
      expect(record.folderPath, '旧文件夹');
      expect(record.identityKey, 'code:SSIS-001');
      expect(record.meta?.title, '某番号作品');
      expect((await cache.allRecords()).length, 1);
    });

    test('执行器抛错：不抛给调用方、原记录不动', () async {
      final cache = await _seededCache();
      final runner = _FakeRunner()..throwError = true;
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|f1',
        fileId: 'f1',
        targetFolderId: 'fid-dst',
        targetFolderPath: '媒体库/SSIS-001',
        sourceFolderId: 'fid-src',
      );

      expect(result.moved, isFalse);
      expect(result.reason, contains('移动失败'));
      final record = await cache.byItem('pan115|f1');
      expect(record?.folderId, 'fid-src');
      expect(record?.folderPath, '旧文件夹');
    });
  });

  group('同夹守卫', () {
    test('目标就是来源夹：不调执行器、不动记录', () async {
      final cache = await _seededCache();
      final runner = _FakeRunner();
      final mover = PanScrapeUserMove(cache: cache, moveFile: runner.call);

      final result = await mover.move(
        providerId: 'pan115',
        itemKey: 'pan115|f1',
        fileId: 'f1',
        targetFolderId: 'fid-src',
        targetFolderPath: '旧文件夹',
        sourceFolderId: 'fid-src',
      );

      expect(result.moved, isFalse);
      expect(result.reason, contains('已经在这个文件夹'));
      expect(runner.calls, isEmpty);
      final record = await cache.byItem('pan115|f1');
      expect(record?.folderId, 'fid-src');
    });
  });
}
