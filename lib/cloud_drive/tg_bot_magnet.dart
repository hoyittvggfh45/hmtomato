/// TG 机器人收磁力 → 115 自动离线（2026-12-10）。
///
/// 流程：用户在 115 离线任务页填入自己机器人的 Bot Token
/// （@BotFather 处领取，形如 `123456:ABC...`）→ 壳内用该
/// key 轮询 Bot API `getUpdates`（long polling）→ 消息里
/// 的磁力链接逐条提交 115 离线 → 轮询 115 任务列表，任务
/// 完成即通知、可播。
///
/// 边界与诚实说明：
/// - key 只存本机：走 [CloudCredentialStore]（与网盘凭证
///   同一套 SharedPreferences + 每安装随机密钥 XOR 混淆，
///   见 cloud_credential_store.dart 文件头——只是混淆，
///   不是 Keystore 级加密）；不上传、不内置默认值、不进
///   代码、不写日志（getUpdates 的 URL 含 key，绝不打日志）。
/// - 不是 TG 登入：不碰用户 TG 账号、不碰鉴权（auth/ 零
///   触碰）；机器人只能收到发给它自己的消息/频道帖，收不
///   到用户私聊别人的消息——这是 Bot API 的既有限制。
/// - 轮询只在开关开着且 key 已保存且 115 已登录时跑；
///   未登录 115 时只收不交（任务记为失败并写明原因）。
/// - 409 冲突（同一 Token 在别处轮询或挂了 webhook）：
///   轮询前先查 getWebhookInfo，挂了就不起轮询；409 到
///   时停轮询、不重试，卡片把开关翻关写回偏好；收件箱
///   409 后也不再拉；进程内只留一个 getUpdates 长轮询
///   （[TgBotMagnetPoller.anyRunning] 守卫）。
/// - 本文件只做判定与编排、不碰 BuildContext：网络
///   （getUpdates）、提交、任务列表都由调用方注入，测试
///   注入假件；页面只负责摆状态、弹通知、点已完成任务起播。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_115_offline.dart';
import 'cloud_credential_store.dart';
import 'auto_offline.dart';
import 'magnet_offline.dart';

/// 409 冲突异常：同一 Bot Token 已在别处轮询 getUpdates
/// 或挂了 webhook，本机已停止轮询——不是网络问题，重试
/// 也没用（再轮询只会继续 409）。见
/// [TgBotMagnetPoller.productionFetch] 与 [_tick] 的处理：
/// 轮询前先查 webhook，409 到时停轮询、不死循环重试，
/// 卡片收到 onConflict 后把开关翻关并写回偏好。
class TgBotConflictException implements Exception {
  const TgBotConflictException([
    this.message =
        '同一 Bot Token 已在别处轮询或挂了 webhook，本机已停止轮询',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Bot Token 形状校验：`数字id:35 位左右字符`（BotFather
/// 下发格式）。只做形状检查，不联网校验——联网校验由首
/// 次 getUpdates 的 401/403 结果说话。
bool tgBotTokenLooksValid(String token) {
  final value = token.trim();
  return RegExp(r'^\d{5,}:[A-Za-z0-9_-]{30,}$').hasMatch(value);
}

/// Token 末 4 位（上屏用，绝不显示完整 key）。
String tgBotTokenTail(String token) {
  final value = token.trim();
  if (value.length <= 4) return '****';
  return '****${value.substring(value.length - 4)}';
}

/// TG 机器人 key 的本机存取：复用网盘凭证存储
/// （CloudCredentialStore，providerId `tg_bot`、字段
/// `bot_token`），只存本机、不上传；没有默认值——没保存
/// 时 [loadToken] 回 null，轮询不启动。
class TgBotTokenStore {
  TgBotTokenStore(this._store);

  final CloudCredentialStore _store;

  static const providerId = 'tg_bot';
  static const fieldName = 'bot_token';

  String? loadToken() {
    final creds = _store.load(providerId);
    final token = creds?.fields[fieldName] ?? '';
    return token.isEmpty ? null : token;
  }

  bool get hasToken => loadToken() != null;

  Future<bool> saveToken(String token) {
    final value = token.trim();
    if (!tgBotTokenLooksValid(value)) return Future.value(false);
    return _store.save(
      providerId,
      CloudCredentials(
        fields: {fieldName: value},
        savedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<bool> clearToken() => _store.clear(providerId);
}

/// 一条 getUpdates 消息（只取轮询要用的字段）。
class TgBotUpdate {
  const TgBotUpdate({
    required this.updateId,
    required this.text,
    this.chatId = 0,
  });

  final int updateId;

  /// 消息正文（text 为空时取 caption；两者都空不进列表）。
  final String text;

  final int chatId;
}

/// getUpdates 响应 → 消息列表（宽容解析：`ok` 非真或
/// result 不是列表回空；message / channel_post /
/// edited_message / edited_channel_post 都认；无文本的
/// 消息跳过，不抛错）。
List<TgBotUpdate> tgBotUpdatesOf(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['ok'] != true) return const [];
    final result = decoded['result'];
    if (result is! List) return const [];
    final updates = <TgBotUpdate>[];
    for (final row in result) {
      if (row is! Map) continue;
      final updateId = row['update_id'];
      if (updateId is! int) continue;
      Map? message;
      for (final key in const [
        'message',
        'channel_post',
        'edited_message',
        'edited_channel_post',
      ]) {
        if (row[key] is Map) {
          message = row[key] as Map;
          break;
        }
      }
      if (message == null) continue;
      final text =
          (message['text'] ?? message['caption'] ?? '').toString();
      if (text.isEmpty) continue;
      final chat = message['chat'];
      final chatId = chat is Map && chat['id'] is int
          ? chat['id'] as int
          : 0;
      updates.add(TgBotUpdate(updateId: updateId, text: text, chatId: chatId));
    }
    return updates;
  } catch (_) {
    return const [];
  }
}

/// getUpdates 请求地址（key 在 path 里——Bot API 的规
/// 定写法；调用方绝不把这个 URL 记日志）。
Uri tgBotGetUpdatesUrl(
  String token, {
  int? offset,
  int timeoutSeconds = 25,
}) {
  final query = <String, String>{
    'timeout': '$timeoutSeconds',
    if (offset != null) 'offset': '$offset',
  };
  return Uri.parse(
    'https://api.telegram.org/bot${token.trim()}/getUpdates',
  ).replace(queryParameters: query);
}

/// 只拉取、不提交：跑一轮 getUpdates，把消息里的磁力按
/// 出现顺序去重返回。不传 offset（不确认消息），不碰 115、
/// 不写指纹表——115 轮询器（[TgBotMagnetPoller]）的 offset
/// 与提交流程完全不受影响。拉取失败直接抛错，由调用方报。
/// [timeoutSeconds] 默认 25（long polling）；弹层手动拉取
/// 传 0（短轮询，毫秒级回来，不占长连接、不与卡片轮询撞）。
Future<List<String>> fetchTgBotMagnetLinks({
  required TgBotFetchUpdates fetchUpdates,
  int? offset,
  int timeoutSeconds = 25,
}) async {
  final body = await fetchUpdates(
    offset: offset,
    timeoutSeconds: timeoutSeconds,
  );
  final links = <String>[];
  for (final update in tgBotUpdatesOf(body)) {
    for (final link in extractMagnetLinks(update.text)) {
      if (!links.contains(link)) links.add(link);
    }
  }
  return links;
}

/// 把拉到的磁力并进已有输入文本：去重（已在输入框里的不
/// 重复填），返回合并后文本与新填条数。只填文本、可编辑，
/// 不入库——入库仍由用户点「入库」触发。
({String text, int added}) mergeNewMagnetLinks(
  String existingText,
  List<String> fetched,
) {
  final existing = extractMagnetLinks(existingText).toSet();
  final fresh = <String>[];
  for (final link in fetched) {
    if (!existing.contains(link) && !fresh.contains(link)) {
      fresh.add(link);
    }
  }
  if (fresh.isEmpty) return (text: existingText, added: 0);
  final sep = existingText.trim().isEmpty ? '' : '\n';
  return (text: '$existingText$sep${fresh.join('\n')}', added: fresh.length);
}

/// TG 机器人磁力收件箱：应用启动/后台定时拉一次
/// getUpdates，把机器人里的磁力先缓存起来，磁力入库弹层
/// 打开时直接有；弹层里的按钮可再手动拉一次。
/// 只拉取、不提交 115、不确认消息（不抢 115 轮询器的
/// offset）；重复拉到的磁力按链接去重；无 key 时静默不跑。
class TgBotMagnetInbox {
  TgBotMagnetInbox._();

  static final TgBotMagnetInbox instance = TgBotMagnetInbox._();

  /// 后台定时拉取间隔：30 分钟一轮。
  static const refreshInterval = Duration(minutes: 30);

  final _links = <String>[];
  DateTime? _lastFetchedAt;
  String? _lastError;
  Timer? _timer;
  bool _refreshing = false;

  /// 409 后已停拉：同一 Token 在别处轮询或挂了 webhook，
  /// 后续 refresh 不再打网络（否则每 30 分钟撞一次 409）。
  bool _conflict = false;

  /// 已缓存的磁力（拉取顺序，新在后）。
  List<String> get links => List.unmodifiable(_links);

  DateTime? get lastFetchedAt => _lastFetchedAt;

  String? get lastError => _lastError;

  /// 是否因 409 冲突停拉。
  bool get hasConflict => _conflict;

  /// 拉一次：返回本次新进缓存的条数。无 key 时返回 0 且
  /// 不报错（后台静默）；[fetchUpdates] 为空走生产实现
  /// （读本机保存的 key 直调 Bot API）。
  Future<int> refresh({TgBotFetchUpdates? fetchUpdates}) async {
    if (_refreshing) return 0;
    // 409 后已停：不再打网络，等用户处理完冲突再说。
    if (_conflict) return 0;
    // 卡片轮询在跑：进程内只留一个 getUpdates 消费者，
    // 收件箱这轮跳过（否则两路长轮询撞 409）。
    if (TgBotMagnetPoller.anyRunning) return 0;
    _refreshing = true;
    try {
      final fetch = fetchUpdates ?? await _productionFetch();
      if (fetch == null) return 0;
      final links = await fetchTgBotMagnetLinks(fetchUpdates: fetch);
      var added = 0;
      for (final link in links) {
        if (!_links.contains(link)) {
          _links.add(link);
          added++;
        }
      }
      _lastFetchedAt = DateTime.now();
      _lastError = null;
      return added;
    } on TgBotConflictException catch (e) {
      _conflict = true;
      _lastError = e.message;
      return 0;
    } catch (e) {
      _lastError = e.toString();
      return 0;
    } finally {
      _refreshing = false;
    }
  }

  /// 启动后台定时拉取：启动先拉一次，之后每 30 分钟拉一
  /// 次；无 key 时不启动定时器（key 保存后下次启动才跑）。
  /// 重复调用不重复起定时器；失败只记 lastError，不抛错。
  Future<void> startBackgroundRefresh({
    TgBotFetchUpdates? fetchUpdates,
  }) async {
    if (_timer != null) return;
    final fetch = fetchUpdates ?? await _productionFetch();
    if (fetch == null) return;
    await refresh(fetchUpdates: fetch);
    _timer = Timer.periodic(
      refreshInterval,
      (_) => unawaited(refresh(fetchUpdates: fetch)),
    );
  }

  Future<TgBotFetchUpdates?> _productionFetch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = TgBotTokenStore(
        CloudCredentialStore(prefs),
      ).loadToken();
      if (token == null) return null;
      return TgBotMagnetPoller.productionFetch(http.Client(), token);
    } catch (_) {
      return null;
    }
  }

  /// 测试用：清缓存、停定时器、清错误与时间、清 409 标志。
  void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _links.clear();
    _lastFetchedAt = null;
    _lastError = null;
    _refreshing = false;
    _conflict = false;
  }
}

/// 一条磁力从 TG 到 115 的全程状态。
enum TgMagnetJobStatus {
  /// 已提交到 115 离线下载，等任务完成。
  submitted,

  /// 本地指纹表/115 任务里已有：没重交，直接等完成。
  alreadySubmitted,

  /// 提交失败（message 带中文原因）。
  failed,

  /// 115 任务已完成，可播（taskName 带任务名）。
  completed,

  /// 等完成超时（maxWait 到点任务还没完）。
  timedOut,
}

/// 一条 TG 磁力任务。
class TgMagnetJob {
  TgMagnetJob({
    required this.magnet,
    required this.infoHash,
    required this.status,
    this.taskName = '',
    this.message = '',
    this.submittedAtMs = 0,
    this.completedAtMs = 0,
  });

  final String magnet;
  final String infoHash;
  TgMagnetJobStatus status;
  String taskName;
  String message;
  final int submittedAtMs;
  int completedAtMs;

  bool get isDone =>
      status == TgMagnetJobStatus.completed ||
      status == TgMagnetJobStatus.failed ||
      status == TgMagnetJobStatus.timedOut;
}

/// getUpdates 拉取函数（测试注入假件；生产走
/// [TgBotMagnetPoller.productionFetch]）。
typedef TgBotFetchUpdates =
    Future<String> Function({int? offset, int timeoutSeconds});

/// TG 机器人收磁力轮询器：long polling 一轮 → 提取磁力
/// → 去重 → 提交 115 → 每轮顺带查已提交任务的完成情况。
/// 完成/失败都经 [onEvent] 推给页面（页面弹通知、刷新
/// 任务列表、给已完成任务挂播放入口）。
class TgBotMagnetPoller {
  TgBotMagnetPoller({
    required this.fetchUpdates,
    required this.submit,
    required this.listTasks,
    required this.onEvent,
    this.onUpdateText,
    this.onConflict,
    this.fetchWebhookUrl,
    Future<bool> Function(String fingerprint)? wasSubmitted,
    Future<void> Function(String fingerprint)? markSubmitted,
    Future<int?> Function()? loadOffset,
    Future<void> Function(int offset)? saveOffset,
    this.pollInterval = const Duration(seconds: 30),
    this.longPollTimeoutSeconds = 25,
    this.maxWait = const Duration(minutes: 30),
  }) : _wasSubmitted = wasSubmitted,
       _markSubmitted = markSubmitted,
       _loadOffset = loadOffset,
       _saveOffset = saveOffset;

  /// 进程内正在跑的轮询器个数（卡片与收件箱共用守卫：
  /// 同一时间只留一个 getUpdates 长轮询，两路撞上必 409）。
  static int _runningCount = 0;

  /// 是否有轮询器在跑。
  static bool get anyRunning => _runningCount > 0;

  /// 测试用：清运行计数（用例间不互相干扰）。
  static void resetForTest() {
    _runningCount = 0;
  }

  /// 拉一轮 getUpdates（原始响应体）。
  final TgBotFetchUpdates fetchUpdates;

  /// 提交一条磁力到 115 离线下载。
  final Future<Pan115SubmitResult> Function(String url) submit;

  /// 当前 115 离线任务列表（完成判定用）。
  final Future<List<Pan115OfflineTask>> Function() listTasks;

  /// 任务状态变化回调（提交/完成/失败/超时都推一次）。
  final void Function(TgMagnetJob job) onEvent;

  /// 每条 update 的原文回调（TG 机器人消息路由用：磁力进演员库、
  /// 海阔口令进规则区；见 tg_bot_router.dart）。可构造时传，
  /// 也可构造后由页面接线（构造器已传时页面不覆盖）；回调抛错
  /// 一律吞掉，不挡轮询、不挡磁力提交。不设时轮询只做 115 提交。
  Future<void> Function(String text)? onUpdateText;

  /// 409／webhook 冲突回调（原因文案）：轮询已停，页面据此把
  /// 开关翻关、写回偏好并弹提示。可构造时传，也可构造后由页
  /// 面接线（与 onUpdateText 同款口径）。
  void Function(String reason)? onConflict;

  /// 轮询前查 webhook 用（生产走 Bot API getWebhookInfo，
  /// 见 [getWebhookUrl]；测试注入假件；为空不查——只靠
  /// 409 兜底）。
  final Future<String> Function()? fetchWebhookUrl;

  final Future<bool> Function(String fingerprint)? _wasSubmitted;
  final Future<void> Function(String fingerprint)? _markSubmitted;
  final Future<int?> Function()? _loadOffset;
  final Future<void> Function(int offset)? _saveOffset;

  /// 轮询间隔：30 秒一轮（getUpdates long polling 25 秒
  /// 占大头，两轮之间不停顿会连成长连接；更密只招限频）。
  final Duration pollInterval;

  /// long polling 超时秒数（Bot API 上限 50，默认 25）。
  final int longPollTimeoutSeconds;

  /// 一条磁力等完成的上限：30 分钟。到点任务还没完记
  /// 超时（用户可从离线任务页继续看，不无限等）。
  final Duration maxWait;

  final _jobs = <TgMagnetJob>[];
  final _seenFingerprints = <String>{};
  int? _offset;
  Timer? _timer;
  bool _inFlight = false;
  String? _lastError;
  DateTime? _lastPollAt;

  /// 是否因 409 冲突停过轮询。
  bool _conflict = false;

  /// stop() 后 start() 的在途 webhook 检查要作废（用户在检查
  /// 的几百毫秒里关了开关时，不许检查完又把定时器起起来）。
  bool _stopRequested = false;

  /// 已收到的全部任务（新在前）。
  List<TgMagnetJob> get jobs => List.unmodifiable(_jobs);

  bool get running => _timer != null;

  /// 最近一次轮询失败原因（无失败为 null，页面状态行用）。
  String? get lastError => _lastError;

  DateTime? get lastPollAt => _lastPollAt;

  /// 是否因 409 冲突停过轮询。
  bool get hasConflict => _conflict;

  /// 生产拉取函数：http 直调 Bot API（key 只放 URL path，
  /// 不记日志、不进 query 以外的任何地方）。409 单独抛
  /// [TgBotConflictException]（同一 Token 在别处轮询或挂了
  /// webhook，重试也没用）；401/403 是 key 无效。
  static TgBotFetchUpdates productionFetch(
    http.Client client,
    String token,
  ) => ({int? offset, int? timeoutSeconds}) async {
    final url = tgBotGetUpdatesUrl(
      token,
      offset: offset,
      timeoutSeconds: timeoutSeconds ?? 25,
    );
    final response = await client
        .get(url)
        .timeout(const Duration(seconds: 35));
    if (response.statusCode == 409) {
      throw const TgBotConflictException();
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw Exception('TG 机器人 key 无效（Bot API 返回 ${response.statusCode}）');
    }
    if (response.statusCode != 200) {
      throw Exception('TG 轮询失败（HTTP ${response.statusCode}）');
    }
    return response.body;
  };

  /// getWebhookInfo：返回已设的 webhook 地址（没挂回 ''；
  /// 查不到/失败回 ''，由 409 兜底，不挡轮询）。
  static Future<String> getWebhookUrl(
    http.Client client,
    String token,
  ) async {
    final url = Uri.parse(
      'https://api.telegram.org/bot${token.trim()}/getWebhookInfo',
    );
    try {
      final response = await client
          .get(url)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return '';
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final result = decoded['result'];
        if (result is Map) return (result['url'] ?? '').toString();
      }
    } catch (_) {
      // 查不到就当没挂：轮询照常起，真冲突时 409 兜底。
    }
    return '';
  }

  /// 启动轮询（已在跑时不重复起）；先查 webhook 再起定时器、
  /// 立刻跑一轮再按间隔跑。webhook 已挂时不起轮询、不拉取，
  /// 经 onConflict 告诉页面（否则每轮都撞 409）。
  Future<void> start() async {
    if (_timer != null) return;
    _stopRequested = false;
    _offset ??= await _loadPersistedOffset();
    String webhook = '';
    try {
      webhook = await fetchWebhookUrl?.call() ?? '';
    } catch (_) {
      // webhook 查失败当没挂处理：轮询照常起，真冲突时 409 兜底。
      webhook = '';
    }
    if (_stopRequested) return;
    if (webhook.isNotEmpty) {
      _lastError = '该 Bot Token 已挂 webhook（$webhook），本机不轮询；要轮询先去 @BotFather 删 webhook';
      onConflict?.call(_lastError!);
      return;
    }
    _timer = Timer.periodic(pollInterval, (_) => unawaited(_tick()));
    _runningCount++;
    await _tick();
  }

  /// 停轮询（在飞的一轮跑完即停，不取消已提交的任务）。
  void stop() {
    _stopRequested = true;
    if (_timer == null) return;
    _timer?.cancel();
    _timer = null;
    if (_runningCount > 0) _runningCount--;
  }

  Future<int?> _loadPersistedOffset() async {
    try {
      return await _loadOffset?.call();
    } catch (_) {
      return null;
    }
  }

  Future<void> _savePersistedOffset(int offset) async {
    try {
      await _saveOffset?.call(offset);
    } catch (_) {
      // offset 存不上只是重启后重读旧消息（去重闸会拦
      // 下已交过的），不算失败。
    }
  }

  Future<void> _tick() async {
    if (_inFlight) return;
    _inFlight = true;
    try {
      await pollOnce();
    } on TgBotConflictException catch (e) {
      // 409：同一 Token 在别处轮询或挂了 webhook——停轮询、
      // 不死循环重试；卡片收到 onConflict 后把开关翻关并
      // 写回偏好，下次进页不再自动续跑（否则每 30 秒撞一次）。
      _conflict = true;
      _lastError = e.message;
      stop();
      onConflict?.call(e.message);
    } catch (e) {
      _lastError = e is Exception
          ? e.toString().replaceFirst('Exception: ', '')
          : 'TG 轮询失败，请检查网络后重试';
    } finally {
      _inFlight = false;
    }
  }

  /// 跑一轮：拉更新 → 提磁力 → 去重 → 提交 → 查完成。
  /// 返回本轮新产生的任务；拉取失败抛错（由 [_tick]
  /// 记进 lastError，start 的定时器不受影响）。
  Future<List<TgMagnetJob>> pollOnce() async {
    final body = await fetchUpdates(
      offset: _offset,
      timeoutSeconds: longPollTimeoutSeconds,
    );
    _lastPollAt = DateTime.now();
    _lastError = null;
    final updates = tgBotUpdatesOf(body);
    var maxId = _offset;
    final created = <TgMagnetJob>[];
    for (final update in updates) {
      if (maxId == null || update.updateId >= maxId) {
        maxId = update.updateId + 1;
      }
      for (final link in extractMagnetLinks(update.text)) {
        final job = await _submitOne(link);
        if (job != null) created.add(job);
      }
      // 原文路由（磁力进演员库、海阔口令进规则区）：放磁力提交
      // 之后，失败吞掉，不挡轮询、不挡磁力提交。
      try {
        await onUpdateText?.call(update.text);
      } catch (_) {}
    }
    if (maxId != null && maxId != _offset) {
      _offset = maxId;
      await _savePersistedOffset(maxId);
    }
    await checkCompletions();
    return created;
  }

  /// 提交一条（去重三道闸：本轮内存指纹 → 本地指纹表 →
  /// 提交；已交过的不重交，记 alreadySubmitted 等完成）。
  Future<TgMagnetJob?> _submitOne(String link) async {
    final fingerprint = offlineLinkFingerprint(link);
    if (_seenFingerprints.contains(fingerprint)) return null;
    _seenFingerprints.add(fingerprint);
    final infoHash = pan115InfoHashOf(link);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    bool submittedBefore = false;
    try {
      submittedBefore = await _wasSubmitted?.call(fingerprint) ?? false;
    } catch (_) {
      submittedBefore = false;
    }
    if (submittedBefore) {
      final job = TgMagnetJob(
        magnet: link,
        infoHash: infoHash,
        status: TgMagnetJobStatus.alreadySubmitted,
        message: '已提交过，等待离线完成',
        submittedAtMs: nowMs,
      );
      _jobs.insert(0, job);
      onEvent(job);
      return job;
    }
    try {
      final result = await submit(link);
      if (!result.ok) {
        final job = TgMagnetJob(
          magnet: link,
          infoHash: infoHash,
          status: TgMagnetJobStatus.failed,
          message: MagnetOfflineSubmitter.genericFailureMessage,
          submittedAtMs: nowMs,
        );
        _jobs.insert(0, job);
        onEvent(job);
        return job;
      }
      await _mark(fingerprint);
      final job = TgMagnetJob(
        magnet: link,
        infoHash: infoHash,
        status: TgMagnetJobStatus.submitted,
        message: '已提交到 115 离线下载',
        submittedAtMs: nowMs,
      );
      _jobs.insert(0, job);
      onEvent(job);
      return job;
    } catch (e) {
      final job = TgMagnetJob(
        magnet: link,
        infoHash: infoHash,
        status: TgMagnetJobStatus.failed,
        message: MagnetOfflineSubmitter.failureMessageOf(e),
        submittedAtMs: nowMs,
      );
      _jobs.insert(0, job);
      onEvent(job);
      return job;
    }
  }

  Future<void> _mark(String fingerprint) async {
    try {
      await _markSubmitted?.call(fingerprint);
    } catch (_) {
      // 指纹记不上只是下次多查一轮，不算失败。
    }
  }

  /// 查已提交任务的完成情况：按 infohash 匹配任务列表，
  /// 完成 → completed（带任务名，页面可播）；任务失败 →
  /// failed；超 maxWait → timedOut。每项只推一次事件。
  Future<void> checkCompletions() async {
    final pending = _jobs
        .where(
          (j) =>
              j.status == TgMagnetJobStatus.submitted ||
              j.status == TgMagnetJobStatus.alreadySubmitted,
        )
        .toList();
    if (pending.isEmpty) return;
    List<Pan115OfflineTask> tasks;
    try {
      tasks = await listTasks();
    } catch (_) {
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final job in pending) {
      Pan115OfflineTask? matched;
      if (job.infoHash.isNotEmpty) {
        for (final task in tasks) {
          if (task.infoHash == job.infoHash) {
            matched = task;
            break;
          }
        }
      }
      if (matched != null && matched.failed) {
        job.status = TgMagnetJobStatus.failed;
        job.message = '115 离线下载失败，可换一个磁力再试';
        onEvent(job);
      } else if (matched != null && matched.done) {
        job.status = TgMagnetJobStatus.completed;
        job.taskName = matched.name;
        job.message = '离线完成，可以播放';
        job.completedAtMs = nowMs;
        onEvent(job);
      } else if (nowMs - job.submittedAtMs >=
          maxWait.inMilliseconds) {
        job.status = TgMagnetJobStatus.timedOut;
        job.message = '等待离线完成超时，片子下好后从离线任务页播放';
        onEvent(job);
      }
    }
  }
}
