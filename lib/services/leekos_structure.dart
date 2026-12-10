/// LeekOS 1.0.0 视频结构复刻（fanqie-leekos-1280）：纯模型层。
///
/// 来源：76 秒逐帧拆解（572x1280，/tmp/leek_frames/f001-f076.jpg）。
/// 本文件只放纯 Dart 定义（分组导航、服务中心卡片、片库类型卡、
/// 分类开关、悬浮形态/大小、播放内核扩展），不依赖 Flutter、不读
/// 盘、不碰鉴权（lib/auth/）。原生实现，不搬对方代码。
library;

/// 服务中心卡片的目标路由 id：调用方按 id 分发到现有页或空态页，
/// 不在这里硬编码 Widget，避免模型层依赖页面层。
class LeekosServiceCard {
  const LeekosServiceCard({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.targetId,
    required this.available,
    this.pendingReason = '',
  });

  /// 卡片 id（同时是排序持久化的键）。
  final String id;

  final String title;
  final String subtitle;

  /// 路由目标 id（见 [kLeekosServiceTargets] 说明）。
  final String targetId;

  /// false = 壳内暂无对应功能，点按进空态页写明“待接入”，不假装有功能。
  final bool available;

  /// [available] 为 false 时的待接入原因（空态页原样展示）。
  final String pendingReason;

  @override
  bool operator ==(Object other) =>
      other is LeekosServiceCard &&
      other.id == id &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.targetId == targetId &&
      other.available == available &&
      other.pendingReason == pendingReason;

  @override
  int get hashCode =>
      Object.hash(id, title, subtitle, targetId, available, pendingReason);
}

/// 服务中心 8 卡（视频第 5x 秒服务中心页，两列大卡，顺序照视频）：
/// TMDB / 下载服务 / 工具箱 / 素材服务 / 弹幕服务 / 云服务 /
/// 本地服务 / 源管理。
const List<LeekosServiceCard> kLeekosServiceCards = <LeekosServiceCard>[
  LeekosServiceCard(
    id: 'tmdb',
    title: 'TMDB',
    subtitle: 'TMDB 元数据查询与匹配',
    targetId: 'tmdb',
    available: true,
  ),
  LeekosServiceCard(
    id: 'download',
    title: '下载服务',
    subtitle: '下载任务管理',
    targetId: 'download',
    available: true,
  ),
  LeekosServiceCard(
    id: 'toolbox',
    title: '工具箱',
    subtitle: '生活服务百宝箱小工具',
    targetId: 'toolbox',
    available: false,
    pendingReason: '工具箱待接入：壳内暂无生活服务小工具集合，未接任何功能。',
  ),
  LeekosServiceCard(
    id: 'material',
    title: '素材服务',
    subtitle: '文案 / 图片 / 视频 / 音频素材',
    targetId: 'material',
    available: false,
    pendingReason: '素材服务待接入：壳内暂无文案 / 图片 / 视频 / 音频素材库。',
  ),
  LeekosServiceCard(
    id: 'danmaku',
    title: '弹幕服务',
    subtitle: '弹幕安装 / 添加 / 启动 / 设置',
    targetId: 'danmaku',
    available: false,
    pendingReason: '弹幕服务待接入：壳内暂无弹幕安装与弹幕源管理。',
  ),
  LeekosServiceCard(
    id: 'cloud',
    title: '云服务',
    subtitle: 'WebDAV / 115 等云盘',
    targetId: 'cloud',
    available: true,
  ),
  LeekosServiceCard(
    id: 'local',
    title: '本地服务',
    subtitle: 'Node / PHP / T4 服务管理',
    targetId: 'local',
    available: true,
  ),
  LeekosServiceCard(
    id: 'source',
    title: '源管理',
    subtitle: '站源 / 书源管理',
    targetId: 'source',
    available: true,
  ),
];

/// 服务中心卡片 id 全集（默认顺序与 [kLeekosServiceCards] 一致）。
const List<String> kLeekosServiceCardIds = <String>[
  'tmdb',
  'download',
  'toolbox',
  'material',
  'danmaku',
  'cloud',
  'local',
  'source',
];

LeekosServiceCard? leekosServiceCardById(String id) {
  for (final card in kLeekosServiceCards) {
    if (card.id == id) return card;
  }
  return null;
}

/// 服务中心卡片顺序规整（纯函数，可单测）：未知 id 丢弃，缺失的
/// 默认卡按默认相对顺序补到末尾；无存量即默认顺序。
List<String> resolveLeekosServiceOrder(List<String>? storedOrder) {
  if (storedOrder == null) return List<String>.of(kLeekosServiceCardIds);
  final known = kLeekosServiceCardIds.toSet();
  final order = <String>[];
  for (final id in storedOrder) {
    if (known.contains(id) && !order.contains(id)) order.add(id);
  }
  for (final id in kLeekosServiceCardIds) {
    if (!order.contains(id)) order.add(id);
  }
  return order;
}

/// 片库类型大卡（视频片库页：喜剧 / 动作 / 爱情 / 科幻 / 动画 /
/// 悬疑 / 惊悚，副标题统一“豆瓣官方榜单·查看完整名单”）。
class LeekosFilmGenre {
  const LeekosFilmGenre({
    required this.id,
    required this.label,
    this.subtitle = '豆瓣官方榜单·查看完整名单',
  });

  final String id;
  final String label;
  final String subtitle;
}

const List<LeekosFilmGenre> kLeekosFilmGenres = <LeekosFilmGenre>[
  LeekosFilmGenre(id: 'comedy', label: '喜剧片'),
  LeekosFilmGenre(id: 'action', label: '动作片'),
  LeekosFilmGenre(id: 'romance', label: '爱情片'),
  LeekosFilmGenre(id: 'scifi', label: '科幻片'),
  LeekosFilmGenre(id: 'animation', label: '动画片'),
  LeekosFilmGenre(id: 'suspense', label: '悬疑片'),
  LeekosFilmGenre(id: 'thriller', label: '惊悚片'),
];

/// 片库顶签（视频片库页）：热播 / 片库 / Top250 / 榜单 / 片单。
const List<String> kLeekosFilmLibraryTabs = <String>[
  '热播',
  '片库',
  'Top250',
  '榜单',
  '片单',
];

/// 播放设置页的分类开关（视频播放设置页，七项，供首页分组显隐用）。
class LeekosCategoryToggle {
  const LeekosCategoryToggle({required this.id, required this.label});

  final String id;
  final String label;
}

const List<LeekosCategoryToggle> kLeekosCategoryToggles =
    <LeekosCategoryToggle>[
      LeekosCategoryToggle(id: 'video', label: '点播'),
      LeekosCategoryToggle(id: 'live', label: '直播'),
      LeekosCategoryToggle(id: 'drama', label: '短剧'),
      LeekosCategoryToggle(id: 'music', label: '音乐'),
      LeekosCategoryToggle(id: 'novel', label: '小说'),
      LeekosCategoryToggle(id: 'comic', label: '漫画'),
      LeekosCategoryToggle(id: 'web', label: '网页'),
    ];

/// 悬浮窗形态（视频播放设置页“形态和大小”）：悬浮窗 / 悬浮球。
enum LeekosFloatShape {
  window('window', '悬浮窗'),
  ball('ball', '悬浮球');

  const LeekosFloatShape(this.id, this.label);

  final String id;
  final String label;

  static LeekosFloatShape parse(String? value) =>
      LeekosFloatShape.values.firstWhere(
        (shape) => shape.id == value,
        orElse: () => LeekosFloatShape.window,
      );
}

/// 悬浮窗大小三档（视频播放设置页“形态和大小”，改动立即生效）。
enum LeekosFloatSize {
  small('small', '小'),
  medium('medium', '中'),
  large('large', '大');

  const LeekosFloatSize(this.id, this.label);

  final String id;
  final String label;

  static LeekosFloatSize parse(String? value) =>
      LeekosFloatSize.values.firstWhere(
        (size) => size.id == value,
        orElse: () => LeekosFloatSize.medium,
      );
}

/// 播放内核扩展定义（视频播放设置页只列 EXO/MPV/MDK/IJK 四核；
/// 壳内只有 EXO/MPV/MDK，见 lib/services/player_kernel.dart）。
class LeekosKernelAvailability {
  const LeekosKernelAvailability({
    required this.id,
    required this.label,
    required this.available,
    this.unavailableReason = '',
  });

  final String id;
  final String label;
  final bool available;

  /// [available] 为 false 时的原因（播放设置页原样展示，不可选）。
  final String unavailableReason;
}

/// 四核可用性：EXO/MPV/MDK 可用；IJK 未接入——壳内无 ijkplayer
/// 依赖与原生通道，不可选中、不假装有。
const List<LeekosKernelAvailability> kLeekosKernelAvailability =
    <LeekosKernelAvailability>[
      LeekosKernelAvailability(id: 'exo', label: 'EXO', available: true),
      LeekosKernelAvailability(id: 'mpv', label: 'MPV', available: true),
      LeekosKernelAvailability(id: 'mdk', label: 'MDK', available: true),
      LeekosKernelAvailability(
        id: 'ijk',
        label: 'IJK',
        available: false,
        unavailableReason: '未接入：壳内无 IJK 播放器实现（无 ijkplayer 依赖与原生通道），不可选。',
      ),
    ];

/// 发现页四段（视频发现页）：点播·热门推荐 / 直播·我的频道 /
/// 本地·最近添加 / 网页·收藏夹。
const List<String> kLeekosDiscoverSections = <String>[
  '点播·热门推荐',
  '直播·我的频道',
  '本地·最近添加',
  '网页·收藏夹',
];

/// 发现页网页收藏夹平台格（视频第 3x 秒，图标格，无用户收藏数据时
/// 只作平台入口展示，不编造成员收藏）。
const List<({String name, String url})> kLeekosWebPlatforms =
    <({String name, String url})>[
      (name: 'Youtube', url: 'https://www.youtube.com'),
      (name: 'Bilibili', url: 'https://www.bilibili.com'),
      (name: '爱奇艺', url: 'https://www.iqiyi.com'),
      (name: '腾讯视频', url: 'https://v.qq.com'),
      (name: '芒果TV', url: 'https://www.mgtv.com'),
      (name: 'CCTV', url: 'https://www.cctv.com'),
      (name: '西瓜视频', url: 'https://www.ixigua.com'),
      (name: '咪咕视频', url: 'https://www.miguvideo.com'),
      (name: '央视频', url: 'https://www.yangshipin.cn'),
    ];

/// 底栏新增“服务”页签 id（进服务中心页）。
const String kLeekosServiceNavId = 'service';
