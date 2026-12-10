import '../services/desktop_platform.dart';
import '../widgets/desktop_settings_body.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../cloud_drive/cloud_drive_browse_page.dart';
import '../cloud_drive/cloud_drive_screen.dart';
import '../cloud_drive/pan_scrape_auto_queue.dart';
import '../cloud_drive/pan_scrape_settings.dart';
import '../cloud_drive/pan_scrape_settings_page.dart';
import '../services/app_skin.dart';
import '../services/app_theme.dart';
import '../services/audio_preferences.dart';
import '../services/native_player.dart';
import '../services/player_enhance.dart';
import '../services/builtin_core_mode.dart';
import '../services/source_registry.dart';
import '../services/file_text_picker.dart';
import '../services/book_open_preferences.dart';
import '../services/episode_still_preferences.dart';
import '../services/film_strip_preview_preferences.dart';
import '../services/library_store.dart';
import '../services/live_settings.dart';
import '../services/midnight_gate.dart';
import '../services/player_menu_preferences.dart';
import '../services/page_purify.dart';
import '../services/subtitle_online.dart';
import '../services/site_health.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'bottom_nav_manage_page.dart';
import 'app_update_page.dart';
import 'bytevc2_verify_page.dart';
import 'cached_books_page.dart';
import 'cached_dramas_page.dart';
import 'cultivation_titles_page.dart';
import 'hongguo_device_page.dart';
import 'hongguo_login_page.dart';
import 'hongguo_route_status_page.dart';
import 'leekos_player_settings_page.dart';
import 'library_backup_page.dart';
import 'ai_source_page.dart';
import 'network_service_page.dart';
import 'onekey_py_page.dart';
import 'parse_center_page.dart';
import 'settings_category_page.dart';
import 'site_icon_pack_page.dart';
import 'source_management_page.dart';
import 'system_tts_settings_page.dart';
import 'text_replacement_page.dart';
import 'tmdb_settings_page.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';

import '../widgets/xp/xp_window_kit.dart';
import '../widgets/xp/xp_dialog_shell.dart';

/// Settings home: a list of category entries (PiliPlus multi-level
/// navigation). Each category opens its own CommonSetting-style page.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    // 开关读的是 ValueNotifier：先把持久化的值读出来，读到后自动重绘。
    unawaited(BookOpenPreferences.instance.load());
    unawaited(LiveSettingsStore.instance.load());
    // 内置代理不在设置首页 build 里触发 load：出口应用已在启动时
    // 由 main 统一做，进代理设置页时再读；首页行只读状态标签，
    // 避免每次重建都去读系统代理（还会在测试里留悬挂计时器）。
    final categories = <SettingsCategory>[
      SettingsCategory(
        icon: LucideIcons.palette,
        title: '外观',
        subtitle: '主题风格、主题模式、OLED 纯黑、背景主题、选集剧照、底部导航',
        // 用 builder 而不是固定 items：切到深色 / 切回浅色后，分类页重建
        // 时会重新判定，OLED 行不必退出重进就能出现或消失。
        // 播放页布局已按改造批迁进播放器「更多」菜单（设置值不丢、
        // 仍是 PlayerLayoutPreferences 同一支偏好）。
        // 2026-12-10 设置分类重排（1280）：播放预览、自动字幕、字幕显示、
        // 18 成人内容、内容过滤已按功能迁出本分类（见下「播放」「字幕」
        // 「内容」三类），本分类只留主题 / 布局 / 显示类；各行偏好本体
        // 与默认值均不动，只改分组归属。
        itemsBuilder: (context) => [
          _themeModeItem(),
          _skinItem(),
          if (isDarkAppearance(
            systemBrightness: MediaQuery.platformBrightnessOf(context),
          ))
            _oledModeItem(),
          _backgroundItem(),
          _backgroundAnimationItem(),
          _episodeStillsItem(),
          if (!isWindowsDesktop)
            SettingsItem(
              icon: LucideIcons.layout_grid,
              title: '底部导航管理',
              subtitle: '排序、隐藏与恢复底栏页签',
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BottomNavManagePage()),
              ),
            ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.play,
        title: '播放',
        subtitle: '播放预览、音频输出设备',
        items: [
          _filmStripPreviewItem(),
          // LeekOS 播放设置页（内核/悬浮窗/分类开关/字幕）：原分支在设置页
          // 新建「播放」分类入口；重排批已建同名「播放」类，入口并入本类，
          // 不重复建类（2026-12-10 集成解）。
          SettingsItem(
            icon: LucideIcons.play,
            title: '播放设置',
            subtitle: '内核 / 悬浮窗形态大小 / 分类开关 / 字幕',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const LeekosPlayerSettingsPage(),
              ),
            ),
          ),
          if (!isWindowsDesktop) _audioOutputItem(),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.captions,
        title: '字幕',
        subtitle: '自动字幕、字幕显示',
        items: [_autoSubtitleItem(), _subtitleVisibleItem()],
      ),
      SettingsCategory(
        icon: LucideIcons.shield_alert,
        title: '内容',
        subtitle: '成人内容开关、页面净化',
        items: [_adultContentItem(), _pagePurifyItem()],
      ),
      SettingsCategory(
        icon: LucideIcons.book_open,
        title: '阅读',
        subtitle: '阅读入口、正文替换',
        items: [
          _shelfDirectReaderItem(),
          _discoverDirectReaderItem(),
          SettingsItem(
            icon: LucideIcons.replace,
            title: '正文替换',
            subtitle: '自定义普通文本或正则替换规则',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TextReplacementPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.headphones,
        title: '听书',
        subtitle: '后台播放、通知栏控制与系统朗读',
        items: [
          _backgroundAudioItem(),
          if (!isWindowsDesktop) _audioCapsuleItem(),
          if (!isWindowsDesktop) _audioRateEngineItem(),
          SettingsItem(
            icon: LucideIcons.mic,
            title: '系统朗读',
            subtitle: '选择 TTS 引擎与语速，支持本地书',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SystemTtsSettingsPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.film,
        title: '短剧',
        subtitle: '工具',
        // 播放相关六行（默认静音/跳片头片尾/去广告/自动回退/悬浮窗/
        // 视频解码器）已按改造批迁进播放器「更多」菜单，设置值不丢、
        // 仍走各自原偏好；这里只留 bytevc2 验证这个工具入口（不搬）。
        // 直播设置整类同批摘除：解码行与播放器菜单重复、睡眠默认
        // 迁进直播全屏页的定时弹窗（同一支 LiveSettingsStore 偏好）。
        items: [
          // 内置核心状态（2026-12-09 定版）：默认空壳只番茄红果，
          // 核心从插件市场内核类安装/卸载切换，这里只报状态与去向。
          SettingsItem(
            icon: LucideIcons.package,
            title: '内置核心',
            subtitle: BuiltinCoreMode.isCoreInstalled
                ? '已安装：内置站全开（卸载回空壳）'
                : '空壳模式：只番茄红果，去「我的 → 插件市场 → 内核」安装全开',
            onTap: (context, _) {},
          ),
          if (!isWindowsDesktop)
            SettingsItem(
              icon: LucideIcons.file_video_camera,
              title: 'bytevc2 转码验证',
              subtitle: '验随包转码器在本机能否落盘、执行与真转码（43 轮验证）',
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const Bytevc2VerifyPage()),
              ),
            ),
          SettingsItem(
            icon: LucideIcons.link,
            title: '解析源聚合中心',
            subtitle: '多解析源聚合、按站路由、健康轮换，取流失败自动嗅探直链',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ParseCenterPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.route,
            title: '红果线路与协议',
            subtitle: '线路与协议参数自动同步状态，可手动同步',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HongguoRouteStatusPage()),
            ),
          ),
          // 2026-12-10 设置分类重排（1280）：「音频输出设备」已按功能
          // 迁入新建的「播放」分类，本分类不再重复挂同一行。
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.sparkles,
        title: '修仙',
        subtitle: '修为与境界',
        items: [
          SettingsItem(
            icon: LucideIcons.trophy,
            title: '称号排行',
            subtitle: '按修为排的 14 档称号，前三是特效称号',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CultivationTitlesPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.user,
        title: '账号',
        subtitle: '红果账号登录、云端收藏与续播',
        items: [
          SettingsItem(
            icon: LucideIcons.user,
            title: '红果账号',
            subtitle: '手机号登录 / 扫码登录，云端收藏、历史与预约',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HongguoLoginPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.smartphone,
            title: '红果设备身份',
            subtitle: '播放信息为空 / 被限流时检测与重置',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HongguoDevicePage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.film,
            title: 'TMDB',
            subtitle: 'TMDB key 与海报视频来源（TMDB / B站）',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TmdbSettingsPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.list,
        title: '站源',
        subtitle: '内置短剧、自定义与导入站源的开关与检测',
        items: [
          SettingsItem(
            icon: LucideIcons.list,
            title: '站源管理',
            subtitle: '开关站源、检测可用性、添加 MacCMS 与远程 JSON 站源',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SourceManagementPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.shapes,
            title: '源图标包',
            subtitle: '徽章包切换、整包下载到本地、单站自定义图标',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SiteIconPackPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.wand_sparkles,
            title: '一键写PY',
            subtitle: '输网址自动生成 py 并导入站源管理',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const OneKeyPyPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.wand_sparkles,
            title: 'AI 写源 / 改源',
            subtitle: '写新源、改旧源：模板探测生成，壳内未接 AI 模型',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AiSourcePage()),
            ),
          ),
          _siteHealthEnabledItem(),
          _siteHealthPickerSortItem(),
          _siteHealthClearItem(),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.book_open,
        title: '书源',
        subtitle: '导入阅读书源（JSON 文件）',
        items: [
          SettingsItem(
            icon: LucideIcons.book_plus,
            title: '书源导入',
            subtitle: '选择 JSON 文件或粘贴远程地址导入，自动识别',
            onTap: (context, _) => _showBookSourceImportDialog(context),
          ),
          SettingsItem(
            icon: LucideIcons.book_down,
            title: 'JSON 书源导入',
            subtitle: '选择 JSON 文件导入，支持单个或数组',
            onTap: (context, _) =>
                _showBookSourceImportDialog(context, jsonOnly: true),
          ),
        ],
      ),
      SettingsCategory(
        icon: LucideIcons.database,
        title: '数据',
        subtitle: '备份与恢复、缓存、阅读与播放历史',
        items: [
          SettingsItem(
            icon: LucideIcons.database,
            title: '备份与导入',
            subtitle: '本机备份、恢复与番茄书架导入',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LibraryBackupPage()),
            ),
          ),
          // 2026-12-10 服务中心清理：服务中心页与底栏「服务」页签全部
          // 去掉，8 张卡里只有云服务有用，移到设置「数据」类，点进去
          // 就是原来的云服务页（WebDAV / 115 等云盘）；其余 7 张不要。
          // 2026-12-10 网盘页清理（1281）：网盘页上的登入进本类——
          // 就是本项「云服务」（CloudDriveScreen，已有同类项，不另
          // 建）；网盘浏览单列一项，点进完整网盘主体（网盘切换／搜
          // 索全在，首页网盘档已撤下）；网盘页上的刮削设置也进本
          // 类（原网盘页 tune 按钮的落点，点进去就是原刮削设置页）。
          SettingsItem(
            icon: LucideIcons.cloud,
            title: '云服务',
            subtitle: 'WebDAV / 115 等云盘',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CloudDriveScreen()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.folder_search,
            title: '网盘浏览',
            subtitle: '网盘切换、搜索网盘视频',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const CloudDriveBrowsePage(),
              ),
            ),
          ),
          // 刮削设置（原网盘页 tune 按钮的落点）：点进原刮削设置页，
          // 返回带回新设置即重建后台刮削队列（与原多媒体页同口径）。
          SettingsItem(
            icon: LucideIcons.wand_sparkles,
            title: '刮削设置',
            subtitle: '网盘刮削：自动刮削、站点链、分类文件夹',
            onTap: (context, setState) async {
              final initial = await PanScrapeSettingsStore().load();
              if (!context.mounted) return;
              final next = await Navigator.push<PanScrapeSettings>(
                context,
                MaterialPageRoute(
                  builder: (_) => PanScrapeSettingsPage(initial: initial),
                ),
              );
              if (next == null) return;
              await PanScrapeAutoBootstrap.reloadSettings(next);
            },
          ),
          SettingsItem(
            icon: LucideIcons.bookmark,
            title: '小说离线缓存',
            subtitle: '离线续读、查看占用和清理缓存',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CachedBooksPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.clapperboard,
            title: '短剧离线缓存',
            subtitle: '短剧下载、离线播放和清理缓存',
            onTap: (context, setState) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CachedDramasPage()),
            ),
          ),
          _clearHistItem(),
        ],
      ),
      // 2026-12-10 设置合并（1281）：「网络」（内置代理与出口设置）
      // 与「服务」（本地接口地址与可用端点）合成一项「网络与服务」，
      // 点进去同一页：上半页代理设置、下半页本地接口，两边内容都在。
      SettingsCategory(
        icon: LucideIcons.network,
        title: '网络与服务',
        subtitle: '内置代理、本地接口地址与可用端点',
        pageBuilder: (_) => const NetworkServicePage(),
        items: const [],
      ),
      SettingsCategory(
        icon: LucideIcons.info,
        title: '关于',
        subtitle: '软件更新与版本',
        items: [
          SettingsItem(
            icon: LucideIcons.refresh_cw,
            title: '软件更新',
            subtitle: '检查新版本、下载并安装',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AppUpdatePage()),
            ),
          ),
        ],
      ),
    ];

    return SettingsScaffold(
      title: '设置',
      body: isWindowsDesktop
          ? DesktopSettingsBody(categories: categories)
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: [
                SettingsGroupCard(
                  children: [
                    for (final cat in categories)
                      SettingsRow(
                        icon: cat.icon,
                        iconTile: true,
                        title: cat.title,
                        subtitle: cat.subtitle,
                        onTap: () => _openCategory(context, cat),
                      ),
                  ],
                ),
              ],
            ),
    );
  }

  static void _openCategory(BuildContext context, SettingsCategory cat) {
    final pageBuilder = cat.pageBuilder;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            pageBuilder ??
            (_) => SettingsCategoryPage(
              title: cat.title,
              items: cat.items,
              itemsBuilder: cat.itemsBuilder,
            ),
      ),
    );
  }

  // ── 修仙 ──────────────────────────────────────────────────────────────

  // ── 书源 ──────────────────────────────────────────────────────────────

  /// 书源导入：选 JSON 文件导入，或在输入框粘贴远程书源地址 / JSON 内容。
  /// 导入时优先用输入框里的内容，按 classifyBookSourceInput 识别：
  /// http(s) 链接走远程拉取，JSON 对象/数组直接导入。导入走注册表
  /// 现成的 addLegadoImport / addLegadoRemote，导入后在站源管理里可见。
  Future<void> _showBookSourceImportDialog(
    BuildContext context, {
    bool jsonOnly = false,
  }) async {
    var text = '';
    var pickedName = '';
    // 选文件失败的文案：直接写在弹窗里（弹窗盖在页上，SnackBar 会被
    // 弹窗挡住看不见），与“选文件失败：原因”同款前缀。
    var pickError = '';
    final urlController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => XpAlertDialog(
          title: Text(jsonOnly ? 'JSON 书源导入' : '书源导入'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    final picked = await pickTextFile(
                      label: 'JSON',
                      extensions: ['json'],
                    );
                    if (picked == null) return;
                    setDialogState(() {
                      text = picked.content;
                      pickedName = picked.name;
                      pickError = '';
                    });
                  } catch (e) {
                    setDialogState(() => pickError = '选文件失败：$e');
                  }
                },
                icon: const Icon(Icons.folder_open),
                label: const Text('选择 JSON 文件'),
              ),
              const SizedBox(height: 8),
              Text(
                pickedName.isEmpty ? '未选择文件' : '已选：$pickedName',
                style: const TextStyle(fontSize: 12),
              ),
              if (pickError.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  pickError,
                  style: TextStyle(
                    fontSize: 12,
                    color: XpPalette.destructiveInk,
                  ),
                ),
              ],
              if (!jsonOnly) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: urlController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '远程书源地址',
                    hintText: '粘贴远程书源地址 http(s)://…',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setDialogState(() {}),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: (text.isEmpty && urlController.text.trim().isEmpty)
                  ? null
                  : () => Navigator.of(dialogContext).pop(true),
              child: const Text('导入'),
            ),
          ],
        ),
      ),
    );
    final typed = urlController.text.trim();
    urlController.dispose();
    if (confirmed != true || !context.mounted) return;
    // 优先用输入框里的内容（远程地址或 JSON），没填才用选中的文件内容。
    final effective = typed.isNotEmpty ? typed : text;
    final registry = SourceRegistry.instance;
    try {
      if (jsonOnly) {
        final trimmed = effective.trim();
        if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('所选文件不是 JSON 书源（单个或数组）')),
          );
          return;
        }
        final entries = await registry.addLegadoImport(effective);
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已导入 ${entries.length} 个书源')));
        return;
      }
      switch (classifyBookSourceInput(effective)) {
        case BookSourceImportKind.invalid:
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('输入内容不是有效的书源')));
        case BookSourceImportKind.remote:
          final entries = await registry.addLegadoRemote(effective.trim());
          if (!context.mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('已导入 ${entries.length} 个书源')));
        case BookSourceImportKind.json:
          final entries = await registry.addLegadoImport(effective);
          if (!context.mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('已导入 ${entries.length} 个书源')));
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  // ── 外观 ──────────────────────────────────────────────────────────────

  /// 主题风格：整套界面换皮——不只是换一个主色，卡片圆角与描边、顶栏
  /// 排版（居中 / 左对齐）、底栏形态（浮动胶囊 / 贴底通栏）都各走一套。
  /// 切换即时生效，且与「主题模式」「背景主题」互不影响。
  SettingsItem _skinItem() => SettingsItem(
    icon: LucideIcons.palette,
    title: '主题风格',
    subtitle: '整套界面换皮：配色、卡片、顶栏与底栏形态一起换',
    trailingBuilder: (context) => ListenableBuilder(
      listenable: skinNotifier,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            appSkinLabel(skinNotifier.value),
            style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
          ),
          const SizedBox(width: 4),
          Icon(LucideIcons.chevron_right, size: 18, color: moyiMutedOnDark),
        ],
      ),
    ),
    onTap: (context, setState) => _showSkinDialog(context),
  );

  Future<void> _showSkinDialog(BuildContext context) async {
    final selected = await showDialog<AppSkin>(
      context: context,
      builder: (c) => XpSimpleDialog(
        backgroundColor: moyiSheetFillNow,
        title: const Text('主题风格'),
        children: [
          RadioGroup<AppSkin>(
            groupValue: skinNotifier.value,
            onChanged: (v) {
              if (v != null) Navigator.pop(c, v);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final skin in AppSkin.values)
                  RadioListTile<AppSkin>(
                    value: skin,
                    title: Row(
                      children: [
                        Text(
                          appSkinLabel(skin),
                          style: const TextStyle(color: Colors.white),
                        ),
                        const SizedBox(width: 8),
                        // 三颗色点：让用户不进退出就能看出两套的配色差。
                        for (final color in _skinSwatches(skin))
                          Container(
                            width: 12,
                            height: 12,
                            margin: const EdgeInsets.only(right: 3),
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                                width: 0.6,
                              ),
                            ),
                          ),
                      ],
                    ),
                    subtitle: Text(
                      appSkinDescription(skin),
                      style: TextStyle(color: moyiMutedOnDark),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    await _setSkin(context, selected);
  }

  /// 预览用色点：主色、辅色、卡片底色（取深色档，弹窗本身是深色底）。
  List<Color> _skinSwatches(AppSkin skin) {
    final dark = AppSkinPalette(skin, dark: true);
    return [dark.accent, dark.secondary, dark.surface];
  }

  /// 皮肤落盘：写入后 MaterialApp / 首页 / 底栏按新皮肤重建；写盘失败只
  /// 提示不保存，界面仍按新皮肤显示（与其它外观偏好同口径）。
  Future<void> _setSkin(BuildContext context, AppSkin skin) async {
    skinNotifier.value = skin;
    try {
      final sp = await SharedPreferences.getInstance();
      if (!await sp.setString(appSkinKey, appSkinName(skin))) {
        throw StateError('Skin preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('主题风格已切换，但未能保存')));
      }
    }
  }

  /// 主题模式（参考 legado 的 themeMode）：跟随系统 / 浅色 / 深色 / 墨水屏
  /// 四选一，墨水屏既然也是一种外观就并进这个入口，不再单列一个开关。
  SettingsItem _themeModeItem() => SettingsItem(
    icon: LucideIcons.sun_moon,
    title: '主题模式',
    trailingBuilder: (context) => ListenableBuilder(
      listenable: Listenable.merge([themeModeNotifier, einkModeNotifier]),
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _appearance.label,
              style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevron_right, size: 18, color: moyiMutedOnDark),
          ],
        );
      },
    ),
    onTap: (context, setState) => _showThemeModeDialog(context),
  );

  /// 当前外观：墨水屏优先级最高（深色反白在墨水屏上残影最重），
  /// 没有开墨水屏时再按深色模式取值。
  _AppearanceChoice get _appearance {
    if (einkModeNotifier.value) return _AppearanceChoice.eink;
    switch (themeModeNotifier.value) {
      case ThemeMode.light:
        return _AppearanceChoice.light;
      case ThemeMode.dark:
        return _AppearanceChoice.dark;
      case ThemeMode.system:
        return _AppearanceChoice.system;
    }
  }

  Future<void> _showThemeModeDialog(BuildContext context) async {
    final selected = await showDialog<_AppearanceChoice>(
      context: context,
      builder: (c) => XpSimpleDialog(
        backgroundColor: moyiSheetFillNow,
        title: const Text('主题模式'),
        children: [
          RadioGroup<_AppearanceChoice>(
            groupValue: _appearance,
            onChanged: (v) {
              if (v != null) Navigator.pop(c, v);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final choice in _AppearanceChoice.values)
                  RadioListTile<_AppearanceChoice>(
                    value: choice,
                    title: Text(
                      choice.label,
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: choice == _AppearanceChoice.eink
                        ? Text(
                            '纯黑白、无毛玻璃、无过渡动画，适合墨水屏设备',
                            style: TextStyle(color: moyiMutedOnDark),
                          )
                        : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    await _setAppearance(context, selected);
  }

  /// 主题模式落盘：浅色 / 深色 / 跟随系统写 theme_mode，墨水屏另存
  /// eink_mode。选墨水屏时保留原先的浅色 / 深色值，退出墨水屏能回到它。
  Future<void> _setAppearance(
    BuildContext context,
    _AppearanceChoice choice,
  ) async {
    final eink = choice == _AppearanceChoice.eink;
    final mode = switch (choice) {
      _AppearanceChoice.system => ThemeMode.system,
      _AppearanceChoice.light => ThemeMode.light,
      _AppearanceChoice.dark => ThemeMode.dark,
      _AppearanceChoice.eink => themeModeNotifier.value,
    };
    einkModeNotifier.value = eink;
    themeModeNotifier.value = mode;
    // 墨水屏恒为浅色外观，OLED 纯黑无从生效：一并关掉，否则以后切回深色
    // 会被上一次的纯黑默默接管。
    if (eink) oledModeNotifier.value = false;
    try {
      final sp = await SharedPreferences.getInstance();
      final modeSaved = await sp.setString(themeModeKey, mode.name);
      final einkSaved = await sp.setBool(einkModeKey, eink);
      final oledSaved = eink ? await sp.setBool(oledModeKey, false) : true;
      if (!modeSaved || !einkSaved || !oledSaved) {
        throw StateError('Appearance preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('外观已更新，但未能保存')));
      }
    }
  }

  /// 选集剧照：影视区详情页的选集从「集名小格」换成 16:9 剧照瓦片
  /// （集自带图 → 刮削到的该集剧照 → 本片剧照池按集号轮流）。
  /// 图多更吃流量，所以留这一个开关；关掉立刻回集名小格。
  SettingsItem _episodeStillsItem() => SettingsItem(
    icon: LucideIcons.images,
    title: '选集剧照',
    subtitle: '影视区详情页的选集显示剧照图，关掉回到集名格子',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: EpisodeStillPreferences.instance.showStills,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '选集剧照',
        onChanged: (v) =>
            unawaited(EpisodeStillPreferences.instance.setShowStills(v)),
      ),
    ),
    onTap: (context, setState) => unawaited(
      EpisodeStillPreferences.instance.setShowStills(
        !EpisodeStillPreferences.instance.showStills.value,
      ),
    ),
  );

  /// 播放预览总开关（用户 2026-12-09 令）：封面卡内预览、胶片带
  /// 预览、首页轮播预览共用一个开关。默认开；关掉全部不自动
  /// 预览只显示封面（在播的即时停），开恢复现行口径。
  SettingsItem _filmStripPreviewItem() => SettingsItem(
    icon: LucideIcons.film,
    title: '播放预览',
    subtitle: '封面/胶片带/首页轮播自动静音预览，关掉只显示封面',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: FilmStripPreviewPreferences.instance.enabled,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '播放预览',
        onChanged: (v) =>
            unawaited(FilmStripPreviewPreferences.instance.set(v)),
      ),
    ),
    onTap: (context, setState) => unawaited(
      FilmStripPreviewPreferences.instance.set(
        !FilmStripPreviewPreferences.instance.enabled.value,
      ),
    ),
  );

  /// 音频输出设备（批7 核对）：媒体路由由安卓系统策略决定
  /// （蓝牙/有线接入即自动切、断开回扬声器），应用内没有可靠
  /// 的强制切换口径（多内核播放器各走各的音频链，强切只会
  /// 一半生效）。这里如实呈现当前可用输出 + 跟随系统说明，
  /// 并给跳系统声音设置的入口，不做假选择器。
  SettingsItem _audioOutputItem() => SettingsItem(
    icon: LucideIcons.volume_2,
    title: '音频输出设备',
    subtitle: '跟随系统路由（扬声器/蓝牙/有线自动切换）',
    onTap: (context, _) => unawaited(_showAudioOutputDialog(context)),
  );

  Future<void> _showAudioOutputDialog(BuildContext context) async {
    final types = await NativePlayer.listAudioOutputTypes();
    if (!context.mounted) return;
    final kinds = summarizeAudioOutputs(types);
    final available = kinds.isEmpty
        ? '当前读不到可用输出设备（系统未返回）'
        : '当前可用：${kinds.map(audioOutputKindLabel).join('、')}';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('音频输出设备'),
        content: Text(
          '$available\n\n'
          '播放声音走哪条输出由系统决定：连上蓝牙耳机/有线耳机'
          '自动切过去，断开自动回扬声器，本应用跟随系统路由。\n\n'
          '想改默认输出或蓝牙设备，去系统声音设置里调。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              final opened = await NativePlayer.openSoundSettings();
              if (!opened && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('系统声音设置打不开，请手动前往：系统设置 → 声音')),
                );
              }
            },
            child: const Text('去系统声音设置'),
          ),
        ],
      ),
    );
  }

  /// 自动字幕开关：默认开，进详情/起播自动搜三站字幕挂载，
  /// 关掉只保留播放器菜单手动搜。
  SettingsItem _autoSubtitleItem() => SettingsItem(
    icon: LucideIcons.captions,
    title: '自动字幕',
    subtitle: '进详情自动匹配片名/番号字幕下载挂载，失败静默',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: AutoSubtitle.enabled,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '自动字幕',
        onChanged: (v) => unawaited(AutoSubtitle.setEnabled(v)),
      ),
    ),
    onTap: (context, setState) =>
        unawaited(AutoSubtitle.setEnabled(!AutoSubtitle.enabled.value)),
  );

  /// 字幕显示总开关（默认开）：播放器内字幕设置同款，关=三核都
  /// 不自动挂字幕、字幕层不渲染；已关过的用户读盘为关不强改。
  SettingsItem _subtitleVisibleItem() => SettingsItem(
    icon: LucideIcons.captions,
    title: '字幕显示',
    subtitle: '播放器默认显示字幕，关掉后不自动挂字幕',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: PlayerMenuPreferences.subtitleVisible,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '字幕显示',
        onChanged: (v) =>
            unawaited(PlayerMenuPreferences.setSubtitleVisible(v)),
      ),
    ),
    onTap: (context, setState) => unawaited(
      PlayerMenuPreferences.setSubtitleVisible(
        !PlayerMenuPreferences.subtitleVisible.value,
      ),
    ),
  );

  /// 页面净化总开关（默认开，B-B5）：网页爬取抽取前去广告/弹窗/
  /// 悬浮层，详情工具行同款开关；关=只去 script/style 等噪声。
  SettingsItem _pagePurifyItem() => SettingsItem(
    icon: LucideIcons.sparkles,
    title: '页面净化',
    subtitle: '网页爬取时去掉广告、弹窗与悬浮层',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: PagePurifyPreferences.enabled,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '页面净化',
        onChanged: (v) => unawaited(PagePurifyPreferences.setEnabled(v)),
      ),
    ),
    onTap: (context, setState) => unawaited(
      PagePurifyPreferences.setEnabled(
        !PagePurifyPreferences.enabled.value,
      ),
    ),
  );

  /// 18 成人内容开关：默认关闭，关=成人站点/短剧成人档/演员库/
  /// 搜索推荐成人条目全部隐藏；开=恢复显示。切换即时生效。
  SettingsItem _adultContentItem() => SettingsItem(
    icon: LucideIcons.shield_alert,
    title: '18 成人内容',
    subtitle: '关闭时隐藏成人站点、短剧成人档与演员库',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: MidnightGate.activated,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '18 成人内容',
        onChanged: (v) => unawaited(MidnightGate.setEnabled(v)),
      ),
    ),
    onTap: (context, setState) =>
        unawaited(MidnightGate.setEnabled(!MidnightGate.activated.value)),
  );

  /// OLED 纯黑：画布纯黑省电，卡片 / 弹层保持近黑，靠描边撑住层次。
  /// 只在深色外观下显示（浅色 / 墨水屏没有可省的黑）。
  SettingsItem _oledModeItem() => SettingsItem(
    icon: LucideIcons.smartphone,
    title: 'OLED 纯黑',
    subtitle: '大面积纯黑省电，仅在深色外观下生效',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: oledModeNotifier,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: 'OLED 纯黑',
        onChanged: (v) => unawaited(_setOledMode(context, v)),
      ),
    ),
    onTap: (context, setState) {
      unawaited(_setOledMode(context, !oledModeNotifier.value));
    },
  );

  Future<void> _setOledMode(BuildContext context, bool value) async {
    oledModeNotifier.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      if (!await sp.setBool(oledModeKey, value)) {
        throw StateError('OLED preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('OLED 纯黑已更新，但未能保存')));
      }
    }
  }

  /// 背景主题：预设色（按当前亮度过滤）或自定义图片，全应用生效，首页
  /// 也跟着换；墨水屏下不生效（纯黑白是硬件约束）。
  SettingsItem _backgroundItem() => SettingsItem(
    icon: LucideIcons.image,
    title: '背景主题',
    subtitle: '全应用背景色或图片，首页也生效',
    trailingBuilder: (context) => ValueListenableBuilder<AppBackground>(
      valueListenable: backgroundNotifier,
      builder: (context, bg, _) {
        if (bg.isImage) return const Icon(LucideIcons.image);
        final color = bg.presetColor;
        if (color != null) {
          return Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: moyiDarkCardBorder),
            ),
          );
        }
        return const Text('默认');
      },
    ),
    onTap: (context, setState) {
      unawaited(_pickBackground(context));
    },
  );

  /// 背景动效开关：七彩琉璃流光动画，关了退静态渐变（省电）。
  SettingsItem _backgroundAnimationItem() => SettingsItem(
    icon: LucideIcons.sparkles,
    title: '背景动效',
    subtitle: '七彩琉璃流光动画，关了用静态渐变',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: backgroundAnimationNotifier,
      builder: (context, value, _) => Switch(
        value: value,
        onChanged: (v) => unawaited(_setBackgroundAnimation(context, v)),
      ),
    ),
    onTap: (context, setState) {
      unawaited(
        _setBackgroundAnimation(context, !backgroundAnimationNotifier.value),
      );
    },
  );

  Future<void> _setBackgroundAnimation(BuildContext context, bool value) async {
    backgroundAnimationNotifier.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      if (!await sp.setBool(backgroundAnimationKey, value)) {
        throw StateError('Background animation preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('背景动效已更新，但未能保存')));
      }
    }
  }

  Future<void> _pickBackground(BuildContext context) async {
    final isDark = isDarkAppearance(
      systemBrightness: MediaQuery.platformBrightnessOf(context),
    );
    final presets = [
      for (final preset in backgroundPresets)
        // 整套色板（紫红 / 中国红）不按亮度过滤：浅色外观下选了也整套
        // 切深色字面，字体不会被底色吞掉。
        if (preset.dark == isDark || preset.palette != null) preset,
    ];
    final pick = await showDialog<String>(
      context: context,
      builder: (context) => XpAlertDialog(
        title: const Text('背景主题'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(LucideIcons.ban),
                title: const Text('默认'),
                subtitle: const Text('跟随主题画布'),
                onTap: () => Navigator.pop(context, 'default'),
              ),
              for (final preset in presets)
                ListTile(
                  leading: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: preset.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  title: Text(preset.name),
                  subtitle: preset.palette != null
                      ? const Text('整套主题 · 弹窗跟着换色')
                      : null,
                  onTap: () => Navigator.pop(context, preset.id),
                ),
              ListTile(
                leading: const Icon(LucideIcons.image),
                title: const Text('从相册选图'),
                onTap: () => Navigator.pop(context, 'custom'),
              ),
            ],
          ),
        ),
      ),
    );
    if (pick == null || !context.mounted) return;
    await _applyBackgroundPick(context, pick);
  }

  Future<void> _applyBackgroundPick(BuildContext context, String pick) async {
    String? imagePath;
    if (pick == 'custom') {
      // 选图器本身可能起不来（权限被拒/容器无相册桥）：单独套 try，
      // 失败给明确提示，不让异常从点击处理里裸奔出去（B3 核查补）。
      XFile? file;
      try {
        file = await ImagePicker().pickImage(source: ImageSource.gallery);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('选图失败：$e')));
        }
        return;
      }
      if (file == null) return;
      try {
        final docs = await getApplicationDocumentsDirectory();
        final ext = file.path.split('.').last.toLowerCase();
        final safeExt = ['jpg', 'jpeg', 'png', 'webp'].contains(ext)
            ? ext
            : 'jpg';
        final dest = File('${docs.path}/app_background.$safeExt');
        await File(file.path).copy(dest.path);
        imagePath = dest.path;
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('图片保存失败，背景未改')));
        }
        return;
      }
    }
    final bg = AppBackground.decode(
      pick == 'custom' ? 'custom' : pick,
      imagePath,
    );
    backgroundNotifier.value = bg;
    try {
      final sp = await SharedPreferences.getInstance();
      final idSaved = await sp.setString(backgroundKey, bg.id);
      final imageSaved = bg.isImage
          ? await sp.setString(backgroundImageKey, bg.imagePath!)
          : await sp.remove(backgroundImageKey);
      if (!idSaved || !imageSaved) {
        throw StateError('Background preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('背景已更新，但未能保存')));
      }
    }
  }

  // ── 阅读 ──────────────────────────────────────────────────────────────

  /// 默认关＝现有行为（先进详情页）。听书/短剧与加载失败时仍停留在详情页。
  ///
  /// 书架的「我的书」和发现入口分成两条（issue #103）：书架里的书点开多半是
  /// 接着读，首页/搜索里的书往往还要先看简介，一条全局开关会让两边互相干扰。
  SettingsItem _shelfDirectReaderItem() => SettingsItem(
    icon: LucideIcons.book_open,
    title: '书架点书直接进入阅读',
    subtitle: '在书架、阅读历史里点书时跳过详情页，接着上次进度读',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.shelfDirectReader,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '书架点书直接进入阅读',
        onChanged: (v) =>
            unawaited(BookOpenPreferences.instance.setShelfDirectReader(v)),
      ),
    ),
    onTap: (context, setState) {
      final current = BookOpenPreferences.instance.shelfDirectReader.value;
      unawaited(BookOpenPreferences.instance.setShelfDirectReader(!current));
    },
  );

  SettingsItem _discoverDirectReaderItem() => SettingsItem(
    icon: LucideIcons.search,
    title: '首页与搜索点书直接进入阅读',
    subtitle: '在首页、搜索、榜单、作者页等入口点书时跳过详情页',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.discoverDirectReader,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '首页与搜索点书直接进入阅读',
        onChanged: (v) =>
            unawaited(BookOpenPreferences.instance.setDiscoverDirectReader(v)),
      ),
    ),
    onTap: (context, setState) {
      final current = BookOpenPreferences.instance.discoverDirectReader.value;
      unawaited(BookOpenPreferences.instance.setDiscoverDirectReader(!current));
    },
  );
  // ── 听书 ──────────────────────────────────────────────────────────────

  SettingsItem _backgroundAudioItem() => SettingsItem(
    icon: LucideIcons.radio,
    title: '后台听书与保活',
    subtitle: '切到后台或锁屏时继续播放，并在通知栏常驻控制卡片',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: AudioPreferences.instance.backgroundPlayback,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '后台听书与保活',
        onChanged: (v) =>
            unawaited(AudioPreferences.instance.setBackgroundPlayback(v)),
      ),
    ),
    onTap: (context, setState) {
      final current = AudioPreferences.instance.backgroundPlayback.value;
      unawaited(AudioPreferences.instance.setBackgroundPlayback(!current));
    },
  );

  /// 切后台且听书在播时在桌面显示灵动岛胶囊（封面 + 标题 + 播放/暂停
  /// + 关闭），点胶囊回听书页，回前台自动收起；悬浮窗权限拿不到时
  /// 只有通知栏控制。开启流程照抄视频悬浮窗开关：无权限先打开系统
  /// 设置让用户授予，授予后回来再点一次。
  SettingsItem _audioCapsuleItem() => SettingsItem(
    icon: LucideIcons.audio_lines,
    title: '后台灵动岛胶囊',
    subtitle: '切到后台且听书在播时在桌面显示悬浮胶囊，需要悬浮窗权限',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: AudioPreferences.instance.audioCapsule,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '后台灵动岛胶囊',
        onChanged: (enabled) => unawaited(_setAudioCapsule(context, enabled)),
      ),
    ),
    onTap: (context, setState) {
      final current = AudioPreferences.instance.audioCapsule.value;
      unawaited(_setAudioCapsule(context, !current));
    },
  );

  Future<void> _setAudioCapsule(BuildContext context, bool enabled) async {
    if (!enabled) {
      await AudioPreferences.instance.setAudioCapsule(false);
      return;
    }
    if (await NativePlayer.canDrawOverlays()) {
      await AudioPreferences.instance.setAudioCapsule(true);
      return;
    }
    await NativePlayer.requestOverlayPermission();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请在系统设置中允许“显示在其他应用的上层”，然后回来再开启')),
      );
    }
  }

  /// 听书倍速的变速实现（issue #129）：默认交给系统混音器，高倍速下明显
  /// 没那么「电音」；内建 Sonic 作为厂商实现异常时的回退档。
  ///
  /// 与「视频解码器」同理：audio sink 在 build 时定型，新建播放器才生效。
  SettingsItem _audioRateEngineItem() => SettingsItem(
    icon: LucideIcons.gauge,
    title: '听书变速引擎',
    subtitle: '高倍速发毛、像电音时可在两档间切换，重新进入听书页生效',
    trailingBuilder: (context) => ValueListenableBuilder<AudioRateEngine>(
      valueListenable: AudioPreferences.instance.rateEngine,
      builder: (context, value, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value.label,
              style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevron_right, size: 18, color: moyiMutedOnDark),
          ],
        );
      },
    ),
    onTap: (context, setState) => _showAudioRateEngineDialog(context, setState),
  );

  Future<void> _showAudioRateEngineDialog(
    BuildContext context,
    StateSetter refresh,
  ) async {
    final current = AudioPreferences.instance.rateEngine.value;
    final selected = await showDialog<AudioRateEngine>(
      context: context,
      builder: (c) => XpSimpleDialog(
        backgroundColor: moyiSheetFillNow,
        title: const Text('听书变速引擎'),
        children: [
          RadioGroup<AudioRateEngine>(
            groupValue: current,
            onChanged: (v) {
              if (v != null) Navigator.pop(c, v);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in AudioRateEngine.values)
                  RadioListTile<AudioRateEngine>(
                    value: value,
                    title: Text(
                      value.label,
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: Text(switch (value) {
                      AudioRateEngine.wsola =>
                        '与番茄官方同一套算法（FFmpeg atempo），高倍速听感最接近原声',
                      AudioRateEngine.platform => '系统混音器变速，不依赖本应用的 native 库',
                      AudioRateEngine.builtIn =>
                        'Media3 内建 Sonic，最稳（默认，1.0.121 的行为）',
                    }, style: TextStyle(color: moyiMutedOnDark)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    await AudioPreferences.instance.setRateEngine(selected);
    refresh(() {});
  }

  // ── 短剧 ──────────────────────────────────────────────────────────────

  // ── 数据 ──────────────────────────────────────────────────────────────

  SettingsItem _clearHistItem() => SettingsItem(
    icon: LucideIcons.trash,
    title: '清空历史',
    subtitle: '删除全部阅读/播放历史与累计时长',
    onTap: (context, setState) => _confirmClear(
      context,
      '清空历史',
      '确定清空全部阅读/播放历史与累计时长吗？',
      LibraryStore.instance.clearReadingData,
    ),
  );

  // ── 站源：站点健康学习（魔蚁同步批 A3）────────────────────────

  /// 总开关（默认开）：按搜索 / 详情 / 播放成功率学习站点健康度，
  /// 供搜索调度与选站弹窗状态点使用；关时不打点不排序。
  SettingsItem _siteHealthEnabledItem() => SettingsItem(
    icon: LucideIcons.activity,
    title: '站点健康排序',
    subtitle: '按搜索 / 详情 / 播放成功率优先调度健康站',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: SiteHealthPrefs.instance.enabled,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '站点健康排序',
        onChanged: (v) => unawaited(SiteHealthPrefs.instance.setEnabled(v)),
      ),
    ),
    onTap: (context, setState) {
      final current = SiteHealthPrefs.instance.enabled.value;
      unawaited(SiteHealthPrefs.instance.setEnabled(!current));
    },
  );

  /// 选站弹窗按健康排序（默认关）：开了弹窗里组内站点按健康分
  /// 降序；默认关保持登记表里的站点顺序。
  SettingsItem _siteHealthPickerSortItem() => SettingsItem(
    icon: LucideIcons.arrow_down_wide_narrow,
    title: '选站弹窗按健康排序',
    subtitle: '切换站点时把更稳的站排前面，默认关',
    trailingBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: SiteHealthPrefs.instance.pickerSort,
      builder: (context, value, _) => SettingsSwitch(
        value: value,
        semanticLabel: '选站弹窗按健康排序',
        onChanged: (v) => unawaited(SiteHealthPrefs.instance.setPickerSort(v)),
      ),
    ),
    onTap: (context, setState) {
      final current = SiteHealthPrefs.instance.pickerSort.value;
      unawaited(SiteHealthPrefs.instance.setPickerSort(!current));
    },
  );

  /// 清空健康记录：删掉已学习的成败计数，全部站回到未知。
  SettingsItem _siteHealthClearItem() => SettingsItem(
    icon: LucideIcons.trash,
    title: '清空健康记录',
    subtitle: '删除已学习的站点成败记录，全部站回到未知',
    onTap: (context, setState) => _confirmClear(
      context,
      '清空健康记录',
      '将删除已学习的站点成败记录，全部站回到未知状态。',
      () => SiteHealthStore.instance.clear(),
    ),
  );

  Future<void> _confirmClear(
    BuildContext context,
    String title,
    String message,
    Future<void> Function() action,
  ) async {
    final ok = await showSettingsConfirmDialog(
      context: context,
      title: title,
      message: message,
      confirmLabel: '清空',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await action();
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已清空')));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('清空失败，请重试')));
      }
    }
  }
}

/// 主题模式的可选项：三种深浅色模式 + 墨水屏。墨水屏本不是 ThemeMode，
/// 但用户眼里它就是第四种外观，所以放进同一个选择器（同 legado）。
enum _AppearanceChoice {
  system('跟随系统'),
  light('浅色'),
  dark('深色'),
  eink('墨水屏');

  const _AppearanceChoice(this.label);

  final String label;
}
