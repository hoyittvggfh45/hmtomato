import 'services/shell_only.dart';
import 'auth/auth_block_page.dart';
import 'auth/auth_gate.dart';
import 'services/audio_downloader.dart';
import 'hiker/hiker_sites.dart';
import 'widgets/desktop_app_frame.dart';
import 'widgets/reader/reader_material_localizations.dart';
import 'services/native_player.dart';
import 'services/desktop_platform.dart';
import 'services/drama_detail_cache.dart';
import 'services/drama_site_content.dart';
import 'services/midnight_gate.dart';
import 'services/drama_sites.dart';
import 'services/web_page_fetch.dart';
import 'services/net_resilience.dart';
import 'services/platform_channel.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'pages/home_page.dart';
import 'pages/game_page.dart';
import 'pages/audio_page.dart';
import 'pages/cached_books_page.dart';
import 'pages/cultivation_create_page.dart';
import 'pages/drama_page.dart';
import 'pages/library_page.dart';
import 'pages/live_page.dart';
import 'pages/mine_page.dart';
import 'pages/service_center_page.dart';
import 'actress/actress_nvku_page.dart';
import 'cloud_drive/tg_bot_magnet.dart';
import 'actress/actress_adapter_repository.dart';
import 'actress/actress_adapter_store.dart';
import 'actress/actress_mytv_bind.dart';
import 'actress/import_job_service.dart';
import 'widgets/xp/import_progress_mini_bar.dart';
import 'pages/bottom_nav_manage_page.dart';
import 'services/app_log.dart';
import 'services/bottom_nav_prefs.dart';
import 'services/app_skin.dart';
import 'services/page_purify.dart';
import 'services/app_theme.dart';
import 'services/audio_download_store.dart';
import 'services/audio_floating_routes.dart';
import 'services/drama_cache_preferences.dart';
import 'services/episode_still_preferences.dart';
import 'services/detail_wallpaper_scope.dart';
import 'services/poster_video_source_preferences.dart';
import 'services/site_icon_pack.dart';
import 'services/source_icon_store.dart';
import 'services/audio_preferences.dart';
import 'services/player_preferences.dart';
import 'services/player_layout_preferences.dart';
import 'services/backend_service.dart';
import 'services/digg_store.dart';
import 'services/drama_channel_preferences.dart';
import 'services/drama_download_store.dart';
import 'services/drama_downloader.dart';
import 'services/fair_memory.dart';
import 'services/connectivity_status.dart';
import 'services/builtin_core_mode.dart';
import 'services/builtin_site_modules.dart';
import 'services/home_feed_cache.dart';
import 'services/hongguo_identity.dart';
import 'services/hongguo_route_sync.dart';
import 'services/library_store.dart';
import 'services/cultivation.dart';
import 'services/game_service.dart';
import 'services/rank_cache.dart';
import 'services/player_style_config.dart';
import 'services/site_library.dart';
import 'services/source_registry.dart';
import 'services/idj_plugin_store.dart';
import 'services/enc_plugin_store.dart';
import 'services/idj_runtime.dart';
import 'services/jar_bridge.dart';
import 'services/zakatv_builtin.dart';
import 'services/short_series_font_scale.dart';
import 'services/playlet_share.dart';
import 'services/poster_cache.dart';
import 'services/list_scroll_smooth.dart';
import 'services/actress_fav_store.dart';
import 'services/shelf_store.dart';
import 'services/follow_checker.dart';
import 'services/follow_store.dart';
import 'services/watch_stats_store.dart';
import 'services/swipe_guide_store.dart';
import 'services/local_media_proxy.dart';
import 'services/local_proxy_preferences.dart';
import 'services/local_proxy_route.dart';
import 'services/proxy_settings.dart';
import 'services/proxy_auto.dart';
import 'actress/actress_nav_avatar.dart';
import 'widgets/editable_bottom_nav_bar.dart';
import 'widgets/external_intake_presenter.dart';
import 'widgets/mounted_refill_notice_presenter.dart';
import 'widgets/site_detect_report.dart';
import 'widgets/lazy_indexed_stack.dart';
import 'widgets/cultivation_level_up_dialog.dart';
import 'widgets/home/home_design.dart';
import 'widgets/series_detail/moyi_detail_theme.dart';

Future<void> main() async {
  // 绑定初始化与 runApp 必须处在同一个 Zone：此前 `ensureInitialized` 在
  // Zone 外、`runApp` 在 `runZonedGuarded` 里，Flutter 每次冷启动都会断言
  // 「Zone mismatch」并把它当成框架异常抛出来（真机 app.log 每次启动一条
  // `[E] framework: Zone mismatch`，2026-10-25），把真正的异常淹没在启动
  // 噪声里。因此整条启动流程收进同一个受保护的 Zone。
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // 网络容灾（DoH）先装再跑鉴权门：鉴权帖拉取走 package:http，
    // 此前 HttpOverrides 在鉴权之后才装，t.me 在 DNS 污染网络下裸直连
    // 必挂、部分用户整页「鉴权异常」。只调装配顺序，不改鉴权源与判定。
    try {
      await NetResiliencePreferences.instance.load();
      HttpOverrides.global = ResilientHttpOverrides();
    } catch (_) {
      // 容灾装配失败不挡鉴权门，拉取退回系统 DNS。
    }
    // 启动第一步：鉴权门（包名自检 → 签名自检 → 频道鉴权帖状态 → 解密核心）。
    // 换包名/换签名/核心解不开 = 篡改，直接退出进程，不显示任何界面；
    // 拉闸、鉴权源拉不到、断网无缓存 = 整页提示，不进主界面。
    Future<void> bootAfterAuth() async {
      try {
        await _prepareRuntime();
      } catch (error, stack) {
        AppLog.e('main', '启动装配失败，继续挂载界面', error: error, stack: stack);
      }
      unawaited(ImportJobService.instance.ensureStartupChecked());
      // TG 机器人磁力后台预拉取（2026-12-10）：启动先拉一次
      // 机器人里的磁力进收件箱缓存，之后每 30 分钟再拉一次，
      // 磁力入库弹层打开时直接有；没保存 key 时静默不跑，
      // 失败只记日志、不挡启动（见 TgBotMagnetInbox）。
      unawaited(TgBotMagnetInbox.instance.startBackgroundRefresh());
      runApp(const ProviderScope(child: FqApp()));
    }

    final auth = await AuthGate.instance.enforce();
    if (auth.verdict == AuthVerdict.tampered) {
      // killProcess 的返回类型是 Future<Never>：进程在这里就没了。
      await AuthGate.instance.killProcess();
    }
    if (!auth.allowed) {
      runApp(
        AuthBlockApp(
          message: auth.message ?? '鉴权异常',
          onRetry: () async {
            final again = await AuthGate.instance.enforce();
            if (again.verdict == AuthVerdict.tampered) {
              await AuthGate.instance.killProcess();
            }
            if (!again.allowed) return again.message ?? '鉴权异常';
            await bootAfterAuth();
            return null;
          },
        ),
      );
      return;
    }
    // 装配失败不许挡住界面：记一条错误后照常 runApp，各页面自行退化。
    await bootAfterAuth();
  }, (error, stack) => AppLog.e('zone', '未捕获异步异常', error: error, stack: stack));
}

/// `runApp` 之前的运行时装配：桌面窗口回调、应用内日志、分享与 Rust 日志的桥。
/// 这些都不决定界面能不能起来，所以失败只记日志（见 [main]）。
Future<void> _prepareRuntime() async {
  if (isWindowsDesktop) await DesktopPlatform.instance.initialize();
  // 应用内日志：接管 debugPrint 与 FlutterError.onError，未处理异步异常由
  // [main] 的 runZonedGuarded 捕获；文件持久化异步开启，失败只退回内存模式。
  AppLog.instance.install();
  unawaited(AppLog.instance.startPersistence());
  // 书架/收藏点开站内条目要用的目录落盘缓存：冷启动读回内存，
  // 之后点开立刻能开页（上游刷新退到后台）。文件读失败不影响启动。
  try {
    await DramaSiteDetailCache.instance.hydrate();
  } catch (error, stack) {
    AppLog.w('main', '目录缓存读回失败，点开时按需再取', error: error, stack: stack);
  }
  // 启动就自动生成 MYTV/db 与 MYTV/m3u（2026-11-24 用户令，魔蚁 v63
  // 同款）：以前只在进演员库时才建目录，不进演员库文件夹就一直没有；
  // 启动先建一次，不等启动、不抛错，没权限时等用户授权后点“重新绑定”再建。
  if (Platform.isAndroid) {
    unawaited(ActressMytvBind.ensureFoldersAtStartup());
  }
  // 红果匿名身份的真机型号：启动早期经设备通道取一次送达身份
  // 层（fqapp/reader 的 deviceInfo），赶在身份服务首次校验前。
  // fail-soft：取不到/超时就退化档案池，不等启动；异步补达的
  // 真值只影响下一次身份校验，不动已定格的在播身份。
  unawaited(primeHongguoDeviceModel());
  // 红果线路/协议同步：启动只装缓存（线路缓存为空才补拉一次），
  // 正常播放不联网；播放失败才由各链回调补拉（10 分钟节流）。
  unawaited(HongguoRouteSync.shared.ensureInitialized());
  // 短剧分享的「系统分享」走 Android 的 Intent.ACTION_SEND
  //（官方同一条路径）。桥不可用时 PlayletShare 自动降级为复制链接，
  // 不会把失败说成成功。
  // 插件回 false 表示没能调起选择器（没有可分享的应用），必须原样返回：
  // 「调不起来」与「已分享」是两件事。
  SharePlusLite.handler = ({required title, required text}) async {
    final launched = await const AppMethodChannel(
      'fqapp/share',
    ).invokeMethod<bool>('shareText', {'title': title, 'text': text});
    return launched ?? false;
  };
  // Rust 核心日志的读取入口：日志页「Rust」视图读 runtime_dir/rust.log。
  // 核心只在 Android 落盘（桌面/测试构建不装 logger），读不到时页面给空态。
  RustLogSource.reader = BackendService.instance.readRustLog;
  if (isWindowsDesktop) {
    DesktopPlatform.instance.beforeClose = () async {
      DramaDownloader.instance.pauseAll();
      AudioDownloader.instance.pauseAll();
      await FairMemoryService.instance.flushForExit();
      try {
        await NativePlayer.pauseOthers();
      } catch (error, stack) {
        // 退出路径继续往下走，但失败要留痕：否则「关闭后还有声音」无从查起。
        AppLog.w('exit', '退出前暂停播放器失败', error: error, stack: stack);
      }
      try {
        await BackendService.instance.stop();
      } catch (error, stack) {
        AppLog.w('exit', '退出前停止后端失败', error: error, stack: stack);
      }
      await Hive.close();
    };
  }
}

Future<void> _initializeLocalData() async {
  // 承重：鉴权门跑完才有 boot（它解锁出来的启动配置）。删掉鉴权调用 /
  // 鉴权没通过，这里直接抛，本地数据不初始化、主界面起不来——
  // 验证不是「弹个提示后面照常进」，是主界面初始化真的依赖它。
  AuthGate.instance.requireBoot();
  await Hive.initFlutter();
  // 以下初始化互相独立（各开各的 box / 各读各的配置），串行等只会把
  // 磁盘 I/O 叠加到冷启动里；并行发起，失败语义与串行时一致：必需项
  // （书架/历史）失败仍使启动失败，可选项各自吞错退化。
  Future<void> optional(Future<void> Function() run) async {
    try {
      await run();
    } catch (error, stack) {
      // 可选项失败时启动照常继续，但必须留下可检索的记录，否则一个永远
      // 打不开的可选 box 会以「某功能默默不生效」的形式表现出来。
      AppLog.w('startup', '可选本地数据初始化失败，已跳过', error: error, stack: stack);
    }
  }

  // 内置站点模块清单（`assets/builtin_sites/modules.json`）：内置站表、分类、
  // 所在区、走哪条桥全在清单里（2026-12-07 用户令：站点从核心摘出来，
  // 可卸载 / 可安装）。必须在任何页面读 `dramaSites` 之前装好——读不到时
  // 模块层回空表，`drama_sites.dart` 用极小兜底表顶上，不挡启动。
  // 内置核心模式（默认空壳只番茄红果，市场装核心包全开）：
  // 必须在读站表前定模式，否则首帧会把摘除站露出来。
  await BuiltinCoreMode.load();
  await ActressModuleGate.load();
  await BuiltinSiteModules.load();

  await Future.wait<void>([
    LibraryStore.instance.init(),
    // The 加入书架 collection is optional data: a failure here must not block
    // startup, which is why it shares the retryable bootstrap with the history.
    ShelfStore.instance.init(),
    // 女优收藏（批6）：与书架同为可选本地数据，开箱失败降级空收藏不挡启动。
    ActressFavStore.instance.init(),
    // 短剧 feed 的 点赞 也是可选本地数据，与书架同一处理：开箱失败不能让
    // 启动失败，否则一个纯装饰性的集合会拖住短剧页之外的所有功能。
    optional(() async {
      await DiggStore.instance.init();
      // DiggStore 自己把「不可用」当成「没有点赞」处理（见 _openBox）。
    }),
    // 追番关注 + 观影墓碑同样是可选本地数据：开箱失败不能拖住启动，
    // 各自把「不可用」当成「没有关注/没有墓碑」处理（见 _openBox）。
    optional(() async {
      await FollowStore.instance.init();
      await WatchStatsStore.instance.init();
      // 追番查新器接站源（B-B4）：女优类关注走 JavDB 网页搜索，
      // 其余类暂无绑定站源走降级（不更新基线、不误报）。
      FollowStore.instance.checker ??= buildSiteFollowChecker();
    }),
    // 「上滑查看更多视频」的一次性标记同样是可选数据：读不到就当没弹过，
    // 弹一次的语义退化成「本次启动弹一次」也不能拖住启动。
    optional(() async {
      await SwipeGuideStore.instance.init();
      // SwipeGuideStore 自己把「不可用」当成「未显示」处理。
    }),
    // 首页 feed 的冷启动缓存也是可选数据：打不开就当没有缓存，
    // 首页退化为先加载再显示，其余行为不变。
    optional(() async {
      HomeFeedCache.hiveReady = true;
      await HomeFeedCache.instance.warmUp();
      // HomeFeedCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 榜单缓存同理：开箱失败只是退化为每次现拉。
    optional(() async {
      RankCache.hiveReady = true;
      await RankCache.instance.warmUp();
      // RankCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 官方播放页开关（PlayerBottomStyleConfig / 清屏反转 / 横屏锁）随同一份
    // 运行时配置读取；读不到就用默认值，不能拖住启动。两者的 load 内部
    // 已各自吞错，这里再包一层 optional，把「不拖启动」从约定变成结构
    // 保证（20261129 启动门加固）。
    optional(PlayerStyleConfig.load),
    // 官方播放页字号档（jk3/b 的 SP）同理：读失败回标准档，不拖启动。
    optional(ShortSeriesFontScale.load),
    // 解码器偏好必须先进内存：`NativePlayer.create` 在起播路径上直接读它，
    // 不能在那里再 await 读盘（见 DecoderPreferenceCache 的说明）。
    optional(DecoderPreferenceCache.load),
    // 离线缓存的记录箱启动即打开：播放器的离线命中只在 box 就绪时才查
    // （避免运行中途首次 openBox 失败产生游离异步错误）。可选数据，失败
    // 只退化为「本会话不查离线」。
    optional(HiveDramaDownloadStore.instance.warmUp),
    // 听书音频离线记录箱：与短剧箱分开，同样只在就绪时才查离线命中。
    optional(HiveAudioDownloadStore.instance.warmUp),
  ]);
  // 听书后台播放开关：异步读取 SharedPreferences，失败退化为默认开启。
  unawaited(AudioPreferences.instance.load());
  // 短剧「边看边往后缓存」的开关与集数：同一条装配链里读，避免播放页
  // 起来时还没加载完、拿默认值把用户关掉的开关又打开。
  unawaited(DramaCachePreferences.instance.load());
  // 详情页选集剧照开关（影视区 16:9 剧照瓦片）：读盘失败按默认开启，
  // 详情页 build 时就能拿到真值，不会先按文案格画一遍再跳版式。
  unawaited(EpisodeStillPreferences.instance.load());
  // 海报视频来源（TMDB / B站）与源图标包、单站自定义图标：启动即读盘，
  // 详情页与站点列表首帧就按用户选的来源/包画，不先闪默认再跳。
  unawaited(PosterVideoSourcePreferences.instance.load());
  unawaited(SiteIconPackService.instance.load());
  unawaited(SourceIconStore.instance.load());
  // 本地代理（FongMiTV 同款）：开关默认开，启动时读盘、开着就起服务
  // （9978 起找空闲端口），关着就不起；/proxy 的 do/siteKey 分发同
  // 时接线。失败只退化为「本次启动不常驻」，播放时按需再起，不挡启动。
  bindLocalProxyRoutes();
  // 网络容灾（GitHub 镜像回退 + DoH）：开关默认开、先读盘再装全局
  // HttpOverrides，让全应用 Dart 侧 HttpClient（含 package:http 与
  // 图片缓存管理器）在系统 DNS 失败/被污染时自动走加密 DNS 解析。
  // 覆盖不到的三条如实记账：Rust 核心解析在 Rust 侧、播放器原生
  // 取流、WebView 内核解析，都不在 Dart HttpClient 这层。
  unawaited(() async {
    try {
      await NetResiliencePreferences.instance.load();
      HttpOverrides.global = ResilientHttpOverrides();
    } catch (error, stack) {
      AppLog.w('startup', '网络容灾初始化失败，本次启动不启用', error: error, stack: stack);
    }
  }());
  unawaited(() async {
    try {
      await LocalProxyPreferences.instance.load();
      if (LocalProxyPreferences.instance.enabled.value) {
        await LocalMediaProxy.instance.start();
      }
    } catch (error, stack) {
      AppLog.w('startup', '本地代理启动失败，本次启动不常驻', error: error, stack: stack);
    }
  }());
  // 站点库：站点已随包内置（2026-11-28 取消激活令）——先静默
  // 装载打包站点库（资产内容戳判重、fail-soft 不挡启动），装
  // 载完再对账登记行；顺序串好，避免对账跑在装载前面白跑。
  // 旧的 ensureBuiltinJarSites()/ensureBuiltinImportedSites()
  // 启动调用仍保持解除（种子/jar 行由站点库行取代）。
  unawaited(() async {
    // 走读路径共用的就绪口：与切站弹窗/直播/管理页的补装共
    // 飞同一程（见 SiteLibraryService.ensureLoadedForRead）。
    await MidnightGate.load();
    await SiteLibraryService.instance.ensureLoadedForRead();
    await SourceRegistry.instance.syncSqlSites();
  }());
  // 内置 jar 启动时校验一次落盘：覆盖安装后指纹变了就重解，避免用户
  // 第一次点站才解包、还撞上并发（见 jar_bridge 的竞态修复说明）。
  // 尽力而为，不挡启动；已落盘且指纹对得上时只是两次 MD5 读盘。
  unawaited(
    JarBridge.verifyBuiltinJar(
      assetPath: zakatvJarAsset,
      configId: zakatvJarId,
      md5: zakatvJarMd5,
    ),
  );
  unawaited(
    JarBridge.verifyBuiltinJar(
      assetPath: youtubeJarAsset,
      configId: youtubeJarId,
      md5: youtubeJarMd5,
    ),
  );
  // （内置导入站的 ensureBuiltinImportedSites 启动调用同样已解除，
  // 见上方站点库对账说明。）
  // 插件系统接线（用户 2026-11-26 令）：试加载走 QuickJS 运行时
  // 探针；装/卸/启停后登记表对账；站 key 撞名判定查登记表 + 站表。
  // 接线只是赋值与单例构造，正常不会失败；仍包一层护栏：插件
  // 系统坏掉只能让插件功能不可用，不许拖住启动（20261129 加固）。
  try {
    IdjPluginStore.probeHandler = IdjRuntime(
      store: SourceRegistry.instance.idjStore,
    ).probe;
    IdjPluginStore.onInstalledChanged = () {
      unawaited(SourceRegistry.instance.syncIdjPluginSites());
    };
    // enc 插件站接线（2026-12-10 NEC 入库修复）：装/卸后登记表
    // 对账，装上的 enc 包进站点列表（插件区）。
    EncPluginStore.onInstalledChanged = () {
      unawaited(SourceRegistry.instance.syncEncPluginSites());
    };
    IdjPluginStore.siteKeyTaken = (siteKey) {
      if (SourceRegistry.instance.customById(siteKey) != null) return true;
      return allDramaSites.any((site) => site.id == siteKey);
    };
  } catch (error, stack) {
    AppLog.w('startup', '插件系统接线失败，插件功能本会话不可用', error: error, stack: stack);
  }
  // 内置代理设置（一期）：读盘并按「手动＞系统＞直连」裁决应用一次
  // 出口；失败退化为直连继续，不拖启动。
  unawaited(ProxySettingsStore.instance.load());
  // 自动代理（二期）：读盘恢复节点／订阅／开关，有节点时启动测活
  // 并应用最优节点；之后每 10 分钟定期测活切换。失败退化为当前
  // 出口继续，不拖启动。
  unawaited(
    ProxyAutoService.instance.load().then((_) {
      ProxyAutoService.instance.startPeriodic();
    }),
  );
  // 短剧切后台悬浮窗开关（#24）：异步读取，失败退化为默认关闭。
  unawaited(PlayerPreferences.loadFloatingWindow());
  // 系统画中画「按 Home 自动进窗」开关：异步读取，失败退化为默认关闭。
  unawaited(PlayerPreferences.loadPipAutoEnter());
  // 播放器内核选择（多内核批）：异步读取，失败退化为默认 EXO。
  unawaited(PlayerPreferences.loadKernel());
  // EXO 渲染方式（表面/纹理）：异步读取，失败退化为默认表面。
  unawaited(PlayerPreferences.loadRenderMode());
  // 离线缓存的网络门（官方 onNetChangeCheck）：断网/只剩计费链路时
  // 自动暂停下载队列，半成品保留。监听失败只退化为「无自动暂停」。
  try {
    Connectivity().onConnectivityChanged.listen((results) {
      final view = foldConnectivity(results);
      DramaDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
      AudioDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
      // 网络变化时重新裁决出口：用户开关 VPN/梯子后，系统代理变了，
      // 出口要跟着变（手动代理优先、其次系统代理、无代理回直连）；
      // 统一经代理设置层裁决，不再直接下发系统代理，避免冲掉手动
      // 设置；失败不抛、不影响下载队列的门控。
      unawaited(ProxySettingsStore.instance.reapply());
    });
  } catch (_) {
    // 监听连通性只为自动暂停下载；拿不到不构成启动失败，但值得留一条记录，
    // 否则「断网没自动暂停」会被当成下载器自己的 bug。
    AppLog.w('startup', '连通性监听注册失败，自动暂停下载不可用');
  }
  // 海报缓存的字节预算清扫：超额时删最旧的图。失败不影响任何页面。
  unawaited(PosterCache.instance.enforceBudget());
  // 列表滑动：内存解码图上限提到 192MB / 500 张（默认 100MB 下长滑
  // 150 张就逐出重解），与磁盘 256MB 预算同量级；小米 TRIM 通道仍可
  // 随时清掉内存缓存，不动磁盘。见 list_scroll_smooth.dart。
  ListScrollSmooth.configureImageCache();
  // 小米澎湃 OS 公平运行内存：注册 TRIM/KILL 通道回调。必须在启动时构造，
  // 否则广播到达时 Dart 侧还没有处理函数，原生侧只能按“未处理”回。
  // 注册失败只退化为「无公平内存回调」，不许拖住启动（20261129 加固）。
  try {
    FairMemoryService.instance.init();
  } catch (error, stack) {
    AppLog.w('startup', '公平内存回调注册失败，已跳过', error: error, stack: stack);
  }
  // 偏好整体读不到（平台存储异常）时全部偏好退化为默认值继续
  // 启动：偏好与本地数据是两回事，不许互相挡门（20261129 加固）。
  final sp = await _loadPreferencesOrNull();
  if (sp != null) {
    // Note: Optional preference schemas cannot block local data startup; see
    // .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md.
    final savedTheme = sp.get(themeModeKey);
    themeModeNotifier.value = themeModeFromName(
      savedTheme is String ? savedTheme : null,
    );
    // 墨水屏模式与深色模式同为可选偏好：读不到退化为关闭，不拖住启动。
    einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
    // 修仙体系：读盘（首次安装未建档时不静默注册，主界面弹创建档案弹窗）。
    unawaited(CultivationService.instance.ensureInitialized());
    // OLED 纯黑与墨水屏互斥；两个旧值同时为 true 时墨水屏优先。
    oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
    // 背景主题：读不到或非法值退化为默认，不拖住启动。
    backgroundNotifier.value = AppBackground.decode(
      sp.getString(backgroundKey),
      sp.getString(backgroundImageKey),
    );
    backgroundAnimationNotifier.value =
        sp.getBool(backgroundAnimationKey) ?? true;
    // 皮肤（整套界面风格）：读不到或非法值退化为仙侠，不拖住启动。
    skinNotifier.value = appSkinFromName(sp.getString(appSkinKey));
    // 播放页布局（短剧上下分屏/左右分栏）同样是可选偏好：读不到退化为
    // 沉浸式，不阻塞启动。
    PlayerLayoutPreferences.mode.value = PlayerLayoutPreferences.decode(
      sp.getString(PlayerLayoutPreferences.key),
    );
    // 短剧分区上次停在哪个频道（官方 SP `last_tab_type`）：同样只读一次，
    // 页面在 initState 同步取用，首帧不会先闪「推荐」。
    DramaChannelPreferences.load(sp);
    // 页面净化总开关（12.79 批5）：读不到退化为默认开，不拖住启动。
    PagePurifyPreferences.applyStored(sp.getBool(pagePurifyEnabledKey));
  }
}

/// 读 SharedPreferences 实例；平台存储异常时回 null（调用方按
/// 「全部偏好用默认值」降级），不让偏好层把启动门挡死。
Future<SharedPreferences?> _loadPreferencesOrNull() async {
  try {
    return await SharedPreferences.getInstance();
  } catch (error, stack) {
    AppLog.w('startup', '偏好读取失败，本次启动使用默认值', error: error, stack: stack);
    return null;
  }
}

class FqApp extends StatefulWidget {
  const FqApp({super.key});

  @override
  State<FqApp> createState() => _FqAppState();
}

class _FqAppState extends State<FqApp> {
  // Official tabbar + 18dp applies on every page. Our floating dock is 64
  // high with an 8px gap; the desktop shell has no bottom bar.
  final _audioRoutes = AudioFloatingRoutes(
    defaultBottomInset: isWindowsDesktop ? 0 : 72,
  );
  // Desktop fullscreen reparents the content; keep the playback owner alive.
  final _audioScopeKey = GlobalKey();
  final _navigatorKey = isWindowsDesktop
      ? DesktopPlatform.navigatorKey
      : GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    // 外部打开导入（导入核查第二卷）：首帧后绑定 intake 呈现
    // 协调——用户在电报/文件管理器里点开站源文件选本 App 时，
    // 原生层送来的文件在这里排队分流导入并给中文结果。桌面版
    // 没有原生接收侧，绑定后两路来源都自然静默。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ExternalIntakePresenter.instance.bind(_navigatorKey);
      // 挂载库后台补线「补好提醒」：同点位绑定（2 秒浮层、
      // 只报喜、合并、只提醒一次，见呈现器文件头）。
      MountedRefillNoticePresenter.instance.bind(_navigatorKey);
      // 一键检测报告从根导航出：用户中途关掉站点库弹窗也弹得到
      // （2026-12-08 用户令）。
      SiteDetectReportPresenter.instance.bind(_navigatorKey);
      // 海阔口令剪贴板全局监听（二期）：回前台＋冷启首帧各查
      // 一次，任意页面都能弹导入确认（三护栏在检测函数里）。
      HaikuoClipboardMonitor.instance.install(
        contextProvider: () => _navigatorKey.currentContext,
      );
    });
  }

  @override
  void dispose() {
    BackendService.instance.cancelStartupTimeout();
    _audioRoutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 网页引擎取页绑定导航键：伍果走 WebView 过指纹门，取页时往导航
    // 的 Overlay 里插离屏页；绑定是幂等赋值，每次重建都可跑。
    WebViewPageFetcher.bind(_navigatorKey);
    MaccmsContentClient.defaultWebFetch = WebViewPageFetcher.fetch;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: einkModeNotifier,
          builder: (context, eink, _) {
            return ListenableBuilder(
              listenable: Listenable.merge([
                oledModeNotifier,
                backgroundNotifier,
                skinNotifier,
                DetailWallpaperScope.instance.depth,
              ]),
              builder: (context, _) {
                final oled = oledModeNotifier.value;
                final background = backgroundNotifier.value;
                final skin = skinNotifier.value;
                // 墨水屏强制浅色纯黑白：深色反白在墨水屏上残影最重。
                final effectiveMode = eink ? ThemeMode.light : mode;
                return MaterialApp(
                  navigatorKey: _navigatorKey,
                  navigatorObservers: [_audioRoutes],
                  builder: (context, child) {
                    final playback = AudioPlaybackScope(
                      key: _audioScopeKey,
                      navigatorKey: _navigatorKey,
                      recentListen: loadRecentListen,
                      child: child ?? const SizedBox.shrink(),
                    );
                    // mui 本地化补在 Navigator 之上：外壳是 SDK MaterialApp，
                    // 只提供 SDK 型的 MaterialLocalizations；material_ui 的
                    // showModalBottomSheet/showDialog 在调用点与路由里都要 mui
                    // 自己的那份（见 reader_material_localizations.dart）。
                    // Localizations.override 是叠加式合并，SDK 的 delegates
                    // 仍在，不动 localizationsDelegates 那行（#79 钉住它）。
                    final framed = ReaderMaterialLocalizations(
                      child: AudioFloatingRouteScope(
                        routes: _audioRoutes,
                        child: isWindowsDesktop
                            ? DesktopAppFrame(child: playback)
                            : playback,
                      ),
                    );
                    // 图片背景：图片铺满 + 半透明罩（浅色罩白、深色罩黑），
                    // 正文颜色按主题亮度来，罩住后仍可读；墨水屏不铺图。
                    // 详情页打开时不铺：详情页自带海报/剧照背景，首页壁纸
                    // 再铺一层会跟海报割裂（见 DetailWallpaperScope）。
                    if (!eink &&
                        background.isImage &&
                        background.imagePath != null &&
                        !DetailWallpaperScope.instance.suppressed) {
                      final isDark =
                          Theme.of(context).brightness == Brightness.dark;
                      final scrim = isDark ? Colors.black : Colors.white;
                      return ImportProgressMiniBarHost(
                        navigatorKey: _navigatorKey,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: Image.file(
                                File(background.imagePath!),
                                fit: BoxFit.cover,
                                errorBuilder: (context, _, _) =>
                                    Container(color: scrim),
                              ),
                            ),
                            Positioned.fill(
                              child: Container(
                                color: scrim.withValues(alpha: 0.55),
                              ),
                            ),
                            framed,
                          ],
                        ),
                      );
                    }
                    return ImportProgressMiniBarHost(
                      navigatorKey: _navigatorKey,
                      child: framed,
                    );
                  },
                  title: '鸿蒙视界',
                  debugShowCheckedModeBanner: false,
                  // OLED 纯黑只在深色下生效（浅色时 createTheme 直接忽略）。
                  theme: _theme(
                    Brightness.light,
                    eink: eink,
                    oled: oled,
                    background: background,
                    skin: skin,
                  ),
                  darkTheme: _theme(
                    Brightness.dark,
                    eink: eink,
                    oled: oled,
                    background: background,
                    skin: skin,
                  ),
                  themeMode: effectiveMode,
                  // 全 App 文案是中文，系统文本菜单（复制/粘贴/全选）与 Material
                  // 内置文案也必须跟着中文：缺 delegates 时一律回退英文（#79）。
                  locale: const Locale('zh', 'CN'),
                  supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  home: AppBootstrap(
                    backendStarter: BackendService.instance.start,
                    child: const RootShell(),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  ThemeData _theme(
    Brightness brightness, {
    bool eink = false,
    bool oled = false,
    AppBackground? background,
    AppSkin skin = AppSkin.xianxia,
  }) => AppTheme.createTheme(
    brightness,
    einkMode: eink,
    oledMode: oled,
    background: background,
    skin: skin,
  );
}

/// Opens local data before any page can access LibraryStore's boxes. Failed
/// initialization is retryable without clearing or replacing the user's data.
/// See .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
///
/// When [backendStarter] is provided, the backend starts concurrently with
/// local-data init instead of waiting for it (the two chains are independent:
/// the backend only needs the asset bundle + app dir, never Hive/SharedPrefs
/// stores). The backend future is deliberately NOT awaited here: RootShell
/// awaits the same shared future (BackendService.start is idempotent) and
/// owns backend-error UI. When null (widget tests), no backend starts here.
class AppBootstrap extends StatefulWidget {
  final Widget child;
  final Future<void> Function()? initializer;
  final Future<void> Function()? backendStarter;

  const AppBootstrap({
    super.key,
    required this.child,
    this.initializer,
    this.backendStarter,
  });

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  bool _initializing = false;
  bool _ready = false;
  bool _failed = false;
  Future<void>? _backendFuture;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (_initializing || _ready) return;
    setState(() {
      _initializing = true;
      _failed = false;
    });
    // Start the backend before awaiting local data (see class doc): the
    // two chains run concurrently; a retry must not start it twice.
    _backendFuture ??= widget.backendStarter?.call();
    // Attach a no-op error handler so a backend failure is never reported
    // as an unhandled async error if RootShell never mounts to await the
    // same future (e.g. local-data init keeps failing). RootShell awaiting
    // the original future still observes the error.
    unawaited(_backendFuture?.then<void>((_) {}, onError: (_) {}));
    try {
      await (widget.initializer ?? _initializeLocalData)();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      // 这里不写日志：启动失败发生在持久化开启之前，而 AppLog 的写入会排到
      // 那条尚未完成的 I/O 之后（test/app_bootstrap_test.dart 的失败路径用例
      // 因此会挂到超时）。失败本身已经由界面的重试入口与 runZonedGuarded 呈现。
      if (mounted) setState(() => _failed = true);
    } finally {
      _initializing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_failed)
                  Icon(
                    LucideIcons.triangle_alert,
                    color: Theme.of(context).colorScheme.error,
                  )
                else
                  const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(_failed ? '无法读取本地数据' : '正在读取本地数据…'),
                if (_failed) ...[
                  const SizedBox(height: 8),
                  // 旧文案写「请检查设备可用空间」是误导：这道门失败
                  // 的真实原因多为数据目录/密钥/偏好等平台存储异常，
                  // 与空间无关（20261129 真机实报：空间剩 100 多 GB
                  // 照样挡门）。文案只说事实：暂时打不开、请重试。
                  const Text('本地数据暂时无法打开，请重试。', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: _initialize,
                    child: const Text('重试'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  final Future<void> Function()? backendStarter;

  const RootShell({super.key, this.backendStarter});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell>
    with SingleTickerProviderStateMixin {
  int _index = 0;

  /// 页签 id ↔ 页索引映射：下标即 LazyIndexedStack 的页索引，
  /// 顺序与 kBottomNavDefaultOrder 一致。页索引语义不变，底栏的
  /// 排序/隐藏只在这层映射之上做。
  static const List<String> _pageTabIds = kBottomNavDefaultOrder;

  /// 底栏页签偏好（顺序 + 隐藏集），变化时重建底栏。
  final BottomNavPrefs _bottomNavPrefs = BottomNavPrefs.instance;

  /// 底栏编辑态（长按页签进入）：拖动排序、点角标隐藏。
  bool _editingNav = false;
  bool _backendReady = false;

  /// 游戏 / 观影 3D 翻转切换的控制器（0..1：前半段旧页转走，
  /// 0.5 处换 tab，后半段新页转进来）。
  late final AnimationController _flipController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );

  /// 翻转进行中（防连点重复翻）。
  bool _flipping = false;

  /// 创建道友档案是否已读盘核对过（未核对完先显示加载，不闪创建页）。
  bool _profileChecked = false;

  /// 上次升境弹窗结算时的总修为（null 表示还没读盘）；修为只涨不跌，
  /// 跨过境界门槛时弹升境庆祝弹窗。
  int? _lastLevelUpXp;

  /// 升境庆祝弹窗是否正在显示（避免修为连续跳变时叠弹窗）。
  bool _levelUpDialogShowing = false;

  /// 底部导航「演员库」tab（2026-11-24 用户令：底部导航影视改成
  /// 演员库）：2026-11-29 用户令演员库门降到筑基期
  /// （unlockedActressLibrary，演员库自己的门），未到筑基显示
  /// 上锁页；首页影视区门（unlockedVideo，元婴）是另一把锁、
  /// 本批不动。门禁只看修为快照，不动修仙体系。
  Widget _actressLibraryTab() {
    if (!ActressModuleGate.available) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('演员库未安装\n到插件市场安装「演员库」插件后显示', textAlign: TextAlign.center),
        ),
      );
    }
    if (!MidnightGate.activated.value) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('18 成人内容未开启\n到设置里打开后显示演员库', textAlign: TextAlign.center),
        ),
      );
    }
    if (!CultivationService.instance.snapshot.unlockedActressLibrary) {
      return _actressLockedBody();
    }
    // 入口口径（2026-11-30 整搬批定版）：演员库整模块以火蚁
    // 版搬入，入口改指火蚁版主页 ActressNvkuPage（首页作品
    // 流/女优名单/游戏收藏三页签）；凡人旧原生页
    // （actress_library_native_page）与合并网页入口/桥/资源
    // 随整搬退役删除（裁决见整搬报告）。
    return ActressNvkuPage(
      repository: XiuxianAppRepository.shared,
      store: LocalStore.instance,
    );
  }

  /// 未到筑基期时的演员库上锁页：不露源名与站名，只写还差多少修为。
  Widget _actressLockedBody() {
    final snapshot = CultivationService.instance.snapshot;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 48, color: moyiMutedOnDark),
            const SizedBox(height: 16),
            const Text(
              '演员库需要筑基期',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '还差 ${snapshot.xpToActressLibrary} 修为（约 ${snapshot.episodesToActressLibrary} 集短剧）解锁，修为到了自动显示演员库。',
              textAlign: TextAlign.center,
              style: TextStyle(color: moyiBodyOnDark),
            ),
            const SizedBox(height: 16),
            MoyiGradientButton(
              label: '去我的页看进度',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const MinePage()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。
  final ScrollController _homeScroll = ScrollController();

  /// 上一次「重复点击底部首页 tab」的时间，用于 800ms 防抖。
  ///
  /// 官方对重复点击用 `throttleFirst(800L, MILLISECONDS)`
  /// （BookshelfVideoMultiTabFragment.java:101）。
  DateTime? _lastHomeTabRepeatAt;

  /// 底部 tab 被选中。重复点当前 tab 时回到首页顶部。
  ///
  /// 官方把它放在底部栏而不是页内：`onBottomTabRepeatClick()` 转发到当前
  /// fragment，最终是 `scrollToPosition(0)`（BookshelfVideoTabFragment.java:247）。
  /// 首页头部是普通 sliver（不是折叠 AppBar），把 offset 归零即等价，吸顶的
  /// 分类栏会自己重新吸住。
  void _selectTab(int index) {
    if (index != _index) {
      setState(() => _index = index);
      return;
    }
    if (index != 1) return; // 只有首页有 feed 需要回顶
    final now = DateTime.now();
    final last = _lastHomeTabRepeatAt;
    if (last != null && now.difference(last).inMilliseconds < 800) return;
    _lastHomeTabRepeatAt = now;
    if (!_homeScroll.hasClients) return;
    // 官方是瞬间跳转（scrollToPosition(0)），没有动画。
    _homeScroll.jumpTo(_homeScroll.position.minScrollExtent);
  }

  String? _backendError;

  @override
  void initState() {
    super.initState();
    // 短剧频道在推荐（视频流）与浅色页之间切换时，悬浮 dock 和系统导航栏
    // 要跟着换肤，所以停在壳层的 build 里监听。
    dramaLightPageNotifier.addListener(_onDramaChromeChanged);
    // 修为变化时刷新导航栏：演员库入口到筑基期才由锁变正常。
    CultivationService.instance.snapshotNotifier.addListener(
      _onCultivationChanged,
    );
    _bottomNavPrefs.addListener(_onBottomNavChanged);
    MidnightGate.activated.addListener(_onAdultToggleChanged);
    unawaited(_bottomNavPrefs.load());
    _startBackend();
    // 挂机游戏服务早启动：进游戏页之前定时器就跑起来，
    // 切到影视区看视频时修为与元宝照涨。
    unawaited(GameService.instance.ensureInitialized());
    // 硬门槛：先读盘核对有没有创建过道友档案；没建档时主界面不挂，
    // 只显示全屏创建人物界面（无跳过、无关闭、返回键也绕不过去），
    // 建档落盘后才进主界面。
    unawaited(_checkProfile());
  }

  void _onDramaChromeChanged() {
    if (mounted) setState(() {});
  }

  void _onBottomNavChanged() {
    if (mounted) setState(() {});
  }

  /// 18 开关切换即时生效：关时若停在演员库页回首页，底栏入口随之显隐。
  void _onAdultToggleChanged() {
    if (!mounted) return;
    if (!MidnightGate.activated.value && _index == 3) _index = 1;
    setState(() {});
  }

  /// 编辑态点角标隐藏页签：被守卫拦下（只剩最后一个可见页签）
  /// 时给中文提示。
  Future<void> _onHideNavTab(String id) async {
    final ok = await _bottomNavPrefs.hide(id);
    if (!ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('至少保留一个页签')));
    }
  }

  void _onCultivationChanged() {
    if (mounted) setState(() {});
    _maybeShowLevelUpDialog();
  }

  /// 读盘核对道友档案：核对完才决定显示创建页还是主界面，
  /// 免得已建档的用户首帧先闪一下创建页。
  ///
  /// 读盘失败不许把界面永远挂在「正在读取本地数据…」上
  /// （20261129 启动门加固）：记日志后照常置核对完成，按当前
  /// 快照（读不到即默认未建档）走创建页/主界面判定。
  Future<void> _checkProfile() async {
    try {
      await CultivationService.instance.ensureInitialized();
    } catch (error, stack) {
      AppLog.e('startup', '修仙档案读盘失败，按默认快照继续', error: error, stack: stack);
    }
    if (!mounted) return;
    _lastLevelUpXp ??= CultivationService.instance.snapshot.totalXp;
    setState(() => _profileChecked = true);
  }

  /// 修为跨过境界门槛时弹升境庆祝弹窗（列新解锁的内容区与成人站档位）。
  /// 首次读盘只记基线不弹；弹窗显示期间的跳变先记着，关掉后重算再弹，
  /// 不叠弹窗、不漏境界。
  void _maybeShowLevelUpDialog() {
    if (!mounted || _levelUpDialogShowing) return;
    final currentXp = CultivationService.instance.snapshot.totalXp;
    final lastXp = _lastLevelUpXp;
    if (lastXp == null) {
      _lastLevelUpXp = currentXp;
      return;
    }
    if (currentXp <= lastXp) {
      _lastLevelUpXp = currentXp;
      return;
    }
    final crossed = crossedRealmIndexes(lastXp, currentXp);
    if (crossed.isEmpty) {
      _lastLevelUpXp = currentXp;
      return;
    }
    _lastLevelUpXp = currentXp;
    _levelUpDialogShowing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _levelUpDialogShowing = false;
        return;
      }
      await showCultivationLevelUpDialog(
        context,
        crossedRealmIndexes: crossed,
        adultRegistryOrder: adultVideoSiteOrder,
        newXp: currentXp,
      );
      _levelUpDialogShowing = false;
      // 关掉后重算一次：弹窗期间又有跳变时补弹，不漏境界。
      _maybeShowLevelUpDialog();
    });
  }

  /// A backend (re)start already in flight. Retries tapped twice must not
  /// start the core twice; the guard also keeps a retry from flashing the
  /// loading screen — while it runs, the old error stays on the degraded
  /// banner and the main UI stays up (see [_degradedShell]).
  bool _backendStarting = false;

  Future<void> _startBackend() async {
    if (_backendStarting) return;
    _backendStarting = true;
    try {
      await (widget.backendStarter ?? BackendService.instance.start)();
      if (mounted) {
        setState(() {
          _backendReady = true;
          _backendError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _backendError = '$e';
        });
      }
    } finally {
      _backendStarting = false;
    }
  }

  /// Degraded shell: the normal main UI with a banner on top saying the
  /// local service failed and some features are unavailable, plus a retry
  /// that really restarts the core and an offline-reading entry. Used when
  /// the backend never came up (e.g. its loopback port stayed held by a
  /// stale process) instead of blocking the whole app on a failure page.
  Widget _degradedShell(Widget shell) {
    final error = _backendError;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.triangle_alert, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('本地服务启动失败，部分功能不可用')),
                    TextButton(
                      onPressed: _startBackend,
                      child: const Text('重试'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const CachedBooksPage(),
                        ),
                      ),
                      child: const Text('离线阅读'),
                    ),
                  ],
                ),
              ),
            ),
            if (error != null)
              // 报错可能很长（测试里 80 行）：直接放 Column 会溢出；
              // 用剩余高度滚动，长报错可滚着看，不顶掉下面的主界面。
              Flexible(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 4,
                    ),
                    child: Text(
                      error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, color: Colors.red),
                    ),
                  ),
                ),
              ),
            Expanded(child: shell),
          ],
        ),
      ),
    );
  }

  /// 本地阅读数据降级态（LibraryStore/ShelfStore 真箱打不开、
  /// 以临时空箱兜底本会话）：主界面照常打开，顶一条横幅说明
  /// 历史与书架本会话为空、原数据未动，并给真重试（重新走
  /// 两库 init，密钥恢复后横幅自动消失）。与本地服务降级横幅
  /// （[_degradedShell]）同款式、两回事，可同时出现。
  bool get _localDataDegraded =>
      LibraryStore.instance.initDegraded || ShelfStore.instance.initDegraded;

  Future<void> _retryLocalData() async {
    try {
      await LibraryStore.instance.init();
    } catch (_) {
      // init 内部已降级处理；连临时箱都开不出时保留横幅现状。
    }
    try {
      await ShelfStore.instance.init();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Widget _localDataDegradedShell(Widget shell) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.triangle_alert, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('本地阅读数据暂时打不开，历史与书架本会话为空（原数据未动）'),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_retryLocalData()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: shell),
          ],
        ),
      ),
    );
  }

  /// 游戏 / 观影切换钮：像 3D 换界面一样翻转切换——
  /// 前半段旧界面转走（0→90 度），中点换 tab，
  /// 后半段新界面转进来（90 度→0）。
  /// 游戏切观影后游戏后台继续挂机（服务层定时器不停）；
  /// 观影切游戏后正在播的视频暂停。
  Future<void> _flipToTab(int index) async {
    if (_flipping) return;
    if (isWindowsDesktop) {
      if (desktopTab.value == index) return;
    } else if (_index == index) {
      return;
    }
    _flipping = true;
    if (index == 0) {
      unawaited(NativePlayer.pauseOthers());
    }
    await _flipController.animateTo(
      0.5,
      duration: const Duration(milliseconds: 300),
    );
    if (!mounted) {
      _flipping = false;
      return;
    }
    if (isWindowsDesktop) {
      desktopTab.value = index;
    } else {
      setState(() => _index = index);
    }
    await _flipController.animateTo(
      1.0,
      duration: const Duration(milliseconds: 300),
    );
    if (mounted) _flipController.value = 0;
    _flipping = false;
  }

  /// 给翻转切换包一层 3D 旋转（带透视的 rotateY）。
  Widget _flipWrap(Widget child) {
    return AnimatedBuilder(
      animation: _flipController,
      builder: (context, child) {
        final value = _flipController.value;
        final angle = value <= 0.5 ? value * math.pi : (1 - value) * math.pi;
        return Transform(
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0015)
            ..rotateY(angle),
          alignment: Alignment.center,
          child: child,
        );
      },
      child: child,
    );
  }

  @override
  void dispose() {
    dramaLightPageNotifier.removeListener(_onDramaChromeChanged);
    CultivationService.instance.snapshotNotifier.removeListener(
      _onCultivationChanged,
    );
    _bottomNavPrefs.removeListener(_onBottomNavChanged);
    _homeScroll.dispose();
    _flipController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 硬门槛：读盘没核对完先显示加载；核对完未建档时只显示全屏创建人物
    // 界面（创建页自带 PopScope 禁返回，没有跳过/关闭），建档落盘后
    // 快照监听会重建、自动进主界面；本地服务在后台照常启动。
    if (!_profileChecked) {
      return const _BootLoading(label: '正在读取本地数据…');
    }
    if (!CultivationService.instance.snapshot.hasProfile) {
      return CultivationCreatePage(
        onCreated: () {
          if (mounted) setState(() {});
        },
      );
    }
    // 本地服务起不来也不整页拦死：还没出结果时只显示加载；一旦失败就进
    // 主界面、顶一条横幅提示部分功能不可用（见 [_degradedShell]），失败
    // 原因仍留在横幅里，重试点下去重新拉起核心。
    final backendDegraded = !_backendReady && _backendError != null;
    if (!_backendReady && !backendDegraded) {
      return _BootLoading(
        label: '正在启动本地服务...',
        action: TextButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const CachedBooksPage()),
          ),
          icon: const Icon(LucideIcons.download),
          label: const Text('离线阅读'),
        ),
      );
    }
    final Widget shell;
    if (isWindowsDesktop) {
      shell = ValueListenableBuilder<int>(
        valueListenable: desktopTab,
        builder: (context, index, _) {
          AudioFloatingRouteScope.configure(context, hidden: index == 2);
          return _flipWrap(
            LazyIndexedStack(
              index: index,
              children: [
                GamePage(
                  active: index == 0,
                  onExit: () => desktopTab.value = 1,
                  onOpenFilmTab: () => desktopTab.value = 3,
                  onOpenDramaTab: () => desktopTab.value = 2,
                  onSwitchToVideo: () => _flipToTab(3),
                ),
                const HomePage(),
                DramaPage(active: index == 2),
                _actressLibraryTab(),
                const LivePage(),
                LibraryPage(
                  onBrowse: () => desktopTab.value = 1,
                  onFindDrama: () => desktopTab.value = 2,
                ),
                const ServiceCenterPage(),
                const MinePage(),
              ],
            ),
          );
        },
      );
    } else {
      AudioFloatingRouteScope.configure(context, hidden: _index == 2);
      final palette = HomePalette.of(context);
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final isDramaTab = _index == 2;
      // 短剧的推荐频道压在全屏视频流上，dock 用深色玻璃。
      final dramaOnVideo = isDramaTab && !dramaLightPageNotifier.value;
      // 墨水屏模式：本 build 由 Theme 变化触发重建（上面读了 Theme.of），
      // 这里直接读 notifier 当前值即可拿到最新开关，不另加监听。
      final eink = einkModeNotifier.value;
      // 第 27 轮背景全换补漏：全页已是魔蚁深紫蓝渐变底，底部导航 dock 与
      // 顶栏也必须走深底（墨水屏除外：白底黑字另有分支）。原来只在深色外观
      // 或短剧视频流时用深色 dock，浅色外观下是白底圆角条，与深底整页脱节。
      final glassDark =
          activeBackgroundPalette()?.dark ?? (!eink || isDark || dramaOnVideo);
      // OLED 纯黑只在深色外观下生效，浅色 / 墨水屏时该值为 false。
      final oled = oledActive();
      // 底栏编辑态：游戏页签选中时整条底栏隐藏（见下方
      // bottomNavigationBar），编辑态也随之不生效。
      final editingNav = _editingNav && _index != 0;
      final actressUnlocked =
          CultivationService.instance.snapshot.unlockedActressLibrary;
      final navUnselectedColor = eink
          ? Colors.black
          : (activeBackgroundPalette()?.muted ??
                (glassDark
                    ? Colors.white.withValues(alpha: 0.65)
                    : palette.muted));
      // 皮肤决定底栏形态：仙侠（默认）是左右留白、四角全圆的浮动胶囊；霓虹
      // 是贴底通栏、只圆上两个角。墨水屏沿用浮动胶囊（纯黑白下不需要第二套
      // 形态，也免得贴底条与手势区打架）。
      final navTokens = AppSkinTokens(skinNotifier.value);
      final navFloating = navTokens.navFloating || eink;
      final navPadding = navFloating
          ? const EdgeInsets.fromLTRB(16, 0, 16, 8)
          : EdgeInsets.zero;
      final navRadius = navFloating
          ? BorderRadius.circular(28)
          : BorderRadius.vertical(top: Radius.circular(navTokens.navRadius));
      final navBar = EditableBottomNavBar(
        showLabels: true,
        tabs: bottomNavTabDefs(
          // 18 开关关：演员库底栏入口隐藏。
          MidnightGate.activated.value
              ? _bottomNavPrefs.visibleIds
              : _bottomNavPrefs.visibleIds.where((id) => id != 'actress'),
          actressUnlocked: actressUnlocked,
          actressIconBuilder: (fallback) =>
              ActressNavAvatarIcon(fallback: fallback),
        ),
        // 当前页页签已被隐藏时 _pageTabIds[_index] 不在可见列表里，
        // 控件内无页签命中即无选中态，不会崩。
        selectedId: _pageTabIds[_index],
        editing: editingNav,
        selectedColor: eink ? Colors.black : HomePalette.accent,
        selectedIconColor: eink ? Colors.white : HomePalette.accent,
        selectedLabelColor: eink
            ? Colors.black
            : (glassDark ? HomePalette.accent : palette.accentText),
        unselectedColor: navUnselectedColor,
        indicatorColor: eink
            ? Colors.black
            : HomePalette.accent.withValues(
                alpha: glassDark ? navTokens.navIndicatorAlpha : 0.12,
              ),
        onSelect: (id) => _selectTab(_pageTabIds.indexOf(id)),
        onEnterEdit: () => setState(() => _editingNav = true),
        onHide: (id) => unawaited(_onHideNavTab(id)),
        onMove: (id, target) => unawaited(_bottomNavPrefs.move(id, target)),
      );

      // 皮肤决定「深色 chrome」的色系：仙侠沿用魔蚁深紫 #1A0F3C；霓虹换成
      // 更冷的近黑紫，配玫红细线，与仙侠的紫金气质一眼区分开。
      // 仙侠沿用魔蚁深紫；霓虹近黑紫；Koreplay 用中性近黑灰。
      final skin = skinNotifier.value;
      // 九档主题色板优先于皮肤 chrome 色（全变口径）。
      final chromeFill =
          activeBackgroundPalette()?.dialog ??
          switch (skin) {
            AppSkin.neon => const Color(0xFF141021),
            AppSkin.koreplay => const Color(0xFF17181D),
            AppSkin.xianxia => moyiSheetFillNow,
          };
      final navFill =
          activeBackgroundPalette()?.dialog ??
          switch (skin) {
            AppSkin.neon => const Color(0xFF110C1D),
            AppSkin.koreplay => const Color(0xFF131418),
            AppSkin.xianxia => moyiSheetFillNow,
          };

      // 编辑态工具条：坐在 dock 上方的一条深色圆角条。
      final navEditBar = Container(
        decoration: BoxDecoration(
          color: chromeFill,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: moyiInkNow.withValues(alpha: 0.16),
            width: 0.8,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '拖动排序 · 点 － 隐藏',
                style: TextStyle(fontSize: 12.5, color: moyiInkNow),
              ),
            ),
            // 「管理」按钮是「我的」页签被隐藏后的后路：移动端设置页入口
            // 只在「我的」页顶栏齿轮，「我的」隐藏后从那里够不着设置；
            // 长按底栏进编辑态、点这里仍能打开底部导航管理页恢复页签。
            TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const BottomNavManagePage(),
                ),
              ),
              child: const Text('管理'),
            ),
            TextButton(
              onPressed: () => setState(() => _editingNav = false),
              child: const Text('完成'),
            ),
          ],
        ),
      );

      // 静态半透明底：与毛玻璃同色，供短剧 tab 复用（短剧 tab 背后是每帧
      // 变化的视频流，BackdropFilter 每帧重算模糊，GPU 满负荷；该 tab 下
      // 用静态底，外观几乎不变；切出短剧 tab 后恢复毛玻璃）。OLED 纯黑直接
      // 用不透明的近黑底：纯黑画布上毛玻璃只会晕出一圈灰，还白白模糊每帧。
      // 第 27 轮背景全换补漏：其余 tab 的 dock 不再是白底（浅灰色圆角条），
      // 改实色深紫 moyiSheetFillNow，与顶栏统一；短剧视频流仍沿用原来的深色
      // 玻璃（背后是视频流，半透明 + 静态底是省 GPU 的做法，不动）。
      // 贴底通栏形态：底栏内容自己让开手势区（SafeArea 的 bottom 已关）。
      final restingBottomInset = navFloating
          ? 0.0
          : MediaQuery.paddingOf(context).bottom;
      // 玻璃拟态（2026-12-09 用户令「底部导航栏使用玻璃」）：此前已有
      // BackdropFilter，但填充是实色 navFill，模糊被实色盖住看不出玻璃。
      // 改半透明渐变填充（上亮下透）+ 高光细描边，内容从栏下透出；
      // 墨水屏仍实色白（下方分支），OLED 纯黑画布仍近黑实色，短剧
      // 视频流仍静态半透明底不跑模糊（省 GPU 口径不变）。
      final staticNavBar = Container(
        decoration: BoxDecoration(
          gradient: oled || dramaOnVideo
              ? null
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    navFill.withValues(alpha: glassDark ? 0.62 : 0.72),
                    navFill.withValues(alpha: glassDark ? 0.45 : 0.58),
                  ],
                ),
          color: oled
              ? const Color(0xFF0C0C0E)
              : (dramaOnVideo
                    ? const Color(0xFF161619).withValues(alpha: 0.72)
                    : null),
          borderRadius: navRadius,
          border: navFloating
              ? Border.all(
                  color: moyiInkNow.withValues(alpha: 0.22),
                  width: 0.8,
                )
              : Border(
                  top: BorderSide(
                    color: palette.line.withValues(alpha: 0.9),
                    width: 0.8,
                  ),
                ),
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: restingBottomInset),
          child: navBar,
        ),
      );

      // 系统导航栏（Android 底部系统自绘的那条）按当前画布取色。Flutter 的
      // light / dark 两套预设都把它写成纯黑底 + 白图标，浅色页面下会在最底部
      // 留一条突兀的黑带；短剧只有视频流（推荐）背后是视频，仍用黑。
      // 第 27 轮背景全换补漏：各页已是魔蚁深紫蓝底，系统导航栏底色跟顶栏 /
      // 底部 dock 统一用实色深紫 moyiSheetFillNow，不再是浅色画布色；墨水屏除外。
      final lightSystemIcons = eink
          ? (dramaOnVideo || isDark)
          : (activeBackgroundPalette()?.dark ?? true);
      shell = Scaffold(
        // 壳层画布：透明顶栏（影视 / 我的页 AppBar）透出的是这里。浅色外观下
        // 主题画布是白色，顶栏“影视 / 游戏 / 分类”一行与状态栏下方就是那块
        // 浅色底（白字“分类”在上面发白）；全页已是魔蚁深紫蓝，壳层画布跟顶栏
        // 统一用实色深紫，墨水屏除外。
        backgroundColor: eink ? null : chromeFill,
        extendBody: true,
        // 状态栏图标亮度挂在壳层、按选中 tab 切换：短剧页是黑底视频流（官方
        // SeriesMallFragment 的透明顶栏直接压在 feed 上），深色图标在黑底上
        // 整条状态栏都看不见，必须浅色；其余三页浅色底用深色。样式放壳层而不是
        // 各页内部，是因为 IndexedStack 里未选中的页不参与绘制，页内
        // AnnotatedRegion 切走后会残留上一个页的样式。
        // 第 27 轮背景全换补漏：各页顶栏已是深底，状态栏图标一律浅色才看得清
        // （墨水屏白底除外，仍按原来的深色图标）。
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value:
              (lightSystemIcons
                      ? SystemUiOverlayStyle.light
                      : SystemUiOverlayStyle.dark)
                  .copyWith(
                    systemNavigationBarColor: dramaOnVideo
                        ? Colors.black
                        : (eink ? palette.canvas : chromeFill),
                    systemNavigationBarDividerColor: dramaOnVideo
                        ? Colors.black
                        : (eink ? palette.canvas : chromeFill),
                    systemNavigationBarIconBrightness: lightSystemIcons
                        ? Brightness.light
                        : Brightness.dark,
                  ),
          child: _flipWrap(
            LazyIndexedStack(
              index: _index,
              children: [
                GamePage(
                  active: _index == 0,
                  onExit: () => setState(() => _index = 1),
                  onOpenFilmTab: () => setState(() => _index = 3),
                  onOpenDramaTab: () => setState(() => _index = 2),
                  onSwitchToVideo: () => _flipToTab(3),
                ),
                HomePage(scrollController: _homeScroll),
                DramaPage(active: _index == 2),
                _actressLibraryTab(),
                const LivePage(),
                // 空书架上的「去书城找书」切回首页 tab；收藏空态的「找短剧」
                // 切到短剧 tab。
                LibraryPage(
                  onBrowse: () => setState(() => _index = 1),
                  onFindDrama: () => setState(() => _index = 2),
                ),
                const ServiceCenterPage(),
                const MinePage(),
              ],
            ),
          ),
        ),
        // 游戏 tab 全屏战场：底部导航藏掉，不遮战场；出游戏靠
        // 游戏内「离开」钮或右上角「观影」切换钮。
        bottomNavigationBar: _index == 0
            ? null
            : SafeArea(
                top: false,
                left: false,
                right: false,
                // 贴底通栏（霓虹皮肤）时底部安全区不再由 SafeArea 推上面，改成
                // 底栏自己的内边距，否则手势条下方会露出一条画布色缝。
                bottom: navFloating,
                child: Padding(
                  padding: navPadding,
                  child: RepaintBoundary(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (editingNav) navEditBar,
                        if (editingNav) const SizedBox(height: 8),
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: navRadius,
                            // 贴底形态没有悬浮阴影，改用一条顶边把底栏和内容分开。
                            border: navFloating
                                ? null
                                : Border(
                                    top: BorderSide(
                                      color: palette.line.withValues(
                                        alpha: 0.9,
                                      ),
                                      width: 0.8,
                                    ),
                                  ),
                            // 墨水屏：阴影是灰阶 + 刷新残影来源，直接去掉，改用实线边框。
                            boxShadow: eink || !navFloating
                                ? null
                                : [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: glassDark ? 0.38 : 0.08,
                                      ),
                                      blurRadius: 22,
                                      offset: const Offset(0, 8),
                                    ),
                                    BoxShadow(
                                      color: HomePalette.accent.withValues(
                                        alpha: glassDark ? 0.06 : 0.03,
                                      ),
                                      blurRadius: 14,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                          ),
                          child: ClipRRect(
                            borderRadius: navRadius,
                            // 墨水屏：BackdropFilter 毛玻璃会把底部栏变成一团灰，改实色。
                            // 短剧 tab：背后是每帧变化的视频流，BackdropFilter 每帧都要
                            // 重算模糊，GPU 一直满负荷；该 tab 下改用同色静态半透明底，
                            // 外观几乎不变，省掉每帧重栅格化。切出短剧 tab 后恢复毛玻璃。
                            child: eink
                                ? Container(
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: navRadius,
                                      border: Border.all(
                                        color: Colors.black,
                                        width: 0.8,
                                      ),
                                    ),
                                    child: navBar,
                                  )
                                : isDramaTab || oled
                                ? staticNavBar
                                : BackdropFilter(
                                    filter: ImageFilter.blur(
                                      sigmaX: 16,
                                      sigmaY: 16,
                                    ),
                                    child: staticNavBar,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      );
    }
    final wrapped = _localDataDegraded ? _localDataDegradedShell(shell) : shell;
    return backendDegraded ? _degradedShell(wrapped) : wrapped;
  }
}

/// 启动/加载页（2026-12-04 用户令）：原来是个转圈，用户要「图标里的人物
/// 头像胶卷跟着转」——改成把 App 图标裁成圆盘慢慢旋，像胶卷盘在卷，底下
/// 一行文案；「离线阅读」这类入口原样挂在文案下面。
///
/// 透明圆裁 + 匀速旋转，不闪、不吃内存：图标是包内资源，一次解码复用。
class _BootLoading extends StatefulWidget {
  const _BootLoading({required this.label, this.action});

  /// 文案：读盘/起服务两种。
  final String label;

  /// 文案下面的入口（启动服务时是「离线阅读」），没有就不占位。
  final Widget? action;

  @override
  State<_BootLoading> createState() => _BootLoadingState();
}

class _BootLoadingState extends State<_BootLoading>
    with SingleTickerProviderStateMixin {
  // 9 秒一圈：看得见在转，又不至于转得人心慌。
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RotationTransition(
                  turns: _spin,
                  child: ClipOval(
                    child: Image.asset(
                      'assets/images/app_logo.webp',
                      width: 132,
                      height: 132,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  widget.label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (widget.action != null) widget.action!,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
