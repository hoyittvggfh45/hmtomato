import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/external_file_intake.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';
import 'package:fqapp/services/source_registry.dart';

/// enc 整套下线验收（2026-12-10 用户令「那就删除」）：
/// 市场 10 包已删、安装路已拆，已装的 enc 包要清干净——载荷、
/// 已装账、登记行三处都不留残留；缓存里的旧 enc 条目不可装，
/// 外部打开 .webox.enc 直接给下架说明。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('老索引缓存里的 enc 条目不可装、给下架原因', () {
    final e = MarketPluginEntry(
      pluginId: 'com.fanren.plugin.enc.14a1a886',
      name: '51',
      version: '1.0.0',
      url: 'packages/enc-14a1a886.webox.enc',
      format: 'enc',
      sha256: '14a1a8861babcc12d85248743bc145e5e7a66f86b2364e79c9b118f604654b52',
      size: 45735,
      stations: 0,
      category: 'enc',
      updatedAt: '2026-12-09',
    );
    expect(e.isEnc, isTrue);
    expect(e.installable, isFalse);
    expect(e.unsupportedReason, contains('已下架'));
  });

  test('下线清理：已装 enc 的载荷与已装账一起清掉，别的不动', () async {
    SharedPreferences.setMockInitialValues({
      'enc_plugins_v1':
          '{"14a1a886": {"id": "14a1a886", "name": "enc"}}',
      'fxp_market_installed_v1': jsonEncode({
        'com.fanren.plugin.enc.14a1a886': '1.0.0',
        'com.fanren.plugin.py.a': '1.0.0',
      }),
    });
    await PluginMarketStore.instance.purgeRemovedEncPlugins();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('enc_plugins_v1'), isNull);
    final installed = await PluginMarketStore.instance.installedVersions();
    expect(installed.containsKey('com.fanren.plugin.enc.14a1a886'), isFalse);
    expect(installed['com.fanren.plugin.py.a'], '1.0.0');
    // 幂等：再跑一次还是干净的。
    await PluginMarketStore.instance.purgeRemovedEncPlugins();
    expect(
      (await PluginMarketStore.instance.installedVersions()).length,
      1,
    );
  });

  test('旧登记行 kind encPlugin 读到直接丢弃', () {
    expect(
      SourceEntry.fromJson({
        'id': 'enc:14a1a886',
        'name': 'enc插件-14a1a886',
        'kind': 'encPlugin',
        'address': '',
        'detail': '',
        'enabled': true,
        'extra': {'pluginId': 'enc:14a1a886'},
      }),
      isNull,
    );
  });

  test('.webox.enc 外部打开直接给下架说明', () {
    expect(
      routeExternalIntakeFile('a.webox.enc'),
      ExternalIntakeRoute.removedEnc,
    );
    expect(
      routeExternalIntakeFile('a.enc'),
      ExternalIntakeRoute.removedEnc,
    );
  });
}
