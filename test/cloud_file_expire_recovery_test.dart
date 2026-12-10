// 网盘文件信息过期修复批（2026-12-10）：
// 内存缓存丢了之后，详情/播放不再谎称“已过期”，而是按
// 落盘缓存 → 内存目录页 → 父目录重列三路找回文件信息；
// 三路都找不回来才报找不到，取数失败报真实原因。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_engine.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';

class _RecoverProvider extends CloudDriveProvider {
  _RecoverProvider();

  final Map<String, List<CloudDriveFile>> folders = {};
  var throwOnList = false;
  var listCalls = 0;

  @override
  String get id => 'stub';
  @override
  String get displayName => '桩网盘';
  @override
  String get appName => 'stub';
  @override
  String get rootFolderId => '0';
  @override
  void Function(String, CloudCredentials)? onCredentialsRefreshed;
  @override
  void Function(String, String)? onSessionExpired;

  @override
  Future<QrLoginSession> startQrLogin(http.Client client) =>
      throw UnimplementedError();
  @override
  Future<QrPollResult> pollQrLogin(
    http.Client client,
    QrLoginSession session,
  ) => throw UnimplementedError();

  @override
  Future<CloudFolderPage> listFolder(
    http.Client client,
    CloudCredentials credentials,
    String folderId,
    int page,
  ) async {
    listCalls++;
    if (throwOnList) {
      throw CloudDriveException('网盘接口 500');
    }
    return CloudFolderPage(
      files: folders[folderId] ?? const [],
      hasMore: false,
    );
  }

  @override
  Future<List<CloudDriveFile>> search(
    http.Client client,
    CloudCredentials credentials,
    String keyword,
    String folderId,
  ) => throw UnsupportedError('桩无搜索');

  @override
  Future<CloudDirectLink> directLink(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
  ) async => CloudDirectLink(url: 'https://cdn.example/${file.id}');

  @override
  Future<CloudDriveFile> createFolder(
    http.Client client,
    CloudCredentials credentials,
    String parentId,
    String name,
  ) => throw UnimplementedError();
  @override
  Future<void> moveFile(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
    String targetFolderId, {
    String? targetFolderPath,
  }) => throw UnimplementedError();
}

const _movie = CloudDriveFile(
  id: 'f1',
  name: '某片.mkv',
  isFolder: false,
  kind: CloudFileKind.video,
);

Future<CloudDriveEngine> _engine(
  _RecoverProvider provider,
  Directory dir,
) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final store = CloudCredentialStore(prefs);
  await store.save(
    'stub',
    const CloudCredentials(fields: {'cookie': 'a=b'}, savedAtMs: 1),
  );
  return CloudDriveEngine(
    credentialStore: store,
    httpClient: http_testing.MockClient(
      (_) async => http.Response('{}', 200),
    ),
    showSuspectedAds: () => false,
    providers: {'stub': provider},
    catalogCacheDir: () async => dir,
  );
}

Future<CatalogPage> _browseRoot(CloudDriveEngine engine) =>
    engine.catalog(source: 'cloud:stub', page: 1, query: '', category: '');

void main() {
  group('文件信息冷开恢复', () {
    test('重启后详情从落盘恢复：出选集、不报过期、可播', () async {
      final dir = await Directory.systemTemp.createTemp('file_cache_a_');
      final provider = _RecoverProvider()..folders['0'] = [_movie];
      final first = await _engine(provider, dir);
      final page = await _browseRoot(first);
      expect(page.items.map((d) => d.id), contains('stub:f1'));
      // 等两路落盘写盘定时器（各 400ms）跑完。
      await Future<void>.delayed(const Duration(milliseconds: 800));

      // 新引擎实例（模拟进程重启）：内存缓存全空。
      final second = await _engine(provider, dir);
      const drama = Drama(id: 'stub:f1', source: 'cloud:stub', title: '某片');
      final detail = await second.detail(drama);
      expect(detail.warning, isNot(contains('已过期')));
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.id, 'f1');
      final plan = await second.resolve(
        drama,
        Episode(const {'id': 'f1', 'title': '某片.mkv'}, 1),
      );
      expect(plan.url, 'https://cdn.example/f1');
      await dir.delete(recursive: true);
    });

    test('落盘文件缓存缺失时走父目录重列找回', () async {
      final dir = await Directory.systemTemp.createTemp('file_cache_b_');
      final provider = _RecoverProvider()..folders['0'] = [_movie];
      final first = await _engine(provider, dir);
      await _browseRoot(first);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      // 删掉文件信息缓存（模拟 12.80 老版本升级：只有目录页缓存，
      // 没有文件信息缓存），目录页缓存留着。
      final fileCache = File('${dir.path}/cloud_file_cache.json');
      expect(await fileCache.exists(), isTrue);
      await fileCache.delete();
      expect(
        await File('${dir.path}/cloud_catalog_pages.json').exists(),
        isTrue,
      );

      final callsBefore = provider.listCalls;
      final second = await _engine(provider, dir);
      const drama = Drama(id: 'stub:f1', source: 'cloud:stub', title: '某片');
      final detail = await second.detail(drama);
      expect(detail.warning, isNot(contains('已过期')));
      expect(detail.episodes, hasLength(1));
      // 恢复确实走了父目录重列（不是凭空编的）。
      expect(provider.listCalls, greaterThan(callsBefore));
      await dir.delete(recursive: true);
    });

    test('剧集分组重启后冷开恢复：出全集', () async {
      final dir = await Directory.systemTemp.createTemp('file_cache_c_');
      final provider = _RecoverProvider()
        ..folders['0'] = const [
          CloudDriveFile(
            id: 'e1',
            name: '测试剧 S01E01.mkv',
            isFolder: false,
            kind: CloudFileKind.video,
          ),
          CloudDriveFile(
            id: 'e2',
            name: '测试剧 S01E02.mkv',
            isFolder: false,
            kind: CloudFileKind.video,
          ),
        ];
      final first = await _engine(provider, dir);
      final page = await _browseRoot(first);
      // 根目录多一张“全部”虚拟文件夹卡，剧集分组是另一张。
      final groupDrama = page.items.singleWhere(
        (d) => d.id.startsWith('stub:group:'),
      );
      expect(groupDrama.id, startsWith('stub:group:'));
      await Future<void>.delayed(const Duration(milliseconds: 800));

      final second = await _engine(provider, dir);
      final detail = await second.detail(groupDrama);
      expect(detail.warning, isNot(contains('已过期')));
      expect(detail.episodes, hasLength(2));
      expect(
        detail.episodes.map((e) => e.id),
        containsAll(['e1', 'e2']),
      );
      await dir.delete(recursive: true);
    });

    test('三路都找不回来：报找不到，不报过期', () async {
      final dir = await Directory.systemTemp.createTemp('file_cache_d_');
      final provider = _RecoverProvider();
      final engine = await _engine(provider, dir);
      const drama = Drama(id: 'stub:gone', source: 'cloud:stub', title: '没了');
      final detail = await engine.detail(drama);
      expect(detail.warning, contains('找不到该文件的信息'));
      expect(detail.warning, isNot(contains('已过期')));
      expect(detail.episodes, isEmpty);
      await expectLater(
        engine.resolve(
          drama,
          Episode(const {'id': 'gone', 'title': 'x'}, 1),
        ),
        throwsA(
          isA<AppFailure>().having(
            (e) => e.message,
            'message',
            contains('找不到该文件的信息'),
          ),
        ),
      );
      await dir.delete(recursive: true);
    });

    test('父目录重列取数失败：报真实失败原因', () async {
      final dir = await Directory.systemTemp.createTemp('file_cache_e_');
      final provider = _RecoverProvider()..folders['0'] = [_movie];
      final first = await _engine(provider, dir);
      await _browseRoot(first);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await File('${dir.path}/cloud_file_cache.json').delete();

      // 第二台引擎的网盘接口挂了：重列父目录抛错。
      provider.throwOnList = true;
      final second = await _engine(provider, dir);
      const drama = Drama(id: 'stub:f1', source: 'cloud:stub', title: '某片');
      final detail = await second.detail(drama);
      expect(detail.warning, contains('文件信息获取失败：网盘接口 500'));
      expect(detail.warning, isNot(contains('已过期')));
      await dir.delete(recursive: true);
    });
  });
}
