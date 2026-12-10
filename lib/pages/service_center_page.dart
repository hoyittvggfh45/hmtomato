/// LeekOS 服务中心页（fanqie-leekos-1280）：复刻视频服务中心页。
///
/// 标题 + 副标题“运行时、下载、云端与工具，长按卡片可拖动排序”，
/// 8 卡两列网格，长按拖动排序并持久化（[LeekosServiceOrderPrefs]）。
///
/// 路由（只接现有页，假装不了的功能进空态页）：
/// - TMDB → [LeekosTmdbInfoPage]（壳内无独立 TMDB 查询页，补全逻辑
///   在详情页，见 [TmdbDetailFillService]；说明页写明这一点 + 搜片入口）
/// - 下载服务 → 现有 [CachedDramasPage]（下载任务管理）
/// - 云服务 → 现有 [CloudDriveScreen]（WebDAV / 115 等云盘）
/// - 本地服务 → 现有 [LocalLibraryPage]
/// - 源管理 → 现有 [SourceManagementPage]
/// - 工具箱 / 素材服务 / 弹幕服务 → [LeekosPendingPage]（待接入，不假装有功能）
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../cloud_drive/cloud_drive_screen.dart';
import '../services/leekos_service_order.dart';
import '../services/leekos_structure.dart';
import '../widgets/leekos_floating_demo.dart';
import 'cached_dramas_page.dart';
import 'film_library_page.dart';
import 'leekos_comic_page.dart';
import 'leekos_discover_page.dart';
import 'local_library_page.dart';
import 'search_page.dart';
import 'source_management_page.dart';

/// 卡片 id → 图标（Material 图标，与模型层解耦）。
IconData leekosServiceCardIcon(String id) => switch (id) {
  'tmdb' => Icons.movie_filter_outlined,
  'download' => Icons.download_outlined,
  'toolbox' => Icons.build_outlined,
  'material' => Icons.perm_media_outlined,
  'danmaku' => Icons.closed_caption_outlined,
  'cloud' => Icons.cloud_outlined,
  'local' => Icons.storage_outlined,
  'source' => Icons.list_alt_outlined,
  _ => Icons.grid_view_outlined,
};

/// 服务中心页：底栏“服务”页签的本体。
class ServiceCenterPage extends StatefulWidget {
  const ServiceCenterPage({super.key, this.orderPrefs});

  /// 测试注入的顺序偏好；缺省新建（读盘规整）。
  final LeekosServiceOrderPrefs? orderPrefs;

  @override
  State<ServiceCenterPage> createState() => _ServiceCenterPageState();
}

class _ServiceCenterPageState extends State<ServiceCenterPage> {
  late final LeekosServiceOrderPrefs _orderPrefs =
      widget.orderPrefs ?? LeekosServiceOrderPrefs();
  final LeekosFloatingDemoController _demoController =
      LeekosFloatingDemoController();

  @override
  void initState() {
    super.initState();
    unawaited(_orderPrefs.load());
    _orderPrefs.addListener(_onOrderChanged);
  }

  @override
  void dispose() {
    _orderPrefs.removeListener(_onOrderChanged);
    _demoController.dispose();
    super.dispose();
  }

  void _onOrderChanged() {
    if (mounted) setState(() {});
  }

  void _openCard(LeekosServiceCard card) {
    final Widget page;
    switch (card.targetId) {
      case 'tmdb':
        page = const LeekosTmdbInfoPage();
      case 'download':
        page = const CachedDramasPage();
      case 'cloud':
        page = const CloudDriveScreen();
      case 'local':
        page = const LocalLibraryPage();
      case 'source':
        page = const SourceManagementPage();
      default:
        page = LeekosPendingPage(
          title: card.title,
          reason: card.pendingReason.isEmpty
              ? '${card.title}待接入。'
              : card.pendingReason,
        );
    }
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final order = _orderPrefs.order;
    final cards = <LeekosServiceCard>[
      for (final id in order) ?leekosServiceCardById(id),
    ];
    return LeekosFloatingDemoHost(
      controller: _demoController,
      child: Scaffold(
        appBar: AppBar(title: const Text('服务中心')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            const Text(
              '运行时、下载、云端与工具，长按卡片可拖动排序',
              style: TextStyle(fontSize: 13, color: Colors.white70),
            ),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 1.6,
              ),
              itemCount: cards.length,
              itemBuilder: (context, index) {
                final card = cards[index];
                return DragTarget<String>(
                  onAcceptWithDetails: (details) {
                    final dragged = details.data;
                    final targetIndex = _orderPrefs.order.indexOf(card.id);
                    unawaited(_orderPrefs.move(dragged, targetIndex));
                  },
                  builder: (context, candidate, rejected) {
                    final hovering = candidate.isNotEmpty;
                    return LongPressDraggable<String>(
                      data: card.id,
                      feedback: Material(
                        elevation: 8,
                        borderRadius: BorderRadius.circular(16),
                        child: SizedBox(
                          width: 160,
                          height: 100,
                          child: _ServiceCardBody(card: card),
                        ),
                      ),
                      childWhenDragging: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white24),
                        ),
                      ),
                      child: _ServiceCardBody(
                        card: card,
                        hovering: hovering,
                        onTap: () => _openCard(card),
                      ),
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 24),
            const Text(
              '内容页',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            _ContentEntry(
              icon: Icons.explore_outlined,
              title: '发现',
              subtitle: '热门推荐 / 直播频道 / 本地最近添加 / 网页收藏夹',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const LeekosDiscoverPage(),
                ),
              ),
            ),
            _ContentEntry(
              icon: Icons.local_movies_outlined,
              title: '片库',
              subtitle: '热播 / 片库 / Top250 / 榜单 / 片单',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const FilmLibraryPage(),
                ),
              ),
            ),
            _ContentEntry(
              icon: Icons.menu_book_outlined,
              title: '漫画',
              subtitle: '站点选择器 + 分类胶囊 + 作品列表',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const LeekosComicPage(),
                ),
              ),
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              icon: const Icon(Icons.picture_in_picture_alt_outlined),
              label: const Text('悬浮小窗演示'),
              onPressed: () => unawaited(_demoController.requestShow(context)),
            ),
            const SizedBox(height: 8),
            const Text(
              '应用外悬浮需系统悬浮窗权限；未授予时只开应用内演示窗，并会明确提示。',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ],
        ),
      ),
    );
  }
}

class _ServiceCardBody extends StatelessWidget {
  const _ServiceCardBody({
    required this.card,
    this.hovering = false,
    this.onTap,
  });

  final LeekosServiceCard card;
  final bool hovering;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: hovering ? const Color(0xFF2A1B5E) : const Color(0xFF1E1445),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    leekosServiceCardIcon(card.id),
                    size: 26,
                    color: Colors.white,
                  ),
                  const Spacer(),
                  if (!card.available)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        color: Colors.white12,
                      ),
                      child: const Text(
                        '待接入',
                        style: TextStyle(fontSize: 10, color: Colors.white70),
                      ),
                    ),
                ],
              ),
              const Spacer(),
              Text(
                card.title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                card.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: Colors.white60),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContentEntry extends StatelessWidget {
  const _ContentEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF1E1445),
      child: ListTile(
        leading: Icon(icon, color: Colors.white),
        title: Text(title, style: const TextStyle(color: Colors.white)),
        subtitle: Text(
          subtitle,
          style: const TextStyle(color: Colors.white60, fontSize: 12),
        ),
        trailing: const Icon(Icons.chevron_right, color: Colors.white54),
        onTap: onTap,
      ),
    );
  }
}

/// 待接入空态页：只写明“待接入 + 原因”，不假装有功能。
class LeekosPendingPage extends StatelessWidget {
  const LeekosPendingPage({
    super.key,
    required this.title,
    required this.reason,
  });

  final String title;
  final String reason;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.construction_outlined,
                size: 48,
                color: Colors.white54,
              ),
              const SizedBox(height: 16),
              Text(
                '$title待接入',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                reason,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// TMDB 说明页：壳内无独立 TMDB 查询页，补全逻辑在详情页
///（[TmdbDetailFillService] 按片名/番号自动匹配评分、阵容、集剧照；
/// 成人内容不走 TMDB；内置公用 Key 轮换兜底，自填优先）。
class LeekosTmdbInfoPage extends StatelessWidget {
  const LeekosTmdbInfoPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TMDB 元数据')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'TMDB 补全已接入详情页：打开影片详情时按片名/番号自动匹配评分、阵容与集剧照；成人内容不走 TMDB。内置公用 Key 轮换兜底，自填优先。',
            style: TextStyle(fontSize: 14, height: 1.6),
          ),
          const SizedBox(height: 8),
          const Text(
            '本卡没有独立的 TMDB 查询页：查询与匹配发生在详情页内，不另设查询入口。',
            style: TextStyle(fontSize: 13, color: Colors.white70, height: 1.6),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const SearchPage()),
            ),
            child: const Text('去搜索影片'),
          ),
        ],
      ),
    );
  }
}
