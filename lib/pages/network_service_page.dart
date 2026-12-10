/// 网络与服务合并页（2026-12-10 设置合并 1281）：设置里「网络」
/// （内置代理与出口设置）与「服务」（本地接口地址与可用端点）
/// 合成一项，点进来就是这一页——上半页是代理设置（档位／手动
/// 代理／失败回落／自动切换），下半页是本地接口（运行状态／地
/// 址／本地代理／网络容灾／可用接口），两边内容都在，不再留两项。
///
/// 两段本体复用各自的页：[ProxySettingsBody] 与 [ApiServiceBody]，
/// 各自的独立页（[ProxySettingsPage]／[ApiServicePage]）只剩薄壳，
/// 老入口与单测照旧。
library;

import 'package:flutter/material.dart';

import '../widgets/settings/settings_widgets.dart';
import 'api_service_page.dart';
import 'proxy_settings_page.dart';

/// 设置「网络与服务」的落点：代理设置＋本地接口同一页。
class NetworkServicePage extends StatelessWidget {
  const NetworkServicePage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '网络与服务',
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: const [
          _SectionHeader('代理设置'),
          ProxySettingsBody(),
          SizedBox(height: 24),
          _SectionHeader('本地接口'),
          ApiServiceBody(),
        ],
      ),
    );
  }
}

/// 合并页里的段标题：与两段本体卡片内的标题同一口径（白字半粗）。
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}
