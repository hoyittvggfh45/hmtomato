/// LeekOS 发现页（fanqie-leekos-1280）：复刻视频发现页的四段聚合。
///
/// - 点播·热门推荐：真实热搜（[ApiClient.hotSearch]，词 + 热度值 +
///   角标），点按进现有 [SearchPage] 按词搜索；拉不到显示空态，不编造；
/// - 直播·我的频道：真实直播源频道（[LiveSources] 默认源的频道表，
///   频道号 + 台名），点按进现有 [LivePage]；拉不到显示空态；
/// - 本地·最近添加：书架最近入架记录（[ShelfStore]，按入架时间倒序
///   取 6 条；本地文件最近添加无独立数据源，口径写明）；无记录显示空态；
/// - 网页·收藏夹：壳内暂无网页收藏存储，平台格只作平台入口展示，
///   点按明示“待接入”；另给“打开网页解析”进现有 [WebScrapePage]。
///   不编造用户收藏。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/search_discovery.dart';
import '../services/api_client.dart';
import '../services/leekos_structure.dart';
import '../services/live_sources.dart';
import '../services/shelf_store.dart';
import '../widgets/leekos_floating_demo.dart';
import 'library_page.dart';
import 'live_page.dart';
import 'search_page.dart';
import 'web_scrape_page.dart';

typedef LeekosHotLoader = Future<HotSearch> Function();
typedef LeekosLiveLoader = Future<List<LiveChannel>> Function();
typedef LeekosLocalLoader = Future<List<ShelfRecord>> Function();

Future<List<ShelfRecord>> _defaultLocalRecords() async {
  final store = ShelfStore.instance;
  if (!store.isReady) return const <ShelfRecord>[];
  final records = [...store.records()]
    ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
  return records.take(6).toList();
}

/// 发现页：四段聚合 + 悬浮小窗演示入口。
class LeekosDiscoverPage extends StatefulWidget {
  const LeekosDiscoverPage({
    super.key,
    this.hotLoader,
    this.liveLoader,
    this.localLoader,
  });

  /// 测试注入；缺省走真实取数（见各段说明）。
  final LeekosHotLoader? hotLoader;
  final LeekosLiveLoader? liveLoader;
  final LeekosLocalLoader? localLoader;

  @override
  State<LeekosDiscoverPage> createState() => _LeekosDiscoverPageState();
}

class _LeekosDiscoverPageState extends State<LeekosDiscoverPage> {
  final LeekosFloatingDemoController _demoController =
      LeekosFloatingDemoController();

  @override
  void dispose() {
    _demoController.dispose();
    super.dispose();
  }

  LeekosHotLoader get _hotLoader =>
      widget.hotLoader ?? () => ApiClient.instance.hotSearch();
  LeekosLiveLoader get _liveLoader =>
      widget.liveLoader ??
      () => LiveSources.loadBuiltinListChannels(LiveSources.defaultSource);
  LeekosLocalLoader get _localLoader =>
      widget.localLoader ?? _defaultLocalRecords;

  @override
  Widget build(BuildContext context) {
    return LeekosFloatingDemoHost(
      controller: _demoController,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('发现'),
          actions: [
            IconButton(
              icon: const Icon(Icons.picture_in_picture_alt_outlined),
              tooltip: '悬浮小窗演示',
              onPressed: () => unawaited(_demoController.requestShow(context)),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _SectionHeader('点播·热门推荐'),
            _HotSection(loader: _hotLoader),
            _SectionHeader('直播·我的频道'),
            _LiveSection(loader: _liveLoader),
            _SectionHeader('本地·最近添加'),
            const Text(
              '数据来源：书架最近入架记录（本地文件最近添加无独立数据源）。',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const SizedBox(height: 8),
            _LocalSection(loader: _localLoader),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const LibraryPage()),
                ),
                child: const Text('打开书架'),
              ),
            ),
            _SectionHeader('网页·收藏夹'),
            const Text(
              '壳内暂无网页收藏存储：平台格只作入口展示，不编造收藏；点按平台明示待接入。',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const SizedBox(height: 8),
            _WebSection(),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const WebScrapePage(),
                  ),
                ),
                child: const Text('打开网页解析'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _EmptyNote extends StatelessWidget {
  const _EmptyNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1445),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(color: Colors.white70)),
    );
  }
}

/// 热门推荐：横向热搜词卡（词 + 热度值 / 角标）。
class _HotSection extends StatelessWidget {
  const _HotSection({required this.loader});

  final LeekosHotLoader loader;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<HotSearch>(
      future: loader(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 96,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return const _EmptyNote('热搜拉取失败，请稍后重试。');
        }
        final entries = snapshot.data?.entries ?? const <HotSearchEntry>[];
        if (entries.isEmpty) return const _EmptyNote('暂无热搜数据。');
        return SizedBox(
          height: 96,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: entries.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final entry = entries[index];
              return InkWell(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => SearchPage(initialQuery: entry.title),
                  ),
                ),
                child: Container(
                  width: 150,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1445),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        [
                          if (entry.badge.isNotEmpty) entry.badge,
                          if (entry.hotValue.isNotEmpty) entry.hotValue,
                        ].join(' · '),
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white54,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// 直播频道：横向台标卡（频道号 + 台名，首字色块当台标，不伪造台标图）。
class _LiveSection extends StatelessWidget {
  const _LiveSection({required this.loader});

  final LeekosLiveLoader loader;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<LiveChannel>>(
      future: loader(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 104,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return const _EmptyNote('直播频道拉取失败，请稍后重试。');
        }
        final channels = snapshot.data ?? const <LiveChannel>[];
        if (channels.isEmpty) return const _EmptyNote('暂无直播频道。');
        final shown = channels.take(8).toList();
        return SizedBox(
          height: 104,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final channel = shown[index];
              final title = channel.title;
              return InkWell(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const LivePage()),
                ),
                child: Container(
                  width: 110,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1445),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor: const Color(0xFF6C4CF1),
                        child: Text(
                          title.isEmpty ? '?' : title.substring(0, 1),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        channel.number.isEmpty ? '' : channel.number,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white54,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// 本地最近添加：书架最近入架横向卡（封面 + 标题）。
class _LocalSection extends StatelessWidget {
  const _LocalSection({required this.loader});

  final LeekosLocalLoader loader;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ShelfRecord>>(
      future: loader(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 120,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return const _EmptyNote('最近添加读取失败，请稍后重试。');
        }
        final records = snapshot.data ?? const <ShelfRecord>[];
        if (records.isEmpty) return const _EmptyNote('暂无最近添加：书架还是空的。');
        return SizedBox(
          height: 120,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: records.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final item = records[index].item;
              return Container(
                width: 150,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1445),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    _CoverThumb(cover: item.cover),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            item.title.isEmpty ? '（无标题）' : item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            item.kind.isEmpty ? '' : item.kind,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _CoverThumb extends StatelessWidget {
  const _CoverThumb({required this.cover});

  final String cover;

  @override
  Widget build(BuildContext context) {
    if (cover.isEmpty) {
      return Container(
        width: 44,
        height: 64,
        decoration: BoxDecoration(
          color: Colors.white12,
          borderRadius: BorderRadius.circular(6),
        ),
        child: const Icon(Icons.image_outlined, color: Colors.white38),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        cover,
        width: 44,
        height: 64,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: 44,
          height: 64,
          color: Colors.white12,
          child: const Icon(Icons.broken_image_outlined, color: Colors.white38),
        ),
      ),
    );
  }
}

/// 网页收藏夹：平台入口格（展示用，点按明示待接入）。
class _WebSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1,
      ),
      itemCount: kLeekosWebPlatforms.length,
      itemBuilder: (context, index) {
        final platform = kLeekosWebPlatforms[index];
        return InkWell(
          onTap: () => ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${platform.name}直达页待接入：网页收藏夹未接通。')),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF1E1445),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Text(
                platform.name,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.white),
              ),
            ),
          ),
        );
      },
    );
  }
}
