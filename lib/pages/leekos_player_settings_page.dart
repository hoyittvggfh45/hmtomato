/// LeekOS 播放设置页（fanqie-leekos-1280）：复刻视频播放设置页。
///
/// - 播放内核：EXO / MPV / MDK 可选（现有 [PlayerPreferences.kernel]，
///   键 `player_kernel_id`）；IJK 列为“未接入”不可选并写明原因
///   （见 [kLeekosKernelAvailability]，不假装有）；
/// - 悬浮窗模式：应用外悬浮权限（走现有 [NativePlayer] 权限路）、
///   后台播放（复用 `player_floating_window_enabled`）、应用内悬浮、
///   应用外悬浮；
/// - 形态和大小：悬浮窗 / 悬浮球 × 大 / 中 / 小，改动立即落盘生效；
/// - 分类开关七项（落盘，供首页分组显隐用）；
/// - 字幕：启用与字号复用现有 [PlayerMenuPreferences] 的
///   `player_subtitle_visible` / `player_subtitle_font_scale`，不另起
///   键；背景不透明度与距底部是现有样式里没有的项，走 `leekos_` 新键。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/leekos_player_prefs.dart';
import '../services/leekos_structure.dart';
import '../services/native_player.dart';
import '../services/player_kernel.dart';
import '../services/player_menu_preferences.dart';
import '../services/player_preferences.dart';

/// 播放设置页。
class LeekosPlayerSettingsPage extends StatefulWidget {
  const LeekosPlayerSettingsPage({super.key});

  @override
  State<LeekosPlayerSettingsPage> createState() =>
      _LeekosPlayerSettingsPageState();
}

class _LeekosPlayerSettingsPageState extends State<LeekosPlayerSettingsPage> {
  bool _overlayGranted = false;

  @override
  void initState() {
    super.initState();
    unawaited(PlayerMenuPreferences.loadAll());
    unawaited(PlayerPreferences.loadKernel());
    unawaited(PlayerPreferences.loadFloatingWindow());
    unawaited(LeekosPlayerPrefs.loadAll());
    unawaited(_refreshOverlayPermission());
  }

  Future<void> _refreshOverlayPermission() async {
    final granted = await NativePlayer.canDrawOverlays();
    if (mounted) setState(() => _overlayGranted = granted);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('播放设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _SectionTitle('播放内核'),
          _KernelSection(),
          _SectionTitle('悬浮窗模式'),
          _OverlayPermissionRow(
            granted: _overlayGranted,
            onRequest: () async {
              await NativePlayer.requestOverlayPermission();
              await _refreshOverlayPermission();
            },
          ),
          ValueListenableBuilder<bool>(
            valueListenable: PlayerPreferences.floatingWindow,
            builder: (context, value, _) => SwitchListTile(
              title: const Text('后台播放'),
              subtitle: const Text('切到后台或锁屏时用悬浮小窗继续播'),
              value: value,
              onChanged: (next) =>
                  unawaited(LeekosPlayerPrefs.setBackgroundPlayback(next)),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: LeekosPlayerPrefs.inAppFloat,
            builder: (context, value, _) => SwitchListTile(
              title: const Text('应用内悬浮'),
              subtitle: const Text('应用内小窗播放'),
              value: value,
              onChanged: (next) =>
                  unawaited(LeekosPlayerPrefs.setInAppFloat(next)),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: LeekosPlayerPrefs.outsideFloat,
            builder: (context, value, _) => SwitchListTile(
              title: const Text('应用外悬浮'),
              subtitle: const Text('需授予系统悬浮窗权限才在应用外显示'),
              value: value,
              onChanged: (next) =>
                  unawaited(LeekosPlayerPrefs.setOutsideFloat(next)),
            ),
          ),
          _SectionTitle('形态和大小'),
          ValueListenableBuilder<LeekosFloatShape>(
            valueListenable: LeekosPlayerPrefs.floatShape,
            builder: (context, shape, _) => SegmentedButton<LeekosFloatShape>(
              segments: [
                for (final option in LeekosFloatShape.values)
                  ButtonSegment<LeekosFloatShape>(
                    value: option,
                    label: Text(option.label),
                  ),
              ],
              selected: {shape},
              onSelectionChanged: (selected) =>
                  unawaited(LeekosPlayerPrefs.setFloatShape(selected.single)),
            ),
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<LeekosFloatSize>(
            valueListenable: LeekosPlayerPrefs.floatSize,
            builder: (context, size, _) => SegmentedButton<LeekosFloatSize>(
              segments: [
                for (final option in LeekosFloatSize.values)
                  ButtonSegment<LeekosFloatSize>(
                    value: option,
                    label: Text(option.label),
                  ),
              ],
              selected: {size},
              onSelectionChanged: (selected) =>
                  unawaited(LeekosPlayerPrefs.setFloatSize(selected.single)),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '形态与大小改动立即生效，已落盘。',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
          _SectionTitle('分类开关'),
          ValueListenableBuilder<Map<String, bool>>(
            valueListenable: LeekosPlayerPrefs.categoryEnabled,
            builder: (context, enabled, _) => Column(
              children: [
                for (final toggle in kLeekosCategoryToggles)
                  SwitchListTile(
                    title: Text(toggle.label),
                    value: enabled[toggle.id] ?? true,
                    onChanged: (next) => unawaited(
                      LeekosPlayerPrefs.setCategoryEnabled(toggle.id, next),
                    ),
                  ),
              ],
            ),
          ),
          _SectionTitle('字幕'),
          ValueListenableBuilder<bool>(
            valueListenable: PlayerMenuPreferences.subtitleVisible,
            builder: (context, value, _) => SwitchListTile(
              title: const Text('启用字幕'),
              value: value,
              onChanged: (next) =>
                  unawaited(LeekosPlayerPrefs.setSubtitleVisible(next)),
            ),
          ),
          ValueListenableBuilder<SubtitleStyleSettings>(
            valueListenable: PlayerMenuPreferences.subtitleStyle,
            builder: (context, style, _) => ListTile(
              title: const Text('字号'),
              subtitle: Slider(
                value: style.fontScale,
                min: 0.5,
                max: 2,
                divisions: 15,
                label: '${style.fontScale.toStringAsFixed(1)}x',
                onChanged: (next) =>
                    unawaited(LeekosPlayerPrefs.setSubtitleFontScale(next)),
              ),
              trailing: Text('${style.fontScale.toStringAsFixed(1)}x'),
            ),
          ),
          ValueListenableBuilder<double>(
            valueListenable: LeekosPlayerPrefs.subtitleBgOpacity,
            builder: (context, value, _) => ListTile(
              title: const Text('背景不透明度'),
              subtitle: Slider(
                value: value,
                min: 0,
                max: 1,
                divisions: 10,
                label: '${(value * 100).round()}%',
                onChanged: (next) =>
                    unawaited(LeekosPlayerPrefs.setSubtitleBgOpacity(next)),
              ),
              trailing: Text('${(value * 100).round()}%'),
            ),
          ),
          ValueListenableBuilder<double>(
            valueListenable: LeekosPlayerPrefs.subtitleBottomOffset,
            builder: (context, value, _) => ListTile(
              title: const Text('距底部位置'),
              subtitle: Slider(
                value: value,
                min: 0,
                max: 120,
                divisions: 12,
                label: '${value.round()}dp',
                onChanged: (next) =>
                    unawaited(LeekosPlayerPrefs.setSubtitleBottomOffset(next)),
              ),
              trailing: Text('${value.round()}dp'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 4),
      child: Text(
        text,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// 播放内核区：EXO/MPV/MDK 单选；IJK 禁用行 + 未接入原因。
class _KernelSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlaybackKernel>(
      valueListenable: PlayerPreferences.kernel,
      builder: (context, selected, _) => RadioGroup<PlaybackKernel>(
        groupValue: selected,
        onChanged: (next) {
          if (next != null) {
            unawaited(PlayerPreferences.setKernel(next));
          }
        },
        child: Column(
          children: [
            for (final entry in kLeekosKernelAvailability)
              if (entry.available)
                RadioListTile<PlaybackKernel>(
                  title: Text(entry.label),
                  value: PlaybackKernel.parse(entry.id),
                )
              else
                ListTile(
                  enabled: false,
                  title: Text('${entry.label}（未接入）'),
                  subtitle: Text(entry.unavailableReason),
                ),
          ],
        ),
      ),
    );
  }
}

/// 应用外悬浮权限行：状态 + 去授权（走现有 NativePlayer 权限路）。
class _OverlayPermissionRow extends StatelessWidget {
  const _OverlayPermissionRow({required this.granted, required this.onRequest});

  final bool granted;
  final Future<void> Function() onRequest;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: const Text('应用外悬浮权限'),
      subtitle: Text(granted ? '已授予' : '未授予：应用外小窗不可用'),
      trailing: granted
          ? const Icon(Icons.check_circle_outline, color: Colors.green)
          : TextButton(
              onPressed: () => unawaited(onRequest()),
              child: const Text('去授权'),
            ),
    );
  }
}
