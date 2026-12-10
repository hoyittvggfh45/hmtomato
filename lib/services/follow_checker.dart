import '../actress/actress_onewk_web.dart' show OnewkFetch, onewkDefaultFetch;
import '../actress/javdb_api.dart'
    show javdbParseActorWorksHtml, javdbWebMirrors;
import 'follow_stats.dart';
import 'follow_store.dart' show FollowChecker;

/// 追番查新器接站源（B-B4）。
///
/// [FollowStore.checker] 的站源实现：女优类关注走 JavDB 网页
/// 搜索取当前作品列表（番号/详情 id 作稳定 id，首查只建基线不
/// 误报，之后新增进未读——见 [FollowTarget.applyCheck]）；
///
/// * 关注自带 `domain` + `path` 时（手动关注绑了站源）直接取
///   该页解析作品卡；
/// * 否则按显示名搜 JavDB 镜像（`search?q=名&f=all`），逐个
///   镜像试到有结果为止；
/// * 其余 7 类关注暂无绑定站源、或全部镜像都拉不到作品卡时
///   走降级（不更新基线、不计未读、不报错，下一轮到期再查）。
///
/// 抓取失败一律按降级处理，不抛错（[FollowStore.checkDue] 本
/// 身也兜底，但查新器自己先守住口径）。
FollowChecker buildSiteFollowChecker({
  OnewkFetch? fetch,
  List<String>? javdbMirrors,
}) {
  final fetchPage = fetch ?? onewkDefaultFetch;
  final mirrors = javdbMirrors ?? javdbWebMirrors;
  return (FollowTarget target) async {
    try {
      // 手动关注绑了站源页：直接取该页。
      if (target.domain.isNotEmpty && target.path.isNotEmpty) {
        final url = target.path.startsWith('http')
            ? target.path
            : 'https://${target.domain}${target.path.startsWith('/') ? target.path : '/${target.path}'}';
        final items = _itemsFromHtml(await fetchPage(url));
        if (items.isEmpty) return FollowCheckOutcome.degraded;
        return FollowCheckOutcome(status: FollowCheckStatus.ok, items: items);
      }
      if (target.kind != FollowKind.actress) {
        return FollowCheckOutcome.degraded;
      }
      final query = Uri.encodeQueryComponent(target.displayName.trim());
      if (query.isEmpty) return FollowCheckOutcome.degraded;
      for (final mirror in mirrors) {
        final url = '$mirror/search?q=$query&f=all';
        final html = await fetchPage(url);
        final items = _itemsFromHtml(html);
        if (items.isNotEmpty) {
          return FollowCheckOutcome(status: FollowCheckStatus.ok, items: items);
        }
      }
      return FollowCheckOutcome.degraded;
    } catch (_) {
      return FollowCheckOutcome.degraded;
    }
  };
}

/// JavDB 作品卡解析 → 查新条目：详情 id 优先（换镜像也稳定），
/// 没有 id 时用番号（同一部作品在不同镜像的 id 可能漂移，番号
/// 才是跨镜像稳定键）。
List<FollowCheckItem> _itemsFromHtml(String html) {
  final seen = <String>{};
  final items = <FollowCheckItem>[];
  for (final movie in javdbParseActorWorksHtml(html)) {
    final id = movie.id.trim().isNotEmpty ? movie.id.trim() : movie.number.trim();
    if (id.isEmpty || !seen.add(id)) continue;
    items.add(FollowCheckItem(id: id, title: movie.title));
  }
  return items;
}
