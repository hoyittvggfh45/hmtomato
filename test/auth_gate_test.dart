import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/auth/auth_gate.dart';

/// 云端发布钥（CN=Wanyuan Tongguan）：core.bin 就是按这把钥生成的。
const cloudSig =
    '8da4a353c3c42fd3efd800d1ae2cd1140d12cb6e47226d5ab7d6f1e5804e72f2';

/// 本地构建钥（CN=Wanyuan Tongguan）：帖里写了它，本地签名包就放行（两把钥各解各的核心）。
const localSig =
    'a764586f92d2ddbb5e62dc3c05484d3d397e3fd21a715a77baef9890bae23ec7';

/// 12.85 新钥（CN=Wanyuan Tongguan）：core_1285.bin 就是按这把钥生成的。
/// 12.85 单签这把钥，自身签名恒为它，解 core_1285.bin。
const rotationSig =
    '125853244920f7ae668c78858530c306cfc1e5e75dde9a69be60033da9ba8125';

String feedText({
  String status = '正常',
  String sig = cloudSig,
  String mark = '🔐',
}) =>
    '$mark鉴权\n状态：$status\n签名：$sig';

void main() {
  setUp(() => AuthGate.instance.resetBootForTest());

  group('鉴权帖解析（仓库/CF 纯文本）', () {
    test('正常帖', () {
      final feed = AuthFeed.parseText(feedText());
      expect(feed, isNotNull);
      expect(feed!.status, AuthStatus.ok);
      expect(feed.signature, cloudSig);
    });

    test('拉闸帖', () {
      final feed = AuthFeed.parseText(feedText(status: '拉闸'));
      expect(feed!.status, AuthStatus.revoked);
    });

    test('缺少标记 / 状态值非法 / 签名不是 64 位 → 解析失败', () {
      expect(AuthFeed.parseText(feedText(mark: '')), isNull);
      expect(AuthFeed.parseText(feedText(status: '暂停')), isNull);
      expect(AuthFeed.parseText(feedText(sig: 'abc')), isNull);
      expect(AuthFeed.parseText(''), isNull);
    });

    test('签名大小写归一', () {
      final feed =
          AuthFeed.parseText(feedText(sig: cloudSig.toUpperCase()));
      expect(feed!.signature, cloudSig);
    });
  });

  group('鉴权门判定', () {
    Future<AuthDecision> run({
      String packageName = kAuthOfficialPackage,
      String selfSig = cloudSig,
      AuthFeed? repoFeed,
      AuthFeed? cfFeed,
      AuthFeed? cache,
      DateTime Function()? clock,
    }) {
      return AuthGate.instance.enforce(
        probe: () async => {'packageName': packageName, 'signature': selfSig},
        fetchRepo: () async => repoFeed,
        fetchCf: () async => cfFeed,
        readCache: () async => cache,
        writeCache: (_) async {},
        clock: clock,
        android: true,
      );
    }

    test('云端签名 + 正常帖 → 放行并解锁核心', () async {
      final decision = await run(
        repoFeed: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: DateTime(2026, 12, 8),
        ),
      );
      expect(decision.verdict, AuthVerdict.allowed);
      expect(decision.boot, isNotNull);
      expect(AuthGate.instance.boot, isNotNull);
    });

    test('包名不符（共存版）→ 闪退', () async {
      final decision = await run(
        packageName: 'com.hongmeng.shijie.g',
        repoFeed: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: DateTime(2026, 12, 8),
        ),
      );
      expect(decision.verdict, AuthVerdict.tampered);
    });

    test('本地签名对云端帖 → 闪退（帖里只有云端钥）', () async {
      final decision = await run(
        selfSig: localSig,
        repoFeed: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: DateTime(2026, 12, 8),
        ),
      );
      expect(decision.verdict, AuthVerdict.tampered);
    });

    test('本地签名 + 帖里两把钥 → 放行（解 core_local.bin）', () async {
      final both = AuthFeed(
        status: AuthStatus.ok,
        signature: cloudSig,
        signatures: {cloudSig, localSig},
        raw: 'x',
        fetchedAt: DateTime(2026, 12, 8),
      );
      final decision = await run(selfSig: localSig, repoFeed: both);
      expect(decision.verdict, AuthVerdict.allowed);
      expect(decision.boot, isNotNull);
    });

    test('两把钥都对不上 → 闪退', () async {
      final both = AuthFeed(
        status: AuthStatus.ok,
        signature: cloudSig,
        signatures: {cloudSig, localSig},
        raw: 'x',
        fetchedAt: DateTime(2026, 12, 8),
      );
      final decision = await run(selfSig: 'f' * 64, repoFeed: both);
      expect(decision.verdict, AuthVerdict.tampered);
    });

    test('帖里写「签名2：」也能解析出来', () {
      final feed = AuthFeed.parseText(
        '🔐鉴权\n状态：正常\n签名：$cloudSig\n签名2：$localSig\n',
      );
      expect(feed, isNotNull);
      expect(feed!.signature, cloudSig);
      expect(feed.signatures.contains(localSig), isTrue);
    });

    test('拉闸 → 拦住提示，不闪退', () async {
      final decision = await run(
        repoFeed: AuthFeed(
          status: AuthStatus.revoked,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: DateTime(2026, 12, 8),
        ),
      );
      expect(decision.verdict, AuthVerdict.blocked);
      expect(decision.message, '服务已暂停');
    });

    test('拉不到帖但缓存 24h 内 → 按缓存放行', () async {
      final now = DateTime(2026, 12, 8, 12);
      final decision = await run(
        clock: () => now,
        cache: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: now.subtract(const Duration(hours: 3)),
        ),
      );
      expect(decision.verdict, AuthVerdict.allowed);
    });

    test('缓存超过 24h → 拦住', () async {
      final now = DateTime(2026, 12, 8, 12);
      final decision = await run(
        clock: () => now,
        cache: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: now.subtract(const Duration(hours: 25)),
        ),
      );
      expect(decision.verdict, AuthVerdict.blocked);
      expect(decision.message, '鉴权异常');
    });

    test('无帖无缓存 → 拦住', () async {
      final decision = await run();
      expect(decision.verdict, AuthVerdict.blocked);
    });

    AuthFeed feedOf(AuthStatus status) => AuthFeed(
          status: status,
          signature: cloudSig,
          signatures: {cloudSig, localSig},
          raw: 'x',
          fetchedAt: DateTime(2026, 12, 9),
        );

    test('仓库挂、CF 正常 → 按 CF 放行', () async {
      final decision = await run(cfFeed: feedOf(AuthStatus.ok));
      expect(decision.verdict, AuthVerdict.allowed);
    });

    test('仓库拉闸不被 CF 正常覆盖（拉闸以仓库为准）', () async {
      final decision = await run(
        repoFeed: feedOf(AuthStatus.revoked),
        cfFeed: feedOf(AuthStatus.ok),
      );
      expect(decision.verdict, AuthVerdict.blocked);
      expect(decision.message, '服务已暂停');
    });

    test('仓库正常不被 CF 拉闸误拦', () async {
      final decision = await run(
        repoFeed: feedOf(AuthStatus.ok),
        cfFeed: feedOf(AuthStatus.revoked),
      );
      expect(decision.verdict, AuthVerdict.allowed);
    });

    test('仓库挂、CF 拉闸 → fail-closed 拦住', () async {
      final decision = await run(cfFeed: feedOf(AuthStatus.revoked));
      expect(decision.verdict, AuthVerdict.blocked);
      expect(decision.message, '服务已暂停');
    });

    test('两源顺序：仓库→CF 依次试', () async {
      final order = <String>[];
      final decision = await AuthGate.instance.enforce(
        probe: () async =>
            {'packageName': kAuthOfficialPackage, 'signature': cloudSig},
        fetchRepo: () async {
          order.add('repo');
          return null;
        },
        fetchCf: () async {
          order.add('cf');
          return feedOf(AuthStatus.ok);
        },
        readCache: () async => null,
        writeCache: (_) async {},
        android: true,
      );
      expect(order, ['repo', 'cf']);
      expect(decision.verdict, AuthVerdict.allowed);
    });

    test('双源都挂 → 走 24h 缓存', () async {
      final now = DateTime(2026, 12, 9, 12);
      final decision = await run(
        clock: () => now,
        cache: AuthFeed(
          status: AuthStatus.ok,
          signature: cloudSig,
          raw: 'x',
          fetchedAt: now.subtract(const Duration(hours: 2)),
        ),
      );
      expect(decision.verdict, AuthVerdict.allowed);
    });

    test('仓库/CF 纯文本解析', () {
      final feed = AuthFeed.parseText(
        '🔐鉴权\n状态：正常\n签名：$cloudSig\n签名2：$localSig\n',
      );
      expect(feed, isNotNull);
      expect(feed!.status, AuthStatus.ok);
      expect(feed.signatures, containsAll(<String>[cloudSig, localSig]));
      expect(AuthFeed.parseText('状态：正常\n签名：$cloudSig'), isNull);
      expect(AuthFeed.parseText('🔐鉴权\n状态：暂停\n签名：$cloudSig'), isNull);
      expect(AuthFeed.parseText(''), isNull);
    });

    test('仓内镜像 auth/feed.txt 可解析（同步流程防写坏格式）', () async {
      final text = await File('auth/feed.txt').readAsString();
      expect(AuthFeed.parseText(text), isNotNull);
    });

    test('未鉴权时 requireBoot 抛（删掉鉴权调用则启动不了）', () {
      expect(() => AuthGate.instance.requireBoot(), throwsStateError);
    });
  });

  group('鉴权核心', () {
    test('云端签名能解开，本地签名解不开', () async {
      final blob = await File('assets/auth/core.bin').readAsBytes();
      final ok = AuthGate.decryptCore(
        Uint8List.fromList(blob),
        cloudSig,
        cloudSig,
      );
      expect(ok, isNotNull);
      final boot = AuthBoot.parse(utf8.decode(ok!));
      expect(boot, isNotNull);
      expect(boot!.seed.length, 64);

      final bad = AuthGate.decryptCore(
        Uint8List.fromList(blob),
        cloudSig,
        localSig,
      );
      expect(bad, isNull);
    });

    test('本地钥核心能解开（core_local.bin）', () async {
      final blob = await File('assets/auth/core_local.bin').readAsBytes();
      final ok = AuthGate.decryptCore(
        Uint8List.fromList(blob),
        localSig,
        localSig,
      );
      expect(ok, isNotNull);
      final boot = AuthBoot.parse(utf8.decode(ok!));
      expect(boot, isNotNull);
      expect(boot!.seed.length, 64);
      // 交叉：云端钥解不开本地核心
      expect(
        AuthGate.decryptCore(Uint8List.fromList(blob), cloudSig, cloudSig),
        isNull,
      );
    });

    test('改一位密文 → MAC 校验失败', () async {
      final blob = await File('assets/auth/core.bin').readAsBytes();
      final tampered = Uint8List.fromList(blob);
      tampered[tampered.length - 1] ^= 0x01;
      expect(AuthGate.decryptCore(tampered, cloudSig, cloudSig), isNull);
    });

    test('轮换新钥核心能解开（core_1285.bin），旧钥解不开它', () async {
      final blob = await File('assets/auth/core_1285.bin').readAsBytes();
      final ok = AuthGate.decryptCore(
        Uint8List.fromList(blob),
        rotationSig,
        rotationSig,
      );
      expect(ok, isNotNull);
      final boot = AuthBoot.parse(utf8.decode(ok!));
      expect(boot, isNotNull);
      expect(boot!.seed.length, 64);
      // 交叉：旧云端钥解不开轮换核心；轮换钥解不开旧核心。
      expect(
        AuthGate.decryptCore(Uint8List.fromList(blob), cloudSig, cloudSig),
        isNull,
      );
      final oldBlob = await File('assets/auth/core.bin').readAsBytes();
      expect(
        AuthGate.decryptCore(
          Uint8List.fromList(oldBlob),
          rotationSig,
          rotationSig,
        ),
        isNull,
      );
      // 帖里三把钥都在：12.85 设备走签名3放行。
      final text = await File('auth/feed.txt').readAsString();
      final feed = AuthFeed.parseText(text);
      expect(feed, isNotNull);
      expect(
        feed!.signatures,
        containsAll(<String>[cloudSig, localSig, rotationSig]),
      );
    });

    test('缓存往返保留全部发布钥（第二把钥断网不误判）', () {
      final feed = AuthFeed(
        status: AuthStatus.ok,
        signature: cloudSig,
        signatures: {cloudSig, localSig},
        raw: 'raw',
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      final back = AuthFeed.fromCacheJson(feed.toCacheJson());
      expect(back, isNotNull);
      expect(back!.signatures, containsAll(<String>[cloudSig, localSig]));
      // 旧格式缓存（无 signatures 字段）仍可读，只含第一把。
      final legacy = AuthFeed.fromCacheJson(
        '{"status":"ok","signature":"$cloudSig","raw":"r","at":1700000000000}',
      );
      expect(legacy!.signatures, {cloudSig});
    });
  });
}
