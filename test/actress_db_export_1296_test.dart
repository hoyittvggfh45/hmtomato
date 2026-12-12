// 女优库导出批（2026-12-12 用户令：「在线导入也要支持
// 导出」）：整库导出 .db 文件名带版本/条数＋说明 txt，
// 导出件落 MYTV/db 后能被挂载/导入列表认回（往返一致）；
// 管理页在线块与导入库卡都有导出入口、点了真导出。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_export.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_market.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 页面接线用假导出器：同步写文件（真导出器流式 IO 在
/// fake async 区推进不了，引擎本体由上面单测覆盖）。
class _FakeExporter extends ActressImportedDbExporter {
  @override
  Future<ActressExportResult> exportCopy({
    required String dbPath,
    required Directory outDir,
    required String version,
    required int works,
    DateTime? now,
  }) async {
    outDir.createSync(recursive: true);
    final target = File(
      '${outDir.path}/${ActressImportedDbExporter.exportFileName(version: version, works: works, now: DateTime(2026, 12, 12))}',
    );
    target.writeAsBytesSync(File(dbPath).readAsBytesSync());
    return ActressExportResult(
      ok: true,
      path: target.path,
      bytes: target.lengthSync(),
      rows: works,
    );
  }
}

class _FakeBridge implements ImportForegroundBridge {
  @override
  Future<void> start(String text, {String? title}) async {}
  @override
  Future<void> update(String text, double fraction) async {}
  @override
  Future<void> stop({
    required bool success,
    required String text,
    String? resultOk,
    String? resultFail,
  }) async {}
  @override
  Future<bool> confirmRunning() async => true;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('db_export_1296_');
  });

  tearDown(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  group('整库导出器', () {
    test('导出 .db 字节与原库一致，文件名带版本条数，说明齐全', () async {
      final source = File('${tempDir.path}/imported.db');
      final bytes = List<int>.generate(100000, (i) => i % 251);
      await source.writeAsBytes(bytes);
      final outDir = Directory('${tempDir.path}/MYTV/db');
      final result = await const ActressImportedDbExporter().exportCopy(
        dbPath: source.path,
        outDir: outDir,
        version: '20261212slim3hsck',
        works: 810299,
        now: DateTime(2026, 12, 12, 23, 5, 6),
      );
      expect(result.ok, isTrue, reason: '${result.error}');
      expect(result.rows, 810299);
      expect(result.path, contains('女优库_20261212slim3hsck_810299部_'));
      expect(result.path, endsWith('.db'));
      expect(await File(result.path!).readAsBytes(), bytes);
      final note = await File('${result.path}.txt').readAsString();
      expect(note, contains('20261212slim3hsck'));
      expect(note, contains('810299 部'));
      // 往返：导出件落 MYTV/db，挂载列表认得回来。
      final service = ActressDbImportService(
        publicRootProvider: () async => tempDir.path,
      );
      final mountFiles = await service.listMytvDbMountFiles();
      expect(
        mountFiles.map((f) => f.path),
        contains(result.path),
      );
    });

    test('没库时诚实报错；同名不覆盖加序号', () async {
      final missing = await const ActressImportedDbExporter().exportCopy(
        dbPath: '${tempDir.path}/nope.db',
        outDir: Directory('${tempDir.path}/out'),
        version: '',
        works: 0,
      );
      expect(missing.ok, isFalse);
      expect(missing.error, contains('先在线导入或本地导入'));

      final source = File('${tempDir.path}/imported.db');
      await source.writeAsString('DBDATA');
      final now = DateTime(2026, 12, 12, 23, 5, 6);
      final first = await const ActressImportedDbExporter().exportCopy(
        dbPath: source.path,
        outDir: Directory('${tempDir.path}/out'),
        version: '',
        works: 42,
        now: now,
      );
      final second = await const ActressImportedDbExporter().exportCopy(
        dbPath: source.path,
        outDir: Directory('${tempDir.path}/out'),
        version: '',
        works: 42,
        now: now,
      );
      expect(first.ok && second.ok, isTrue);
      expect(first.path, contains('本地导入_42部'));
      expect(second.path, isNot(first.path));
      expect(second.path, contains('_2.db'));
    });
  });

  testWidgets('管理页在线块导出按钮点了真导出当前库', (tester) async {
    tester.view.physicalSize = const Size(800, 2800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    File('${tempDir.path}/external.db').writeAsStringSync('EXTDB');
    File('${tempDir.path}/imported.db').writeAsStringSync('IMPDB-DATA');
    final source = ActressDbSource(
      externalPath: () async => '${tempDir.path}/external.db',
      importedPath: () async => '${tempDir.path}/imported.db',
      worksCounter: (_) async => 42,
    );
    final outDir = Directory('${tempDir.path}/MYTV/db');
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
          importJobService: ImportJobService(foreground: _FakeBridge()),
          onLibraryChanged: () async {},
          onlineEntryLoader: () async => ActressDbOnlineEntry(
            name: '官方数据库包',
            version: '20261212slim3hsck',
            url: Uri.parse('https://example.invalid/actress_db.exe'),
            sha256: '',
            size: 0,
          ),
          exportDirectoryProvider: () async => outDir,
          dbExporter: _FakeExporter(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('db-online-export-button')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('dual-export-imported')),
        findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('db-online-export-button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final exported = outDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.db'))
        .toList();
    expect(exported, hasLength(1));
    expect(exported.single.readAsStringSync(), 'IMPDB-DATA');
    expect(find.text('导出完成'), findsOneWidget);
  });
}
