import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/egress_http.dart';
import '../services/proxy_settings.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';

/// 内置代理设置页（一期）：档位＋手动代理＋失败回落。
///
/// 出口优先级（写死、界面明示）：手动设置 ＞ 系统代理 ＞ 直连。
/// 一期没有代理内核：订阅/节点链接要靠内核消费，那件二期以市场
/// 可装模块形态提供（不内置进主包）；本页只管裸代理口与系统代理。
class ProxySettingsPage extends StatefulWidget {
  const ProxySettingsPage({super.key});

  @override
  State<ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<ProxySettingsPage> {
  final _store = ProxySettingsStore.instance;
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;

  @override
  void initState() {
    super.initState();
    final settings = _store.settings;
    _hostController = TextEditingController(text: settings.host);
    _portController = TextEditingController(
      text: settings.port > 0 ? '${settings.port}' : '',
    );
    _usernameController = TextEditingController(text: settings.username);
    _passwordController = TextEditingController(text: settings.password);
    unawaited(_store.load());
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  ProxySettings get _settings => _store.settings;

  /// 文本字段的当前值（未保存）：拼一份候选设置，保存按钮与开关
  /// 变更都以它为底，避免切个开关把没保存的地址冲掉。
  ProxySettings _draft() {
    return _settings.copyWith(
      host: _hostController.text.trim(),
      port: int.tryParse(_portController.text.trim()) ?? 0,
      username: _usernameController.text,
      password: _passwordController.text,
    );
  }

  void _apply(ProxySettings next) {
    unawaited(_store.update(next));
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '内置代理',
      body: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          final settings = _settings;
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            children: [
              _statusCard(settings),
              const SizedBox(height: 16),
              _tierCard(settings),
              const SizedBox(height: 16),
              _manualCard(settings),
              const SizedBox(height: 16),
              _fallbackCard(settings),
              const SizedBox(height: 16),
              _notesCard(settings),
            ],
          );
        },
      ),
    );
  }

  Widget _statusCard(ProxySettings settings) {
    final systemProxy = _store.systemProxyUrl;
    return SettingsGroupCard(
      children: [
        SettingsRow(
          icon: LucideIcons.network,
          iconTile: true,
          title: '当前出口',
          subtitle: settings.tier == ProxyTier.off
              ? '内置代理已关，全部直连'
              : '优先级：手动代理 ＞ 系统代理 ＞ 直连',
          trailing: Text(
            _store.statusLabel.value,
            style: const TextStyle(fontSize: 14, color: moyiPurple),
          ),
          showChevron: false,
        ),
        SettingsRow(
          icon: LucideIcons.smartphone,
          title: '系统代理',
          subtitle: systemProxy == null
              ? '未检测到（手机没开 VPN / 梯子代理）'
              : '已检测到：$systemProxy',
          showChevron: false,
        ),
      ],
    );
  }

  Widget _tierCard(ProxySettings settings) {
    Widget tierRow(ProxyTier tier, String title, String subtitle) {
      final selected = settings.tier == tier;
      return SettingsRow(
        icon: selected ? LucideIcons.circle_check : LucideIcons.circle,
        title: title,
        subtitle: subtitle,
        trailing: selected
            ? const Icon(LucideIcons.check, size: 18, color: moyiPurple)
            : null,
        showChevron: false,
        onTap: () => _apply(_draft().copyWith(tier: tier)),
      );
    }

    return SettingsGroupCard(
      children: [
        tierRow(ProxyTier.off, '关', '不走任何代理，全部直连'),
        tierRow(ProxyTier.fetchOnly, '仅代理取页', '接口、海阔、爬取、图片、市场下载走代理；播放不走（默认）'),
        tierRow(ProxyTier.global, '全局', '播放也走代理：视频很费代理流量，节点慢时更容易卡'),
      ],
    );
  }

  Widget _manualCard(ProxySettings settings) {
    final draft = _draft();
    final manualInvalid = settings.manualEnabled && draft.manualUrl == null;
    return SettingsGroupCard(
      showDividers: false,
      children: [
        SettingsRow(
          icon: LucideIcons.sliders_horizontal,
          iconTile: true,
          title: '使用手动代理',
          subtitle: '填一个现成的 HTTP / SOCKS5 代理口，开了优先于系统代理',
          trailing: SettingsSwitch(
            value: settings.manualEnabled,
            semanticLabel: '使用手动代理',
            onChanged: (v) => _apply(_draft().copyWith(manualEnabled: v)),
          ),
          showChevron: false,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<ManualProxyType>(
                segments: const [
                  ButtonSegment(
                    value: ManualProxyType.http,
                    label: Text('HTTP'),
                  ),
                  ButtonSegment(
                    value: ManualProxyType.socks5,
                    label: Text('SOCKS5'),
                  ),
                ],
                selected: {settings.manualType},
                onSelectionChanged: (selection) {
                  if (selection.isEmpty) return;
                  _apply(_draft().copyWith(manualType: selection.first));
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _hostController,
                decoration: const InputDecoration(
                  labelText: '地址',
                  hintText: '如 127.0.0.1 或代理服务器域名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _portController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '端口',
                  hintText: '1–65535',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _usernameController,
                decoration: const InputDecoration(
                  labelText: '账号（没有可不填）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码（没有可不填）',
                  border: OutlineInputBorder(),
                ),
              ),
              if (settings.manualType == ManualProxyType.socks5) ...[
                const SizedBox(height: 12),
                const Text(
                  '注意：SOCKS5 只有番茄核心与 jar 站能走；App 里海阔、'
                  '图片、爬取这些页面走不了 SOCKS5，会按直连取页。'
                  '域名在代理侧解析（socks5h），防 DNS 污染。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
              if (manualInvalid) ...[
                const SizedBox(height: 12),
                Text(
                  '地址或端口还没填对，手动代理暂未生效，当前按系统代理／直连走。',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => _apply(_draft()),
                  child: const Text('保存并应用'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fallbackCard(ProxySettings settings) {
    return SettingsGroupCard(
      children: [
        SettingsRow(
          icon: LucideIcons.undo_2,
          iconTile: true,
          title: '代理失败回落直连',
          subtitle: '经代理取页失败时，自动用直连重试一次（核心与 jar 链由核心侧处理）',
          trailing: SettingsSwitch(
            value: settings.fallbackDirect,
            semanticLabel: '代理失败回落直连',
            onChanged: (v) => _apply(_draft().copyWith(fallbackDirect: v)),
          ),
          showChevron: false,
        ),
      ],
    );
  }

  Widget _notesCard(ProxySettings settings) {
    final bothActive = settings.manualUsable && _store.systemProxyUrl != null;
    return SettingsGroupCard(
      showDividers: false,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '说明',
                style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
              ),
              const SizedBox(height: 8),
              const Text(
                '· 代理方能看到你访问的目标域名，这是代理的固有属性。\n'
                '· 本功能只代理本 App 的流量，不接管其他 App，也不占用系统的 VPN 位置。\n'
                '· 订阅链接、节点分享链接需要代理内核才能用：内核二期以市场可装模块提供，'
                '本期不内置，装好后这里自动多出节点档。',
                style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
              ),
              if (bothActive) ...[
                const SizedBox(height: 8),
                const Text(
                  '· 当前手动代理与系统代理并存：手动优先，系统代理不生效。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
