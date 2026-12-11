// 加载性能测量夹具（2026-12-05 加载慢优化批）：只测量、不改行为。
//
// 全部数字跑真资产：
// - 站点库：随包 assets/site_library/site_library.sql.gz（638 站）
//   ＋roster.json，用 dart:ffi 直调系统 libsqlite3 做真执行器
//   （与 site_library_device_state_e2e_test 同款夹具路）；
// - 演员库：工作区现存的 slim3 真库（254MB、510,653 作品），
//   文件不在时整组跳过（CI 异机无此文件）。
//
// 跑法：flutter test test/perf_load_bench_test.dart -r expanded
// 每项以 [BENCH] 前缀打印毫秒数，报告取数于此。
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'support/stripped_site_library.dart';

import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

void bench(String name, int ms, [String extra = '']) {
  // ignore: avoid_print
  print('[BENCH] $name = ${ms}ms $extra');
}

Future<T> timed<T>(String name, Future<T> Function() run) async {
  final sw = Stopwatch()..start();
  final result = await run();
  sw.stop();
  bench(name, sw.elapsedMilliseconds);
  return result;
}

// ── libsqlite3 FFI（与 e2e 测试同款最小面＋bind 面）────────────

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
typedef _BindTextC =
    Int32 Function(Pointer<Void>, Int32, Pointer<Utf8>, Int32, Pointer<Void>);
typedef _BindTextDart =
    int Function(Pointer<Void>, int, Pointer<Utf8>, int, Pointer<Void>);
typedef _BindIntC = Int32 Function(Pointer<Void>, Int32, Int64);
typedef _BindIntDart = int Function(Pointer<Void>, int, int);
typedef _BindDoubleC = Int32 Function(Pointer<Void>, Int32, Double);
typedef _BindDoubleDart = int Function(Pointer<Void>, int, double);
typedef _BindNullC = Int32 Function(Pointer<Void>, Int32);
typedef _BindNullDart = int Function(Pointer<Void>, int);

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
      errmsg = lib.lookupFunction<_ErrmsgC, _ErrmsgDart>('sqlite3_errmsg'),
      bindText = lib.lookupFunction<_BindTextC, _BindTextDart>(
        'sqlite3_bind_text',
      ),
      bindInt = lib.lookupFunction<_BindIntC, _BindIntDart>(
        'sqlite3_bind_int64',
      ),
      bindDouble = lib.lookupFunction<_BindDoubleC, _BindDoubleDart>(
        'sqlite3_bind_double',
      ),
      bindNull = lib.lookupFunction<_BindNullC, _BindNullDart>(
        'sqlite3_bind_null',
      );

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
  final _BindTextDart bindText;
  final _BindIntDart bindInt;
  final _BindDoubleDart bindDouble;
  final _BindNullDart bindNull;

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

class FfiDb {
  FfiDb._(this._sqlite, this._db);
  final SqliteLib _sqlite;
  final Pointer<Void> _db;

  static Future<FfiDb> open(
    SqliteLib sqlite,
    String path, {
    bool readOnly = false,
  }) async {
    final dbPtr = calloc<Pointer<Void>>();
    final pathPtr = path.toNativeUtf8();
    try {
      // READWRITE|CREATE 或 READONLY(0x1)
      final flags = readOnly ? 0x1 : (0x2 | 0x4);
      final rc = sqlite.open(pathPtr, dbPtr, flags, nullptr);
      if (rc != 0) throw StateError('sqlite 打开失败（$path）rc=$rc');
      return FfiDb._(sqlite, dbPtr.value);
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

  Future<void> execute(String sql) async {
    final sqlPtr = sql.toNativeUtf8();
    try {
      final rc = _sqlite.exec(_db, sqlPtr, nullptr, nullptr, nullptr);
      if (rc != 0) throw StateError('SQL 执行失败：${_err()}（$sql）');
    } finally {
      calloc.free(sqlPtr);
    }
  }

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    final stmtPtr = calloc<Pointer<Void>>();
    final sqlPtr = sql.toNativeUtf8();
    final argPtrs = <Pointer<Utf8>>[];
    try {
      final rc = _sqlite.prepare(_db, sqlPtr, -1, stmtPtr, nullptr);
      if (rc != 0) throw StateError('SQL 准备失败：${_err()}（$sql）');
      final stmt = stmtPtr.value;
      if (args != null) {
        for (var i = 0; i < args.length; i++) {
          final value = args[i];
          final idx = i + 1;
          if (value == null) {
            _sqlite.bindNull(stmt, idx);
          } else if (value is int) {
            _sqlite.bindInt(stmt, idx, value);
          } else if (value is double) {
            _sqlite.bindDouble(stmt, idx, value);
          } else {
            final p = value.toString().toNativeUtf8();
            argPtrs.add(p);
            // SQLITE_STATIC 语义：字符串指针在 step 期间存活即可。
            _sqlite.bindText(stmt, idx, p, -1, nullptr);
          }
        }
      }
      final rows = <Map<String, Object?>>[];
      while (true) {
        final stepRc = _sqlite.step(stmt);
        if (stepRc == 100) {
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
      for (final p in argPtrs) {
        calloc.free(p);
      }
    }
  }

  Future<void> close() async {
    _sqlite.close(_db);
  }
}

class FfiSiteLibraryExecutor implements SiteLibrarySqlExecutor {
  FfiSiteLibraryExecutor._(this._ffi);
  final FfiDb _ffi;

  static Future<FfiSiteLibraryExecutor> open(
    SqliteLib sqlite,
    String path,
  ) async => FfiSiteLibraryExecutor._(await FfiDb.open(sqlite, path));

  @override
  Future<void> execute(String sql) => _ffi.execute(sql);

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
  Future<List<Map<String, Object?>>> query(String sql) => _ffi.query(sql);

  @override
  Future<void> close() => _ffi.close();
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

  late Uint8List assetBytes;
  late String assetSha;

  Future<SiteLibrarySqlExecutor> realFactory(String path) =>
      FfiSiteLibraryExecutor.open(sqlite, path);

  SiteLibraryService makeService(Directory root) {
    return SiteLibraryService(
      supportDirectoryProvider: () async => root,
      readExecutorFactory: realFactory,
      importer: SiteLibraryImporter(executorFactory: realFactory),
      assetLoader: (_) async =>
          File('assets/site_library/roster.json').readAsString(),
      assetBytesLoader: (_) async =>
          ByteData.view(Uint8List.fromList(assetBytes).buffer),
    );
  }

  setUpAll(() async {
    assetBytes = await File(bundledSiteLibraryAssetPath).readAsBytes();
    assetSha = sha256.convert(assetBytes).toString();
  });

  group('S 转储管线（纯 Dart，真资产）', () {
    test('S1-S6 分段计时', () async {
      bench('S0 资产字节数', 0, '${assetBytes.length} bytes, sha=$assetSha');
      await timed(
        'S2 sha256(资产 11.4MB)',
        () async => sha256.convert(assetBytes).toString(),
      );
      final plainLen = await timed('S3 gzip 全量解压', () async {
        var total = 0;
        await for (final chunk in Stream<List<int>>.value(
          assetBytes,
        ).transform(gzip.decoder)) {
          total += chunk.length;
        }
        return total;
      });
      bench('S3 解压后字节数', 0, '$plainLen bytes');
      final dump = await timed(
        'S4 parseSiteLibrarySqlDump（解压+切行+切句+组行）',
        () => parseSiteLibrarySqlDump(Stream.value(assetBytes), gzipped: true),
      );
      bench(
        'S4 行数',
        0,
        'stations=${dump.stationRows.length} code=${dump.codeRows.length} assets=${dump.assetRows.length}',
      );
      await timed('S5a 逐行 code sha256（638 行）', () async {
        for (final row in dump.codeRows) {
          final codeText = row['code_text'];
          if (codeText == null) continue;
          sha256.convert(utf8.encode('$codeText')).toString();
        }
      });
      await timed('S5b payload 重算', () async {
        computeSiteLibraryPayloadSha256(
          stations: [
            for (final row in dump.stationRows)
              (
                siteId: '${row['site_id']}',
                kind: '${row['kind']}',
                name: '${row['name']}',
              ),
          ],
          codes: [
            for (final row in dump.codeRows)
              (
                siteId: '${row['site_id']}',
                codeSha256: '${row['code_sha256']}',
              ),
          ],
          assets: [
            for (final row in dump.assetRows)
              (assetId: '${row['asset_id']}', md5: '${row['md5']}'),
          ],
          manifest: (
            formatVersion: '${dump.manifest?['format_version'] ?? ''}',
            coreVersion: '${dump.manifest?['core_version'] ?? ''}',
            libraryVersion: '${dump.manifest?['library_version'] ?? ''}',
          ),
        );
      });
      final validated = await timed(
        'S5 validateSiteLibraryDumpRows（全量校验）',
        () async => validateSiteLibraryDumpRows(dump),
      );
      bench(
        'S5 校验结果',
        0,
        'version=${validated.version} count=${validated.count}',
      );
      final roster = await timed('S6 roster.json 读+解析', () async {
        final text = await File(
          'assets/site_library/roster.json',
        ).readAsString();
        return parseSiteLibraryRoster(text);
      });
      bench('S6 roster 条数', 0, '${roster.length}');
    }, timeout: const Timeout(Duration(minutes: 10)));
  });

  group('L 站点库服务链（FFI 真执行器）', () {
    late Directory root;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      root = Directory.systemTemp.createTempSync('perf_site_');
      LiveSources.sqlSources = [];
    });

    tearDown(() {
      LiveSources.sqlSources = [];
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('L1 首装 ensure 全程', () async {
      final service = makeService(root);
      await timed(
        'L1 ensureBundledSiteLibraryLoaded（首装：导入回放+校验+load）',
        () async {
          await service.ensureBundledSiteLibraryLoaded();
        },
      );
      expect(service.imported, isTrue);
      expect(service.stations, hasLength(638));
      final dbFile = File('${root.path}/site_library/site_library.db');
      bench('L1 落盘库大小', 0, '${await dbFile.length()} bytes');
      final indexFile = File(
        '${root.path}/site_library/stations_index_db.json',
      );
      bench(
        'L1 DB 索引缓存',
        0,
        'exists=${await indexFile.exists()} size=${await indexFile.exists() ? await indexFile.length() : 0}',
      );
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('L2-L3 冷启（库+戳+索引都在）', () async {
      final installer = makeService(root);
      await installer.ensureBundledSiteLibraryLoaded();
      expect(installer.imported, isTrue);
      LiveSources.sqlSources = [];

      final cold = makeService(root);
      await timed('L2 冷启 ensure 全程（资产读+sha+load 索引复用）', () async {
        await cold.ensureBundledSiteLibraryLoaded();
      });
      expect(cold.imported, isTrue);
      expect(cold.stations, hasLength(638));

      final cold2 = makeService(root);
      await timed('L3 冷启 load() 单程（DB 指纹索引复用）', () async {
        await cold2.load();
      });
      expect(cold2.imported, isTrue);
      expect(cold2.stations, hasLength(638));

      // 微观：DB 文件流式 sha256、逐个 exists、并行 exists。
      final dbFile = File('${root.path}/site_library/site_library.db');
      final dbSize = await dbFile.length();
      await timed('M1 流式 sha256(DB 文件 $dbSize B)', () async {
        final digest = await sha256.bind(dbFile.openRead()).first;
        return digest.toString();
      });
      final paths = [
        for (final s in cold2.stations) s.codeFilePath,
      ].whereType<String>().toList();
      bench('M0 代码文件数', 0, '${paths.length}');
      await timed('M2 逐个 await exists（${paths.length} 个）', () async {
        for (final p in paths) {
          await File(p).exists();
        }
      });
      await timed('M3 并行 exists（Future.wait）', () async {
        await Future.wait([for (final p in paths) File(p).exists()]);
      });
      final indexText = await File(
        '${root.path}/site_library/stations_index_db.json',
      ).readAsString();
      await timed(
        'M4 索引 JSON 解码（${indexText.length} 字符）',
        () async => jsonDecode(indexText),
      );
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('L4-L5 直读链（首装直读+冷启站表缓存）', () async {
      // 导入器必败 → ensure 穿落直读（与真机 sqflite 走不通时同路）。
      SiteLibraryService makeDirectService(Directory r) {
        return SiteLibraryService(
          supportDirectoryProvider: () async => r,
          readExecutorFactory: realFactory,
          importer: SiteLibraryImporter(
            executorFactory: (_) async => throw StateError('夹具：装库链必败'),
          ),
          assetLoader: (_) async =>
              File('assets/site_library/roster.json').readAsString(),
          assetBytesLoader: (_) async =>
              ByteData.view(Uint8List.fromList(assetBytes).buffer),
        );
      }

      final first = makeDirectService(root);
      await timed('L4 直读首装 ensure（解析+校验+落盘代码+写站表缓存）', () async {
        await first.ensureBundledSiteLibraryLoaded();
      });
      expect(first.imported, isTrue);
      expect(first.stations, hasLength(638));
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('site_library_bundled_direct_sha256_v1'),
        assetSha,
      );

      final cold = makeDirectService(root);
      await timed('L5 直读冷启 ensure（站表索引缓存复用）', () async {
        await cold.ensureBundledSiteLibraryLoaded();
      });
      expect(cold.imported, isTrue);
      expect(cold.stations, hasLength(638));
      expect(LiveSources.sqlSources, hasLength(26));
    }, timeout: const Timeout(Duration(minutes: 10)));
  });

  group('R 登记表 CPU（638 站）', () {
    test('R1-R3 组表/序列化/弹窗组表', () async {
      SharedPreferences.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('perf_reg_');
      addTearDown(() {
        LiveSources.sqlSources = [];
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      // 直读拿真站表（导入器必败穿落直读，与 L4 同路）。
      final service = SiteLibraryService(
        supportDirectoryProvider: () async => root,
        readExecutorFactory: realFactory,
        importer: SiteLibraryImporter(
          executorFactory: (_) async => throw StateError('夹具：装库链必败'),
        ),
        assetLoader: (_) async =>
            File('assets/site_library/roster.json').readAsString(),
        assetBytesLoader: (_) async =>
            ByteData.view(Uint8List.fromList(assetBytes).buffer),
      );
      await service.ensureBundledSiteLibraryLoaded();
      expect(service.stations, hasLength(638));
      final stations = service.stations;

      final entries = await timed(
        'R1 buildSqlSiteEntries（638 站组登记条目）',
        () async => buildSqlSiteEntries(stations, bundled: true),
      );
      bench('R1 条目数', 0, '${entries.length}');
      final encoded = await timed(
        'R2a 登记表 JSON 编码（落盘形态）',
        () async => jsonEncode([for (final e in entries) e.toJson()]),
      );
      bench('R2a JSON 长度', 0, '${encoded.length} 字符');
      await timed('R2b 登记表 JSON 解码+fromJson（冷启 load 形态）', () async {
        final decoded = jsonDecode(encoded) as List;
        return [
          for (final e in decoded)
            if (e is Map<String, dynamic>) SourceEntry.fromJson(e),
        ];
      });
      final dialog = await timed(
        'R3 videoZoneSiteEntries（弹窗组表）',
        () async =>
            videoZoneSiteEntries(entries, isBuiltinEnabled: (_) => true),
      );
      bench('R3 组表条数', 0, '${dialog.length}');
    }, timeout: const Timeout(Duration(minutes: 10)));
  });

  group('A 演员库（slim3 真库）', () {
    final dbPath =
        '/home/hatch/workspace/xiuxian_whos_oneclick_20261203/slim3_check.db';
    late ActressLibraryDbFallback db;

    setUp(() async {
      db = ActressLibraryDbFallback(
        pathResolver: () async => dbPath,
        opener: (path) async {
          final ffi = await FfiDb.open(sqlite, path, readOnly: true);
          return (sql, [args]) => ffi.query(sql, args);
        },
      );
    });

    test('A1-A6 首屏与常用 op', () async {
      if (!File(dbPath).existsSync()) {
        bench('A 跳过', 0, '真库不在：$dbPath');
        return;
      }
      bench('A0 库大小', 0, '${File(dbPath).lengthSync()} bytes');
      final r1 = await timed(
        'A1 handle list p1（开库+首屏一页）',
        () => db.handle({'op': 'list', 'page': 1, 'limit': 30}),
      );
      bench(
        'A1 结果',
        0,
        'ok=${r1['ok']} items=${(r1['items'] as List?)?.length}',
      );
      final r2 = await timed(
        'A2 handle list p2（热）',
        () => db.handle({'op': 'list', 'page': 2, 'limit': 30}),
      );
      bench(
        'A2 结果',
        0,
        'ok=${r2['ok']} items=${(r2['items'] as List?)?.length}',
      );
      final r3 = await timed(
        'A3 handle actresses p1（32k 名单+606k 计数现算）',
        () => db.handle({'op': 'actresses', 'page': 1, 'limit': 60}),
      );
      bench(
        'A3 结果',
        0,
        'ok=${r3['ok']} n=${(r3['actresses'] as List?)?.length}',
      );
      final r4 = await timed(
        'A4 handle actresses p2（再一页）',
        () => db.handle({'op': 'actresses', 'page': 2, 'limit': 60}),
      );
      bench(
        'A4 结果',
        0,
        'ok=${r4['ok']} n=${(r4['actresses'] as List?)?.length}',
      );
      final r5 = await timed(
        'A5 handle tags（标签全量计数）',
        () => db.handle({'op': 'tags'}),
      );
      bench('A5 结果', 0, 'ok=${r5['ok']}');
      final r6 = await timed(
        'A6 handle categoryFacets',
        () => db.handle({'op': 'categoryFacets'}),
      );
      bench('A6 结果', 0, 'ok=${r6['ok']}');
      final r6b = await timed(
        'A6b handle categoryFacets（第二次，应走缓存）',
        () => db.handle({'op': 'categoryFacets'}),
      );
      bench(
        'A6b 结果',
        0,
        'ok=${r6b['ok']} same=${identical(r6, r6b) || r6.toString() == r6b.toString()}',
      );
    }, timeout: const Timeout(Duration(minutes: 10)));
  });
}
