// 网盘刮削演员库新增站核对（1283 批）：演员库桥接/在线/线路/
// 补位源新增的 111 站是否都进了刮削站点范围——规格表、链
// 配置、适配器三处对账。新增站一律 B 层登记（规格在、取数
// 未实现）、默认不勾：链里留位、勾上即生效，默认行为不变。
// 每站一例：链配置里找得到、适配器建得出来（PanSpecOnly-
// Adapter）。不在表里的 3 站（PH 无番号体系、javpk/onewk
// 纯磁力站）不适用刮削，见规格表头注释，不在此断言。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapters_impl.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

/// 1283 新增站：有码链 109 站（桥接 py JAV 30＋jar JAV 24
/// ＋MacCMS 资源站 50＋在线/线路源 5；zwwm 不在其中）。
const kAddedCodedSiteIds = <String>[
  'abjav',
  'aijav',
  'avdb',
  'avhwa',
  'avtoday',
  'avyanjiuyuan',
  'insav',
  'jav188',
  'javdino',
  'javfun',
  'javgg',
  'javhdtube',
  'javmenu',
  'javmit',
  'javsiri',
  'javtiful',
  'javtsunami',
  'javzw',
  'kissjav',
  'memojav',
  'mythav',
  'qinav',
  'ssis',
  'taiav',
  'tinyav',
  'topjav',
  'vjav',
  'xojav',
  'yiren',
  'hmav',
  'javverse',
  'av01',
  'xszav',
  'jav380',
  'javher',
  'javmap',
  'avcnn',
  'javwine',
  'njav',
  'javhd',
  'jable',
  '321av',
  'supjav',
  'javplay',
  'javguru',
  'javrate',
  'jav',
  'jav777',
  'goodav',
  'av6k',
  'zggjav',
  'go2av',
  'netflav',
  'avbigplat',
  'aosikazy',
  'baofengzy',
  'changzhangzy',
  'ckzy',
  'dadizy',
  'danaizizy',
  'doudouzy',
  'dyttzy',
  'fanhaozy',
  'feifanzy',
  'guangsuzy',
  'haohuazy',
  'heiheizy',
  'heiliaozy',
  'honglouzy',
  'hongniuzy',
  'huosuzy',
  'huyazy',
  'ikunzy',
  'jipinzy',
  'jisuzy',
  'jjzy',
  'jkunzy',
  'jp98zy',
  'juliangzy',
  'kuaichezy',
  'laosepzy',
  'lebozy',
  'mangguozy',
  'maoyanzy',
  'moduzy',
  'naixxzy',
  'niuniuzy',
  'okzy',
  'souavzy',
  'subozy',
  'suonizy',
  'taohuazy',
  'tianyazy',
  'wsyzy',
  'wujinzy',
  'xiguazy',
  'xingbazy',
  'xingyezy',
  'yayazy',
  'yinghuazy',
  'yuanlibzy',
  'yutuzy',
  'zuidazy',
  'zy360',
  'av123',
  'av18',
  'missav',
  'chaoliu',
  'ltxlib',
];

/// 1283 新增站：无码链 3 站（中文无码、无码流出、MissAV
/// 兼属；MissAV 同时在有码链）。
const kAddedUncensoredSiteIds = <String>['zwwm', 'xx01', 'missav'];

/// 1283 新增站全集（111 站，去重）。
final kAddedSiteIds = <String>{
  ...kAddedCodedSiteIds,
  ...kAddedUncensoredSiteIds,
};

void main() {
  group('1283 演员库新增站进刮削', () {
    test('规格齐：111 站都在规格表里，id 与站名一一对应', () {
      expect(kAddedSiteIds.length, 111);
      for (final id in kAddedSiteIds) {
        final spec = panScrapeSiteSpecs[id];
        expect(spec, isNotNull, reason: '规格表缺 $id');
        expect(spec!.id, id);
        expect(spec.name, isNotEmpty, reason: id);
        expect(spec.note, contains('1283'), reason: id);
      }
      expect(panScrapeSiteSpecs.length, 156); // 原 45 + 新增 111
    });

    test('链配置里找得到：有码链 109、无码链 3，链内无重无野站', () {
      final s = PanScrapeDefaults.settings;
      expect(s.chains['coded'], containsAll(kAddedCodedSiteIds));
      expect(s.chains['uncensored'], containsAll(kAddedUncensoredSiteIds));
      for (final entry in s.chains.entries) {
        final chain = entry.value;
        expect(
          chain.length,
          chain.toSet().length,
          reason: '${entry.key} 链内有重复站',
        );
        for (final id in chain) {
          expect(
            panScrapeSiteSpecs.containsKey(id),
            isTrue,
            reason: '${entry.key} 链有野站 $id（规格表无此站）',
          );
        }
      }
      // 链头口径不动：新增站只在链尾。
      expect(s.chains['coded']!.take(5), [
        'local',
        'javdb',
        'dmm',
        'javbus',
        'javlibrary',
      ]);
      expect(s.chains['uncensored']!.take(3), ['local', 'javdb', 'avsox']);
    });

    test('适配器建得出来：111 站全是 B 层 PanSpecOnlyAdapter', () {
      final adapters = panBuildAdapters();
      expect(adapters.length, panScrapeSiteSpecs.length);
      for (final id in kAddedSiteIds) {
        final adapter = adapters[id];
        expect(adapter, isNotNull, reason: '适配器表缺 $id');
        expect(adapter, isA<PanSpecOnlyAdapter>(), reason: id);
        expect(adapter!.id, id);
        expect(adapter.spec, same(panScrapeSiteSpecs[id]));
      }
    });

    test('B 层取数恒落空：新增站 fetch 回 null，不编造、不抛错', () async {
      final adapters = panBuildAdapters();
      final ctx = PanScrapeContext(
        identity: panIdentify('SSIS-001 x.mp4'),
        settings: PanScrapeDefaults.settings,
        deps: PanScrapeDeps(),
      );
      // 抽样三站（有码/无码/补位各一）验 B 层口径即可，
      // 全量 111 站逐站 fetch 无意义（同一实现）。
      for (final id in ['abjav', 'zwwm', 'ltxlib']) {
        expect(await adapters[id]!.fetch(ctx), isNull, reason: id);
      }
    });

    test('默认不勾：新增站不在默认勾选里，默认行为不变', () {
      final s = PanScrapeDefaults.settings;
      for (final id in kAddedSiteIds) {
        expect(s.enabledSites, isNot(contains(id)), reason: id);
        expect(s.chainFor('coded'), isNot(contains(id)), reason: id);
        expect(s.chainFor('uncensored'), isNot(contains(id)), reason: id);
      }
      // 勾上即生效：补一个启用集，链里立刻找得到。
      final enabled = s.copyWith(
        enabledSites: {...s.enabledSites, 'abjav', 'zwwm'},
      );
      expect(enabled.chainFor('coded'), contains('abjav'));
      expect(enabled.chainFor('uncensored'), contains('zwwm'));
    });

    test('分组自动归组：有码组、无码组、MissAV 兼属', () {
      expect(panSiteGroupOf(panScrapeSiteSpecs['abjav']!), 'coded');
      expect(panSiteGroupOf(panScrapeSiteSpecs['javverse']!), 'coded');
      expect(panSiteGroupOf(panScrapeSiteSpecs['aosikazy']!), 'coded');
      expect(panSiteGroupOf(panScrapeSiteSpecs['av123']!), 'coded');
      expect(panSiteGroupOf(panScrapeSiteSpecs['ltxlib']!), 'coded');
      expect(panSiteGroupOf(panScrapeSiteSpecs['zwwm']!), 'uncensored');
      expect(panSiteGroupOf(panScrapeSiteSpecs['xx01']!), 'uncensored');
      expect(panSiteGroupOf(panScrapeSiteSpecs['missav']!), 'coded');
      expect(
        panSiteCrossGroupsOf(panScrapeSiteSpecs['missav']!),
        contains('番号 · 无码'),
      );
      final grouped = panGroupedSiteSpecs();
      expect(grouped['coded']!.length, 137); // 原 28 + 新增 109
      expect(grouped['uncensored']!.length, 7); // 原 5 + zwwm/xx01
    });
  });
}
