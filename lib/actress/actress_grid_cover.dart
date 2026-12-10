import '../services/shell_proxy_url.dart'
    show splitHikerPicSuffix, unwrapShellProxyUrl;
import 'actress_models.dart' show canonicalAvCodeKey, isMagnetHashText;

/// 演员库网格封面归一（纯模块，无 Flutter 依赖，可单测）。
///
/// 背景（2026-12-10 定根）：`高清中字字幕` 全类 4,539 行
/// `pic_url` 全空——库里就没有封面，不是加载失败。网格层
/// 补封面只走两条确定性路：库封面归一后直用；空则从 hersav
/// 播放地址零请求派生（`v.hersav.me/<hash>/<hash>.m3u8` →
/// `v.hersav.me/images/av/<hash>.jpg`）；仍空的行由网格页
/// 按番号走既有 [MagnetEnrichService] 队列补全（本地→JavDB），
/// 本模块只负责挑码，不发任何网络请求。

/// who's 老域名（显示层读时改写，不写库）。
const _legacyWhosHost = 'v-proxy.imgcaches.cc';

/// who's 现用域名。
const _currentWhosHost = 'v.hersav.me';

/// hersav 播放地址里的 32 位 hex hash（播
/// `https://v.hersav.me/<hash>/<hash>.m3u8`）。
final _hersavHashRe = RegExp(r'v\.hersav\.me/([0-9a-fA-F]{32})/');

/// 归一一条封面地址：去空白 → 解 `127.0.0.1` 代理包 →
/// 剥海阔图片后缀（`@Referer=` 等进 headers 回传）→
/// `//` 补 `https:` → 老域名读时改写现域名 → 非 http(s)
/// 回空串。headers 只有后缀/代理包里带了请求头时才非空，
/// 调用方须把它传给图片组件（Referer 在里面）。
({String url, Map<String, String> headers}) normalizeGridCover(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return (url: '', headers: const {});
  if (text.contains(r'\/')) text = text.replaceAll(r'\/', '/').trim();

  final headers = <String, String>{};
  final unwrapped = unwrapShellProxyUrl(text);
  if (unwrapped != null) {
    text = unwrapped.url;
    headers.addAll(unwrapped.headers);
  }
  final split = splitHikerPicSuffix(text);
  text = split.url;
  headers.addAll(split.headers);
  if (text.isEmpty) return (url: '', headers: const {});
  if (text.startsWith('//')) text = 'https:$text';

  final uri = Uri.tryParse(text);
  if (uri == null) return (url: '', headers: const {});
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return (url: '', headers: const {});
  }
  if (uri.host == _legacyWhosHost) {
    text = text.replaceFirst('://$_legacyWhosHost', '://$_currentWhosHost');
  }
  return (url: text, headers: headers);
}

/// 从播放地址派生 hersav 封面：`v.hersav.me/<32 位 hex>/`
/// 提取 hash → `https://v.hersav.me/images/av/<hash>.jpg`。
/// 磁力链接、短 hash、非 hersav 地址一律回 null（不猜）。
String? hersavCoverForPlayUrl(String? playUrl) {
  final text = playUrl?.trim() ?? '';
  if (text.isEmpty) return null;
  final match = _hersavHashRe.firstMatch(text);
  if (match == null) return null;
  final hash = match.group(1)!.toLowerCase();
  return 'https://v.hersav.me/images/av/$hash.jpg';
}

/// 网格封面取值：库封面（归一后）优先，空则 hersav 派生，
/// 再空回 `''`。只返回地址串——后缀里的请求头在数据层
/// 没有落处，卡片层对同一地址再跑一次 [normalizeGridCover]
/// 取头（见 `AvWorkCard`）。
String resolveGridCover({required String dbCover, String playUrl = ''}) {
  final normalized = normalizeGridCover(dbCover);
  if (normalized.url.isNotEmpty) return normalized.url;
  return hersavCoverForPlayUrl(playUrl) ?? '';
}

/// 挑码用的一行输入：调用方先把展示番号提好（与卡片同款
/// `magnetCardDisplayCode` / `actressCodeOfDrama` 口径），
/// 本模块只做空封面过滤与去重，不从标题里再提番号。
typedef GridCoverRow = ({String cover, String code, String title});

/// 从一页里挑封面空且能提出展示番号的行：跳过有图行、
/// 无番号行、番号是磁力哈希串的行；按原序去重（同一番号
/// 只留一次），上限 [cap]（默认 30）。返回展示番号串，
/// 调用方逐个喂 `MagnetEnrichService.enqueueCode`。
List<String> coverlessGridCodes(Iterable<GridCoverRow> rows, {int cap = 30}) {
  final out = <String>[];
  final seen = <String>{};
  for (final row in rows) {
    if (out.length >= cap) break;
    if (row.cover.trim().isNotEmpty) continue;
    final code = row.code.trim();
    if (code.isEmpty || isMagnetHashText(code)) continue;
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(code);
  }
  return out;
}
