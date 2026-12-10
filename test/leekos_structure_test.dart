import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/leekos_structure.dart';

void main() {
  test('服务中心 8 卡齐全、id 唯一、路由目标齐全', () {
    expect(kLeekosServiceCards.length, 8);
    expect(kLeekosServiceCards.map((card) => card.id).toSet().length, 8);
    expect(
      kLeekosServiceCardIds,
      kLeekosServiceCards.map((card) => card.id).toList(),
    );
    for (final card in kLeekosServiceCards) {
      expect(card.targetId, isNotEmpty);
      expect(leekosServiceCardById(card.id), card);
    }
    expect(leekosServiceCardById('不存在'), isNull);
  });

  test('工具箱/素材/弹幕三卡待接入且有原因，另五卡可用', () {
    final pending = kLeekosServiceCards.where((c) => !c.available).toList();
    expect(pending.map((c) => c.id).toList(), [
      'toolbox',
      'material',
      'danmaku',
    ]);
    for (final card in pending) {
      expect(card.pendingReason, isNotEmpty);
    }
    expect(kLeekosServiceCards.where((c) => c.available).length, 5);
  });

  test('服务中心顺序规整：未知丢弃、缺失补末尾、无存量即默认', () {
    expect(resolveLeekosServiceOrder(null), kLeekosServiceCardIds);
    expect(resolveLeekosServiceOrder(['source', '未知卡', 'source', 'tmdb']), [
      'source',
      'tmdb',
      'download',
      'toolbox',
      'material',
      'danmaku',
      'cloud',
      'local',
    ]);
    expect(resolveLeekosServiceOrder([]), kLeekosServiceCardIds);
  });

  test('片库类型卡 7 个、顶签 5 个', () {
    expect(kLeekosFilmGenres.length, 7);
    expect(kLeekosFilmGenres.map((g) => g.label).toList(), [
      '喜剧片',
      '动作片',
      '爱情片',
      '科幻片',
      '动画片',
      '悬疑片',
      '惊悚片',
    ]);
    for (final genre in kLeekosFilmGenres) {
      expect(genre.subtitle, contains('豆瓣官方榜单'));
    }
    expect(kLeekosFilmLibraryTabs, ['热播', '片库', 'Top250', '榜单', '片单']);
  });

  test('分类开关 7 项：点播/直播/短剧/音乐/小说/漫画/网页', () {
    expect(kLeekosCategoryToggles.map((t) => t.label).toList(), [
      '点播',
      '直播',
      '短剧',
      '音乐',
      '小说',
      '漫画',
      '网页',
    ]);
    expect(kLeekosCategoryToggles.map((t) => t.id).toSet().length, 7);
  });

  test('悬浮形态/大小解析：非法值回默认', () {
    expect(LeekosFloatShape.parse('ball'), LeekosFloatShape.ball);
    expect(LeekosFloatShape.parse('xxx'), LeekosFloatShape.window);
    expect(LeekosFloatShape.parse(null), LeekosFloatShape.window);
    expect(LeekosFloatSize.parse('large'), LeekosFloatSize.large);
    expect(LeekosFloatSize.parse('xxx'), LeekosFloatSize.medium);
    expect(LeekosFloatSize.parse(null), LeekosFloatSize.medium);
  });

  test('播放内核：EXO/MPV/MDK 可用，IJK 未接入且有原因', () {
    expect(kLeekosKernelAvailability.length, 4);
    final ijk = kLeekosKernelAvailability.last;
    expect(ijk.id, 'ijk');
    expect(ijk.available, isFalse);
    expect(ijk.unavailableReason, contains('未接入'));
    expect(
      kLeekosKernelAvailability
          .where((k) => k.available)
          .map((k) => k.id)
          .toList(),
      ['exo', 'mpv', 'mdk'],
    );
  });

  test('发现页四段与网页平台格', () {
    expect(kLeekosDiscoverSections, [
      '点播·热门推荐',
      '直播·我的频道',
      '本地·最近添加',
      '网页·收藏夹',
    ]);
    expect(
      kLeekosWebPlatforms.map((p) => p.name).toList(),
      containsAll(['Youtube', 'Bilibili', '爱奇艺', '芒果TV', 'CCTV']),
    );
    for (final platform in kLeekosWebPlatforms) {
      expect(platform.url, startsWith('https://'));
    }
  });

  test('底栏服务页签 id 为 service', () {
    expect(kLeekosServiceNavId, 'service');
  });
}
