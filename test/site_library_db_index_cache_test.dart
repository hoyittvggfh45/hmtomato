// 站点冷启复用（2026-12-02 站点重载修复）：
// 用户报「站点加载成功、下次打开又要重新加载站点」。定案：
// load() 的文件戳捷径只在进程内成立（_imported/_stamp 是内
// 存态），冷启恒不命中，每次打开都无条件全量读库——光
// station_code 的 code_text 就 31MB 级整表过 sqflite 通道，
// 而代码文件明明都在盘上。修法：全量读成功后把站表索引连
// 同库文件内容指纹（sha256）落盘（stations_index_db.json），
// 冷启先验指纹，命中且代码/ext 文件都在盘上就免开库复用。
// 本组钉死六条口径：
// ① 同内容二次打开不重载（执行器零创建）；
// ② 库内容变更后全量重载一次、随后恢复复用；
// ③ 加载失败不落索引标记；
// ④ 一站代码文件缺失：索引仍复用、缺失站路径置空、其余站照常
//    （2026-12-11 切站失败批：旧口径「任一缺文件就整份否决」
//    让冷启每次都重解 45MB 转储，切站弹窗每次都转圈）；
// ⑤ 缺失过多（>10 站且 >10%）：仍否决索引、全量读自愈补回
//    （代码目录被清的场景）。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// load() 够用的假执行器：按查询表名回夹具行（load 只查
/// schema_meta/manifest/stations/station_code，不验签）。
class _FakeExec implements SiteLibrarySqlExecutor {
  @override
  Future<void> execute(String sql) async {}

  @override
  Future<void> executeBatch(List<String> statements) async {}

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    if (sql.contains('FROM schema_meta')) {
      return [
        {'key': 'format', 'value': 'site_library'},
      ];
    }
    if (sql.contains('FROM manifest')) {
      return [
        {
          'library_version': '20261202',
          'format_version': '1',
          'core_version': '2026.11.27',
        },
      ];
    }
    if (sql.contains('FROM station_code')) {
      return [
        {
          'site_id': 'demo',
          'file_name': 'demo.py',
          'code_text': "# demo spider\nprint('hi')\n",
          'code_sha256': sha256
              .convert(utf8.encode("# demo spider\nprint('hi')\n"))
              .toString(),
          'ext': null,
          'class_name': null,
          'jar_asset_id': null,
        },
        {
          'site_id': 'livem3u1',
          'file_name': 'livem3u1.m3u',
          'code_text': '#EXTM3U\n#EXTINF:-1,台一\nhttp://x/1.m3u8\n',
          'code_sha256': sha256
              .convert(
                utf8.encode('#EXTM3U\n#EXTINF:-1,台一\nhttp://x/1.m3u8\n'),
              )
              .toString(),
          'ext': null,
          'class_name': null,
          'jar_asset_id': null,
        },
      ];
    }
    if (sql.contains('FROM stations')) {
      return [
        {
          'site_id': 'demo',
          'canon_id': 'demo',
          'name': '演示站',
          'kind': 'pyImport',
          'zone': 'video',
          'content_type': 'video',
          'is_adult': 0,
          'sort_order': 1,
          'verify_note': null,
        },
        {
          'site_id': 'livem3u1',
          'canon_id': 'livem3u1',
          'name': '直播清单一',
          'kind': 'liveM3u',
          'zone': 'live',
          'content_type': null,
          'is_adult': 1,
          'sort_order': 2,
          'verify_note': null,
        },
      ];
    }
    return [];
  }

  @override
  Future<void> close() async {}
}

/// 读不出站的坏库执行器：format 不对，load() 直接重置回名单态。
class _BrokenExec implements SiteLibrarySqlExecutor {
  @override
  Future<void> execute(String sql) async {}

  @override
  Future<void> executeBatch(List<String> statements) async {}

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    if (sql.contains('FROM schema_meta')) {
      return [
        {'key': 'format', 'value': 'something_else'},
      ];
    }
    return [];
  }

  @override
  Future<void> close() async {}
}

/// N 站假执行器（2026-12-11 切站失败批）：缺文件过多否决口径
/// 需要 >10 站的夹具，_FakeExec 只有 2 站测不出否决线。
class _ManyStationsExec implements SiteLibrarySqlExecutor {
  _ManyStationsExec(this.count);
  final int count;

  @override
  Future<void> execute(String sql) async {}

  @override
  Future<void> executeBatch(List<String> statements) async {}

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    if (sql.contains('FROM schema_meta')) {
      return [
        {'key': 'format', 'value': 'site_library'},
      ];
    }
    if (sql.contains('FROM manifest')) {
      return [
        {
          'library_version': '20261202',
          'format_version': '1',
          'core_version': '2026.11.27',
        },
      ];
    }
    if (sql.contains('FROM station_code')) {
      return List.generate(count, (i) {
        final code = '# s$i spider\n';
        return {
          'site_id': 's$i',
          'file_name': 's$i.py',
          'code_text': code,
          'code_sha256': sha256.convert(utf8.encode(code)).toString(),
          'ext': null,
          'class_name': null,
          'jar_asset_id': null,
        };
      });
    }
    if (sql.contains('FROM stations')) {
      return List.generate(count, (i) {
        return {
          'site_id': 's$i',
          'canon_id': 's$i',
          'name': '站$i',
          'kind': 'pyImport',
          'zone': 'video',
          'content_type': 'video',
          'is_adult': 0,
          'sort_order': i + 1,
          'verify_note': null,
        };
      });
    }
    return [];
  }

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('site_db_index_');
    LiveSources.sqlSources = [];
  });

  tearDown(() {
    LiveSources.sqlSources = [];
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  File dbFile() => File('${root.path}/site_library/site_library.db');
  File indexFile() =>
      File('${root.path}/site_library/stations_index_db.json');

  Future<void> seedDb(String bytes) async {
    await Directory('${root.path}/site_library').create(recursive: true);
    await dbFile().writeAsString(bytes);
  }

  SiteLibraryService makeService(
    Future<SiteLibrarySqlExecutor> Function(String) readFactory,
  ) {
    return SiteLibraryService(
      supportDirectoryProvider: () async => root,
      readExecutorFactory: readFactory,
      assetLoader: (_) async => '[]',
    );
  }

  /// 等 unawaited 的索引写入落盘且指纹对上目标内容。
  Future<void> waitForIndexSha(String dbBytes) async {
    final want = sha256.convert(utf8.encode(dbBytes)).toString();
    for (var i = 0; i < 60; i++) {
      if (indexFile().existsSync()) {
        try {
          final raw = jsonDecode(await indexFile().readAsString());
          if (raw is Map && raw['db_sha256'] == want) return;
        } catch (_) {}
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('索引未在预期时间内以目标指纹落盘（want=$want）');
  }

  test('同内容二次打开免开库复用站表', () async {
    await seedDb('FAKEDB-V1');
    var creationsA = 0;
    final a = makeService((_) async {
      creationsA++;
      return _FakeExec();
    });
    await a.load();
    expect(creationsA, 1);
    expect(a.imported, isTrue);
    expect(a.stations, hasLength(2));
    await waitForIndexSha('FAKEDB-V1');

    // 新实例模拟新进程：内存态全冷，只能靠落盘索引复用。
    var creationsB = 0;
    final b = makeService((_) async {
      creationsB++;
      return _FakeExec();
    });
    await b.load();
    expect(creationsB, 0, reason: '指纹命中必须免开库，不许再全量读');
    expect(b.imported, isTrue);
    expect(b.stations.map((s) => s.siteId), ['demo', 'livem3u1']);
    expect(b.libraryVersion, '20261202');
    // 直播源也按索引站表组装回来，不押在开库上。
    expect(LiveSources.sqlSources, hasLength(1));
  });

  test('库内容变更后全量重载一次、随后恢复复用', () async {
    await seedDb('FAKEDB-V1');
    final a = makeService((_) async => _FakeExec());
    await a.load();
    await waitForIndexSha('FAKEDB-V1');

    // 换库（导入/更新在盘上换掉文件）：内容指纹变，索引失效。
    await dbFile().writeAsString('FAKEDB-V2-CHANGED');
    var creationsB = 0;
    final b = makeService((_) async {
      creationsB++;
      return _FakeExec();
    });
    await b.load();
    expect(creationsB, 1, reason: '内容变了必须全量重载一次，不许冻在旧站表');
    expect(b.imported, isTrue);
    expect(b.stations, hasLength(2));
    await waitForIndexSha('FAKEDB-V2-CHANGED');

    var creationsC = 0;
    final c = makeService((_) async {
      creationsC++;
      return _FakeExec();
    });
    await c.load();
    expect(creationsC, 0, reason: '重载后索引已刷新，必须恢复复用');
    expect(c.imported, isTrue);
  });

  test('加载失败不落索引标记', () async {
    await seedDb('FAKEDB-BROKEN');
    final a = makeService((_) async => _BrokenExec());
    await a.load();
    expect(a.imported, isFalse);
    // 给 unawaited 写盘留出可能的执行窗口，再断言它绝不存在。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(
      indexFile().existsSync(),
      isFalse,
      reason: '加载失败不得落「已加载」标记，下次打开照常重试',
    );

    // 修好后（此处换好执行器模拟库恢复）照常全量读并落索引。
    final b = makeService((_) async => _FakeExec());
    await b.load();
    expect(b.imported, isTrue);
    await waitForIndexSha('FAKEDB-BROKEN');
  });

  test('一站代码文件缺失：索引仍复用、缺失站路径置空、其余站照常', () async {
    await seedDb('FAKEDB-V1');
    final a = makeService((_) async => _FakeExec());
    await a.load();
    await waitForIndexSha('FAKEDB-V1');
    final demo = a.stations.firstWhere((s) => s.siteId == 'demo');
    final codePath = demo.codeFilePath;
    expect(codePath, isNotNull);
    await File(codePath!).delete();
    expect(await File(codePath).exists(), isFalse);

    var creationsB = 0;
    final b = makeService((_) async {
      creationsB++;
      return _FakeExec();
    });
    await b.load();
    expect(creationsB, 0, reason: '一站缺文件不得拖垮整份索引，必须免开库复用');
    expect(b.imported, isTrue);
    expect(b.stations.map((s) => s.siteId), ['demo', 'livem3u1']);
    final demoB = b.stations.firstWhere((s) => s.siteId == 'demo');
    expect(
      demoB.codeFilePath,
      isNull,
      reason: '缺失站只置空路径、站照常进表，点开时按无代码失败',
    );
  });

  test('多站代码文件缺失过多：仍否决索引、全量读自愈补回', () async {
    await seedDb('FAKEDB-V1');
    final a = makeService((_) async => _ManyStationsExec(12));
    await a.load();
    expect(a.stations, hasLength(12));
    await waitForIndexSha('FAKEDB-V1');
    final codePaths = a.stations.map((s) => s.codeFilePath).toList();
    expect(codePaths.every((p) => p != null), isTrue);
    for (final p in codePaths) {
      await File(p!).delete();
    }

    var creationsB = 0;
    final b = makeService((_) async {
      creationsB++;
      return _ManyStationsExec(12);
    });
    await b.load();
    expect(
      creationsB,
      1,
      reason: '12 站全缺（>10 且 >10%）必须穿落全量读，不许认残缺索引',
    );
    expect(b.imported, isTrue);
    expect(b.stations, hasLength(12));
    for (final p in codePaths) {
      expect(
        await File(p!).exists(),
        isTrue,
        reason: '全量读的 materialize 必须把代码文件补回',
      );
    }
  });
}
