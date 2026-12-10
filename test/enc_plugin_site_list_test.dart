import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/enc_plugin_store.dart';
import 'package:fqapp/services/midnight_gate.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// NEC（enc）入库修复验收：enc 插件装上后要进站点列表（插件区），
/// 卸掉后摘站；行是登记指针，载荷无宿主密钥解不开、点开守卫在
/// video_page（本文件只验登记与分区，不验播放）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SourceRegistry.instance.debugResetForTest();
  });

  tearDown(() async {
    // 清掉本文件装的 enc 包与登记行，别污染同进程别的单测。
    for (final plugin in await EncPluginStore.instance.list()) {
      await EncPluginStore.instance.uninstall(plugin.id);
    }
    await SourceRegistry.instance.syncEncPluginSites();
    SourceRegistry.instance.debugResetForTest();
  });

  test('装 enc 包 → 登记成站 → 进短剧站表 → 卸载摘站', () async {
    final registry = SourceRegistry.instance;
    final installed = await EncPluginStore.instance.installBytes(
      utf8.encode(_encText()),
      name: 'enc',
    );

    await registry.syncEncPluginSites();
    final siteKey = 'enc:${installed.id}';
    final entry = registry.customById(siteKey);
    expect(entry, isNotNull);
    expect(entry!.kind, SourceKind.encPlugin);
    // 市场里 9/10 个 enc 包都叫「enc」，行名缀 id 区分，别全叫 enc。
    expect(entry.name, 'enc插件-${installed.id}');
    expect(entry.contentType, ContentType.video);
    expect(entry.extra['pluginId'], siteKey);
    // 登记进了短剧/影视共用的站表（点开走全链的入口）。
    expect(allDramaSites.any((site) => site.id == siteKey), isTrue);

    // 卸载后对账摘干净，站表里也不留。
    await EncPluginStore.instance.uninstall(installed.id);
    await registry.syncEncPluginSites();
    expect(registry.customById(siteKey), isNull);
    expect(allDramaSites.any((site) => site.id == siteKey), isFalse);
  });

  test('有名字的 enc 包用安装名登记；删登记行即卸包不复活', () async {
    final registry = SourceRegistry.instance;
    final installed = await EncPluginStore.instance.installBytes(
      utf8.encode(_encText()),
      name: '51',
    );
    await registry.syncEncPluginSites();
    final siteKey = 'enc:${installed.id}';
    expect(registry.customById(siteKey)?.name, '51');

    // 站点列表里删行（弹窗长按兜底路）即卸包：载荷一并清掉，
    // 下次对账不把残留包重新登记回来。
    await registry.removeCustom(siteKey);
    expect(await EncPluginStore.instance.list(), isEmpty);
    await registry.syncEncPluginSites();
    expect(registry.customById(siteKey), isNull);
  });

  test('enc 站进影视区统一站表第四路、落在插件区', () {
    final entry = SourceEntry(
      id: 'enc:0123456789abcdef',
      name: 'enc插件-0123456789abcdef',
      kind: SourceKind.encPlugin,
      extra: {'pluginId': 'enc:0123456789abcdef', 'contentType': 'video'},
    );
    // 第四路可播站表收 enc 行（进统一站表的前提）。
    expect(
      videoPagePlayableSites([entry]).any((e) => e.id == entry.id),
      isTrue,
    );
    // 分区判插件区（不受境界分档门禁拦，和 idj 同口径）。
    // 18 开关默认关时影视区整区隐藏，单测里先打开再算表。
    MidnightGate.activated.value = true;
    final entries = videoZoneSiteEntries([entry], 0);
    MidnightGate.activated.value = false;
    expect(entries.any((e) => e.id == entry.id), isTrue);
    expect(
      entries.firstWhere((e) => e.id == entry.id).zone,
      SiteGridZone.plugin,
    );
  });
}

/// 合法 enc 包文本：WBXJS1. + base64url（首字节 0x01 的 32 字节）。
String _encText() {
  final payload = [0x01, ...List.filled(31, 0)];
  return 'WBXJS1.${base64Url.encode(payload)}';
}
