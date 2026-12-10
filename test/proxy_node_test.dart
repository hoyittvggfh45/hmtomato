import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/proxy_node.dart';

void main() {
  group('Trojan 解析', () {
    test('trojan 链接：密码＋sni＋备注', () {
      final node = parseProxyNode(
        'trojan://pass%40123@node.example.com:443?sni=sni.example.com#Test',
      );
      expect(node, isNotNull);
      expect(node!.type, ProxyNodeKind.trojan);
      expect(node.password, 'pass@123');
      expect(node.host, 'node.example.com');
      expect(node.port, 443);
      expect(node.sni, 'sni.example.com');
      expect(node.remark, 'Test');
      expect(node.canCarryTraffic, isTrue);
    });

    test('trojan 往返：proxyUrl 再解析字段一致', () {
      const node = ProxyNode(
        type: ProxyNodeKind.trojan,
        host: 'node.example.com',
        port: 443,
        password: 'secret-token',
        remark: '试用',
        sni: 'sni.example.com',
      );
      final reparsed = parseProxyNode(node.proxyUrl!);
      expect(reparsed!.type, ProxyNodeKind.trojan);
      expect(reparsed.password, 'secret-token');
      expect(reparsed.sni, 'sni.example.com');
      expect(reparsed.remark, '试用');
    });

    test('trojan allowInsecure 进 skipCertVerify', () {
      final node = parseProxyNode(
        'trojan://pw@node.example.com:443?allowInsecure=1',
      );
      expect(node!.skipCertVerify, isTrue);
    });
  });

  group('VLESS 解析', () {
    test('vless tls：uuid＋sni＋type', () {
      final node = parseProxyNode(
        'vless://550e8400-e29b-41d4-a716-446655440000@node.example.com:443'
        '?encryption=none&security=tls&sni=sni.example.com&fp=chrome&type=tcp#Node',
      );
      expect(node, isNotNull);
      expect(node!.type, ProxyNodeKind.vless);
      expect(node.username, '550e8400-e29b-41d4-a716-446655440000');
      expect(node.security, 'tls');
      expect(node.sni, 'sni.example.com');
      expect(node.network, 'tcp');
      expect(node.canCarryTraffic, isTrue);
      expect(node.isReality, isFalse);
    });

    test('vless reality：pbk/sid 入库、不可走流量', () {
      final node = parseProxyNode(
        'vless://550e8400-e29b-41d4-a716-446655440000@node.example.com:443'
        '?encryption=none&security=reality&sni=www.example.com'
        '&pbk=abc123&sid=00&type=tcp#Reality',
      );
      expect(node, isNotNull);
      expect(node!.security, 'reality');
      expect(node.publicKey, 'abc123');
      expect(node.shortId, '00');
      expect(node.isReality, isTrue);
      expect(node.canCarryTraffic, isFalse);
    });

    test('vless ws 不可走流量，encryption 非 none 拒绝', () {
      final ws = parseProxyNode(
        'vless://550e8400-e29b-41d4-a716-446655440000@node.example.com:443'
        '?encryption=none&security=tls&type=ws#WS',
      );
      expect(ws!.canCarryTraffic, isFalse);
      expect(
        parseProxyNode(
          'vless://550e8400-e29b-41d4-a716-446655440000@node.example.com:443'
          '?encryption=aes-128-gcm&security=tls',
        ),
        isNull,
      );
    });

    test('vless 往返：proxyUrl 再解析字段一致', () {
      const node = ProxyNode(
        type: ProxyNodeKind.vless,
        host: 'node.example.com',
        port: 443,
        username: '550e8400-e29b-41d4-a716-446655440000',
        remark: 'V',
        sni: 'sni.example.com',
        security: 'tls',
      );
      final reparsed = parseProxyNode(node.proxyUrl!);
      expect(reparsed!.security, 'tls');
      expect(reparsed.sni, 'sni.example.com');
      expect(reparsed.username, '550e8400-e29b-41d4-a716-446655440000');
    });
  });

  group('Clash YAML 订阅', () {
    test('流式 proxies：vless reality＋trojan＋socks5，ss 忽略', () {
      const yaml = '''
port: 7890
proxies:
  - {name: "VLESS Reality", type: vless, server: v.example.com, port: 443, uuid: 550e8400-e29b-41d4-a716-446655440000, tls: true, servername: www.example.com, network: tcp, reality-opts: {public-key: pk123, short-id: ab}, fingerprint: chrome}
  - {name: "Trojan", type: trojan, server: t.example.com, port: 443, password: pw123, sni: sni.example.com}
  - {name: "Socks", type: socks5, server: s.example.com, port: 1080}
  - {name: "SS", type: ss, server: ss.example.com, port: 8388, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - {name: "选择", type: select, proxies: ["VLESS Reality"]}
''';
      final result = parseSubscriptionText(yaml);
      expect(result.nodes.length, 3);
      expect(result.ignored, 1);
      final vless = result.nodes.firstWhere(
        (node) => node.type == ProxyNodeKind.vless,
      );
      expect(vless.isReality, isTrue);
      expect(vless.publicKey, 'pk123');
      expect(vless.shortId, 'ab');
      expect(vless.sni, 'www.example.com');
      final trojan = result.nodes.firstWhere(
        (node) => node.type == ProxyNodeKind.trojan,
      );
      expect(trojan.password, 'pw123');
      expect(trojan.sni, 'sni.example.com');
    });

    test('块式 proxies：trojan＋vless tls', () {
      const yaml = '''
proxies:
  - name: Trojan块式
    type: trojan
    server: t.example.com
    port: 443
    password: pw123
    sni: sni.example.com
  - name: VLESS TLS
    type: vless
    server: v.example.com
    port: 443
    uuid: 550e8400-e29b-41d4-a716-446655440000
    tls: true
    servername: sni.example.com
    network: tcp
''';
      final result = parseSubscriptionText(yaml);
      expect(result.nodes.length, 2);
      expect(result.ignored, 0);
      expect(result.nodes[0].remark, 'Trojan块式');
      expect(result.nodes[1].security, 'tls');
      expect(result.nodes[1].canCarryTraffic, isTrue);
    });

    test('整份 base64 的 Clash YAML', () {
      const yaml = 'proxies:\n'
          '  - {name: "T", type: trojan, server: t.example.com, port: 443, password: pw}\n';
      final encoded = base64Encode(utf8.encode(yaml));
      final result = parseSubscriptionText(encoded);
      expect(result.nodes.length, 1);
      expect(result.nodes.first.type, ProxyNodeKind.trojan);
    });

    test('逐行订阅混 trojan/vless/http', () {
      const text = 'trojan://pw@a.example.com:443?sni=s.example.com\n'
          'vless://550e8400-e29b-41d4-a716-446655440000@b.example.com:443?encryption=none&security=tls\n'
          'http://c.example.com:8080\n'
          'ss://nonsense\n';
      final result = parseSubscriptionText(text);
      expect(result.nodes.length, 3);
      expect(result.ignored, 1);
    });
  });

  group('节点 JSON 往返（新字段）', () {
    test('trojan/vless 字段保留', () {
      const node = ProxyNode(
        type: ProxyNodeKind.vless,
        host: 'v.example.com',
        port: 443,
        username: '550e8400-e29b-41d4-a716-446655440000',
        remark: 'V',
        sni: 'sni.example.com',
        security: 'reality',
        publicKey: 'pk',
        shortId: 'ab',
        network: 'tcp',
        skipCertVerify: true,
      );
      final restored = ProxyNode.fromJson(node.toJson());
      expect(restored!.security, 'reality');
      expect(restored.publicKey, 'pk');
      expect(restored.shortId, 'ab');
      expect(restored.skipCertVerify, isTrue);
      expect(restored.isReality, isTrue);
    });
  });
}
