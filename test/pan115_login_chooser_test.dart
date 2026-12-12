// 115 登录方式选择（2026-12-12 用户令）：登入中心点
// 「登录」先弹六种方式全露出，不再只有扫码。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_credential_store.dart';
import 'package:fqapp/cloud_drive/cloud_drive_login.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';

void main() {
  testWidgets('115 登录先出六种方式选择', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = CloudCredentialStore(prefs);
    final client = http_testing.MockClient(
      (request) async => http.Response('{}', 200),
    );
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            captured = context;
            return const Scaffold(body: Text('home'));
          },
        ),
      ),
    );
    final future = startCloudDriveLogin(
      captured,
      provider: Pan115Provider(),
      client: client,
      store: store,
    );
    await tester.pumpAndSettle();
    for (final label in const [
      '扫码登录',
      '账号密码登录',
      '短信验证码登录',
      '开放平台 OAuth',
      '电视端登录（扫码）',
      '手动粘贴凭证',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await future, isFalse);
  });
}
