// 光鸭云盘（开放平台 OAuth）测试。
//
// 验收口径：全部是 MockClient 夹具回包，不连真网盘、不碰真开发者
// 应用——授权页/换 Token/列表/直链的真账号实测列在报告的「待真机验」
// 清单里，这里不冒充。协议来源：官方开放平台文档 v1.3/v1.4
// （app.guangyapan.com/pan/docs/open-api，2026-12-10 实取）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_stations.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

CloudCredentials _creds({
  String accessToken = 'at-1',
  String refreshToken = 'rt-1',
  String clientId = 'cid-1',
}) => CloudCredentials(
  fields: {
    'client_id': clientId,
    'access_token': accessToken,
    'refresh_token': refreshToken,
    // 远未来过期：业务测试不触发“快过期先刷新”，只测 117 重试。
    'expires_at_ms': '9999999999999',
    'user_id': 'u-1',
  },
  savedAtMs: 1,
);

Map<String, dynamic> _tokenBody({
  String access = 'at-new',
  String refresh = 'rt-new',
  int expiresIn = 7200,
}) => {
  'token_type': 'Bearer',
  'access_token': access,
  'refresh_token': refresh,
  'expires_in': expiresIn,
  'sub': 'u-9',
};

Map<String, dynamic> _ok(Object? data) => {
  'code': 0,
  'msg': 'success[0]',
  'data': data,
};

void main() {
  group('光鸭 PKCE / 授权地址 / 回调', () {
    test('challenge 是 RFC 7636 附录 B 向量', () {
      expect(
        guangyaCodeChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });

    test('verifier 43 字符、只含 base64url 字符', () {
      final verifier = guangyaPkceVerifier();
      expect(verifier.length, 43);
      expect(verifier.contains(RegExp(r'[^A-Za-z0-9_-]')), isFalse);
      expect(guangyaCodeChallenge(verifier).contains('='), isFalse);
    });

    test('授权地址参数齐全：scope 固定 user offline、S256', () {
      final url = guangyaAuthorizeUrl(
        clientId: 'cid-1',
        codeChallenge: 'CHALLENGE',
        redirectUri: 'https://example.com/cb',
        state: 'st-1',
      );
      expect(url.host, 'www.guangyapan.com');
      expect(url.path, '/oauth/');
      final q = url.queryParameters;
      expect(q['client_id'], 'cid-1');
      expect(q['response_type'], 'code');
      expect(q['scope'], 'user offline');
      expect(q['code_challenge'], 'CHALLENGE');
      expect(q['code_challenge_method'], 'S256');
      expect(q['redirect_uri'], 'https://example.com/cb');
      expect(q['state'], 'st-1');
    });

    test('回调解析：成功取 code；error/state 缺 code 都抛中文错', () {
      expect(
        guangyaParseCallbackQuery({'code': 'c-1', 'state': 'st-1'}, 'st-1'),
        'c-1',
      );
      expect(
        () => guangyaParseCallbackQuery({
          'error': 'access_denied',
          'error_description': 'user denied',
          'state': 'st-1',
        }, 'st-1'),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('access_denied'),
          ),
        ),
      );
      expect(
        () => guangyaParseCallbackQuery({
          'code': 'c-1',
          'state': 'other',
        }, 'st-1'),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('state 不一致'),
          ),
        ),
      );
      expect(
        () => guangyaParseCallbackQuery({'state': 'st-1'}, 'st-1'),
        throwsA(isA<CloudDriveException>()),
      );
    });
  });

  group('光鸭签名与 Token 解析', () {
    test('Device 签名是文档 4.2 的 MD5 向量', () {
      expect(
        guangyaDeviceCodeSign('testid', '1700000000', 'testsecret'),
        'e356dc0c3cb76fa17de2bf12a203eaa6',
      );
    });

    test('Token 回包解析：过期时间 = 保存时 + expires_in 秒', () {
      final creds = guangyaCredentialsFromTokenJson(
        _tokenBody(expiresIn: 1200),
        clientId: 'cid-1',
        nowMs: 1000000,
      );
      expect(creds, isNotNull);
      expect(creds!.fields['access_token'], 'at-new');
      expect(creds.fields['refresh_token'], 'rt-new');
      expect(creds.fields['expires_at_ms'], '${1000000 + 1200 * 1000}');
      expect(creds.fields['user_id'], 'u-9');
    });

    test('Token 回包缺 access_token/refresh_token 返回 null', () {
      expect(
        guangyaCredentialsFromTokenJson({'access_token': 'x'}, clientId: 'c'),
        isNull,
      );
      expect(
        guangyaCredentialsFromTokenJson({'refresh_token': 'x'}, clientId: 'c'),
        isNull,
      );
    });

    test('错误码中文映射：117/123/430/164/未知码', () {
      expect(guangyaErrorMessage(117, ''), contains('请重新登录'));
      expect(guangyaErrorMessage(123, ''), contains('未开通'));
      expect(guangyaErrorMessage(430, ''), contains('会员'));
      expect(guangyaErrorMessage(164, ''), contains('会员'));
      expect(guangyaErrorMessage(999, 'weird'), contains('999'));
    });
  });

  group('光鸭换 Token / 刷新', () {
    test('exchangeCode：POST 账号域名换 Token，字段按文档 5.4', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(_tokenBody());
      });
      final creds = await GuangyaProvider().exchangeCode(
        client,
        clientId: 'cid-1',
        code: 'code-1',
        codeVerifier: 'verifier-1',
        redirectUri: 'https://example.com/cb',
      );
      expect(creds.fields['access_token'], 'at-new');
      final request = requests.single;
      expect(request.url.host, 'openapi-account.guangyapan.com');
      expect(request.url.path, '/v1/auth/token');
      expect(request.headers['x-client-id'], 'cid-1');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['grant_type'], 'authorization_code');
      expect(body['code'], 'code-1');
      expect(body['code_verifier'], 'verifier-1');
      expect(body['redirect_uri'], 'https://example.com/cb');
    });

    test('refreshToken：失败返回 null，不抛错', () async {
      final client = http_testing.MockClient(
        (_) async => _json({'code': 117, 'msg': 'bad'}, 200),
      );
      // 业务码 117 的刷新回包不是 Token 形状 → 解析失败 → null。
      expect(await GuangyaProvider().refreshToken(client, _creds()), isNull);
      final client2 = http_testing.MockClient(
        (_) async => http.Response('error', 500),
      );
      expect(await GuangyaProvider().refreshToken(client2, _creds()), isNull);
    });

    test('credentialsFromRefreshToken：刷新 + 验活都过才返回凭证', () async {
      final client = http_testing.MockClient((request) async {
        if (request.url.path == '/v1/auth/token') {
          return _json(_tokenBody());
        }
        return _json(
          _ok({
            'userId': 'u-9',
            'nickName': '鸭鸭',
            'vipStatus': 2,
            'totalSpace': 100,
            'usedSpace': 10,
          }),
        );
      });
      final creds = await GuangyaProvider().credentialsFromRefreshToken(
        client,
        clientId: 'cid-1',
        refreshToken: 'rt-old',
      );
      expect(creds?.fields['access_token'], 'at-new');

      final badClient = http_testing.MockClient((request) async {
        if (request.url.path == '/v1/auth/token') {
          return _json(_tokenBody());
        }
        return _json({'code': 117, 'msg': 'token 无效', 'data': {}});
      });
      expect(
        await GuangyaProvider().credentialsFromRefreshToken(
          badClient,
          clientId: 'cid-1',
          refreshToken: 'rt-old',
        ),
        isNull,
      );
    });

    test('pollDeviceCode：authorization_pending 纯文本返回 null', () async {
      final pending = http_testing.MockClient(
        (_) async => http.Response('authorization_pending', 200),
      );
      expect(
        await GuangyaProvider().pollDeviceCode(
          pending,
          clientId: 'cid-1',
          projectId: 'pj-1',
          deviceId: 'dev-1',
          deviceCode: 'dc-1',
        ),
        isNull,
      );
      final authed = http_testing.MockClient((_) async => _json(_tokenBody()));
      final creds = await GuangyaProvider().pollDeviceCode(
        authed,
        clientId: 'cid-1',
        projectId: 'pj-1',
        deviceId: 'dev-1',
        deviceCode: 'dc-1',
      );
      expect(creds?.fields['access_token'], 'at-new');
    });
  });

  group('光鸭列表 / 直链', () {
    Map<String, dynamic> listData() => {
      'total': 250,
      'list': [
        {
          'fileId': 'f-dir',
          'fileName': '电影',
          'resType': 2,
          'ctime': 1762845661,
        },
        {
          'fileId': 'f-mp4',
          'fileName': '片.mp4',
          'fileSize': 1024,
          'bizId': 'biz-1',
          'mineType': 'video/mp4',
          'fileType': 2,
          'resType': 1,
          'ext': '.mp4',
          'ctime': 1762931573,
          'thumbnail': 'https://example.com/t.jpg',
        },
        {
          'fileId': 'f-jpg',
          'fileName': '封面.jpg',
          'fileSize': 10,
          'bizId': 'biz-2',
          'fileType': 1,
          'resType': 1,
          'ext': '.jpg',
          'ctime': 1762931573,
        },
      ],
    };

    test('listFolder：根目录不带 parentId、page 从 0 起、条目归一', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(_ok(listData()));
      });
      final page = await GuangyaProvider().listFolder(client, _creds(), '', 1);
      expect(page.total, 250);
      expect(page.hasMore, isTrue); // 1*100 < 250
      expect(page.files.length, 3);
      expect(page.files[0].isFolder, isTrue);
      expect(page.files[0].kind, CloudFileKind.folder);
      expect(page.files[1].kind, CloudFileKind.video);
      expect(page.files[1].extra['bizId'], 'biz-1');
      expect(page.files[1].thumbnailUrl, 'https://example.com/t.jpg');
      expect(page.files[1].modifiedMs, 1762931573 * 1000);
      expect(page.files[2].kind, CloudFileKind.image);
      final request = requests.single;
      expect(request.url.host, 'openapi.guangyapan.com');
      expect(request.url.path, '/openapi/v1/file/get_file_list');
      expect(request.url.queryParameters['page'], '0');
      expect(request.url.queryParameters['pageSize'], '100');
      expect(request.url.queryParameters.containsKey('parentId'), isFalse);
      expect(request.headers['x-client-id'], 'cid-1');
      expect(request.headers['Authorization'], 'Bearer at-1');
    });

    test('listFolder：子目录带 parentId、第二页 page=1', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(_ok({'total': 3, 'list': []}));
      });
      final page = await GuangyaProvider().listFolder(
        client,
        _creds(),
        'f-dir',
        2,
      );
      expect(page.hasMore, isFalse);
      expect(requests.single.url.queryParameters['parentId'], 'f-dir');
      expect(requests.single.url.queryParameters['page'], '1');
    });

    test('listFolder：业务 117 刷新一次重试成功，并通知落盘', () async {
      var listCalls = 0;
      CloudCredentials? refreshedCreds;
      final provider = GuangyaProvider()
        ..onCredentialsRefreshed = (_, creds) {
          refreshedCreds = creds;
        };
      final client = http_testing.MockClient((request) async {
        if (request.url.path == '/v1/auth/token') {
          return _json(_tokenBody());
        }
        listCalls++;
        if (listCalls == 1) {
          return _json({'code': 117, 'msg': 'token 无效', 'data': {}});
        }
        return _json(_ok({'total': 0, 'list': []}));
      });
      final page = await provider.listFolder(client, _creds(), '', 1);
      expect(page.files, isEmpty);
      expect(listCalls, 2);
      expect(refreshedCreds, isNotNull);
    });

    test('listFolder：117 且刷新失败，报“请重新登录”', () async {
      final client = http_testing.MockClient((request) async {
        if (request.url.path == '/v1/auth/token') {
          return http.Response('error', 500);
        }
        return _json({'code': 117, 'msg': 'token 无效', 'data': {}});
      });
      expect(
        () => GuangyaProvider().listFolder(client, _creds(), '', 1),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('请重新登录'),
          ),
        ),
      );
    });

    test('listFolder：123 未开通能力如实报错', () async {
      final client = http_testing.MockClient(
        (_) async => _json({'code': 123, 'msg': 'forbidden', 'data': {}}),
      );
      expect(
        () => GuangyaProvider().listFolder(client, _creds(), '', 1),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('未开通'),
          ),
        ),
      );
    });

    test('directLink：视频走 vod 直链，带过期时间', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(
          _ok({
            'signedURL': 'https://cdn.example.com/v.mp4?x=1',
            'urlDuration': 3600,
            'requestId': 'r-1',
          }),
        );
      });
      final file = CloudDriveFile(
        id: 'f-mp4',
        name: '片.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
        extra: const {'bizId': 'biz-1'},
      );
      final link = await GuangyaProvider().directLink(client, _creds(), file);
      expect(link.url, 'https://cdn.example.com/v.mp4?x=1');
      expect(link.expiresAtMs, greaterThan(0));
      final request = requests.single;
      expect(request.url.path, '/openapi/v1/file/get_vod_download_url');
      expect(request.url.queryParameters['fileId'], 'f-mp4');
      expect(request.url.queryParameters['bizId'], 'biz-1');
    });

    test('directLink：视频缺 bizId 先补查详情再取 vod', () async {
      final paths = <String>[];
      final client = http_testing.MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path.endsWith('/get_file_detail')) {
          return _json(
            _ok({
              'fileInfo': {'fileId': 'f-mp4', 'bizId': 'biz-9'},
              'videoResource': [],
            }),
          );
        }
        return _json(
          _ok({
            'signedURL': 'https://cdn.example.com/v.mp4',
            'urlDuration': 3600,
          }),
        );
      });
      final file = CloudDriveFile(
        id: 'f-mp4',
        name: '片.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
      );
      final link = await GuangyaProvider().directLink(client, _creds(), file);
      expect(link.url, 'https://cdn.example.com/v.mp4');
      expect(paths, [
        '/openapi/v1/file/get_file_detail',
        '/openapi/v1/file/get_vod_download_url',
      ]);
    });

    test('directLink：非视频走文件下载地址', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(
          _ok({
            'signedURL': 'https://cdn.example.com/f.zip',
            'urlDuration': 21600,
          }),
        );
      });
      final file = CloudDriveFile(
        id: 'f-zip',
        name: '包.zip',
        isFolder: false,
        kind: CloudFileKind.other,
      );
      final link = await GuangyaProvider().directLink(client, _creds(), file);
      expect(link.url, 'https://cdn.example.com/f.zip');
      expect(requests.single.url.path, '/openapi/v1/file/get_res_download_url');
    });

    test('search 抛 UnsupportedError（文档无搜索接口）', () async {
      final client = http_testing.MockClient(
        (_) async => _json(_ok({'total': 0, 'list': []})),
      );
      expect(
        () => GuangyaProvider().search(client, _creds(), '片', ''),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('startQrLogin 如实报不支持扫码', () async {
      final client = http_testing.MockClient((_) async => _json(_ok({})));
      expect(
        () => GuangyaProvider().startQrLogin(client),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('不支持扫码'),
          ),
        ),
      );
    });
  });

  group('光鸭建夹 / 移动 / 账号', () {
    test('createFolder：POST create_dir，返回新建文件夹', () async {
      final requests = <http.Request>[];
      final client = http_testing.MockClient((request) async {
        requests.add(request);
        return _json(
          _ok({
            'fileId': 'dir-9',
            'fileName': '电影',
            'parentId': '',
            'resType': 2,
            'ctime': 1762931573,
          }),
        );
      });
      final folder = await GuangyaProvider().createFolder(
        client,
        _creds(),
        '',
        '电影',
      );
      expect(folder.id, 'dir-9');
      expect(folder.isFolder, isTrue);
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/openapi/v1/file/create_dir');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['dirName'], '电影');
      expect(body['parentId'], '');
    });

    test('createFolder：123 未开通写能力如实报错', () async {
      final client = http_testing.MockClient(
        (_) async => _json({'code': 123, 'msg': 'forbidden', 'data': {}}),
      );
      expect(
        () => GuangyaProvider().createFolder(client, _creds(), '', '电影'),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('未开通'),
          ),
        ),
      );
    });

    test('moveFile：taskId 轮询到完成', () async {
      final paths = <String>[];
      final client = http_testing.MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path.endsWith('/move_file')) {
          return _json(_ok({'taskId': 't-1'}));
        }
        return _json(_ok({'status': 2}));
      });
      final file = CloudDriveFile(
        id: 'f-1',
        name: '片.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
      );
      await GuangyaProvider().moveFile(client, _creds(), file, 'dir-9');
      expect(paths, [
        '/openapi/v1/file/move_file',
        '/openapi/v1/file/get_task_status',
      ]);
    });

    test('moveFile：任务失败报“移动失败”', () async {
      final client = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/move_file')) {
          return _json(_ok({'taskId': 't-1'}));
        }
        return _json(_ok({'status': 3}));
      });
      final file = CloudDriveFile(
        id: 'f-1',
        name: '片.mp4',
        isFolder: false,
        kind: CloudFileKind.video,
      );
      expect(
        () => GuangyaProvider().moveFile(client, _creds(), file, 'dir-9'),
        throwsA(
          isA<CloudDriveException>().having(
            (e) => e.message,
            'message',
            contains('移动失败'),
          ),
        ),
      );
    });

    test('accountInfo：解析昵称/VIP/容量', () async {
      final client = http_testing.MockClient(
        (_) async => _json(
          _ok({
            'userId': 'u-9',
            'nickName': '鸭鸭',
            'avatar': 'https://example.com/a.png',
            'vipStatus': 2,
            'vipLeftSeconds': 86400,
            'totalSpace': 2000000,
            'usedSpace': 100,
          }),
        ),
      );
      final info = await GuangyaProvider().accountInfo(client, _creds());
      expect(info.nickname, '鸭鸭');
      expect(info.isVip, isTrue);
      expect(info.totalBytes, 2000000);
      expect(info.usedBytes, 100);
    });
  });

  group('光鸭注册与成站', () {
    test('注册表含光鸭，显示名与站表条目一致', () async {
      final providers = createCloudDriveProviders();
      expect(providers.map((p) => p.id), contains('guangya'));
      expect(cloudDriveDisplayNames['guangya'], '光鸭云盘');
      expect(providers.length, 6);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CloudCredentialStore(prefs);
      await store.save('guangya', _creds());
      final entries = CloudDriveStations.entriesFor(store);
      expect(entries.map((e) => e.id), contains('cloud:guangya'));
      expect(entries.firstWhere((e) => e.id == 'cloud:guangya').name, '光鸭云盘');
    });
  });
}
