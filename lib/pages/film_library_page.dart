/// LeekOS 片库页（fanqie-leekos-1280）：复刻视频片库页。
///
/// 顶签：热播 / 片库 / Top250 / 榜单 / 片单。
///
/// 数据口径（不编造榜单内容）：
/// - 片库 tab：7 张类型大卡（喜剧 / 动作 / 爱情 / 科幻 / 动画 /
///   悬疑 / 惊悚，副标题“豆瓣官方榜单·查看完整名单”，右侧三张海报
///   拼图为样式占位、非真实海报），点按进现有 [SearchPage] 按类型词搜索；
/// - 热播 / Top250 / 榜单 / 片单：壳内没有独立的热播榜 / Top250 /
///   片单数据集，接现有榜单页 [RankPage]（真实榜单接口
///   ApiClient.rankCatalog / rankBoard），各 tab 写明数据来源；
///   Top250 明确写清“榜单接口未区分 Top250，不编造排名”。
library;

import 'package:flutter/material.dart';

import '../services/leekos_structure.dart';
import 'rank_page.dart';
import 'search_page.dart';

/// 片库页：顶签 + 各 tab 内容。
class FilmLibraryPage extends StatelessWidget {
  const FilmLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: kLeekosFilmLibraryTabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('片库'),
          bottom: TabBar(
            isScrollable: true,
            tabs: [for (final tab in kLeekosFilmLibraryTabs) Tab(text: tab)],
          ),
        ),
        body: TabBarView(
          children: [
            _HotTab(),
            const _GenreTab(),
            _RankTab(
              title: 'Top250',
              note:
                  'Top250 暂未接通独立数据源：现有榜单接口未区分 Top250 榜单，'
                  '这里不编造 Top250 排名，先复用榜单页的真实榜单数据。',
            ),
            _RankTab(
              title: '榜单',
              note:
                  '数据来源：现有榜单页（RankPage），走真实榜单接口 '
                  'ApiClient.rankCatalog / rankBoard。',
            ),
            _RankTab(title: '片单', note: '片单暂未接通独立数据源：壳内暂无片单集合，先复用榜单页的真实榜单数据。'),
          ],
        ),
      ),
    );
  }
}

void _openRankPage(BuildContext context) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const RankPage()),
  );
}

void _openSearchPage(BuildContext context, {String? query}) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => SearchPage(initialQuery: query)),
  );
}

/// 热播 tab：热播榜无独立数据源，热门推荐见首页点播 feed；
/// 给出现有榜单与搜索两个真实入口。
class _HotTab extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return _NoteTab(
      note:
          '热播榜暂未接通独立数据源：热门推荐在首页点播 feed 里实时出，'
          '这里不另造一份热播榜。',
      actions: [
        FilledButton(
          onPressed: () => _openRankPage(context),
          child: const Text('打开榜单'),
        ),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: () => _openSearchPage(context),
          child: const Text('打开搜索·看热搜'),
        ),
      ],
    );
  }
}

/// Top250 / 榜单 / 片单 tab：来源说明 + 打开真实榜单页。
class _RankTab extends StatelessWidget {
  const _RankTab({required this.title, required this.note});

  final String title;
  final String note;

  @override
  Widget build(BuildContext context) {
    return _NoteTab(
      note: note,
      actions: [
        FilledButton(
          onPressed: () => _openRankPage(context),
          child: Text('打开$title榜单'),
        ),
      ],
    );
  }
}

class _NoteTab extends StatelessWidget {
  const _NoteTab({required this.note, required this.actions});

  final String note;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: const Color(0xFF1E1445),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              note,
              style: const TextStyle(
                fontSize: 14,
                height: 1.6,
                color: Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Wrap(children: actions),
      ],
    );
  }
}

/// 片库 tab：7 张类型大卡，点按进现有搜索按类型词搜。
class _GenreTab extends StatelessWidget {
  const _GenreTab();

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: kLeekosFilmGenres.length,
      itemBuilder: (context, index) {
        final genre = kLeekosFilmGenres[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _GenreCard(genre: genre),
        );
      },
    );
  }
}

class _GenreCard extends StatelessWidget {
  const _GenreCard({required this.genre});

  final LeekosFilmGenre genre;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF1E1445),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSearchPage(context, query: genre.label),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      genre.label,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      genre.subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white60,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '点按按类型搜索',
                      style: TextStyle(fontSize: 11, color: Colors.white38),
                    ),
                  ],
                ),
              ),
              // 右侧三张海报拼图：样式占位（渐变块 + 胶片图标），
              // 不是真实海报，不冒充任何影片封面。
              Row(
                children: [
                  for (var i = 0; i < 3; i++)
                    Padding(
                      padding: EdgeInsets.only(left: i == 0 ? 0 : 6),
                      child: Container(
                        width: 44,
                        height: 64,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.lerp(
                                const Color(0xFF6C4CF1),
                                const Color(0xFF2A1B5E),
                                i / 2,
                              )!,
                              const Color(0xFF141021),
                            ],
                          ),
                        ),
                        child: const Icon(
                          Icons.movie_outlined,
                          size: 20,
                          color: Colors.white38,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
