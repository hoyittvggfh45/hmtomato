// 磁力云播放总入口单测（2026-12-10）：
// - 磁力识别：大小写/前后空白容忍、缺 btih/空哈希拒绝；大写 BTIH 也能取哈希；
// - 编排器：115 已离线直接播（不碰兜底）、未离线提交后播（等 waiter 就绪）、
//   115 失败/超时原样回（不拿兜底掩盖）、未登录进兜底（解析出直链播、
//   无源/全失败给明确文案分开说）、无效磁力不调等待器、取消截断兜底腿；
// - 兜底适配器：无可用源 → hadSources=false；有源逐源轮换嗅流；
//   解析中心直收 magnet: 入参；
// - 网关路：未登录 + 兜底解析出 → playable（与 115 腿同一出口，
//   调用方固定 Drama id 不变，续播因此两腿共用）；未登录 + 无源 →
//   needsLogin 带明确原因；不传兜底保持老口径。
// 全部注入假件，不碰真库真网真 115。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_magnet_enrich.dart';
import 'package:fqapp/actress/actress_magnet_play.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/magnet_cloud_play.dart';
import 'package:fqapp/cloud_drive/magnet_play.dart';
import 'package:fqapp/services/parse_center.dart';

const _magnet =
    'magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=test.mp4';
const _magnetUpper =
    'MAGNET:?XT=URN:BTIH:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _hash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _driveUrl = 'https://cdn115.test/sigl-020.m3u8';
const _parseUrl = 'https://parse.test/stream.m3u8';

void main() {
  group('磁力识别', () {
    test('标准/大写/前后空白都认', () {
      expect(isMagnetLink(_magnet), isTrue);
      expect(isMagnetLink(_magnetUpper), isTrue);
      expect(isMagnetLink('  $_magnet  \n'), isTrue);
      expect(normalizeMagnetLink('  $_magnet  '), _magnet);
    });

    test('缺 btih/空哈希/非磁力拒绝', () {
      expect(isMagnetLink('magnet:?xt=urn:sha1:abc'), isFalse);
      expect(isMagnetLink('magnet:?xt=urn:btih:'), isFalse);
      expect(isMagnetLink('magnet:?xt=urn:btih:&dn=x'), isFalse);
      expect(isMagnetLink('https://example.com/a.mp4'), isFalse);
      expect(isMagnetLink(''), isFalse);
      expect(isMagnetLink(null), isFalse);
    });

    test('大写 BTIH 也能取哈希（小写归一）', () {
      expect(pan115InfoHashOf(_magnetUpper), _hash);
      expect(pan115InfoHashOf(_magnet), _hash);
    });
  });

  group('MagnetCloudPlayResolver 编排', () {
    Future<MagnetPlayProgress> ready115({
      required String code,
      required String url,
      void Function(MagnetPlayProgress progress)? onProgress,
    }) async => const MagnetPlayProgress(
      MagnetPlayPhase.ready,
      message: '115 网盘里已有这部片，直接播放',
      hit: (url: _driveUrl, headers: <String, String>{}),
      instant: true,
    );

    Future<MagnetPlayProgress> notLoggedIn115({
      required String code,
      required String url,
      void Function(MagnetPlayProgress progress)? onProgress,
    }) async => const MagnetPlayProgress(
      MagnetPlayPhase.notLoggedIn,
      message: '未登录 115 网盘，登录后可用磁力播放',
    );

    test('115 已离线直接播：ready via115，不碰兜底', () async {
      var fallbackCalls = 0;
      final resolver = MagnetCloudPlayResolver(
        run115: ready115,
        resolveFallback: (url) async {
          fallbackCalls++;
          return const MagnetCloudFallbackResult(
            url: _parseUrl,
            hadSources: true,
          );
        },
      );
      final result = await resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      expect(result.kind, MagnetCloudPlayKind.ready);
      expect(result.via115, isTrue);
      expect(result.url, _driveUrl);
      expect(result.message, '115 网盘里已有这部片，直接播放');
      expect(fallbackCalls, 0);
    });

    test('未离线提交后播：waiter 提交→就绪，全程 115 腿', () async {
      var submitted = false;
      final waiter = MagnetPlayWaiter(
        isLoggedIn: () async => true,
        findInDrive: (code) async => submitted
            ? const (url: _driveUrl, headers: <String, String>{})
            : null,
        wasSubmitted: (_) async => false,
        markSubmitted: (_) async {},
        taskExists: (_, _) async => false,
        submit: (url) async {
          submitted = true;
          return const Pan115SubmitResult(ok: true, infoHash: _hash);
        },
        listTasks: () async => [
          if (submitted)
            Pan115OfflineTask(
              infoHash: _hash,
              name: 'SIGL-020.mp4',
              percent: 1,
              done: true,
            ),
        ],
        pollInterval: const Duration(milliseconds: 1),
        maxWait: const Duration(seconds: 5),
        delay: (_) async {},
      );
      var fallbackCalls = 0;
      final resolver = MagnetCloudPlayResolver(
        run115: ({required code, required url, onProgress}) =>
            waiter.run(code: code, url: url, onProgress: onProgress),
        resolveFallback: (url) async {
          fallbackCalls++;
          return const MagnetCloudFallbackResult(
            url: _parseUrl,
            hadSources: true,
          );
        },
      );
      final result = await resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      expect(result.kind, MagnetCloudPlayKind.ready);
      expect(result.via115, isTrue);
      expect(result.url, _driveUrl);
      expect(submitted, isTrue);
      expect(fallbackCalls, 0);
    });

    test('115 提交失败原样回 failed，不拿兜底掩盖', () async {
      final waiter = MagnetPlayWaiter(
        isLoggedIn: () async => true,
        findInDrive: (_) async => null,
        wasSubmitted: (_) async => false,
        markSubmitted: (_) async {},
        taskExists: (_, _) async => false,
        submit: (_) async => const Pan115SubmitResult(ok: false),
        listTasks: () async => const [],
        pollInterval: const Duration(milliseconds: 1),
        delay: (_) async {},
      );
      var fallbackCalls = 0;
      final resolver = MagnetCloudPlayResolver(
        run115: ({required code, required url, onProgress}) =>
            waiter.run(code: code, url: url, onProgress: onProgress),
        resolveFallback: (url) async {
          fallbackCalls++;
          return const MagnetCloudFallbackResult(
            url: _parseUrl,
            hadSources: true,
          );
        },
      );
      final result = await resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      expect(result.kind, MagnetCloudPlayKind.failed);
      expect(result.message, isNotEmpty);
      expect(fallbackCalls, 0);
    });

    test('未登录 + 兜底解析出直链：ready via115=false', () async {
      final seen = <MagnetPlayPhase>[];
      final resolver = MagnetCloudPlayResolver(
        run115: notLoggedIn115,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: _parseUrl, hadSources: true),
      );
      final result = await resolver.play(
        code: 'SIGL-020',
        magnetUrl: '  $_magnet ',
        onProgress: (p) => seen.add(p.phase),
      );
      expect(result.kind, MagnetCloudPlayKind.ready);
      expect(result.via115, isFalse);
      expect(result.url, _parseUrl);
      expect(seen, contains(MagnetPlayPhase.resolvingFallback));
    });

    test('未登录 + 无可用解析源：failed 没配源文案，loginWouldHelp', () async {
      final resolver = MagnetCloudPlayResolver(
        run115: notLoggedIn115,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: '', hadSources: false),
      );
      final result = await resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      expect(result.kind, MagnetCloudPlayKind.failed);
      expect(result.message, kMagnetCloudNoSourceMessage);
      expect(result.loginWouldHelp, isTrue);
    });

    test('未登录 + 有源全失败：failed 解析失败文案，loginWouldHelp', () async {
      final resolver = MagnetCloudPlayResolver(
        run115: notLoggedIn115,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: '', hadSources: true),
      );
      final result = await resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      expect(result.kind, MagnetCloudPlayKind.failed);
      expect(result.message, kMagnetCloudFallbackFailedMessage);
      expect(result.loginWouldHelp, isTrue);
    });

    test('无效磁力：failed，不调等待器不调兜底', () async {
      var run115Calls = 0;
      var fallbackCalls = 0;
      final resolver = MagnetCloudPlayResolver(
        run115: ({required code, required url, onProgress}) async {
          run115Calls++;
          return ready115(code: code, url: url);
        },
        resolveFallback: (url) async {
          fallbackCalls++;
          return const MagnetCloudFallbackResult(
            url: _parseUrl,
            hadSources: true,
          );
        },
      );
      final result = await resolver.play(
        code: 'SIGL-020',
        magnetUrl: 'not-a-magnet',
      );
      expect(result.kind, MagnetCloudPlayKind.failed);
      expect(result.message, contains('不是有效的磁力链接'));
      expect(run115Calls, 0);
      expect(fallbackCalls, 0);
    });

    test('取消截断兜底腿：cancel 后回 cancelled', () async {
      final gate = Completer<MagnetCloudFallbackResult>();
      final resolver = MagnetCloudPlayResolver(
        run115: notLoggedIn115,
        resolveFallback: (_) => gate.future,
      );
      final future = resolver.play(code: 'SIGL-020', magnetUrl: _magnet);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      resolver.cancel();
      gate.complete(
        const MagnetCloudFallbackResult(url: _parseUrl, hadSources: true),
      );
      expect((await future).kind, MagnetCloudPlayKind.cancelled);
    });
  });

  group('兜底适配器 resolveMagnetViaParseCenter', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('中心表无可用源 → hadSources=false，不发请求', () async {
      var fetcherCalls = 0;
      final store = ParseCenterStore(
        prefsFactory: () async => SharedPreferences.getInstance(),
        fetcher: (url) async {
          fetcherCalls++;
          return '';
        },
      );
      final result = await resolveMagnetViaParseCenter(_magnet, store: store);
      expect(result.hadSources, isFalse);
      expect(result.resolved, isFalse);
      expect(fetcherCalls, 0);
    });

    test('有源：磁力当 {url} 参数发过去，嗅到 m3u8 即播', () async {
      final requested = <String>[];
      final store = ParseCenterStore(
        prefsFactory: () async => SharedPreferences.getInstance(),
        fetcher: (url) async {
          requested.add(url);
          return 'xxx "$_parseUrl" yyy';
        },
      );
      // 先把一条可用源写进中心表。
      await store.save([
        const ParseCenterSource(
          name: '测试解析',
          template: 'https://parse.test/?url={url}',
          sites: ['*'],
        ),
      ]);
      final result = await resolveMagnetViaParseCenter(_magnet, store: store);
      expect(result.hadSources, isTrue);
      expect(result.url, _parseUrl);
      expect(requested.single, contains(Uri.encodeComponent(_magnet)));
    });

    test('解析中心直收 magnet: 入参（guard 已放开）', () async {
      final store = ParseCenterStore(
        prefsFactory: () async => SharedPreferences.getInstance(),
        fetcher: (url) async => 'play: $_parseUrl',
        sniffRetries: 1,
        sniffInterval: Duration.zero,
      );
      await store.save([
        const ParseCenterSource(
          name: '测试解析',
          template: 'https://parse.test/?url={url}',
          sites: ['*'],
        ),
      ]);
      expect(await store.resolve(_magnet), _parseUrl);
      expect(await store.resolve('ftp://x/y'), '');
    });
  });

  group('网关路 MagnetOfflinePlayFlow + 兜底', () {
    late _FakeGateway gateway;

    setUp(() {
      gateway = _FakeGateway();
    });

    test('未登录 + 兜底解析出 → playable（与 115 腿同一出口）', () async {
      gateway.loggedIn = false;
      final flow = MagnetOfflinePlayFlow.withFallback(
        gateway,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: _parseUrl, hadSources: true),
      );
      final outcome = await flow.play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetPlayOutcomeKind.playable);
      expect(outcome.url, _parseUrl);
      expect(gateway.submitCalls, 0);
    });

    test('未登录 + 无源 → needsLogin 带没配源的明确原因', () async {
      gateway.loggedIn = false;
      final flow = MagnetOfflinePlayFlow.withFallback(
        gateway,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: '', hadSources: false),
      );
      final outcome = await flow.play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetPlayOutcomeKind.needsLogin);
      expect(outcome.message, kMagnetCloudNoSourceMessage);
    });

    test('未登录 + 有源全失败 → needsLogin 带解析失败的明确原因', () async {
      gateway.loggedIn = false;
      final flow = MagnetOfflinePlayFlow.withFallback(
        gateway,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: '', hadSources: true),
      );
      final outcome = await flow.play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetPlayOutcomeKind.needsLogin);
      expect(outcome.message, kMagnetCloudFallbackFailedMessage);
    });

    test('不传兜底保持老口径：未登录只回 needsLogin', () async {
      gateway.loggedIn = false;
      final outcome = await MagnetOfflinePlayFlow(
        gateway,
      ).play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetPlayOutcomeKind.needsLogin);
      expect(outcome.message, '115 还没登入');
    });

    test('115 腿不变：已登录 + 盘里有片直接播，不碰兜底', () async {
      gateway.loggedIn = true;
      gateway.file = const CloudDriveFile(
        id: 'f1',
        name: 'SIGL-020.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
      );
      var fallbackCalls = 0;
      final flow = MagnetOfflinePlayFlow.withFallback(
        gateway,
        resolveFallback: (url) async {
          fallbackCalls++;
          return const MagnetCloudFallbackResult(
            url: _parseUrl,
            hadSources: true,
          );
        },
      );
      final outcome = await flow.play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetPlayOutcomeKind.playable);
      expect(outcome.url, _driveUrl);
      expect(fallbackCalls, 0);
    });

    test('续播复用：115 腿与兜底腿给同一条磁力返回同一可播地址口径', () async {
      // 调用方（列表/挂载页）用固定 Drama id 起播，播放地址相同
      // 即续播记录相同；这里断言两腿的 playable 出口同形。
      gateway.loggedIn = true;
      gateway.file = const CloudDriveFile(
        id: 'f1',
        name: 'SIGL-020.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
      );
      final via115 = await MagnetOfflinePlayFlow(
        gateway,
      ).play(code: 'SIGL-020', magnetUrls: [_magnet]);
      gateway.loggedIn = false;
      final viaFallback = await MagnetOfflinePlayFlow.withFallback(
        gateway,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: _driveUrl, hadSources: true),
      ).play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(via115.kind, MagnetPlayOutcomeKind.playable);
      expect(viaFallback.kind, MagnetPlayOutcomeKind.playable);
      expect(viaFallback.url, via115.url);
      expect(viaFallback.headers, via115.headers);
    });
  });

  group('MagnetLineLauncher + 兜底', () {
    test('网关不在 + 兜底解析出 → drive playable', () async {
      final launcher = MagnetLineLauncher(
        gateway: null,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: _parseUrl, hadSources: true),
      );
      final outcome = await launcher.play(
        code: 'SIGL-020',
        magnetUrls: [_magnet],
      );
      expect(outcome.kind, MagnetLineOutcomeKind.drive);
      expect(outcome.driveOutcome?.kind, MagnetPlayOutcomeKind.playable);
      expect(outcome.driveOutcome?.url, _parseUrl);
    });

    test('网关不在 + 无源 → failed 明确原因', () async {
      final launcher = MagnetLineLauncher(
        gateway: null,
        resolveFallback: (_) async =>
            const MagnetCloudFallbackResult(url: '', hadSources: false),
      );
      final outcome = await launcher.play(
        code: 'SIGL-020',
        magnetUrls: [_magnet],
      );
      expect(outcome.kind, MagnetLineOutcomeKind.failed);
      expect(outcome.message, kMagnetCloudNoSourceMessage);
    });

    test('网关不在 + 不传兜底保持老口径', () async {
      final outcome = await MagnetLineLauncher(
        gateway: null,
      ).play(code: 'SIGL-020', magnetUrls: [_magnet]);
      expect(outcome.kind, MagnetLineOutcomeKind.failed);
      expect(outcome.message, '115 网盘还没接上，这部片暂时播不了');
    });
  });
}

/// 假 115 网关：登录态/盘内文件可配，提交计数。
class _FakeGateway implements Pan115Gateway {
  bool loggedIn = true;
  CloudDriveFile? file;
  var submitCalls = 0;

  @override
  Future<bool> isLoggedIn() async => loggedIn;

  @override
  Future<CloudDriveFile?> findFileByCode(String code) async => file;

  @override
  Future<CloudDirectLink?> directLink(CloudDriveFile file) async =>
      const CloudDirectLink(url: _driveUrl);

  @override
  Future<List<Pan115OfflineTask>> listOfflineTasks() async => const [];

  @override
  Future<bool> submitOffline(String url) async {
    submitCalls++;
    return true;
  }

  @override
  Future<Set<String>> submittedHashes() async => const {};

  @override
  Future<void> recordSubmitted(String hash) async {}
}
