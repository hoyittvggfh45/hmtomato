import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/egress_http.dart';
import 'package:fqapp/services/proxy_auto.dart';
import 'package:fqapp/services/proxy_node.dart';
import 'package:fqapp/services/proxy_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = ProxySettingsStore.instance;
  final auto = ProxyAutoService.instance;

  /// 假探针：fast 通 50ms、slow 通 300ms，其余一律不通。不碰真网。
  Future<int?> fakeProbe(ProxyNode node) async {
    return switch (node.host) {
      'fast.example.com' => 50,
      'slow.example.com' => 300,
      _ => null,
    };
  }

  Future<ProxyNode> addCheckedNode(String line) async {
    final node = parseProxyNode(line)!;
    await auto.addNode(node);
    return node;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    store.resetForTest();
    EgressHttp.resetForTest();
    auto.resetForTest();
    await auto.load();
  });

  tearDown(() {
    auto.resetForTest();
    EgressHttp.resetForTest();
    store.resetForTest();
  });

  group('节点解析 parseProxyNode', () {
    test('socks5 带账号密码与备注', () {
      final node = parseProxyNode(
        'socks5://user:p%40ss@127.0.0.1:1080#香港节点',
      );
      expect(node, isNotNull);
      expect(node!.type, ManualProxyType.socks5);
      expect(node.host, '127.0.0.1');
      expect(node.port, 1080);
      expect(node.username, 'user');
      expect(node.password, 'p@ss');
      expect(node.remark, '香港节点');
      expect(node.proxyUrl, 'socks5h://user:p%40ss@127.0.0.1:1080');
    });

    test('http 与裸 host:port（默认 HTTP）', () {
      final httpNode = parseProxyNode('http://proxy.example.com:3128');
      expect(httpNode!.type, ManualProxyType.http);
      expect(httpNode.proxyUrl, 'http://proxy.example.com:3128');

      final bare = parseProxyNode('proxy.example.com:8080 # 备注');
      expect(bare!.type, ManualProxyType.http);
      expect(bare.host, 'proxy.example.com');
      expect(bare.port, 8080);
      expect(bare.remark, '备注');
    });

    test('不支持的协议与非法行返回 null', () {
      expect(parseProxyNode('ss://abc@host:8388'), isNull);
      expect(parseProxyNode('vmess://eyJhZGQiOiJ4In0='), isNull);
      expect(parseProxyNode('http://host:notaport'), isNull);
      expect(parseProxyNode('http://host:70000'), isNull);
      expect(parseProxyNode(''), isNull);
      expect(parseProxyNode('# 注释行'), isNull);
    });

    test('单行 base64 解出来是节点', () {
      final encoded = base64Encode(
        utf8.encode('socks5://127.0.0.1:1080'),
      );
      final node = parseProxyNode(encoded);
      expect(node!.type, ManualProxyType.socks5);
      expect(node.port, 1080);
    });
  });

  group('订阅解析 parseSubscriptionText', () {
    test('逐行＋去重＋忽略行计数', () {
      final result = parseSubscriptionText(
        'socks5://127.0.0.1:1080\n'
        'http://proxy.example.com:3128\n'
        'socks5://127.0.0.1:1080\n'
        'ss://nonsense\n'
        '\n',
      );
      expect(result.nodes.length, 2);
      expect(result.ignored, 1);
    });

    test('整份 base64 订阅', () {
      final encoded = base64Encode(
        utf8.encode(
          'http://a.example.com:8080\nsocks5://b.example.com:1080\n',
        ),
      );
      final result = parseSubscriptionText(encoded);
      expect(result.nodes.length, 2);
      expect(result.nodes.first.host, 'a.example.com');
      expect(result.nodes.last.type, ManualProxyType.socks5);
    });
  });

  group('节点 JSON 往返', () {
    test('toJson/fromJson 保留字段', () {
      const node = ProxyNode(
        type: ManualProxyType.socks5,
        host: '127.0.0.1',
        port: 1080,
        username: 'u',
        password: 'p',
        remark: '备注',
        source: ProxyNodeSource.subscription,
        latencyMs: 42,
        alive: true,
      );
      final restored = ProxyNode.fromJson(node.toJson());
      expect(restored!.id, node.id);
      expect(restored.remark, '备注');
      expect(restored.latencyMs, 42);
      expect(restored.alive, isTrue);
      expect(ProxyNode.fromJson(<String, dynamic>{'host': '', 'port': 0}), isNull);
    });
  });

  group('自动测活与切换', () {
    test('测活后挑延迟最低的节点应用到设置层', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await addCheckedNode('socks5://fast.example.com:1080');
      await addCheckedNode('http://dead.example.com:8080');

      await auto.healthCheckAll(probe: fakeProbe);
      expect(auto.nodes.length, 3);
      expect(auto.pickBest()!.host, 'fast.example.com');

      final changed = await auto.applyBest();
      expect(changed, isTrue);
      expect(auto.activeNodeId, auto.pickBest()!.id);
      expect(store.settings.manualEnabled, isTrue);
      expect(store.settings.manualType, ManualProxyType.socks5);
      expect(store.settings.host, 'fast.example.com');
      expect(store.settings.port, 1080);
      expect(auto.statusLabel.value, contains('fast.example.com'));
      expect(auto.statusLabel.value, contains('50ms'));
    });

    test('无可用节点时清掉手动出口，回落系统代理／直连', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await auto.healthCheckAll(probe: fakeProbe);
      await auto.applyBest();
      expect(store.settings.manualEnabled, isTrue);

      // 节点全死：再次测活（假探针只认 fast/slow，换死节点）。
      await auto.removeNode('http|slow.example.com|3128|');
      await addCheckedNode('http://dead.example.com:8080');
      await auto.healthCheckAll(probe: fakeProbe);
      expect(auto.pickBest(), isNull);
      await auto.applyBest();
      expect(store.settings.manualEnabled, isFalse);
      expect(auto.activeNodeId, isNull);
      expect(
        auto.statusLabel.value,
        anyOf(contains('已回落系统代理'), contains('已直连')),
      );
    });

    test('当前节点失败触发切换到下一个可用节点', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await addCheckedNode('socks5://fast.example.com:1080');
      await auto.healthCheckAll(probe: fakeProbe);
      await auto.applyBest();
      expect(store.settings.host, 'fast.example.com');

      await auto.onActiveNodeFailed();
      expect(store.settings.host, 'slow.example.com');
      expect(auto.activeNode!.host, 'slow.example.com');
    });

    test('用户手填了别的代理后自动让路、不覆盖', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await auto.healthCheckAll(probe: fakeProbe);
      await auto.applyBest();
      expect(store.settings.host, 'slow.example.com');

      // 用户在手动卡片改成自己的代理（自动没接管过它）。
      await store.update(
        store.settings.copyWith(
          manualEnabled: true,
          manualType: ManualProxyType.http,
          host: 'myproxy.example.com',
          port: 8888,
        ),
      );
      final changed = await auto.applyBest();
      expect(changed, isFalse);
      expect(store.settings.host, 'myproxy.example.com');
      expect(auto.statusLabel.value, contains('手动代理优先'));
    });

    test('Reality 节点即使测活通也不参与选优', () async {
      await auto.addNode(
        const ProxyNode(
          type: ProxyNodeKind.vless,
          host: 'reality.example.com',
          port: 443,
          username: '550e8400-e29b-41d4-a716-446655440000',
          security: 'reality',
          sni: 'www.example.com',
        ),
      );
      await addCheckedNode('http://slow.example.com:3128');
      await auto.healthCheckAll(
        probe: (node) async =>
            node.host == 'reality.example.com' ? 10 : fakeProbe(node),
      );
      expect(auto.pickBest()!.host, 'slow.example.com');
      await auto.applyBest();
      expect(store.settings.host, 'slow.example.com');
    });

    test('自动关掉后 applyBest 不切换', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await auto.healthCheckAll(probe: fakeProbe);
      await auto.setAutoEnabled(false);
      expect(await auto.applyBest(), isFalse);
      expect(store.settings.manualEnabled, isFalse);
      expect(auto.statusLabel.value, contains('已关'));
    });

    test('点选节点直接应用，删除生效节点切下一个', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await addCheckedNode('socks5://fast.example.com:1080');
      await auto.healthCheckAll(probe: fakeProbe);

      expect(await auto.selectNode('http|slow.example.com|3128|'), isTrue);
      expect(store.settings.host, 'slow.example.com');

      await auto.removeNode('http|slow.example.com|3128|');
      expect(store.settings.host, 'fast.example.com');
      expect(auto.nodes.length, 1);
    });
  });

  group('订阅导入', () {
    test('导入替换旧订阅节点、手填节点不动', () async {
      await addCheckedNode('http://manual.example.com:8080');
      const first =
          'http://a.example.com:8080\nsocks5://b.example.com:1080\nbad-line\n';
      final firstResult = await auto.importSubscription(
        url: 'https://example.com/sub',
        fetcher: (_) async => first,
        probe: fakeProbe,
      );
      expect(firstResult.total, 2);
      expect(firstResult.added, 2);
      expect(firstResult.ignored, 1);
      expect(auto.nodes.length, 3);

      const second = 'http://c.example.com:8080\n';
      final secondResult = await auto.importSubscription(
        url: 'https://example.com/sub',
        fetcher: (_) async => second,
        probe: fakeProbe,
      );
      expect(secondResult.added, 1);
      expect(secondResult.replaced, 0);
      expect(auto.nodes.length, 2); // 手填 1 个＋新订阅 1 个
      expect(
        auto.nodes.any((node) => node.host == 'manual.example.com'),
        isTrue,
      );
      expect(auto.subscriptionUrl, 'https://example.com/sub');
    });

    test('订阅地址非法抛错', () async {
      expect(
        () => auto.importSubscription(url: 'ftp://example.com/sub'),
        throwsArgumentError,
      );
    });
  });

  group('开关与节点持久化', () {
    test('load 恢复节点与开关（假探针不参与读盘）', () async {
      await addCheckedNode('http://slow.example.com:3128');
      await auto.setAutoEnabled(false);
      expect(auto.autoEnabled, isFalse);

      auto.resetForTest();
      store.resetForTest();
      EgressHttp.resetForTest();
      await auto.load();
      expect(auto.autoEnabled, isFalse);
      expect(auto.nodes.length, 1);
      expect(auto.nodes.first.host, 'slow.example.com');
    });

    test('load 注册出口失败回调', () async {
      expect(EgressHttp.onProxyFailure, isNotNull);
    });
  });
}
