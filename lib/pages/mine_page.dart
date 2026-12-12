import 'dart:async';

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../models/reading_stats.dart';
import '../services/book_open_preferences.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/mine/mine_entries.dart';
import '../widgets/mine/mine_heatmap.dart';
import '../widgets/mine/plugin_market_xp.dart';
import '../widgets/mine/rainbow_gear_button.dart';
import '../widgets/mine/mine_summary.dart';
import '../widgets/mine/mine_top_books.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'detail_page.dart';
import 'hongguo_login_page.dart';
import 'settings_page.dart';

/// 我的：修仙档案卡下面内嵌插件市场（鸿蒙市场的观感：搜索 + 分类 +
/// 卡片网格 + 已装列表，装完直接进站点表；原凡人那套折叠插件管理
/// 已下线），再往下是阅读统计（今日阅读已挪到读得最多下面、入口列
/// 表上面，内容不变）、热力图、读得最多，最后是离线缓存 /
/// 备份与导入 / 数据库导入。应用设置在标题栏齿轮。
///
/// 统计来自本地阅读历史与实测阅读时长；页面在 tab 隐藏或被不透明路由盖住
/// 时不跟着存储刷新，下次可见时一次追上。
class MinePage extends StatefulWidget {
  const MinePage({super.key});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  ReadingStats _stats = ReadingStats.empty;
  bool _loading = true;
  late final Listenable _historyChanges;
  late final Listenable _readTimeChanges;
  Timer? _reloadTimer;
  bool _visible = false;
  bool _storeDirty = true;

  @override
  void initState() {
    super.initState();
    _historyChanges = LibraryStore.instance.historyListenable
      ..addListener(_scheduleStoreReload);
    _readTimeChanges = LibraryStore.instance.readTimeListenable
      ..addListener(_scheduleStoreReload);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasVisible = _visible;
    _visible = TickerMode.valuesOf(context).enabled;
    if (!_visible) {
      _reloadTimer?.cancel();
      _reloadTimer = null;
    } else if (!wasVisible || _storeDirty) {
      _reloadFromStore();
    }
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    _historyChanges.removeListener(_scheduleStoreReload);
    _readTimeChanges.removeListener(_scheduleStoreReload);
    super.dispose();
  }

  void _scheduleStoreReload() {
    _storeDirty = true;
    _reloadTimer?.cancel();
    _reloadTimer = null;
    if (!_visible) return;
    _reloadTimer = Timer(const Duration(milliseconds: 250), _reloadFromStore);
  }

  void _reloadFromStore() {
    if (!mounted || !_visible) return;
    _reloadTimer?.cancel();
    _reloadTimer = null;
    _storeDirty = false;
    final store = LibraryStore.instance;
    final history = store.historySnapshot();
    final stats = ReadingStats.from(
      history: history,
      readTime: store.readTimeSnapshot(),
      readTimeKinds: store.readTimeKindSnapshot(),
    );
    setState(() {
      _stats = stats;
      _loading = false;
    });
  }

  void _openEntry(Map<String, dynamic> entry) {
    openBookDetail(
      context,
      MediaItem(
        id: historyContentId(entry),
        title: '${entry['title'] ?? ''}',
        cover: '${entry['cover'] ?? ''}',
        author: '${entry['author'] ?? ''}',
        badge: '',
        ep: '',
        kind: '${entry['kind'] ?? 'book'}',
        seriesId: entry['seriesId']?.toString(),
        episodeId: entry['episodeId']?.toString(),
      ),
      entry: BookOpenEntry.shelf,
    );
  }

  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(DateTime.now());
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('我的'),
        centerTitle: false,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        foregroundColor: moyiInkNow,
        actions: [
          // 设置齿轮旋转发光七彩祥云圈：默认原始主题浅底下
          // 白齿轮撞色看不见（2026-12-12 用户报障），深盘垫底
          // + 七彩光圈，任何背景都看得见。
          RainbowGearButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const MoyiPageBackground(
              child: Center(child: CircularProgressIndicator()),
            )
          : MoyiPageBackground(
              child: ListView(
                padding: EdgeInsets.only(bottom: homeBottomClearance(context)),
                children: [
                  const HongguoAccountTile(),
                  const SizedBox(height: 8),
                  const PluginMarketSection(key: Key('mine-plugin-section')),
                  MineHeatmap(stats: _stats, today: today),
                  MineTopBooks(rank: _stats.rank, onOpen: _openEntry),
                  MineSummary(stats: _stats, today: today),
                  const MineEntries(),
                ],
              ),
            ),
    );
  }
}
