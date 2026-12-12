import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

import '../services/drama_site_content.dart';
import '../widgets/site_grid_dialog.dart';
import 'haikuo_clipboard.dart';
import 'haikuo_cloud6.dart';
import 'haikuo_codec.dart';
import 'haikuo_export.dart';
import 'haikuo_program.dart';
import 'haikuo_runner_page.dart';
import 'haikuo_site_client.dart';
import 'hghubx_site_client.dart';
import 'haikuo_store.dart';

/// 番茄侧海阔站接线（2026-12-05 海阔移植一期）：
///
/// 海阔不建独立区域——规则仓库就是核心里的一个站源仓库，海阔站
/// 以普通条目形态进影视区站点列表的「插件区」，与 idj 插件站
/// 共用一个区（条目 id 带 `hiker:` 前缀作类型标记，点击走运行页、
/// 长按走卸载/分享，与插件站各走各路、互不干扰）。
///
/// 本文件集中放：共用仓库实例、条目映射、打开运行页、长按卸载、
/// 长按分享（编口令）、剪切板口令检测弹窗。

/// 全 App 共用一份海阔规则仓库（文件落盘存储，多实例同文件，
/// 用一份只是省去重复装载）。
final HaikuoStore haikuoStore = HaikuoStore();

/// 海阔站在站点列表里的 id 前缀（类型标记）。
const String hikerSiteIdPrefix = 'hiker:';

/// 海阔站名同步缓存：选站弹窗/条目组表时顺手填，供当前站名
/// 这类同步取值点（首页影视站名、影视页站名片）读——仓库是
/// 异步的，同步点读不到时回落空，不编名。
final Map<String, String> _hikerSiteNameCache = {};

String? hikerSiteNameSync(String? siteId) =>
    siteId == null ? null : _hikerSiteNameCache[siteId];

String hikerSiteIdOf(HaikuoProgram program) =>
    '$hikerSiteIdPrefix${program.id}';

bool isHikerSiteId(String? id) =>
    id != null && id.startsWith(hikerSiteIdPrefix);

String hikerProgramIdOf(String siteId) =>
    siteId.substring(hikerSiteIdPrefix.length);

/// 海阔站 → 插件区条目（组沿影视区插件站老口径进「视频」组）。
Future<List<SiteGridEntry>> hikerPluginZoneEntries({HaikuoStore? store}) async {
  final s = store ?? haikuoStore;
  // 内置规则播种（2026-12-12 定根：ensureBuiltinRules 零调用方、
  // 资产缺失，内置规则从不落库）：进插件区先播种一次（版本标记
  // 挡重复），失败吞掉不拖垮列表。
  await s.ensureBuiltinRules();
  final programs = await s.list();
  for (final program in programs) {
    _hikerSiteNameCache[hikerSiteIdOf(program)] = program.name;
  }
  return [
    for (final program in programs)
      (
        id: hikerSiteIdOf(program),
        name: program.name,
        zone: SiteGridZone.plugin,
        group: SiteGridGroup.video,
      ),
  ];
}

Future<HaikuoProgram?> hikerProgramForSiteId(
  String siteId, {
  HaikuoStore? store,
}) async {
  if (!isHikerSiteId(siteId)) return null;
  final targetId = hikerProgramIdOf(siteId);
  final programs = await (store ?? haikuoStore).list();
  for (final program in programs) {
    if (program.id == targetId) return program;
  }
  return null;
}

/// 长按卸载：真删仓库里该条规则（programs.json 落盘删除，重启
/// 不复活）。删完回 true；条目本就不存在回 false。
Future<bool> uninstallHikerSite(String siteId, {HaikuoStore? store}) async {
  final s = store ?? haikuoStore;
  final program = await hikerProgramForSiteId(siteId, store: s);
  if (program == null) return false;
  await s.remove(program.id);
  return true;
}

/// 批量卸载（2026-12-06 用户令：站点列表弹窗批量选择，海阔站与
/// 导入站同一套「一键删除／卸载」）。一次读库、一次落盘，重启不
/// 复活。返回真正删掉的规则条数。
Future<int> uninstallHikerSites(
  Iterable<String> siteIds, {
  HaikuoStore? store,
}) async {
  final s = store ?? haikuoStore;
  final programIds = <String>{};
  for (final siteId in siteIds) {
    if (!isHikerSiteId(siteId)) continue;
    programIds.add(hikerProgramIdOf(siteId));
  }
  if (programIds.isEmpty) return 0;
  return s.removeMany(programIds);
}

/// 长按分享：把该条规则编成海阔官方口令（导入链认的同一种
/// ￥ 口令）。条目不存在回 null。
Future<String?> hikerShareCodeForSite(
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null) return null;
  return HaikuoCodec.buildShareCode(program);
}

/// 长按分享（官方短口令版，2026-12-08 用户令）：官方 App 分享出来
/// 的是**云剪贴板短码**，不是几百字的 ￥ 长口令——
///
/// ```
/// 云6oooole/xxxxxx/cocmel73udir3ubr
/// 小程序：看看鸭
/// ```
///
/// 所以这里照同一形态走：先把规则的 ￥ 口令文本真上传到云剪贴板 6
/// （[uploadCloud6ShareCode]，与官方同一个服务端），再把返回的短码
/// 拼成上面两行。上传失败（离线 / 服务端抽风）回落到本地 ￥ 长口令，
/// 分享不因此断掉，只是变长。
///
/// [upload] 仅供测试注入假传输，默认走真上传。
Future<HikerShareCode?> hikerCloudShareCodeForSite(
  String siteId, {
  HaikuoStore? store,
  Future<HaikuoCloud6Upload> Function(String content)? upload,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null) return null;
  final content = HaikuoCodec.buildShareCode(program);
  try {
    final uploaded = await (upload ?? uploadCloud6ShareCode)(content);
    return HikerShareCode(
      text: buildCloud6ShareText(
        path: uploaded.path,
        password: uploaded.password,
        title: program.name,
      ),
      shortForm: true,
    );
  } catch (_) {
    // 上传不通就退回长口令：能导就行，不让用户空手。
    return HikerShareCode(text: content, shortForm: false);
  }
}

/// 分享结果：口令文本 + 是不是官方那种云短码（决定提示怎么说）。
class HikerShareCode {
  const HikerShareCode({required this.text, required this.shortForm});

  final String text;
  final bool shortForm;
}

/// 导出单条海阔规则文件（2026-12-07 用户令：要官方那种分享和导出）。
///
/// 写 `.json` → 调系统分享面板 → 回一句给用户看的实话：
/// 面板调起来了说「已导出并调起分享」，调不起来就只说「已导出到哪」，
/// 绝不把「文件写好了」说成「已经发出去了」。
Future<String?> exportHikerRuleFile(
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null) return null;
  final service = const HaikuoExportService();
  try {
    final file = await service.writeRuleFile(program);
    final shared = await service.shareFile(file, title: program.name);
    return shared
        ? '已导出「${program.name}」，并调起了系统分享'
        : '已导出到：${file.path}';
  } catch (error) {
    return '导出失败：$error';
  }
}

/// 批量导出海阔规则：一个 zip，里面一条一个 `.json`，另附 manifest。
Future<String?> exportHikerRulesZip(List<String> siteIds) async {
  final programs = <HaikuoProgram>[];
  for (final id in siteIds) {
    final program = await hikerProgramForSiteId(id);
    if (program != null) programs.add(program);
  }
  if (programs.isEmpty) return null;
  final service = const HaikuoExportService();
  try {
    final file = await service.writeRulesZip(programs);
    final shared = await service.shareFile(file, title: '海阔规则导出');
    return shared
        ? '已导出 ${programs.length} 条规则，并调起了系统分享'
        : '已导出 ${programs.length} 条规则到：${file.path}';
  } catch (error) {
    return '导出失败：$error';
  }
}


/// 点开海阔站运行页（规则作者排版的 WebView 页）。
/// 三期零回落起选站路径不再走这里：任何形态的规则站都走当前
/// 站路（分类/网格/详情/播放全壳原生）。本函数只保留给运行页
/// 组件本身的存量入口，不作选站分流。

Future<void> openHikerSite(
  BuildContext context,
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null || !context.mounted) return;
  if (program.ruleType == 'hghubX') {
    final reason = hghubxShellBlockReason(program);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(reason ?? '这是 HGhubX 格式的规则，壳内暂不支持运行，先给你收在扩展区里'),
      ),
    );
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => HaikuoRunnerPage(program: program)),
  );
}

// ---------------------------------------------------------------------------
// 三期：壳内一体化接线（规则站点 = 普通站点，零回落）
// ---------------------------------------------------------------------------

/// 按站点 id 建壳站点客户端（登记表 `hiker:` 分支与测试共用）：
/// 规则不存在才回 null；任何形态都出客户端走壳原生面。
/// 经典规则与 HGhubX 规则回各自的客户端，同为
/// [DramaSiteContentClient]。
Future<DramaSiteContentClient?> haikuoClientForSiteId(
  String siteId, {
  HaikuoStore? store,
  HaikuoEvalFn? evalFn,
}) async {
  if (!isHikerSiteId(siteId)) return null;
  return haikuoClientForProgramId(
    hikerProgramIdOf(siteId),
    store: store ?? haikuoStore,
    evalFn: evalFn,
  );
}

/// 全部海阔站 id：当前站回落校正的合法集要用（海阔站不在登记
/// 表里，不补这份名单，已保存的海阔当前站会在冷启/回落校正时
/// 被误判为野 id 换掉）。三期起全部规则站都是壳内站。
Future<List<String>> hikerShellSiteIds({HaikuoStore? store}) async {
  final programs = await (store ?? haikuoStore).list();
  return [for (final program in programs) hikerSiteIdOf(program)];
}

/// 保存过的站点 id 是不是海阔壳内站（冷启恢复当前站时用）：
/// 仓库里有这个程序就是。
Future<bool> isHikerShellSiteId(String? siteId, {HaikuoStore? store}) async {
  if (!isHikerSiteId(siteId)) return false;
  return await hikerProgramForSiteId(siteId!, store: store) != null;
}

/// 剪贴板检测正在跑（含弹窗已打开）：全局监听与页面触发点
/// 共用这把锁，同一时刻只许一处在查/在弹，不叠窗。
bool _haikuoClipboardPromptBusy = false;

/// 剪贴板口令检测入口（护栏一：同一内容只弹一次，靠摘要存取；
/// 护栏二：App 自己复制的口令不回弹，复制点先调
/// [markHaikuoSelfCopiedText] 落摘要；护栏三：候选解出的规则
/// 全部已在仓库里时不弹）。
///
/// 触发点（二期放宽为全局）：App 前台监听
/// [HaikuoClipboardMonitor]（回前台＋冷启首帧，任意页面都弹）
/// 为主，影视区站点列表打开时与影视页回前台的旧触发点保留，
/// 三路共用摘要去重与在飞锁，不会重复弹。安卓只允许前台读
/// 剪贴板，本函数也只在前台被调用。
///
/// 返回 true 表示本次有新站导入成功。
Future<bool> maybePromptHaikuoClipboardImport(
  BuildContext context, {
  HaikuoStore? store,
  HaikuoClipboardSeenStore? seenStore,
  bool autoImport = true,
}) async {
  if (_haikuoClipboardPromptBusy) return false;
  _haikuoClipboardPromptBusy = true;
  try {
    return await _maybePromptHaikuoClipboardImportInner(
      context,
      store: store,
      seenStore: seenStore,
      autoImport: autoImport,
    );
  } finally {
    _haikuoClipboardPromptBusy = false;
  }
}

/// 全局剪贴板监听（二期）：App 回到前台（以及冷启首帧）就查
/// 一次剪贴板，不绑任何页面——用户停在哪个界面，检测到新口令
/// 都经导航键的上下文弹窗。页面级旧触发点保留作冗余，三路
/// 共用 [maybePromptHaikuoClipboardImport] 的在飞锁与摘要
/// 去重，不叠弹、不重弹。
class HaikuoClipboardMonitor with WidgetsBindingObserver {
  HaikuoClipboardMonitor._();

  static final HaikuoClipboardMonitor instance = HaikuoClipboardMonitor._();

  BuildContext? Function()? _contextProvider;
  HaikuoStore? _storeOverride;
  HaikuoClipboardSeenStore? _seenStoreOverride;
  bool _installed = false;
  bool _autoImport = true;
  bool _checking = false;
  DateTime? _lastCheckAt;

  /// 挂监听：[contextProvider] 给弹窗用的上下文（主 App 传
  /// 导航键的 currentContext）。重复调只更新提供者，不重复挂。
  /// store / seenStore 仅测试注入用，生产走默认全局件。
  void install({
    required BuildContext? Function() contextProvider,
    HaikuoStore? store,
    HaikuoClipboardSeenStore? seenStore,
    bool autoImport = true,
  }) {
    _contextProvider = contextProvider;
    _storeOverride = store;
    _seenStoreOverride = seenStore;
    _autoImport = autoImport;
    if (_installed) return;
    _installed = true;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (_checking) return;
    final now = DateTime.now();
    final last = _lastCheckAt;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _lastCheckAt = now;
    _checking = true;
    try {
      final context = _contextProvider?.call();
      if (context == null || !context.mounted) return;
      await maybePromptHaikuoClipboardImport(
        context,
        store: _storeOverride,
        seenStore: _seenStoreOverride,
        autoImport: _autoImport,
      );
    } catch (_) {
      // 全局监听的查错不许冒泡打断前台页面：摘要去重保证下次
      // 回前台还会再查。
    } finally {
      _checking = false;
    }
  }
}

Future<bool> _maybePromptHaikuoClipboardImportInner(
  BuildContext context, {
  HaikuoStore? store,
  HaikuoClipboardSeenStore? seenStore,
  bool autoImport = true,
}) async {
  final seen = seenStore ?? SharedPrefsHaikuoClipboardSeenStore();
  String? text;
  try {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    text = data?.text;
  } catch (_) {
    return false;
  }
  if (text == null || text.trim().isEmpty) return false;
  final candidates = HaikuoClipboardScan.extract(text);
  final digest = HaikuoClipboardScan.digestOf(text);
  if (await seen.readDigest() == digest) return false;
  // 先落摘要：无论导入与否、含取消，本内容都不再重复弹。
  await seen.writeDigest(digest);
  if (candidates.isEmpty) return false;
  // 护栏三：候选能离线解出的规则全部已在仓库里（同一批规则换
  // 了文本形态再来）→ 不弹。解不出（云口令/链接等要联网的）
  // 按未导入处理，照常弹。判断只用仓库的同步快照
  // （HaikuoStore.lastKnownPrograms）：冷会话还没读过库时快照
  // 为空，跳过本护栏照常弹——不为它现读盘阻塞弹窗（真 IO 在
  // 假时钟测试区里等不到、生产里也没必要让用户等读盘）；真
  // 导入时有同名替换兜底，不会堆出重复条目。
  final guardStore = store ?? haikuoStore;
  final knownPrograms = guardStore.lastKnownPrograms;
  if (knownPrograms != null) {
    var allImported = true;
    for (final candidate in candidates) {
      if (!await haikuoCandidateAlreadyImported(
        candidate.text,
        () async => knownPrograms,
      )) {
        allImported = false;
        break;
      }
    }
    if (allImported) return false;
  }
  if (!context.mounted) return false;

  List<HaikuoClipboardCandidate> chosen;
  if (autoImport) {
    // 自动导入（用户 2026-12-07 定）：查到就导，不再弹「是否立即导入」。
    // 能进这条链的只有 Scan 认得出的口令形态（￥ 口令 / rule:// /
    // base64:// / 海阔深链 / 云口令短码 / 规则 JSON），普通复制不触发；
    // 同一份内容由摘要去重，不会反复导；能离线解出的规则已在仓库里时
    // 上面那道护栏已经挡掉了。多条一并导，结果用一条短提示回执。
    chosen = candidates;
  } else if (candidates.length == 1) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-confirm'),
        title: const Text(
          '温馨提示',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        content: Text(
          '剪贴板检测到小程序规则「${candidates.first.label}」，是否立即导入？',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-ok'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('立即导入'),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    chosen = candidates;
  } else {
    final picked = await showDialog<List<HaikuoClipboardCandidate>>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-list'),
        title: const Text(
          '检测到多条小程序规则',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        // 批量不设上限：条目再多也全列，列表自己滚动，
        // 不靠砍条数解决呈现。字色走 XP 壳层文字环境（弹窗
        // 配色批口径），不写死浅色。
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final candidate in candidates)
                  ListTile(
                    key: ValueKey(
                      'hiker-clipboard-item-${candidate.text.hashCode}',
                    ),
                    title: Text(
                      candidate.label,
                      style: const TextStyle(fontSize: 14),
                    ),
                    trailing: Icon(
                      Icons.download,
                      color: XpPalette.iconAccent,
                      size: 18,
                    ),
                    onTap: () => Navigator.pop(dialogContext, [candidate]),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-list-cancel'),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-list-all'),
            onPressed: () => Navigator.pop(dialogContext, candidates),
            child: const Text('全部导入'),
          ),
        ],
      ),
    );
    if (picked == null || picked.isEmpty) return false;
    chosen = picked;
  }
  if (!context.mounted) return false;

  final s = store ?? haikuoStore;
  final report = await importHaikuoCandidates(s, chosen, origin: '剪贴板');
  final imported = report.importedPrograms.length;
  if (!context.mounted) return imported > 0;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (chosen.length == 1) {
    // 单条老路：成功短提示（替换提示按同名口径带上）、失败直报原因。
    if (report.failures.isNotEmpty) {
      messenger?.showSnackBar(
        SnackBar(content: Text(report.failures.first.failure!)),
      );
    } else if (imported > 0) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            '${autoImport ? '已自动导入' : '已导入'} $imported 个海阔站，在站点列表「扩展区」里'
            '${report.replacedNames.isEmpty ? '' : '；已替换同名规则 ${report.replacedNames.join('、')}'}',
          ),
        ),
      );
    }
  } else {
    // 多条：中文汇总（成功逐条列名、失败列名＋原因）。
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          autoImport ? '自动导入结果：${report.summaryText}' : report.summaryText,
        ),
        duration: const Duration(seconds: 6),
      ),
    );
  }
  return imported > 0;
}
