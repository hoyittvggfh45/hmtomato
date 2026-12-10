/// 刷剧模式纯逻辑（移植自鸿蒙 DS `lib/pages/detail/binge_mode.dart`，
///
/// DS 原版是 GetX + PlayerKernel 形态（`BingeMode.enter` 经内核视图的
/// `onEnterBingeRequest` 进全屏续体）；视界没有 PlayerKernel/DetailController，
/// 播放会话是 [InlineVideoPlayback]、宿主是 [SeriesDetailPage]，所以这里只
/// 移植**纯判定/文案**部分，进出与播放全部由 [ShuajuPage] 经既有会话实现。
/// 本文件不碰播放器、不碰网络、不读任何单例：所有函数都可直接单测。
library;

/// 剥掉集名里的 HTML 标签（DS 用 `stripNameHtml`，视界没有同款工具，
/// 这里只做最小实现：去标签 + 去首尾空白）。
String _stripTags(String raw) => raw.replaceAll(RegExp(r'<[^>]*>'), '').trim();

String _normalizeEpisodeName(String raw) => _stripTags(raw);

final _episodeTitleRe = RegExp(r'第\s*\d+\s*[集话]');

/// 顶栏集数标题（DS §4.7）：集名本身带「第N集/第N话」就直接用，否则回退
/// 序号（1 起）。不猜其它命名形态——源给的集名就是最权威的展示文案。
String shuajuEpisodeTitle(String episodeName, int index) {
  final name = _normalizeEpisodeName(episodeName);
  if (_episodeTitleRe.hasMatch(name)) return name;
  return '第${index + 1}集';
}

/// 备注归一化：剥标签 + 去空白（含全角空格）+ 全角数字转半角。
String _normalizeRemarks(String raw) {
  final buf = StringBuffer();
  for (final rune in _stripTags(raw).runes) {
    if (rune == 0x20 || rune == 0x09 || rune == 0x3000) continue;
    if (rune >= 0xFF10 && rune <= 0xFF19) {
      buf.writeCharCode(rune - 0xFF10 + 0x30);
      continue;
    }
    buf.writeCharCode(rune);
  }
  return buf.toString();
}

final _finishedRe = RegExp(r'已?完结');
final _fullCountRe = RegExp(r'全(\d+)集');

/// 完结判定（DS §4.7）：只认备注——含「完结」，或「全N集」且 N ≥ 总集数。
/// 备注没写就**不显示**（不靠集数多寡推测）。
bool shuajuIsFinished(String remarks, int total) {
  final r = _normalizeRemarks(remarks);
  if (r.isEmpty) return false;
  if (_finishedRe.hasMatch(r)) return true;
  final m = _fullCountRe.firstMatch(r);
  if (m == null) return false;
  final n = int.tryParse(m.group(1) ?? '');
  return n != null && total > 0 && n >= total;
}

/// 底部副行（DS §4.4）：第N集 · 全M集 [· 已完结] [· 线路名]——缺项不留空分隔符。
String shuajuSubtitle({
  required int episodeNumber,
  required int total,
  required String lineName,
  required int lineCount,
  required String remarks,
}) {
  final parts = <String>['第$episodeNumber集'];
  if (total > 0) parts.add('全$total集');
  if (shuajuIsFinished(remarks, total)) parts.add('已完结');
  if (lineCount > 1 && lineName.isNotEmpty) parts.add(lineName);
  return parts.join(' · ');
}

/// 选集胶囊文案（DS §4.1）：选集 · 已完结 · 全N集。
String shuajuEpisodesLabel({required bool finished, required int total}) {
  final parts = <String>['选集'];
  if (finished) parts.add('已完结');
  if (total > 0) parts.add('全$total集');
  return parts.join(' · ');
}

/// 右上角集数计数（截图里的 `1/109`）：当前集/总集数，1 起。
String shuajuCounter(int currentIndex, int total) =>
    '${currentIndex + 1}/$total';

/// 入口可见（DS `bingeEntryAllowed` 的视界口径）：影视区内联播放链
/// 完整（有目录、有可播集、取流口在）才出「刷剧」按钮。短剧/小说/
/// 漫画/听书不走这条路（它们没有内联播放器 + 站取流链）。
bool shuajuEntryAllowed({
  required bool inlinePlayback,
  required bool hasContentLoader,
  required bool hasEpisodes,
  required bool hasPlayable,
}) => inlinePlayback && hasContentLoader && hasEpisodes && hasPlayable;

/// 下一条可播集下标：从 [current] 往后找第一条未禁用的；没有返回 null。
/// 播完自动连播与上滑切集共用（禁用集直接跳过，不进取流、不报错）。
int? shuajuNextIndex(
  int current,
  int total, {
  bool Function(int index)? isDisabled,
}) {
  for (var i = current + 1; i < total; i++) {
    if (isDisabled == null || !isDisabled(i)) return i;
  }
  return null;
}

/// 上一条可播集下标：从 [current] 往前找第一条未禁用的；没有返回 null。
int? shuajuPrevIndex(int current, {bool Function(int index)? isDisabled}) {
  for (var i = current - 1; i >= 0; i--) {
    if (isDisabled == null || !isDisabled(i)) return i;
  }
  return null;
}

/// 竖滑切集方向（DS：上滑下一集、下滑上一集）：
/// 返回 +1 = 下一集、-1 = 上一集、0 = 位移/速度都不够，不切。
/// [dy] 是手指竖向位移（上滑为负），[velocity] 是竖向速度（px/s，上滑为负）。
int shuajuSwipeStep({
  required double dy,
  required double velocity,
  double minDistance = 60,
  double minVelocity = 250,
}) {
  if (dy <= -minDistance || velocity <= -minVelocity) return 1;
  if (dy >= minDistance || velocity >= minVelocity) return -1;
  return 0;
}
