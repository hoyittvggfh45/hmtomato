import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/proxy_settings_page.dart';
import 'package:fqapp/services/egress_http.dart';
import 'package:fqapp/services/proxy_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = ProxySettingsStore.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    store.resetForTest();
    EgressHttp.resetForTest();
  });

  group('手动代理 URL 拼装', () {
    test('HTTP 无账号', () {
      const settings = ProxySettings(
        manualEnabled: true,
        host: '127.0.0.1',
        port: 8080,
      );
      expect(settings.manualUrl, 'http://127.0.0.1:8080');
      expect(settings.manualUsable, isTrue);
    });

    test('HTTP 带账号密码，特殊字符编码', () {
      const settings = ProxySettings(
        manualEnabled: true,
        host: 'proxy.example.com',
        port: 3128,
        username: 'user@x',
        password: 'p:ss/w',
      );
      expect(
        settings.manualUrl,
        'http://user%40x:p%3Ass%2Fw@proxy.example.com:3128',
      );
    });

    test('SOCKS5 按 socks5h 下发', () {
      const settings = ProxySettings(
        manualEnabled: true,
        manualType: ManualProxyType.socks5,
        host: '127.0.0.1',
        port: 1080,
      );
      expect(settings.manualUrl, 'socks5h://127.0.0.1:1080');
    });

    test('地址或端口不合法时不拼 URL、按未配置处理', () {
      const noHost = ProxySettings(manualEnabled: true, port: 8080);
      const noPort = ProxySettings(manualEnabled: true, host: '127.0.0.1');
      const badPort = ProxySettings(
        manualEnabled: true,
        host: '127.0.0.1',
        port: 70000,
      );
      expect(noHost.manualUrl, isNull);
      expect(noPort.manualUrl, isNull);
      expect(badPort.manualUrl, isNull);
      expect(noHost.manualUsable, isFalse);
    });

    test('开关没开时 manualUsable 为假（URL 仍可拼给界面预览）', () {
      const settings = ProxySettings(host: '127.0.0.1', port: 8080);
      expect(settings.manualUrl, 'http://127.0.0.1:8080');
      expect(settings.manualUsable, isFalse);
    });
  });

  group('设置存取往返与裁决', () {
    test('默认设置：仅代理取页、无手动、回落开、状态直连', () async {
      await store.load();
      expect(store.settings.tier, ProxyTier.fetchOnly);
      expect(store.settings.manualEnabled, isFalse);
      expect(store.settings.fallbackDirect, isTrue);
      expect(store.statusLabel.value, '直连');
      expect(store.effectiveUrl, isNull);
      expect(EgressHttp.proxyUrl, isNull);
    });

    test('存手动设置后重启读回，裁决为手动代理且 Dart 工厂同步', () async {
      await store.load();
      await store.update(
        const ProxySettings(
          tier: ProxyTier.global,
          manualEnabled: true,
          host: '127.0.0.1',
          port: 8080,
          username: 'u',
          password: 'p',
          fallbackDirect: false,
        ),
      );
      expect(store.statusLabel.value, '手动代理');
      expect(store.effectiveUrl, 'http://u:p@127.0.0.1:8080');
      expect(EgressHttp.proxyUrl, 'http://u:p@127.0.0.1:8080');
      expect(EgressHttp.tier, ProxyTier.global);
      expect(EgressHttp.fallbackDirect, isFalse);
      expect(
        EgressHttp.dartProxyUrlFor(EgressScope.playbackFunnel),
        isNotNull,
        reason: '全局档下 Dart 侧漏斗面也应拿到出口',
      );

      // 落盘核对：键已写进 SharedPreferences。
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString('proxy_manual_host'), '127.0.0.1');
      expect(sp.getInt('proxy_manual_port'), 8080);
      expect(sp.getString('proxy_tier'), 'global');

      // 模拟重启：复位内存态后重新 load，应读回同一份设置。
      store.resetForTest();
      await store.load();
      expect(store.settings.manualEnabled, isTrue);
      expect(store.settings.host, '127.0.0.1');
      expect(store.settings.port, 8080);
      expect(store.settings.tier, ProxyTier.global);
      expect(store.statusLabel.value, '手动代理');
    });

    test('档位关：手动设置还在，但裁决直连且核心口径清零', () async {
      await store.load();
      await store.update(
        const ProxySettings(
          tier: ProxyTier.off,
          manualEnabled: true,
          host: '127.0.0.1',
          port: 8080,
        ),
      );
      expect(store.statusLabel.value, '直连');
      expect(store.effectiveUrl, isNull);
      expect(EgressHttp.proxyUrl, isNull);
      expect(
        EgressHttp.dartProxyUrlFor(EgressScope.fetch),
        isNull,
        reason: '档位关时 Dart 链不许走代理',
      );
    });

    testWidgets('代理设置页能打开：状态卡、档位与手动表单都在', (tester) async {
      // 先在真实异步区把设置读盘应用完（系统代理读取带超时计时器，
      // 假异步区里会留悬挂计时器），页面里 load 随即变空转。
      await tester.runAsync(() async {
        await store.load();
      });
      // 自动卡片把页面顶长了：ListView 懒构建，默认 600 高视口
      // 下档位／手动表单不构建；直接把视口拉高到 2400 一次全建，
      // 比滚屏断言稳（页里 TextField 自带 Scrollable，
      // scrollUntilVisible 的默认 scrollable 命中多个会抛错）。
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const MaterialApp(home: ProxySettingsPage()));
      await tester.pumpAndSettle();
      expect(find.text('当前出口'), findsOneWidget);
      expect(find.text('仅代理取页'), findsOneWidget);
      expect(find.text('全局'), findsOneWidget);
      expect(find.text('使用手动代理'), findsOneWidget);
      expect(find.text('保存并应用'), findsOneWidget);
    });

    test('手动 SOCKS5：核心口径拿到 socks5h，Dart 链直连', () async {
      await store.load();
      await store.update(
        const ProxySettings(
          manualEnabled: true,
          manualType: ManualProxyType.socks5,
          host: '127.0.0.1',
          port: 1080,
        ),
      );
      expect(store.effectiveUrl, 'socks5h://127.0.0.1:1080');
      expect(EgressHttp.proxyUrl, 'socks5h://127.0.0.1:1080');
      expect(
        EgressHttp.dartProxyUrlFor(EgressScope.fetch),
        isNull,
        reason: 'SOCKS 出口 Dart 链走不了，保持直连（设置页有中文点名）',
      );
    });
  });
}
