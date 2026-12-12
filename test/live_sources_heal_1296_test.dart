import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 2026-12-12 群友报障复现：导入演员库＋装全部插件后直播源
/// 没了。定根：大文件导入/批量装插件期间站点库装载撞上直播
/// 代码文件落盘失败，残缺装载被当成功落戳写缓存，之后每程
/// 命中缓存跳过，直播源永久缺席且无自愈。
/// 本测模拟落盘被堵（目标路径被目录占住）→直播源缺失→
/// 解除阻塞后 ensureLoadedForRead 必须自愈找回；另测残站
/// 站表缓存（直播行路径为空）不被认、穿落重装。

String _sha(String text) => sha256.convert(utf8.encode(text)).toString();

class _FakeExecutor implements SiteLibrarySqlExecutor {
  _FakeExecutor(this.stationRows, this.codeRows);

  final List<Map<String, Object?>> stationRows;
  final List<Map<String, Object?>> codeRows;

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
        {'library_version': '20261212'},
      ];
    }
    if (sql.contains('FROM station_code')) return codeRows;
    if (sql.contains('FROM stations')) return stationRows;
    return [];
  }

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory libDir;
  const m3uCode = '#EXTM3U\n#EXTINF:-1,台一\nhttp://x/1.m3u8\n';
  final m3uHash = _sha(m3uCode);
  const platformExt =
      '{"name":"平台一","protocol":"pingtai",'
      '"endpoints":["https://example.com/live"],"adult":true}';

  List<Map<String, Object?>> stationRows() => [
    {
      'site_id': 'livem3u1',
      'canon_id': 'livem3u1',
      'name': '直播清单一',
      'kind': 'liveM3u',
      'zone': 'live',
      'content_type': null,
      'is_adult': 1,
      'sort_order': 1,
      'verify_note': null,
    },
    {
      'site_id': 'liveplat1',
      'canon_id': 'liveplat1',
      'name': '直播平台一',
      'kind': 'livePlatform',
      'zone': 'live',
      'content_type': null,
      'is_adult': 1,
      'sort_order': 2,
      'verify_note': null,
    },
  ];

  List<Map<String, Object?>> codeRows() => [
    {
      'site_id': 'livem3u1',
      'file_name': 'livem3u1.m3u',
      'code_text': m3uCode,
      'code_sha256': m3uHash,
      'ext': null,
      'class_name': null,
      'jar_asset_id': null,
    },
    {
      'site_id': 'liveplat1',
      'file_name': null,
      'code_text': null,
      'code_sha256': _sha(platformExt),
      'ext': platformExt,
      'class_name': null,
      'jar_asset_id': null,
    },
  ];

  SiteLibraryService makeService() {
    return SiteLibraryService(
      supportDirectoryProvider: () async => root,
      readExecutorFactory: (_) async =>
          _FakeExecutor(stationRows(), codeRows()),
      assetLoader: (_) async => '[]',
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('live_heal_1296_');
    libDir = Directory('${root.path}/site_library')..createSync();
    LiveSources.sqlSources = [];
  });

  tearDown(() {
    LiveSources.sqlSources = [];
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('直播代码落盘失败后 ensure 自愈找回，不永久缺席', () async {
    await File('${libDir.path}/site_library.db').writeAsString('DB');
    // 堵住直播清单代码落盘：目标文件路径被同名目录占住，
    // writeAsString 必抛（模拟大导入/批量装插件期间落盘失败）。
    final blocked = Directory(
      '${libDir.path}/code/$m3uHash/livem3u1.m3u',
    )..createSync(recursive: true);

    final service = makeService();
    await service.load();
    expect(service.imported, isTrue);
    expect(service.stations, hasLength(2));
    // 平台源在、清单源缺——残缺装载现场。
    expect(LiveSources.sqlSources.map((s) => s.id), ['liveplat1']);

    // 残缺装载不得写站表索引缓存（写了就会毒化后续冷启）。
    // 索引写是 unawaited，给它一程事件循环再断言。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      await File('${libDir.path}/stations_index_db.json').exists(),
      isFalse,
    );

    // 阻塞解除（导入/安装结束、空间恢复）后，读路径 ensure
    // 必须自愈：强制重读重新落盘，直播源齐全。
    await blocked.delete(recursive: true);
    await service.ensureLoadedForRead();
    expect(
      LiveSources.sqlSources.map((s) => s.id),
      containsAll(['livem3u1', 'liveplat1']),
    );
    final live = LiveSources.sqlSources.firstWhere(
      (s) => s.id == 'livem3u1',
    );
    final channels = await LiveSources.loadBuiltinListChannels(live);
    expect(channels.single.title, '台一');

    // 自愈后再次 ensure 直接返回、源表不丢。
    await service.ensureLoadedForRead();
    expect(LiveSources.sqlSources, hasLength(2));
  });

  test('残站站表缓存（直播行路径为空）不被认，穿落重装', () async {
    // 预置一份毒缓存：资产戳对得上，但直播清单行 cp 为空。
    // 直读装载应拒收缓存、走完整解析（这里资产给小夹具
    // sql，解析出 0 站即算穿落——关键是不能命中缓存把
    // 残站当装载成功）。
    final assetBytes = utf8.encode('CREATE TABLE stations(site_id TEXT);\n');
    final assetSha = sha256.convert(assetBytes).toString();
    await File('${libDir.path}/stations_index.json').writeAsString(
      jsonEncode({
        'format': 2,
        'asset_sha256': assetSha,
        'version': '20261212',
        'stations': [
          {
            'sid': 'livem3u1',
            'cid': 'livem3u1',
            'n': '直播清单一',
            'k': 'liveM3u',
            'z': 'live',
            'ct': null,
            'ad': 1,
            'so': 1,
            'vn': null,
            'fn': 'livem3u1.m3u',
            'cs': m3uHash,
            'cn': null,
            'ja': null,
            'ex': null,
            'cp': null,
            'ep': null,
          },
        ],
      }),
    );
    final service = SiteLibraryService(
      supportDirectoryProvider: () async => root,
      readExecutorFactory: (_) async =>
          _FakeExecutor(stationRows(), codeRows()),
      assetLoader: (_) async => '[]',
      assetBytesLoader: (_) async =>
          ByteData.view(Uint8List.fromList(assetBytes).buffer),
    );
    await service.ensureBundledSiteLibraryLoaded();
    // 没命中毒缓存：站表不是缓存里那 1 个残站。
    expect(
      service.stations.where((s) => s.siteId == 'livem3u1'),
      isEmpty,
    );
    expect(LiveSources.sqlSources, isEmpty);
  });
}
