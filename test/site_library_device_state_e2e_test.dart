// 设备状态端到端复现（2026-11-29 +3 真机站点仍未恢复批）：
//
// 既有站点库测试全用假执行器——SQL 从没被真回放过，真机断点
// 无从复现。本组用 dart:ffi 直调系统 libsqlite3 做真执行器，
// 拿随包真资产（assets/site_library/site_library.sql.gz，
// 638 站）跑 ensure 全链：真解压→真回放→真校验→真换库→
// 真 load→LiveSources 组装→登记对账→弹窗计数。
//
// 场景：
// 1. 全新态：无戳无库 → 装出 638、直播 26 源、戳落盘；
// 2. 中毒态（旧戳＋坏文件）：+2 时期留下的坏库配好戳 →
//    自愈重装出 638；
// 3. 中毒态（旧戳＋旧 schema 库）：盘上库缺 canon_id 列，
//    load() 的查询必抛 → 自愈穿落重装出 638；
// 4. 冷读态：盘上库完好但本会话服务从未 load（管理页/弹窗
//    的读法）→ ensureLoadedForRead() 后计数恢复。
//
// libsqlite3 不在的主机（CI 异机）整组跳过，不假红。
import 'dart:ffi';
import 'dart:io';

import 'support/stripped_site_library.dart';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ── libsqlite3 FFI 绑定（只用本组需要的最小面）────────────────

typedef _OpenC =
    Int32 Function(Pointer<Utf8>, Pointer<Pointer<Void>>, Int32, Pointer<Utf8>);
typedef _OpenDart =
    int Function(Pointer<Utf8>, Pointer<Pointer<Void>>, int, Pointer<Utf8>);
typedef _ExecC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _ExecDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PrepareC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Int32,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PrepareDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      int,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _StepC = Int32 Function(Pointer<Void>);
typedef _StepDart = int Function(Pointer<Void>);
typedef _ColCountC = Int32 Function(Pointer<Void>);
typedef _ColCountDart = int Function(Pointer<Void>);
typedef _ColNameC = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _ColNameDart = Pointer<Utf8> Function(Pointer<Void>, int);
typedef _ColTypeC = Int32 Function(Pointer<Void>, Int32);
typedef _ColTypeDart = int Function(Pointer<Void>, int);
typedef _ColTextC = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _ColTextDart = Pointer<Utf8> Function(Pointer<Void>, int);
typedef _ColIntC = Int64 Function(Pointer<Void>, Int32);
typedef _ColIntDart = int Function(Pointer<Void>, int);
typedef _ColDoubleC = Double Function(Pointer<Void>, Int32);
typedef _ColDoubleDart = double Function(Pointer<Void>, int);
typedef _ErrmsgC = Pointer<Utf8> Function(Pointer<Void>);
typedef _ErrmsgDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _VoidPtrC = Int32 Function(Pointer<Void>);
typedef _VoidPtrDart = int Function(Pointer<Void>);

class SqliteLib {
  SqliteLib._(DynamicLibrary lib)
    : open = lib.lookupFunction<_OpenC, _OpenDart>('sqlite3_open_v2'),
      exec = lib.lookupFunction<_ExecC, _ExecDart>('sqlite3_exec'),
      prepare = lib.lookupFunction<_PrepareC, _PrepareDart>(
        'sqlite3_prepare_v2',
      ),
      step = lib.lookupFunction<_StepC, _StepDart>('sqlite3_step'),
      columnCount = lib.lookupFunction<_ColCountC, _ColCountDart>(
        'sqlite3_column_count',
      ),
      columnName = lib.lookupFunction<_ColNameC, _ColNameDart>(
        'sqlite3_column_name',
      ),
      columnType = lib.lookupFunction<_ColTypeC, _ColTypeDart>(
        'sqlite3_column_type',
      ),
      columnText = lib.lookupFunction<_ColTextC, _ColTextDart>(
        'sqlite3_column_text',
      ),
      columnInt = lib.lookupFunction<_ColIntC, _ColIntDart>(
        'sqlite3_column_int64',
      ),
      columnDouble = lib.lookupFunction<_ColDoubleC, _ColDoubleDart>(
        'sqlite3_column_double',
      ),
      finalize = lib.lookupFunction<_VoidPtrC, _VoidPtrDart>(
        'sqlite3_finalize',
      ),
      close = lib.lookupFunction<_VoidPtrC, _VoidPtrDart>('sqlite3_close'),
      errmsg = lib.lookupFunction<_ErrmsgC, _ErrmsgDart>('sqlite3_errmsg');

  final _OpenDart open;
  final _ExecDart exec;
  final _PrepareDart prepare;
  final _StepDart step;
  final _ColCountDart columnCount;
  final _ColNameDart columnName;
  final _ColTypeDart columnType;
  final _ColTextDart columnText;
  final _ColIntDart columnInt;
  final _ColDoubleDart columnDouble;
  final _VoidPtrDart finalize;
  final _VoidPtrDart close;
  final _ErrmsgDart errmsg;

  static SqliteLib? tryLoad() {
    for (final name in [
      'libsqlite3.so.0',
      'libsqlite3.so',
      'libsqlite3.dylib',
    ]) {
      try {
        return SqliteLib._(DynamicLibrary.open(name));
      } catch (_) {
        continue;
      }
    }
    return null;
  }
}

/// 真 SQLite 执行器：与 sqflite 同语义（execute 单句、batch
/// 走单事务、query 回行列表），供本组端到端复现用。
class FfiSiteLibraryExecutor implements SiteLibrarySqlExecutor {
  FfiSiteLibraryExecutor._(this._sqlite, this._db);

  final SqliteLib _sqlite;
  final Pointer<Void> _db;

  static Future<FfiSiteLibraryExecutor> open(
    SqliteLib sqlite,
    String path,
  ) async {
    final dbPtr = calloc<Pointer<Void>>();
    final pathPtr = path.toNativeUtf8();
    try {
      // SQLITE_OPEN_READWRITE(0x2) | SQLITE_OPEN_CREATE(0x4)
      final rc = sqlite.open(pathPtr, dbPtr, 0x2 | 0x4, nullptr);
      if (rc != 0) {
        throw StateError('sqlite 打开失败（$path）rc=$rc');
      }
      return FfiSiteLibraryExecutor._(sqlite, dbPtr.value);
    } finally {
      calloc.free(dbPtr);
      calloc.free(pathPtr);
    }
  }

  String _err() {
    try {
      return _sqlite.errmsg(_db).toDartString();
    } catch (_) {
      return '未知 sqlite 错误';
    }
  }

  @override
  Future<void> execute(String sql) async {
    final sqlPtr = sql.toNativeUtf8();
    try {
      final rc = _sqlite.exec(_db, sqlPtr, nullptr, nullptr, nullptr);
      if (rc != 0) throw StateError('SQL 执行失败：${_err()}（$sql）');
    } finally {
      calloc.free(sqlPtr);
    }
  }

  @override
  Future<void> executeBatch(List<String> statements) async {
    await execute('BEGIN IMMEDIATE TRANSACTION');
    try {
      for (final statement in statements) {
        await execute(statement);
      }
      await execute('COMMIT');
    } catch (_) {
      try {
        await execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    final stmtPtr = calloc<Pointer<Void>>();
    final sqlPtr = sql.toNativeUtf8();
    try {
      final rc = _sqlite.prepare(_db, sqlPtr, -1, stmtPtr, nullptr);
      if (rc != 0) throw StateError('SQL 准备失败：${_err()}（$sql）');
      final stmt = stmtPtr.value;
      final rows = <Map<String, Object?>>[];
      while (true) {
        final stepRc = _sqlite.step(stmt);
        if (stepRc == 100) {
          // SQLITE_ROW
          final count = _sqlite.columnCount(stmt);
          final row = <String, Object?>{};
          for (var i = 0; i < count; i++) {
            final name = _sqlite.columnName(stmt, i).toDartString();
            final type = _sqlite.columnType(stmt, i);
            row[name] = switch (type) {
              1 => _sqlite.columnInt(stmt, i),
              2 => _sqlite.columnDouble(stmt, i),
              3 => _sqlite.columnText(stmt, i).toDartString(),
              5 => null,
              _ => _sqlite.columnText(stmt, i).toDartString(),
            };
          }
          rows.add(row);
        } else if (stepRc == 101) {
          // SQLITE_DONE
          break;
        } else {
          throw StateError('SQL 读取失败：${_err()}（$sql）');
        }
      }
      _sqlite.finalize(stmt);
      return rows;
    } finally {
      calloc.free(stmtPtr);
      calloc.free(sqlPtr);
    }
  }

  @override
  Future<void> close() async {
    _sqlite.close(_db);
  }
}

void main() {
  // 站点库已剥离到插件市场：没有随包资产时整组跳过（见
  // test/support/stripped_site_library.dart）。
  if (!hasBundledSiteLibrary) {
    test('站点库已剥离到插件市场', () {}, skip: strippedLibrarySkipReason);
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  final sqlite = SqliteLib.tryLoad();
  if (sqlite == null) {
    test('libsqlite3 不在，本组跳过', () {}, skip: '主机无 libsqlite3');
    return;
  }

  late Directory root;
  late Uint8List assetBytes;
  late String assetSha;

  Future<SiteLibrarySqlExecutor> realFactory(String path) =>
      FfiSiteLibraryExecutor.open(sqlite, path);

  SiteLibraryService makeService() {
    return SiteLibraryService(
      supportDirectoryProvider: () async => root,
      readExecutorFactory: realFactory,
      importer: SiteLibraryImporter(executorFactory: realFactory),
      assetLoader: (_) async => '[]',
      assetBytesLoader: (_) async =>
          ByteData.view(Uint8List.fromList(assetBytes).buffer),
    );
  }

  Future<void> expectFullyLoaded(SiteLibraryService service) async {
    expect(service.imported, isTrue, reason: '站点库应已装载');
    expect(service.stations, hasLength(638), reason: '应读出全部 638 站');
    expect(service.isBundledLoad, isTrue);
    expect(
      LiveSources.sqlSources,
      hasLength(26),
      reason: '直播应组装出 23 个清单源＋3 个平台源',
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('site_library_bundled_asset_sha256_v1'),
      assetSha,
      reason: '验数通过后戳必须落盘',
    );
    // 登记对账＋弹窗计数：与真机同一条管线（buildSqlSiteEntries
    // → syncSqlSites 的 wanted → videoZoneSiteEntries）。
    final entries = buildSqlSiteEntries(
      service.stations,
      bundled: service.isBundledLoad,
    );
    final dialog = videoZoneSiteEntries(entries, isBuiltinEnabled: (_) => true);
    final builtin = dialog.where((e) => e.zone == SiteGridZone.builtin).length;
    expect(builtin, greaterThanOrEqualTo(36), reason: 'xp=0 时内置区至少 36 站');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('site_e2e_');
    LiveSources.sqlSources = [];
    assetBytes = await File(bundledSiteLibraryAssetPath).readAsBytes();
    assetSha = sha256Hex(assetBytes);
  });

  tearDown(() {
    LiveSources.sqlSources = [];
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('场景1 全新态：首启装出 638 站＋直播 26 源＋弹窗内置区有数', () async {
    final service = makeService();
    await service.ensureBundledSiteLibraryLoaded();
    await expectFullyLoaded(service);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('场景2 中毒态（旧戳＋坏文件）：自愈重装出 638', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('site_library_bundled_asset_sha256_v1', assetSha);
    final dir = Directory('${root.path}/site_library');
    await dir.create(recursive: true);
    await File('${dir.path}/site_library.db').writeAsString('BROKENDB');
    final service = makeService();
    await service.ensureBundledSiteLibraryLoaded();
    await expectFullyLoaded(service);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('场景3 中毒态（旧戳＋旧 schema 库缺列）：自愈穿落重装出 638', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('site_library_bundled_asset_sha256_v1', assetSha);
    final dir = Directory('${root.path}/site_library');
    await dir.create(recursive: true);
    final dbPath = '${dir.path}/site_library.db';
    final seed = await FfiSiteLibraryExecutor.open(sqlite, dbPath);
    await seed.execute(
      'CREATE TABLE schema_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    await seed.execute(
      "INSERT INTO schema_meta VALUES('format','site_library')",
    );
    await seed.execute(
      'CREATE TABLE manifest(id INTEGER PRIMARY KEY, library_version TEXT,'
      ' format_version TEXT, core_version TEXT)',
    );
    await seed.execute(
      "INSERT INTO manifest VALUES(1,'20261120','1','2026.11.20')",
    );
    // 旧 schema：stations 没有 canon_id 列，load() 的 SELECT 必抛。
    await seed.execute(
      'CREATE TABLE stations(site_id TEXT, name TEXT, kind TEXT,'
      ' zone TEXT, content_type TEXT, is_adult INTEGER,'
      ' sort_order INTEGER, verify_note TEXT)',
    );
    await seed.execute(
      "INSERT INTO stations VALUES('old1','旧站','pyImport','video',"
      "'video',0,1,NULL)",
    );
    await seed.execute(
      'CREATE TABLE station_code(site_id TEXT, file_name TEXT,'
      ' code_text TEXT, code_sha256 TEXT, ext TEXT, class_name TEXT,'
      ' jar_asset_id TEXT)',
    );
    await seed.close();
    final service = makeService();
    await service.ensureBundledSiteLibraryLoaded();
    await expectFullyLoaded(service);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('场景4 冷读态：盘上库完好、本会话未 load，读路径自愈后计数恢复', () async {
    // 先用一个服务把库装好（模拟此前某次启动装成过）。
    final installer = makeService();
    await installer.ensureBundledSiteLibraryLoaded();
    expect(installer.imported, isTrue);
    LiveSources.sqlSources = [];
    // 新服务＝新会话：内存状态全冷，盘上库与戳都在。
    final cold = makeService();
    expect(cold.imported, isFalse);
    await cold.ensureLoadedForRead();
    expect(cold.imported, isTrue);
    expect(cold.stations, hasLength(638));
    expect(LiveSources.sqlSources, hasLength(26));
  }, timeout: const Timeout(Duration(minutes: 4)));
}

/// sha256 hex（与服务层同口径）。
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();
