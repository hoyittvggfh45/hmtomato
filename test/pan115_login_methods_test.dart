// 115 五种登录方法测试（2026-12-10，分支 fanqie-115-login-1280）。
//
// 验收第一档：扫码换凭证 host/字段/回包解析、账号密码纯函数与
// RSA 加解密往返、密码登录成功/二次验证/密钥过期重试、短信发码
// +校验、OAuth 设备码/换令牌/刷新/粘贴、登录码有码/无码、开放
// 列表与 401 刷新重试、凭证存取往返 + 站源注册。全部是夹具回包，
// 不连真网盘——真账号全链逐项列在报告的「未验」清单里。
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_stations.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';

http_testing.MockClient _recording(
  List<http.Request> sink,
  http.Response Function(http.Request request) respond,
) {
  return http_testing.MockClient((request) async {
    sink.add(request);
    return respond(request);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

http.Response _jsonWithCookie(
  Object body,
  String setCookie, [
  int status = 200,
]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {
    'content-type': 'application/json; charset=utf-8',
    'set-cookie': setCookie,
  },
);

const _pan115Cookie = 'UID=U1; CID=C1; SEID=S1; path=/';

/// 同一套三件套的 Set-Cookie 写法：parseSetCookies 按“逗号 +
/// 名字=”切分多条 Cookie，分号只分隔一条 Cookie 的属性，所以
/// mock 的 set-cookie 头必须用逗号分隔三条（分号写法只会解析出
/// UID，CID/SEID 会报“凭证不完整”）。
const _pan115SetCookie = 'UID=U1, CID=C1, SEID=S1';

/// index_info 验活夹具（state=true 即凭证有效）。
http.Response _indexInfoOk(_) => _json({'state': true, 'data': {}});

/// 测试内手编 PEM：SubjectPublicKeyInfo DER（与 provider 的
/// _parseRsaPublicKey 手写步进互为镜像，编错了解析就失败）。
Uint8List _derLength(int length) {
  if (length < 128) return Uint8List.fromList([length]);
  final bytes = <int>[];
  var value = length;
  while (value > 0) {
    bytes.insert(0, value & 0xff);
    value >>= 8;
  }
  return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
}

Uint8List _derTlv(int tag, Uint8List content) =>
    Uint8List.fromList([tag, ..._derLength(content.length), ...content]);

Uint8List _derInt(BigInt value) {
  var hex = value.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  if (bytes.isNotEmpty && bytes[0] & 0x80 != 0) bytes.insert(0, 0);
  return _derTlv(0x02, Uint8List.fromList(bytes));
}

String _publicKeyPem(pc.RSAPublicKey key) {
  final inner = _derTlv(
    0x30,
    Uint8List.fromList([..._derInt(key.modulus!), ..._derInt(key.exponent!)]),
  );
  final algId = _derTlv(
    0x30,
    Uint8List.fromList([
      ..._derTlv(
        0x06,
        Uint8List.fromList([
          0x2a,
          0x86,
          0x48,
          0x86,
          0xf7,
          0x0d,
          0x01,
          0x01,
          0x01,
        ]),
      ),
      ..._derTlv(0x05, Uint8List(0)),
    ]),
  );
  final bitString = _derTlv(0x03, Uint8List.fromList([0x00, ...inner]));
  final spki = _derTlv(0x30, Uint8List.fromList([...algId, ...bitString]));
  final b64 = base64Encode(spki);
  final lines = <String>['-----BEGIN PUBLIC KEY-----'];
  for (var i = 0; i < b64.length; i += 64) {
    lines.add(b64.substring(i, (i + 64).clamp(0, b64.length)));
  }
  lines.add('-----END PUBLIC KEY-----');
  return lines.join('\n');
}

pc.AsymmetricKeyPair<pc.PublicKey, pc.PrivateKey> _generateRsaKeyPair() {
  final secureRandom = pc.FortunaRandom();
  secureRandom.seed(
    pc.KeyParameter(
      Uint8List.fromList(List<int>.generate(32, (i) => i * 7 + 3)),
    ),
  );
  final params = pc.RSAKeyGeneratorParameters(BigInt.from(65537), 512, 5);
  final generator = pc.RSAKeyGenerator()
    ..init(pc.ParametersWithRandom(params, secureRandom));
  return generator.generateKeyPair();
}

String _decryptRsa(pc.RSAPrivateKey privateKey, String cipherB64) {
  final engine = pc.PKCS1Encoding(pc.RSAEngine());
  engine.init(false, pc.PrivateKeyParameter<pc.RSAPrivateKey>(privateKey));
  return utf8.decode(engine.process(base64Decode(cipherB64)));
}

void main() {
  group('115 扫码换凭证', () {
    test('换凭证走 passportapi + app=qandroid，data.cookie 字符串解析', () async {
      final requests = <http.Request>[];
      final client = _recording(requests, (request) {
        if (request.url.path.contains('get/status')) {
          return _json({
            'state': 1,
            'data': {'status': 2},
          });
        }
        if (request.url.path.contains('index_info')) {
          return _indexInfoOk(request);
        }
        return _jsonWithCookie({
          'state': true,
          'data': {'cookie': _pan115Cookie},
        }, _pan115SetCookie);
      });
      final result = await Pan115Provider().pollQrLogin(
        client,
        _qrSession(
          {'uid': 'U123', 'time': '1700000000', 'sign': 's1'},
          qrContent: 'https://115.com/scan/dg-test',
          message: '请用 115 App 扫码确认',
        ),
      );
      expect(result.status, QrPollStatus.success);
      expect(result.credentials, isNotNull);
      expect(result.credentials!.fields['cookie'], contains('UID=U1'));
      // 轮询一次 + 换凭证一次 + 验活一次。
      expect(requests.length, 3);
      final finish = requests[1];
      expect(finish.url.host, 'passportapi.115.com');
      expect(finish.url.path, '/app/1.0/qandroid/1.0/login/qrcode/');
      final form = Uri.splitQueryString(finish.body);
      expect(form['app'], 'qandroid');
      expect(form['account'], 'U123');
    });

    test('轮询 status==2 但换凭证 state==false：报服务端原话，不走兜底', () async {
      final client = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('get/status')) {
          return _json({
            'state': 1,
            'data': {'status': 2},
          });
        }
        return _json({'state': false, 'error': '账号验证失败'});
      });
      final result = await Pan115Provider().pollQrLogin(
        client,
        _qrSession({'uid': 'U123', 'time': '1', 'sign': 's'}),
      );
      expect(result.status, QrPollStatus.failed);
      expect(result.message, contains('账号验证失败'));
    });

    test('轮询 status==2 但服务器没给凭证：报“没有返回凭证”', () async {
      final client = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('get/status')) {
          return _json({
            'state': 1,
            'data': {'status': 2},
          });
        }
        return _json({'state': true, 'data': {}});
      });
      final result = await Pan115Provider().pollQrLogin(
        client,
        _qrSession({'uid': 'U123', 'time': '1', 'sign': 's'}),
      );
      expect(result.status, QrPollStatus.failed);
      expect(result.message, contains('没有返回凭证'));
    });

    test('轮询 status 映射：0 等待、1 已扫、-1 过期、-2 取消', () async {
      Future<QrPollStatus> pollWith(int status) async {
        final client = _recording(<http.Request>[], (_) {
          return _json({
            'state': 1,
            'data': {'status': status},
          });
        });
        final result = await Pan115Provider().pollQrLogin(
          client,
          _qrSession({'uid': 'U', 'time': '1', 'sign': 's'}),
        );
        return result.status;
      }

      expect(await pollWith(0), QrPollStatus.waiting);
      expect(await pollWith(1), QrPollStatus.scanned);
      expect(await pollWith(-1), QrPollStatus.expired);
      expect(await pollWith(-2), QrPollStatus.failed);
    });
  });

  group('115 账号密码纯函数', () {
    test('passwordTransform：48 位 hex 置换（与官网 JS 逐值对照）', () {
      // 期望值由 node 直接跑 login-api.js 的 e(t) 得出（见报告）：
      // 全过四轮剩 40 位；全 0 / 全 f 时每轮 splice 与 pop 恒相等。
      expect(
        Pan115Provider.passwordTransform(
          '0123456789abcdef0123456789abcdef0123456789abcdef',
        ),
        '123456789bcdef123456789abcdef0123456789abcde',
      );
      expect(
        Pan115Provider.passwordTransform(
          '000000000000000000000000000000000000000000000000',
        ),
        '0000000000000000000000000000000000000000',
      );
      expect(
        Pan115Provider.passwordTransform('password123'),
        crypto.sha1.convert(utf8.encode('password123')).toString(),
      );
    });

    test('passwordLevel：长度<=5 为 0，种类+长度>8 计分', () {
      expect(Pan115Provider.passwordLevel('abc'), 0);
      expect(Pan115Provider.passwordLevel('abcdef'), 1);
      expect(Pan115Provider.passwordLevel('abcDEF123'), 4);
      expect(Pan115Provider.passwordLevel('abcDEF123!@#'), 5);
    });

    test('ssoPassword 与手工 sha1 链一致', () {
      const password = 'password123';
      const account = 'user@example.com';
      const ssoext = 'aabbccddeeff00112233445566778899';
      final inner = crypto.sha1
          .convert(
            utf8.encode(
              '${Pan115Provider.passwordTransform(password)}'
              '${crypto.sha1.convert(utf8.encode(account))}',
            ),
          )
          .toString();
      final expected = crypto.sha1
          .convert(utf8.encode('$inner${ssoext.toUpperCase()}'))
          .toString();
      expect(Pan115Provider.ssoPassword(password, account, ssoext), expected);
    });

    test('RSA 加解密往返：明文 = sha1(密码)_秒', () {
      final pair = _generateRsaKeyPair();
      final publicKey = pair.publicKey as pc.RSAPublicKey;
      final privateKey = pair.privateKey as pc.RSAPrivateKey;
      final pem = _publicKeyPem(publicKey);
      final plain =
          '${crypto.sha1.convert(utf8.encode('password123'))}_1700000000';
      final cipher = Pan115Provider.rsaEncryptPassword(pem, plain);
      expect(_decryptRsa(privateKey, cipher), plain);
      // base64 后的 PEM 文本同样可解（getKey 回包形态）。
      final cipher2 = Pan115Provider.rsaEncryptPassword(
        base64Encode(utf8.encode(pem)),
        plain,
      );
      expect(_decryptRsa(privateKey, cipher2), plain);
    });
  });

  group('115 账号密码登录', () {
    late String pemB64;
    late pc.RSAPrivateKey privateKey;

    setUp(() {
      final pair = _generateRsaKeyPair();
      privateKey = pair.privateKey as pc.RSAPrivateKey;
      pemB64 = base64Encode(
        utf8.encode(_publicKeyPem(pair.publicKey as pc.RSAPublicKey)),
      );
    });

    http_testing.MockClient loginClient(
      List<http.Request> requests, {
      required http.Response Function(http.Request request) onLogin,
    }) {
      return _recording(requests, (request) {
        if (request.url.path.contains('login/getKey')) {
          return _json({
            'state': true,
            'data': {'key': pemB64},
          });
        }
        if (request.url.path.contains('/login/login')) {
          return onLogin(request);
        }
        if (request.url.path.contains('index_info')) {
          return _indexInfoOk(request);
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
    }

    test('成功：ssopw/pwd_level 字段正确，凭证落盘三件套', () async {
      final requests = <http.Request>[];
      final client = loginClient(
        requests,
        onLogin: (request) {
          final form = Uri.splitQueryString(request.body);
          // passwd 是 RSA 密文：解密后应为 sha1(密码)_秒。
          final plain = _decryptRsa(privateKey, form['passwd']!);
          expect(
            plain.startsWith(
              '${crypto.sha1.convert(utf8.encode('password123'))}_',
            ),
            isTrue,
          );
          expect(
            form['login[ssopw]'],
            Pan115Provider.ssoPassword(
              'password123',
              'user@example.com',
              form['login[ssoext]']!,
            ),
          );
          expect(
            form['login[pwd_level]'],
            '${Pan115Provider.passwordLevel('password123')}',
          );
          expect(form['login[ssoent]'], 'A1');
          return _jsonWithCookie({
            'state': true,
            'data': {'user_id': '12345'},
          }, _pan115SetCookie);
        },
      );
      final result = await Pan115Provider().loginWithPassword(
        client,
        'user@example.com',
        'password123',
      );
      expect(result.ok, isTrue);
      expect(result.credentials, isNotNull);
      expect(
        result.credentials!.fields['cookie'],
        allOf(contains('UID='), contains('CID='), contains('SEID=')),
      );
      expect(
        requests.where((r) => r.url.path.contains('login/getKey')).length,
        1,
      );
    });

    test('二次验证：errno 40101010 → needsTwoStep 带 userId/codeId', () async {
      final requests = <http.Request>[];
      final client = loginClient(
        requests,
        onLogin: (_) {
          return _json({
            'state': true,
            'errno': 40101010,
            'data': {'user_id': '12345', 'code_id': 'cid1', 'sso_mode': 'sms'},
          });
        },
      );
      final result = await Pan115Provider().loginWithPassword(
        client,
        'user@example.com',
        'password123',
      );
      expect(result.ok, isFalse);
      expect(result.needsTwoStep, isTrue);
      expect(result.userId, '12345');
      expect(result.codeId, 'cid1');
      expect(result.ssoMode, 'sms');
    });

    test('密钥过期：errno 40101060 重取 key 再试一次即成功', () async {
      final requests = <http.Request>[];
      var loginCount = 0;
      final client = loginClient(
        requests,
        onLogin: (_) {
          loginCount++;
          if (loginCount == 1) {
            return _json({
              'state': false,
              'errno': 40101060,
              'error': 'key 过期',
            });
          }
          return _jsonWithCookie({
            'state': true,
            'data': {'user_id': '12345'},
          }, _pan115SetCookie);
        },
      );
      final result = await Pan115Provider().loginWithPassword(
        client,
        'user@example.com',
        'password123',
      );
      expect(result.ok, isTrue);
      expect(loginCount, 2);
      expect(
        requests.where((r) => r.url.path.contains('login/getKey')).length,
        2,
      );
    });

    test('密码错误：errno 40101009 报服务端原话', () async {
      final client = loginClient(
        <http.Request>[],
        onLogin: (_) {
          return _json({
            'state': false,
            'errno': 40101009,
            'error': '用户名或密码错误',
          });
        },
      );
      final result = await Pan115Provider().loginWithPassword(
        client,
        'user@example.com',
        'wrong',
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('用户名或密码错误'));
    });
  });

  group('115 短信二步与手机号验证码', () {
    test('发码成功带 codeId/ssoMode，校验成功落凭证', () async {
      final requests = <http.Request>[];
      final client = _recording(requests, (request) {
        if (request.url.path.contains('code/sms/login')) {
          final form = Uri.splitQueryString(request.body);
          expect(form['account'], '12345');
          return _json({
            'state': true,
            'data': {'code_id': 'cid9', 'sso_mode': 'sms'},
          });
        }
        if (request.url.path.contains('/login/vip')) {
          final form = Uri.splitQueryString(request.body);
          expect(form['account'], '12345');
          expect(form['code'], '123456');
          expect(form['code_id'], 'cid9');
          return _jsonWithCookie({'state': true}, _pan115SetCookie);
        }
        if (request.url.path.contains('index_info')) {
          return _indexInfoOk(request);
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
      final provider = Pan115Provider();
      final send = await provider.sendTwoStepSms(client, '12345');
      expect(send.ok, isTrue);
      expect(send.codeId, 'cid9');
      final creds = await provider.verifyTwoStepSms(
        client,
        userId: '12345',
        code: '123456',
        codeId: send.codeId,
        ssoMode: send.ssoMode,
      );
      expect(creds.fields['cookie'], contains('UID='));
    });

    test('手机号发码 + 校验走同一对接口', () async {
      final client = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('code/sms/login')) {
          return _json({'state': true, 'data': {}});
        }
        if (request.url.path.contains('/login/vip')) {
          return _jsonWithCookie({'state': true}, _pan115SetCookie);
        }
        if (request.url.path.contains('index_info')) {
          return _indexInfoOk(request);
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
      final provider = Pan115Provider();
      final send = await provider.sendSmsCode(client, '13800000000');
      expect(send.ok, isTrue);
      final creds = await provider.loginWithSmsCode(
        client,
        phone: '13800000000',
        code: '123456',
      );
      expect(creds.fields['cookie'], contains('SEID='));
    });
  });

  group('115 开放平台 OAuth', () {
    test('设备码：verifier 64 字符，challenge_method=sha256', () async {
      final requests = <http.Request>[];
      final client = _recording(requests, (request) {
        return _json({
          'state': true,
          'data': {
            'uid': 'OU1',
            'time': '1700000000',
            'sign': 'sg',
            'qrcode': 'https://115.com/scan/open-1',
          },
        });
      });
      final code = await Pan115Provider().startOpenDeviceCode(
        client,
        Pan115Provider.openAppIdDefault,
      );
      expect(code.uid, 'OU1');
      expect(code.qrcode, contains('115.com/scan/'));
      expect(code.verifier.length, 64);
      final request = requests.single;
      expect(request.url.host, 'passportapi.115.com');
      expect(request.url.path, '/open/authDeviceCode');
      final form = Uri.splitQueryString(request.body);
      expect(form['client_id'], Pan115Provider.openAppIdDefault);
      expect(form['code_challenge_method'], 'sha256');
      expect(form['code_challenge'], isNotEmpty);
      // challenge = sha256(verifier) 的 base64url 无填充。
      final expectedChallenge = base64Url
          .encode(crypto.sha256.convert(utf8.encode(code.verifier)).bytes)
          .replaceAll('=', '');
      expect(form['code_challenge'], expectedChallenge);
    });

    test('轮询确认后换令牌：access/refresh 落凭证', () async {
      final client = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('get/status')) {
          return _json({
            'state': 1,
            'data': {'status': 2},
          });
        }
        if (request.url.path.contains('deviceCodeToToken')) {
          final form = Uri.splitQueryString(request.body);
          expect(form['uid'], 'OU1');
          expect(form['code_verifier'], isNotEmpty);
          return _json({
            'state': true,
            'data': {
              'access_token': 'at1',
              'refresh_token': 'rt1',
              'expires_in': 7200,
            },
          });
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
      final provider = Pan115Provider();
      final poll = await provider.pollOpenDeviceCode(
        client,
        _qrSession({'uid': 'OU1', 'time': '1', 'sign': 's'}),
      );
      expect(poll.status, QrPollStatus.success);
      final creds = await provider.exchangeOpenDeviceCode(
        client,
        'OU1',
        'verifier-64-chars-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx',
      );
      expect(creds.fields['auth_type'], 'open');
      expect(creds.fields['access_token'], 'at1');
      expect(creds.fields['refresh_token'], 'rt1');
    });

    test('刷新令牌：失败返回 null；粘贴 refresh_token 刷新+验活', () async {
      final provider = Pan115Provider();
      final badClient = _recording(<http.Request>[], (_) {
        return _json({'state': false, 'error': 'token 无效'});
      });
      expect(await provider.refreshOpenToken(badClient, 'bad-rt'), isNull);

      final goodClient = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('refreshToken')) {
          return _json({
            'state': true,
            'data': {'access_token': 'at2', 'refresh_token': 'rt2'},
          });
        }
        if (request.url.path.contains('/open/user/info')) {
          return _json({
            'state': true,
            'data': {'user_id': '123'},
          });
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
      final creds = await provider.credentialsFromOpenRefreshToken(
        goodClient,
        'rt1',
      );
      expect(creds.fields['access_token'], 'at2');
      expect(creds.fields['refresh_token'], 'rt2');
    });

    test('开放列表：解析文件夹/文件；401 刷新一次后重试成功', () async {
      final refreshed = <CloudCredentials>[];
      final provider = Pan115Provider()
        ..onCredentialsRefreshed = (id, creds) {
          refreshed.add(creds);
        };
      var listCalls = 0;
      final client = _recording(<http.Request>[], (request) {
        if (request.url.path.contains('/open/ufile/files')) {
          listCalls++;
          if (listCalls == 1) {
            return http.Response('unauthorized', 401);
          }
          expect(request.headers['Authorization'], 'Bearer at2');
          return _json({
            'state': true,
            'count': 2,
            'data': [
              {
                'file_id': 'c1',
                'file_name': '电影',
                'file_type': 1,
                'file_size': 0,
              },
              {
                'file_id': 'f1',
                'file_name': '片.mp4',
                'file_type': 0,
                'file_size': 12345,
                'pick_code': 'pc1',
              },
            ],
          });
        }
        if (request.url.path.contains('refreshToken')) {
          return _json({
            'state': true,
            'data': {'access_token': 'at2', 'refresh_token': 'rt2'},
          });
        }
        return _json({'state': false, 'error': '未 mock 的接口'});
      });
      final page = await provider.listFolder(
        client,
        const CloudCredentials(
          fields: {
            'auth_type': 'open',
            'access_token': 'at1',
            'refresh_token': 'rt1',
          },
          savedAtMs: 1,
        ),
        '0',
        1,
      );
      expect(listCalls, 2);
      expect(refreshed.length, 1);
      expect(refreshed.single.fields['access_token'], 'at2');
      expect(page.files.length, 2);
      expect(page.files[0].isFolder, isTrue);
      expect(page.files[1].isFolder, isFalse);
      expect(page.files[1].extra['pickcode'], 'pc1');
      expect(page.total, 2);
    });

    test('开放凭证搜索抛 UnsupportedError（引擎回落浏览）', () async {
      final client = _recording(<http.Request>[], (_) => _json({}));
      expect(
        () => Pan115Provider().search(
          client,
          const CloudCredentials(
            fields: {'auth_type': 'open', 'access_token': 'at1'},
            savedAtMs: 1,
          ),
          '片',
          '0',
        ),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });

  group('115 电视端登录码', () {
    test('有码：code 原样返回；无码：code 为空 + TV 二维码地址', () async {
      final withCode = _recording(<http.Request>[], (_) {
        return _json({
          'state': true,
          'data': {
            'uid': 'TU1',
            'time': '1700000000',
            'sign': 'sg',
            'code': '12345',
          },
        });
      });
      final session = await Pan115Provider().startTvCodeLogin(withCode);
      expect(session.code, '12345');
      expect(session.uid, 'TU1');

      final withoutCode = _recording(<http.Request>[], (_) {
        return _json({
          'state': true,
          'data': {'uid': 'TU2', 'time': '1700000000', 'sign': 'sg'},
        });
      });
      final fallback = await Pan115Provider().startTvCodeLogin(withoutCode);
      expect(fallback.code, isEmpty);
      expect(
        fallback.qrImageUrl,
        contains('qrcodeapi.115.com/api/1.0/tv/1.0/qrcode?uid=TU2'),
      );
    });

    test('轮询确认后用 app=tv 换凭证', () async {
      final requests = <http.Request>[];
      final client = _recording(requests, (request) {
        if (request.url.path.contains('get/status')) {
          return _json({
            'state': 1,
            'data': {'status': 2},
          });
        }
        if (request.url.path.contains('index_info')) {
          return _indexInfoOk(request);
        }
        return _jsonWithCookie({
          'state': true,
          'data': {'cookie': _pan115Cookie},
        }, _pan115SetCookie);
      });
      final result = await Pan115Provider().pollTvCodeLogin(
        client,
        _qrSession({'uid': 'TU1', 'time': '1', 'sign': 's'}),
      );
      expect(result.status, QrPollStatus.success);
      expect(result.credentials, isNotNull);
      final finish = requests.firstWhere(
        (r) => r.url.path.contains('login/qrcode'),
      );
      expect(finish.url.path, '/app/1.0/tv/1.0/login/qrcode/');
      expect(Uri.splitQueryString(finish.body)['app'], 'tv');
    });
  });

  group('115 凭证存取与站源注册', () {
    test('凭证存取往返 + entriesFor 含 pan115', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CloudCredentialStore(prefs);
      const creds = CloudCredentials(
        fields: {'cookie': 'UID=U1; CID=C1; SEID=S1'},
        savedAtMs: 1,
      );
      await store.save('pan115', creds);
      final loaded = store.load('pan115');
      expect(loaded, isNotNull);
      expect(loaded!.fields['cookie'], contains('UID=U1'));
      final entries = CloudDriveStations.entriesFor(store);
      expect(entries.any((e) => e.id == 'cloud:pan115'), isTrue);
      await store.clear('pan115');
      expect(store.load('pan115'), isNull);
      expect(
        CloudDriveStations.entriesFor(store).any((e) => e.id == 'cloud:pan115'),
        isFalse,
      );
    });
  });
}

/// 轮询会话夹具：过期时间取明天，测试内永不过期。
QrLoginSession _qrSession(
  Map<String, String> state, {
  String qrContent = '',
  String message = '',
}) => QrLoginSession(
  qrContent: qrContent,
  qrImageUrl: '',
  message: message,
  state: state,
  expiresAt: DateTime.now().add(const Duration(days: 1)),
);
