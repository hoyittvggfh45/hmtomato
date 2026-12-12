import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/auth/tg_group_auth.dart';
import 'package:pointycastle/export.dart' as pc;

String b64url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List bigIntBytes(BigInt v, int len) {
  final hex = v.toRadixString(16).padLeft(len * 2, '0');
  return Uint8List.fromList([
    for (var i = 0; i < len; i++)
      int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
  ]);
}

void main() {
  test('未配置服务器时休眠不锁', () {
    expect(TgGroupAuth.instance.configured, isFalse);
    expect(TgGroupAuth.instance.builtinLocked, isFalse);
    expect(TgGroupAuth.instance.state.value, TgAuthState.dormant);
  });

  test('凭证验签：Worker 同格式签名通过、篡改拒绝', () {
    final params = pc.ECDomainParameters('prime256v1');
    final keyGen = pc.ECKeyGenerator()
      ..init(pc.ParametersWithRandom(
        pc.ECKeyGeneratorParameters(params),
        pc.FortunaRandom()..seed(pc.KeyParameter(
            Uint8List.fromList(List.generate(32, (i) => i + 7)))),
      ));
    final pair = keyGen.generateKeyPair();
    final priv = pair.privateKey as pc.ECPrivateKey;
    final pub = pair.publicKey as pc.ECPublicKey;
    final jwk = jsonEncode({
      'kty': 'EC',
      'crv': 'P-256',
      'x': b64url(bigIntBytes(pub.Q!.x!.toBigInteger()!, 32)),
      'y': b64url(bigIntBytes(pub.Q!.y!.toBigInteger()!, 32)),
    });
    final body = b64url(utf8.encode(jsonEncode({
      'tg_id': 42,
      'device_id': 'device-1234567890abcdef',
      'exp': 9999999999,
    })));
    final signer = pc.ECDSASigner(pc.SHA256Digest())
      ..init(
        true,
        pc.ParametersWithRandom(
          pc.PrivateKeyParameter(priv),
          pc.FortunaRandom()
            ..seed(pc.KeyParameter(
                Uint8List.fromList(List.generate(32, (i) => i + 3)))),
        ),
      );
    final sig = signer.generateSignature(Uint8List.fromList(utf8.encode(body)))
        as pc.ECSignature;
    final credential =
        '$body.${b64url([...bigIntBytes(sig.r, 32), ...bigIntBytes(sig.s, 32)])}';

    final payload = TgGroupAuth.verifyCredential(credential, jwk);
    expect(payload?['tg_id'], 42);
    expect(payload?['device_id'], 'device-1234567890abcdef');

    final tamperedBody = b64url(utf8.encode(jsonEncode({
      'tg_id': 43,
      'device_id': 'device-1234567890abcdef',
      'exp': 9999999999,
    })));
    expect(
      TgGroupAuth.verifyCredential(
          '$tamperedBody.${credential.split('.')[1]}', jwk),
      isNull,
    );
    expect(TgGroupAuth.verifyCredential('garbage', jwk), isNull);
  });

  test('内置源加密包 AES-GCM 往返，错钥解不开', () {
    final rnd = Random(1);
    final key = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
    final nonce = Uint8List.fromList(List.generate(12, (_) => rnd.nextInt(256)));
    final plain = Uint8List.fromList(utf8.encode('{"sites":[]}'));
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(true, pc.AEADParameters(pc.KeyParameter(key), 128, nonce, Uint8List(0)));
    final blob = Uint8List.fromList([...nonce, ...cipher.process(plain)]);
    expect(TgGroupAuth.decryptBuiltinBlob(blob, key), plain);
    final wrong = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
    expect(TgGroupAuth.decryptBuiltinBlob(blob, wrong), isNull);
  });
}
