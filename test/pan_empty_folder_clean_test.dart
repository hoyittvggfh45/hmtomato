import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/pan_empty_folder_clean.dart';

CloudDriveFile _file(String name, int bytes, {String id = ''}) =>
    CloudDriveFile(
      id: id.isEmpty ? name : id,
      name: name,
      isFolder: false,
      kind: classifyCloudFile(name: name, isFolder: false),
      sizeBytes: bytes,
    );

CloudDriveFile _folder(String id, String name) => CloudDriveFile(
      id: id,
      name: name,
      isFolder: true,
      kind: CloudFileKind.folder,
    );

const _mb = 1024 * 1024;

void main() {
  group('广告件判定与 100MB 边界', () {
    test('mp4 不超过 100MB 是广告件，超过是正片', () {
      expect(isAdCleanFile(_file('a.mp4', 99 * _mb)), isTrue);
      expect(isAdCleanFile(_file('a.mp4', 100 * _mb)), isTrue);
      expect(isAdCleanFile(_file('a.mp4', 100 * _mb + 1)), isFalse);
      expect(isAdCleanFile(_file('a.MP4', 101 * _mb)), isFalse);
    });

    test('大小未知的 mp4 保守按正片', () {
      expect(isAdCleanFile(_file('a.mp4', 0)), isFalse);
    });

    test('txt/html/apk/url/图片是广告件', () {
      for (final name in ['a.txt', 'a.html', 'a.htm', 'a.apk', 'a.url', 'a.jpg', 'a.png']) {
        expect(isAdCleanFile(_file(name, 1024)), isTrue, reason: name);
      }
    });

    test('其他视频/音频/字幕/压缩包不是广告件', () {
      for (final name in ['a.mkv', 'a.avi', 'a.ts', 'a.mp3', 'a.srt', 'a.zip', 'a.iso', 'a.strm']) {
        expect(isAdCleanFile(_file(name, 1024)), isFalse, reason: name);
      }
    });

    test('清单判定：空/全广告/有正片', () {
      expect(classifyCleanFiles(const []), FolderCleanVerdict.empty);
      expect(
        classifyCleanFiles([_file('a.mp4', 50 * _mb), _file('b.txt', 10)]),
        FolderCleanVerdict.adOnly,
      );
      expect(
        classifyCleanFiles([_file('a.mp4', 50 * _mb), _file('b.mp4', 200 * _mb)]),
        FolderCleanVerdict.keep,
      );
      expect(
        classifyCleanFiles([_file('a.txt', 10), _file('b.mkv', 10)]),
        FolderCleanVerdict.keep,
      );
    });
  });

  group('扫描与删除', () {
    // 树：根
    //  ├ 空夹/空子夹
    //  ├ 广告夹/子夹（小mp4+txt+图）
    //  ├ 正片夹（大mp4 + 空子夹）
    //  └ 混合夹（小mp4 + mkv）
    Map<String, List<CloudDriveFile>> tree() => {
          '0': [
            _folder('empty', '空夹'),
            _folder('ad', '广告夹'),
            _folder('real', '正片夹'),
            _folder('mix', '混合夹'),
            _file('根目录正片.mp4', 500 * _mb),
          ],
          'empty': [_folder('empty-sub', '空子夹')],
          'empty-sub': [],
          'ad': [_folder('ad-sub', '子夹'), _file('广告.txt', 100)],
          'ad-sub': [_file('小广告.mp4', 30 * _mb), _file('图.jpg', 2000)],
          'real': [_file('正片.mp4', 800 * _mb), _folder('real-empty', '空子夹')],
          'real-empty': [],
          'mix': [_file('小.mp4', 10 * _mb), _file('正片.mkv', 900 * _mb)],
        };

    test('清单只列最顶层可删夹，标类型与文件数', () async {
      final provider = _FakeProvider(tree());
      final cleaner = EmptyFolderCleaner(
        provider: provider,
        httpClient: http.Client(),
        credentials: const CloudCredentials(fields: {}, savedAtMs: 0),
      );
      final result = await cleaner.scan();
      expect(result.targets.map((t) => t.path), ['广告夹', '正片夹/空子夹', '空夹']);
      final ad = result.targets.firstWhere((t) => t.path == '广告夹');
      expect(ad.verdict, FolderCleanVerdict.adOnly);
      expect(ad.fileCount, 3);
      final empty = result.targets.firstWhere((t) => t.path == '空夹');
      expect(empty.verdict, FolderCleanVerdict.empty);
      expect(empty.fileCount, 0);
      expect(provider.deleted, isEmpty, reason: '扫描只读不删');
    });

    test('列夹失败的夹及其祖先不列入', () async {
      final t = tree();
      final provider = _FakeProvider(t, failFolders: {'ad-sub'});
      final cleaner = EmptyFolderCleaner(
        provider: provider,
        httpClient: http.Client(),
        credentials: const CloudCredentials(fields: {}, savedAtMs: 0),
      );
      final result = await cleaner.scan();
      expect(result.targets.map((t) => t.path), isNot(contains('广告夹')));
      expect(result.errors, isNotEmpty);
    });

    test('删除逐夹复核：复核变正片跳过，失败如实列', () async {
      final t = tree();
      final provider = _FakeProvider(t, failDelete: {'empty'});
      final cleaner = EmptyFolderCleaner(
        provider: provider,
        httpClient: http.Client(),
        credentials: const CloudCredentials(fields: {}, savedAtMs: 0),
      );
      final scan = await cleaner.scan();
      // 扫描后广告夹里被放入正片，复核应跳过。
      t['ad'] = [...t['ad']!, _file('新正片.mp4', 600 * _mb)];
      final outcomes = await cleaner.deleteTargets(scan.targets);
      final byPath = {for (final o in outcomes) o.target.path: o};
      expect(byPath['广告夹']!.deleted, isFalse);
      expect(byPath['广告夹']!.reason, contains('复核'));
      expect(byPath['空夹']!.deleted, isFalse);
      expect(byPath['空夹']!.reason, contains('删除失败'));
      expect(byPath['正片夹/空子夹']!.deleted, isTrue);
      expect(provider.deleted, ['real-empty']);
    });
  });
}

class _FakeProvider extends CloudDriveProvider {
  _FakeProvider(this.tree, {this.failFolders = const {}, this.failDelete = const {}});

  final Map<String, List<CloudDriveFile>> tree;
  final Set<String> failFolders;
  final Set<String> failDelete;
  final List<String> deleted = [];

  @override
  String get id => 'fake';
  @override
  String get displayName => '假网盘';
  @override
  String get appName => '假 App';
  @override
  String get rootFolderId => '0';
  @override
  bool get supportsDeleteFolder => true;

  @override
  void Function(String providerId, CloudCredentials credentials)?
      onCredentialsRefreshed;

  @override
  void Function(String providerId, String expiredCookie)? onSessionExpired;

  @override
  Future<CloudFolderPage> listFolder(
    http.Client client,
    CloudCredentials credentials,
    String folderId,
    int page,
  ) async {
    if (failFolders.contains(folderId)) {
      throw CloudDriveException('列夹失败');
    }
    return CloudFolderPage(files: tree[folderId] ?? const [], hasMore: false);
  }

  @override
  Future<void> deleteFolder(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile folder, {
    required String parentId,
  }) async {
    if (failDelete.contains(folder.id)) {
      throw CloudDriveException('删除失败');
    }
    deleted.add(folder.id);
  }

  @override
  Future<QrLoginSession> startQrLogin(http.Client client) =>
      throw UnimplementedError();
  @override
  Future<QrPollResult> pollQrLogin(http.Client client, QrLoginSession session) =>
      throw UnimplementedError();
  @override
  Future<List<CloudDriveFile>> search(
    http.Client client,
    CloudCredentials credentials,
    String keyword,
    String folderId,
  ) => throw UnimplementedError();
  @override
  Future<CloudDirectLink> directLink(
    http.Client client,
    CloudCredentials credentials,
    CloudDriveFile file,
  ) => throw UnimplementedError();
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
