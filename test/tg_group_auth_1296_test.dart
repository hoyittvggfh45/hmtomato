import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/auth/auth_gate.dart';
import 'package:fqapp/auth/tg_group_auth.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

String b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Uint8List bigIntBytes(BigInt v, int len) {
  final hex = v.toRadixString(16).padLeft(len * 2, '0');
  return Uint8List.fromList([
    for (var i = 0; i < len; i++)
      int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
  ]);
}

/// 测试密钥对：模拟 Worker 签凭证（真机公钥在 tg_auth_config）。
class TestSigner {
  TestSigner() {
    final params = pc.ECDomainParameters('prime256v1');
    final keyGen = pc.ECKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.ECKeyGeneratorParameters(params),
          pc.FortunaRandom()..seed(
            pc.KeyParameter(
              Uint8List.fromList(List.generate(32, (i) => i + 7)),
            ),
          ),
        ),
      );
    final pair = keyGen.generateKeyPair();
    _priv = pair.privateKey as pc.ECPrivateKey;
    final pub = pair.publicKey as pc.ECPublicKey;
    publicJwk = jsonEncode({
      'kty': 'EC',
      'crv': 'P-256',
      'x': b64url(bigIntBytes(pub.Q!.x!.toBigInteger()!, 32)),
      'y': b64url(bigIntBytes(pub.Q!.y!.toBigInteger()!, 32)),
    });
  }

  late final pc.ECPrivateKey _priv;
  late final String publicJwk;
  final Uint8List sourceKey = Uint8List.fromList(
    List.generate(32, (i) => i * 3 + 1),
  );

  String credential({
    required String deviceId,
    int tgId = 42,
    int? exp,
    String? keyFp,
  }) {
    final body = b64url(
      utf8.encode(
        jsonEncode({
          'tg_id': tgId,
          'device_id': deviceId,
          'exp':
              exp ?? DateTime.now().millisecondsSinceEpoch ~/ 1000 + 24 * 3600,
          'key_fp': keyFp ?? TgGroupAuth.keyFingerprint(sourceKey),
        }),
      ),
    );
    final signer = pc.ECDSASigner(pc.SHA256Digest())
      ..init(
        true,
        pc.ParametersWithRandom(
          pc.PrivateKeyParameter(_priv),
          pc.FortunaRandom()..seed(
            pc.KeyParameter(
              Uint8List.fromList(List.generate(32, (i) => i + 3)),
            ),
          ),
        ),
      );
    final sig =
        signer.generateSignature(Uint8List.fromList(utf8.encode(body)))
            as pc.ECSignature;
    return '$body.${b64url([...bigIntBytes(sig.r, 32), ...bigIntBytes(sig.s, 32)])}';
  }

  Map<String, dynamic> unlockResponse(String deviceId) => {
    'in_group': true,
    'tg_id': 42,
    'credential': credential(deviceId: deviceId),
    'source_key': base64Encode(sourceKey),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final auth = TgGroupAuth.instance;
  late TestSigner signer;

  setUp(() async {
    signer = TestSigner();
    SharedPreferences.setMockInitialValues({});
    auth.resetForTest();
    AuthGate.instance.resetBootForTest();
    auth.debugEnforcedOverride = true;
    auth.debugPublicKeyJwkOverride = signer.publicJwk;
  });
  tearDown(() => auth.resetForTest());

  test('三处常量已填（服务器/公钥/机器人）', () {
    expect(kTgAuthServerUrl, 'https://tgauth.ystv.top');
    expect(kTgAuthBotUsername, '@minsaav_bot');
    final jwk = jsonDecode(kTgAuthPublicKeyJwk) as Map<String, dynamic>;
    expect(jwk['crv'], 'P-256');
    expect(auth.configured, isTrue);
    expect(kTgAuthVerifyWindow, const Duration(minutes: 2));
  });

  test('凭证验签：Worker 同格式通过、篡改拒绝', () async {
    final device = await auth.deviceId();
    final cred = signer.credential(deviceId: device);
    final payload = TgGroupAuth.verifyCredential(cred, signer.publicJwk);
    expect(payload?['tg_id'], 42);
    final tampered = b64url(utf8.encode(jsonEncode({'tg_id': 43})));
    expect(
      TgGroupAuth.verifyCredential(
        '$tampered.${cred.split('.')[1]}',
        signer.publicJwk,
      ),
      isNull,
    );
    expect(TgGroupAuth.verifyCredential('garbage', signer.publicJwk), isNull);
  });

  test('填注册 ID claim 成功 → 解锁；无效 ID 给中文原因', () async {
    final device = await auth.deviceId();
    auth.debugPostOverride = (path, body) async {
      expect(path, '/bind/claim');
      expect(body['device_id'], device);
      if (body['reg_id'] == 'ABCDEFGHJK') return signer.unlockResponse(device);
      return {'in_group': false, 'reason': 'invalid_reg'};
    };
    final bad = await auth.claimRegId('zzzzzzzzzz');
    expect(bad.ok, isFalse);
    expect(bad.message, contains('无效'));
    expect(auth.state.value, isNot(TgAuthState.unlocked));

    final ok = await auth.claimRegId(' abcdefghjk ');
    expect(ok.ok, isTrue);
    expect(auth.state.value, TgAuthState.unlocked);
    expect(auth.builtinLocked, isFalse);
    expect(auth.sourceKey, signer.sourceKey);
  });

  test('2 分钟倒计时：未验证到期退出，验证通过取消', () async {
    var expired = 0;
    auth.armExitDeadline(
      onExpire: () => expired++,
      window: const Duration(milliseconds: 600),
    );
    auth.debugPostOverride = (path, body) async => {
      'in_group': false,
      'reason': 'unbound',
    };
    await auth.ensureStartupState();
    expect(auth.state.value, TgAuthState.unbound);
    expect(auth.remainingSeconds.value, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(expired, 1);
    expect(auth.remainingSeconds.value, isNull);
  });

  test('倒计时内验证通过 → 取消计时不退出', () async {
    var expired = 0;
    final device = await auth.deviceId();
    auth.armExitDeadline(
      onExpire: () => expired++,
      window: const Duration(milliseconds: 600),
    );
    auth.debugPostOverride = (path, body) async {
      if (path == '/bind/claim') return signer.unlockResponse(device);
      return {'in_group': false, 'reason': 'unbound'};
    };
    await auth.ensureStartupState();
    expect(auth.remainingSeconds.value, isNotNull);
    final ok = await auth.claimRegId('ABCDEFGHJK');
    expect(ok.ok, isTrue);
    expect(auth.remainingSeconds.value, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(expired, 0);
  });

  test('无有效凭证断网不宽限：过期凭证启动即未验证+倒计时', () async {
    final device = await auth.deviceId();
    final expiredCred = signer.credential(
      deviceId: device,
      exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60,
    );
    SharedPreferences.setMockInitialValues({
      'tg_auth_device_id_v1': device,
      'tg_auth_credential_v1': expiredCred,
      'tg_auth_source_key_v1': base64Encode(signer.sourceKey),
      'tg_auth_tg_id_v1': '42',
    });
    auth.debugPostOverride = (path, body) async => null; // 断网/429
    var expired = 0;
    auth.armExitDeadline(
      onExpire: () => expired++,
      window: const Duration(milliseconds: 500),
    );
    await auth.ensureStartupState();
    expect(auth.state.value, TgAuthState.locked);
    expect(auth.builtinLocked, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(expired, 1);
  });

  test('有效凭证启动直进：断网也解锁免退出', () async {
    final device = await auth.deviceId();
    SharedPreferences.setMockInitialValues({
      'tg_auth_device_id_v1': device,
      'tg_auth_credential_v1': signer.credential(deviceId: device),
      'tg_auth_source_key_v1': base64Encode(signer.sourceKey),
      'tg_auth_tg_id_v1': '42',
    });
    auth.debugPostOverride = (path, body) async => null; // 断网
    var expired = 0;
    auth.armExitDeadline(
      onExpire: () => expired++,
      window: const Duration(milliseconds: 400),
    );
    await auth.ensureStartupState();
    expect(auth.state.value, TgAuthState.unlocked);
    expect(auth.remainingSeconds.value, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(expired, 0);
  });

  test('运行时触发：凭证被篡改/密钥指纹对不上 → guard 锁死', () async {
    final device = await auth.deviceId();
    auth.debugPostOverride = (path, body) async {
      if (path == '/bind/claim') {
        return {
          'in_group': true,
          'tg_id': 42,
          // key_fp 与下发密钥对不上：伪造一侧
          'credential': signer.credential(deviceId: device, keyFp: '0' * 16),
          'source_key': base64Encode(signer.sourceKey),
        };
      }
      return {'in_group': false, 'reason': 'unbound'};
    };
    final result = await auth.claimRegId('ABCDEFGHJK');
    expect(result.ok, isFalse);
    expect(auth.state.value, isNot(TgAuthState.unlocked));
    expect(await auth.guardRuntime('playback'), isFalse);
    expect(auth.runtimeKey(), isNull);
  });

  test('运行时触发：解锁后 guard 通过，runtimeKey 三路派生非空', () async {
    final device = await auth.deviceId();
    // 核心 boot 先解锁（承重链），runtimeKey 才派生得出来。
    await AuthGate.instance.enforce(
      probe: () async => {
        'packageName': kAuthOfficialPackage,
        'signature':
            '125853244920f7ae668c78858530c306cfc1e5e75dde9a69be60033da9ba8125',
      },
      android: true,
    );
    auth.debugPostOverride = (path, body) async =>
        signer.unlockResponse(device);
    await auth.claimRegId('ABCDEFGHJK');
    expect(await auth.guardRuntime('builtin'), isTrue);
    expect(await auth.guardRuntime('playback'), isTrue);
    expect(await auth.guardRuntime('periodic'), isTrue);
    final key = auth.runtimeKey();
    expect(key, isNotNull);
    expect(key!.length, 32);
    // 派生确定性：同输入同输出，且不等于下发密钥本身。
    expect(auth.runtimeKey(), key);
    expect(key, isNot(signer.sourceKey));
    expect(sha256.convert(key).toString().length, 64);
  });

  test('服务器明确不在频道 → 立即锁并清缓存', () async {
    final device = await auth.deviceId();
    var inGroup = true;
    auth.debugPostOverride = (path, body) async => inGroup
        ? signer.unlockResponse(device)
        : {'in_group': false, 'reason': 'not_member', 'tg_id': 42};
    await auth.claimRegId('ABCDEFGHJK');
    expect(auth.state.value, TgAuthState.unlocked);
    inGroup = false;
    await auth.checkNow();
    expect(auth.state.value, TgAuthState.locked);
    expect(auth.sourceKey, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('tg_auth_credential_v1'), isNull);
  });

  test('内置源加密包 AES-GCM 往返，错钥解不开', () {
    final rnd = Random(1);
    final key = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
    final nonce = Uint8List.fromList(
      List.generate(12, (_) => rnd.nextInt(256)),
    );
    final plain = Uint8List.fromList(utf8.encode('{"sites":[]}'));
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        true,
        pc.AEADParameters(pc.KeyParameter(key), 128, nonce, Uint8List(0)),
      );
    final blob = Uint8List.fromList([...nonce, ...cipher.process(plain)]);
    expect(TgGroupAuth.decryptBuiltinBlob(blob, key), plain);
    final wrong = Uint8List.fromList(
      List.generate(32, (_) => rnd.nextInt(256)),
    );
    expect(TgGroupAuth.decryptBuiltinBlob(blob, wrong), isNull);
  });
}
