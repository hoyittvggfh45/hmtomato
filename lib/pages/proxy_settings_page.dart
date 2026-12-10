import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/egress_http.dart';
import '../services/proxy_auto.dart';
import '../services/proxy_node.dart';
import '../services/proxy_settings.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';

/// 内置代理设置页（一期＋自动二期）：档位＋手动代理＋失败回落＋
/// 自动切换（订阅导入／节点测活／无可用节点回落系统代理）。
///
/// 出口优先级（写死、界面明示）：手动设置 ＞ 系统代理 ＞ 直连。
/// 自动层只负责挑节点写进手动设置，不改裁决；用户在手动卡片改了
/// 别的代理后，自动让路、不覆盖。
///
/// 2026-12-10 设置合并（1281）：「网络」与「服务」合为「网络与
/// 服务」一页，本体抽成 [ProxySettingsBody]（不带壳、可拼进合
/// 并页），[ProxySettingsPage] 只剩薄壳，老入口与单测照旧。
class ProxySettingsPage extends StatefulWidget {
  const ProxySettingsPage({super.key});

  @override
  State<ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<ProxySettingsPage> {
  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '内置代理',
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: const [ProxySettingsBody()],
      ),
    );
  }
}

/// 内置代理设置本体（无壳）：卡片列，供 [ProxySettingsPage] 与
/// 合并页 [NetworkServicePage] 共用。
class ProxySettingsBody extends StatefulWidget {
  const ProxySettingsBody({super.key});

  @override
  State<ProxySettingsBody> createState() => _ProxySettingsBodyState();
}

class _ProxySettingsBodyState extends State<ProxySettingsBody> {
  final _store = ProxySettingsStore.instance;
  final _auto = ProxyAutoService.instance;
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _subController;
  late final TextEditingController _nodeController;
  late final TextEditingController _sniController;
  bool _importing = false;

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
    _subController = TextEditingController(text: _auto.subscriptionUrl);
    _nodeController = TextEditingController();
    _sniController = TextEditingController(text: settings.sni);
    unawaited(_store.load());
    unawaited(_auto.load());
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _subController.dispose();
    _nodeController.dispose();
    _sniController.dispose();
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
      sni: _sniController.text.trim(),
    );
  }

  void _apply(ProxySettings next) {
    unawaited(_store.update(next));
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _importSubscription() async {
    final url = _subController.text.trim();
    if (url.isEmpty) {
      _snack('请先填订阅链接');
      return;
    }
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final result = await _auto.importSubscription(url: url);
      _snack(
        '订阅已更新：共 ${result.total} 个节点，新增 ${result.added} 个'
        '${result.ignored > 0 ? '，忽略 ${result.ignored} 行' : ''}',
      );
    } catch (error) {
      _snack('订阅导入失败：$error');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _checkNow() async {
    if (_auto.checking) return;
    await _auto.healthCheckAll();
    await _auto.applyBest();
    if (mounted) _snack(_auto.statusLabel.value);
  }

  Future<void> _addNode() async {
    final node = parseProxyNode(_nodeController.text.trim());
    if (node == null) {
      _snack('节点格式不对，支持 socks5://、http:// 或 host:port');
      return;
    }
    final result = await _auto.addNode(node);
    _nodeController.clear();
    if (_auto.autoEnabled) {
      await _auto.healthCheckAll();
      await _auto.applyBest();
    }
    if (mounted) {
      _snack(result.added ? '已添加节点 ${node.displayName}' : '节点已存在，已更新');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_store, _auto]),
      builder: (context, _) {
        final settings = _settings;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _statusCard(settings),
            const SizedBox(height: 16),
            _autoCard(),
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
            style: TextStyle(fontSize: 14, color: moyiPurple),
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

  Widget _autoCard() {
    final nodes = _auto.nodes;
    return SettingsGroupCard(
      showDividers: false,
      children: [
        SettingsRow(
          icon: LucideIcons.zap,
          iconTile: true,
          title: '自动切换节点',
          subtitle: _auto.statusLabel.value,
          trailing: SettingsSwitch(
            value: _auto.autoEnabled,
            semanticLabel: '自动切换节点',
            onChanged: (v) => unawaited(_auto.setAutoEnabled(v)),
          ),
          showChevron: false,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '订阅链接（http(s)）：支持逐行节点、整份 base64 与 Clash YAML，'
                '导入后自动测活、用最快的节点；节点全死时回落系统代理，'
                '系统代理也没有就直连。支持 HTTP / SOCKS5 / Trojan / VLESS，'
                'VLESS + Reality 只解析入库、不走流量。',
                style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _subController,
                decoration: const InputDecoration(
                  labelText: '订阅链接',
                  hintText: 'https://…/subscribe',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  FilledButton(
                    onPressed: _importing ? null : _importSubscription,
                    child: Text(_importing ? '导入中…' : '导入／更新订阅'),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed:
                        _auto.checking || nodes.isEmpty ? null : _checkNow,
                    child: Text(_auto.checking ? '测活中…' : '立即测活'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nodeController,
                decoration: const InputDecoration(
                  labelText: '手动加一个节点',
                  hintText: '如 trojan://密码@host:1080?sni=xxx 或 socks5://host:1080',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => unawaited(_addNode()),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton(
                  onPressed: _addNode,
                  child: Text('添加节点'),
                ),
              ),
              if (nodes.isNotEmpty) ...[
                const SizedBox(height: 8),
                ...nodes.map((node) {
                  final isActive = _auto.activeNodeId == node.id;
                  final alive = node.alive;
                  return SettingsRow(
                    icon: alive == true
                        ? LucideIcons.circle_check
                        : alive == false
                            ? LucideIcons.circle_x
                            : LucideIcons.circle,
                    title: node.displayName,
                    subtitle:
                        '${switch (node.type) {
                          ManualProxyType.socks5 => 'SOCKS5',
                          ManualProxyType.trojan => 'Trojan',
                          ManualProxyType.vless =>
                            node.isReality ? 'VLESS·Reality（需内核）' : 'VLESS',
                          ManualProxyType.http => 'HTTP',
                        }} '
                        '${node.host}:${node.port}'
                        '${alive == true ? ' · ${node.latencyMs ?? 0}ms' : ''}'
                        '${alive == false ? ' · 不通' : ''}',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isActive)
                          Text(
                            '使用中',
                            style: TextStyle(fontSize: 13, color: moyiPurple),
                          ),
                        IconButton(
                          icon: const Icon(LucideIcons.trash, size: 18),
                          tooltip: '删除节点',
                          onPressed: () => unawaited(_auto.removeNode(node.id)),
                        ),
                      ],
                    ),
                    showChevron: false,
                    onTap: () => unawaited(_auto.selectNode(node.id)),
                  );
                }),
              ],
              if (nodes.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '还没节点：填订阅链接导入，或手动加一个节点。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
            ],
          ),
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
            ? Icon(LucideIcons.check, size: 18, color: moyiPurple)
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
          subtitle: '填一个现成的代理口，开了优先于系统代理',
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
                  ButtonSegment(
                    value: ManualProxyType.trojan,
                    label: Text('Trojan'),
                  ),
                  ButtonSegment(
                    value: ManualProxyType.vless,
                    label: Text('VLESS'),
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
                decoration: InputDecoration(
                  labelText: settings.manualType == ManualProxyType.vless
                      ? 'UUID'
                      : '账号（没有可不填）',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: settings.manualType == ManualProxyType.trojan
                      ? '密码（Trojan 密码）'
                      : '密码（没有可不填）',
                  border: const OutlineInputBorder(),
                ),
              ),
              if (settings.manualType == ManualProxyType.trojan ||
                  settings.manualType == ManualProxyType.vless) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _sniController,
                  decoration: const InputDecoration(
                    labelText: 'SNI（没有可不填，Trojan 常与地址不同）',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (settings.manualType == ManualProxyType.vless) ...[
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'none', label: Text('不加密')),
                    ButtonSegment(value: 'tls', label: Text('TLS')),
                    ButtonSegment(value: 'reality', label: Text('Reality')),
                  ],
                  selected: {
                    settings.security.isEmpty ? 'none' : settings.security,
                  },
                  onSelectionChanged: (selection) {
                    if (selection.isEmpty) return;
                    _apply(_draft().copyWith(security: selection.first));
                  },
                ),
              ],
              if (settings.manualType == ManualProxyType.socks5) ...[
                const SizedBox(height: 12),
                Text(
                  '注意：SOCKS5 只有番茄核心与 jar 站能走；App 里海阔、'
                  '图片、爬取这些页面走不了 SOCKS5，会按直连取页。'
                  '域名在代理侧解析（socks5h），防 DNS 污染。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
              if (settings.manualType == ManualProxyType.trojan) ...[
                const SizedBox(height: 12),
                Text(
                  '注意：Trojan 走壳内隧道客户端，取页／取流经隧道出站；'
                  '核心与 jar 站不认 Trojan，当前按直连／系统代理走。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
              if (settings.manualType == ManualProxyType.vless) ...[
                const SizedBox(height: 12),
                Text(
                  settings.security == 'reality'
                      ? '注意：VLESS + Reality 需要定制 TLS 握手，当前版本'
                          '不支持走流量，只能测连通性；要走流量请选 TLS 或不加密，'
                          '或等后续接内核模块。'
                      : '注意：VLESS 走壳内隧道客户端，取页／取流经隧道出站；'
                          '核心与 jar 站不认 VLESS，当前按直连／系统代理走。',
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
                  child: Text('保存并应用'),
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
              Text(
                '说明',
                style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
              ),
              const SizedBox(height: 8),
              Text(
                '· 代理方能看到你访问的目标域名，这是代理的固有属性。\n'
                '· 本功能只代理本 App 的流量，不接管其他 App，也不占用系统的 VPN 位置。\n'
                '· 自动切换认 HTTP / SOCKS5 / Trojan / VLESS 节点（ss、vmess 等协议不支持，会在导入时忽略）；'
                'VLESS + Reality 与 ws/grpc 节点只解析入库、不走流量。\n'
                '· 你在下面手动卡片里改了别的代理后，自动切换会让路、不再覆盖；'
                '想恢复自动，在上面点选一个节点或重新导入订阅。',
                style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
              ),
              if (bothActive) ...[
                const SizedBox(height: 8),
                Text(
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
