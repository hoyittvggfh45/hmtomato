import 'dart:io';

import 'package:flutter/services.dart';

import '../actress/actress_db_import.dart';
import '../actress/actress_db_source.dart';
import '../actress/import_job_service.dart';
import 'idj_plugin_store.dart';
import 'local_file_import.dart';
import 'site_library.dart';
import 'source_registry.dart';
import 'sql_text_stream.dart' show importFailureZh;

/// 外部打开导入分流（导入核查第二卷）：用户在电报/文件管理器里
/// 点开站源文件、选本 App 打开时，原生层（ExternalIntakePlugin，
/// 通道 fqapp/external_intake）保留原始文件名把文件交到这里。
/// 本服务只做一件事——**分流**：按扩展名＋文件头把文件送进现行
/// 各条导入链落账，不新造第二套账：
/// - 文本类（py/js/json/html/xbpq…）→ [LocalFileImportService]
///   （与站源管理页批量导入同一条链：判型、登记、汇总同口径）；
/// - .idjplugin → 登记表持有的 [IdjPluginStore.installBundleBytes]
///   （与插件区本地安装同一条链）；
/// - .sql/.db/.gz（或文件头就是 SQLite/gzip）→ 统一导入分发
///   [UnifiedImportDispatch]，由 [ImportJobService] 驱动（与
///   数据库管理页「选其他文件」同一条链：认库＋分段导入）；
/// - 本地 .jar → 本树 jar 桥只认网址导入（登记表 addJarImport
///   只收 http 地址），这里给中文说明请用户走站源管理填地址，
///   不硬塞（第一卷登记的后续项）；
/// - 文本链认不出的内容 → 保留原名＋中文报错（importFailureZh
///   清洗），不改名、不露英文原文。

/// 外部文件分流到的现行导入链。
enum ExternalIntakeRoute {
  /// 文本类：走批量导入链按扩展名＋内容嗅探判型落账。
  text,

  /// .idjplugin 插件包：走插件商店安装链。
  idjPlugin,

  /// 已下架的 .webox.enc 插件包：不再安装，直接给中文说明。
  removedEnc,

  /// 数据库文件：走统一导入认库分发链。
  library,

  /// 本地 .jar：现行链只收网址，给中文说明、不落账。
  localJar,
}

/// 分流判定（纯函数，单测钉住）：先看扩展名——idjplugin、jar、
/// sql/db/gz 各归其路；扩展名不在表里时再看文件头，SQLite 魔数
/// 或 gzip 魔数直接归数据库链（改了后缀的库文件也能进对路）；
/// 其余一律交文本链判型（文本链自己有内容嗅探与中文报错）。
ExternalIntakeRoute routeExternalIntakeFile(
  String name, {
  List<int> head = const [],
}) {
  final lowerName = name.toLowerCase();
  final ext = lowerName.contains('.') ? lowerName.split('.').last : '';
  if (ext == 'idjplugin') return ExternalIntakeRoute.idjPlugin;
  if (lowerName.endsWith('.webox.enc') || lowerName.endsWith('.enc')) {
    return ExternalIntakeRoute.removedEnc;
  }
  if (ext == 'jar') return ExternalIntakeRoute.localJar;
  if (ext == 'sql' || ext == 'db' || ext == 'gz') {
    return ExternalIntakeRoute.library;
  }
  if (_looksLikeLibraryBytes(head)) return ExternalIntakeRoute.library;
  return ExternalIntakeRoute.text;
}

/// 文件头是不是数据库链的东西：gzip 魔数 1F 8B（.sql.gz/.db.gz
/// 改名或无后缀时靠它认），或 SQLite 文件头「SQLite format 3」。
bool _looksLikeLibraryBytes(List<int> head) {
  if (head.length >= 2 && head[0] == 0x1f && head[1] == 0x8b) return true;
  if (head.length >= 15) {
    final magic = String.fromCharCodes(head.take(15));
    if (magic == 'SQLite format 3') return true;
  }
  return false;
}

/// 一次外部文件导入的结果：成功与否＋一句中文汇总（带原文件名
/// 的语境由呈现层补，message 本身只说导成了什么/为什么没成）。
class ExternalIntakeResult {
  const ExternalIntakeResult({
    required this.fileName,
    required this.ok,
    required this.message,
    this.siteIds = const [],
  });

  final String fileName;
  final bool ok;
  final String message;

  /// 文本链成功时新登记的站 id（其余链为空）。
  final List<String> siteIds;
}

/// 原生接收通道：待处理文件的推送（onExternalFile）与启动兜底
/// 取（takePendingFile）。非安卓环境没有原生侧，取为空、推送
/// 永不触发，整条外部打开链自然静默（桌面版无此入口）。
class ExternalFileIntakeChannel {
  ExternalFileIntakeChannel._();

  static const MethodChannel _channel = MethodChannel('fqapp/external_intake');

  /// 注册原生推送回调：App 运行中点开文件、原生拷好后推一次
  /// {name, path, ownedCopy, error?}。
  static void setPushHandler(
    void Function(Map<String, dynamic> payload) handler,
  ) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onExternalFile') {
        final payload = _asStringKeyedMap(call.arguments);
        if (payload != null) handler(payload);
      }
    });
  }

  /// 启动兜底取：冷启动的推送可能赶在回调注册之前，待处理项
  /// 在原生侧留着，启动后主动取一次。取回的项不自动清除——
  /// 处理完由 [clearPendingFile] 清，去重口径收在呈现层一处。
  static Future<Map<String, dynamic>?> takePendingFile() async {
    try {
      return _asStringKeyedMap(
        await _channel.invokeMethod<dynamic>('takePendingFile'),
      );
    } catch (_) {
      return null;
    }
  }

  /// 处理完清掉原生侧待处理项（连带删我们拷的临时副本；
  /// file URI 的原文件原生侧不会删）。
  static Future<void> clearPendingFile() async {
    try {
      await _channel.invokeMethod<void>('clearPendingFile');
    } catch (_) {}
  }

  static Map<String, dynamic>? _asStringKeyedMap(dynamic raw) {
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }
}

/// 外部文件导入服务：单例，把一个（原名＋本地路径）分流落账。
class ExternalFileIntakeService {
  ExternalFileIntakeService._();

  static final ExternalFileIntakeService instance =
      ExternalFileIntakeService._();

  /// 导入一个外部打开送进来的文件。任何失败都收成中文结果
  /// 返回，不抛给呈现层——呈现层只负责把结果给用户看。
  Future<ExternalIntakeResult> importFile({
    required String name,
    required String path,
  }) async {
    final List<int> bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '读取文件失败：${importFailureZh(e)}',
      );
    }
    final head = bytes.length > 512 ? bytes.sublist(0, 512) : bytes;
    final route = routeExternalIntakeFile(name, head: head);
    return switch (route) {
      ExternalIntakeRoute.text => await _importText(name, bytes),
      ExternalIntakeRoute.idjPlugin => await _importIdjPlugin(name, bytes),
      ExternalIntakeRoute.removedEnc => ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: 'enc 插件已下架：加密包无宿主密钥不能播，已从市场移除',
      ),
      ExternalIntakeRoute.library => await _importLibrary(name, path),
      ExternalIntakeRoute.localJar => ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '本地 .jar 文件暂时导不了：请在站源管理的「导入蜘蛛」里填 jar 的网址地址导入',
      ),
    };
  }

  /// 文本链：与站源管理页批量导入同一条——单文件成一批，
  /// 判型/登记/失败口径全复用，结果取批里唯一一条。
  Future<ExternalIntakeResult> _importText(String name, List<int> bytes) async {
    final batch = await LocalFileImportService.instance.importPickedFiles([
      (name: name, bytes: bytes, error: null),
    ]);
    final result = batch.results.single;
    if (!result.ok) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: importFailureZh(result.error),
      );
    }
    final sites = result.sites.map((s) => '${s.name}（${s.zone}）').join('、');
    return ExternalIntakeResult(
      fileName: name,
      ok: true,
      message: sites.isEmpty ? '已导入' : '已导入：$sites',
      siteIds: result.siteIds,
    );
  }

  /// 插件链：与插件区本地安装同一条（登记表持有的商店实例，
  /// 装后通知登记侧对账的接线在商店静态回调上，各实例共用）。
  Future<ExternalIntakeResult> _importIdjPlugin(
    String name,
    List<int> bytes,
  ) async {
    try {
      final installed = await SourceRegistry.instance.idjStore
          .installBundleBytes(bytes);
      return ExternalIntakeResult(
        fileName: name,
        ok: true,
        message: '已安装插件「${installed.entry.name}」',
      );
    } catch (e) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: idjPluginUserErrorText(e, '安装失败，请稍后重试'),
      );
    }
  }

  /// 数据库链：与数据库管理页「选其他文件」同一条——统一分发
  /// 认库＋分段导入，由导入任务服务驱动（切后台照常跑完）；
  /// 这里等它落终局后取统一口汇总行。这里的 path 是原生层备
  /// 好的本地副本（content 拷贝或 file 原路径），分发只读不删，
  /// 临时副本的清理在原生侧 clearPendingFile 时做。
  Future<ExternalIntakeResult> _importLibrary(String name, String path) async {
    final job = ImportJobService.instance;
    if (job.isRunning) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
      );
    }
    final dispatch = UnifiedImportDispatch(
      source: ActressDbSource.instance,
      importService: ActressDbImportService(source: ActressDbSource.instance),
      siteLibrary: SiteLibraryService.instance,
    );
    final started = await job.start(
      sourceName: name,
      runner: (onProgress, isCancelled) => dispatch.run(
        path: path,
        sourceName: name,
        deleteAfter: false,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
    if (!started) {
      return ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: '数据库正在导入中，请等当前导入完成后再打开这个文件',
      );
    }
    final state = job.state.value;
    if (state.phase == ImportJobPhase.succeeded) {
      return ExternalIntakeResult(
        fileName: name,
        ok: true,
        message: state.message ?? '数据库导入成功',
      );
    }
    return ExternalIntakeResult(
      fileName: name,
      ok: false,
      message: state.error ?? '数据库导入失败',
    );
  }
}
