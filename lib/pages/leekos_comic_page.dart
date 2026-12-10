/// LeekOS 漫画页（fanqie-leekos-1280）：复刻视频漫画页的顶栏结构。
///
/// 顶栏：当前站点选择器（横向站名片）+ 分类胶囊（横向分类片）+ 二级
/// 标签行（本站分类的第二级分类，无二级时不画）；下方两列大图卡由
/// 现有 [SiteBrowsePage] 按站出作品网格（不另写一份取数/点按逻辑）。
///
/// 数据口径：站点表走现有阅读区站表
/// [readingZoneSiteEntries]（漫画区，含“多源合并”默认项）；分类走
/// 选中站的 [DramaSiteContentClient.categories]；无站 / 无分类 /
/// 取数失败都显示空态，不编造站名与分类。选“多源合并”时无单站可
/// 下钻，显示空态请选具体站点。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/cultivation.dart';
import '../services/drama_site_content.dart';
import '../services/drama_sites.dart';
import '../services/reading_zone_sites.dart';
import '../services/source_registry.dart';
import '../services/zone_source_gate.dart';
import '../widgets/site_grid_dialog.dart';
import 'site_browse_page.dart';

typedef LeekosComicSiteLoader = Future<List<SiteGridEntry>> Function();
typedef LeekosComicCategoryLoader =
    Future<List<DramaSiteCategory>> Function(String siteId);

Future<List<SiteGridEntry>> _defaultComicSites() async {
  try {
    await SourceRegistry.instance.load();
    await CultivationService.instance.ensureInitialized();
  } catch (_) {
    // 取数失败时按空表走空态，不挡页。
  }
  return readingZoneSiteEntries(
    ReadingZone.comic,
    SourceRegistry.instance.custom,
    CultivationService.instance.snapshot.totalXp,
  );
}

Future<List<DramaSiteCategory>> _defaultComicCategories(String siteId) async {
  if (siteId == readingZoneMergedSiteId) {
    return const <DramaSiteCategory>[];
  }
  final client = await SourceRegistry.instance.clientFor(siteId);
  if (client == null) return const <DramaSiteCategory>[];
  return client.categories();
}

/// 漫画页：站点选择器 + 分类胶囊 + 站内作品网格。
class LeekosComicPage extends StatefulWidget {
  const LeekosComicPage({
    super.key,
    this.siteLoader,
    this.categoryLoader,
    this.browseClient,
  });

  /// 测试注入；缺省走真实站表与真实站分类。
  final LeekosComicSiteLoader? siteLoader;
  final LeekosComicCategoryLoader? categoryLoader;

  /// 测试注入的站内浏览客户端，直通 [SiteBrowsePage.client]；
  /// 缺省走登记表取客户端。
  final DramaSiteContentClient? browseClient;

  @override
  State<LeekosComicPage> createState() => _LeekosComicPageState();
}

class _LeekosComicPageState extends State<LeekosComicPage> {
  List<SiteGridEntry> _sites = const [];
  List<DramaSiteCategory> _categories = const [];
  String? _siteId;
  String? _categoryId;
  bool _loadingSites = true;
  bool _loadingCategories = false;
  String? _siteError;
  String? _categoryError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSites());
  }

  Future<void> _loadSites() async {
    try {
      final sites = await (widget.siteLoader ?? _defaultComicSites)();
      if (!mounted) return;
      setState(() {
        _sites = sites;
        _loadingSites = false;
      });
      if (sites.isNotEmpty) {
        await _selectSite(sites.first.id);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingSites = false;
        _siteError = e.toString();
      });
    }
  }

  Future<void> _selectSite(String siteId) async {
    setState(() {
      _siteId = siteId;
      _categoryId = null;
      _categories = const [];
      _loadingCategories = true;
      _categoryError = null;
    });
    try {
      final categories =
          await (widget.categoryLoader ?? _defaultComicCategories)(siteId);
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _loadingCategories = false;
        if (categories.isNotEmpty) _categoryId = categories.first.id;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCategories = false;
        _categoryError = e.toString();
      });
    }
  }

  SiteGridEntry? get _selectedSite {
    for (final site in _sites) {
      if (site.id == _siteId) return site;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('漫画')),
      body: Column(
        children: [
          // 站点选择器：当前站点横向站名片。
          SizedBox(
            height: 48,
            child: _loadingSites
                ? const Center(child: CircularProgressIndicator())
                : _siteError != null
                ? Center(child: Text('站点表拉取失败：$_siteError'))
                : _sites.isEmpty
                ? const Center(child: Text('暂无漫画站源。'))
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _sites.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final site = _sites[index];
                      final selected = site.id == _siteId;
                      return ChoiceChip(
                        label: Text(site.name),
                        selected: selected,
                        onSelected: (_) => unawaited(_selectSite(site.id)),
                      );
                    },
                  ),
          ),
          // 分类胶囊：选中站的一级分类。
          SizedBox(
            height: 44,
            child: _loadingCategories
                ? const Center(child: CircularProgressIndicator())
                : _categoryError != null
                ? Center(child: Text('分类拉取失败：$_categoryError'))
                : _categories.isEmpty
                ? Center(
                    child: Text(
                      _siteId == readingZoneMergedSiteId
                          ? '多源合并下无单站分类，请选具体站点。'
                          : '本站暂无分类。',
                      style: const TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _categories.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final category = _categories[index];
                      final selected = category.id == _categoryId;
                      return ChoiceChip(
                        label: Text(category.displayName),
                        selected: selected,
                        onSelected: (_) =>
                            setState(() => _categoryId = category.id),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _selectedSite == null
                ? const Center(child: Text('暂无漫画站源。'))
                : _selectedSite!.id == readingZoneMergedSiteId
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: Text(
                        '当前为“多源合并”，请在上方选一个具体漫画站后浏览作品。',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : _categoryId == null
                ? const Center(child: Text('本站暂无分类。'))
                : SiteBrowsePage(
                    key: ValueKey('${_selectedSite!.id}|$_categoryId'),
                    siteId: _selectedSite!.id,
                    siteName: _selectedSite!.name,
                    client: widget.browseClient,
                    initialCategoryId: _categoryId,
                  ),
          ),
        ],
      ),
    );
  }
}
