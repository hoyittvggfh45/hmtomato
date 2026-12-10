import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fxp/plugin_market_store.dart';

MarketPluginEntry entry({
  String category = '影视',
  String format = '',
  String url = 'https://example.com/a.exe',
  String pluginId = 'com.fanren.plugin.py.a',
}) => MarketPluginEntry(
  pluginId: pluginId,
  name: 'a',
  version: '1.0.0',
  url: url,
  format: format,
  sha256: '',
  size: 0,
  stations: 0,
  category: category,
  updatedAt: '',
);

void main() {
  test('idj 文本包归 idj 区', () {
    final e = entry(
      category: '影视',
      url: 'https://example.com/a.idjplugin',
      pluginId: 'com.fanren.plugin.idj.a',
    );
    expect(e.zone, 'idj');
    expect(e.installable, isTrue);
  });

  test('enc 包已下架：不可装、给下架原因、不进 enc 区', () {
    final e = entry(url: 'https://example.com/a.webox.enc');
    expect(e.isEnc, isTrue);
    expect(e.installable, isFalse);
    expect(e.unsupportedReason, contains('已下架'));
    expect(e.zone, isNot('enc'));
  });

  test('app/env 分类已删不可装不列出', () {
    for (final c in ['app', 'env']) {
      final e = entry(category: c, url: 'https://example.com/a.idjplugin');
      expect(e.installable, isFalse, reason: c);
    }
  });

  test('普通站点插件按仓库分类归位', () {
    expect(entry(format: 'fxp1').zone, '影视');
  });
}
