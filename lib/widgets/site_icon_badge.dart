import 'dart:io';

import 'package:flutter/material.dart';

import '../services/site_icon_pack.dart';
import '../services/source_icon_store.dart';

/// 站源小徽章的解析结果（纯函数 [resolveSiteIconRef] 算出，单测钉住
/// 优先级；Widget 只负责按结果画图）。
///
/// 优先级：单站自定义图标（本地文件）→ 已下载图标包（本地文件）→
/// 内置新版徽章（本地渐变 + 首字，零联网）→ 默认（调用方给的回落件，
/// 旧口径首字色块）。
enum SiteIconRefKind { file, badgeV2, fallback }

class SiteIconRef {
  const SiteIconRef.file(this.path) : kind = SiteIconRefKind.file;
  const SiteIconRef.badgeV2() : kind = SiteIconRefKind.badgeV2, path = null;
  const SiteIconRef.fallback() : kind = SiteIconRefKind.fallback, path = null;

  final SiteIconRefKind kind;

  /// [SiteIconRefKind.file] 时的本地文件绝对路径。
  final String? path;
}

SiteIconRef resolveSiteIconRef({
  required String siteKey,
  String? customIconPath,
  String? downloadedIconPath,
  required bool useBadgeV2,
}) {
  if (customIconPath != null && customIconPath.isNotEmpty) {
    return SiteIconRef.file(customIconPath);
  }
  if (downloadedIconPath != null && downloadedIconPath.isNotEmpty) {
    return SiteIconRef.file(downloadedIconPath);
  }
  if (useBadgeV2) return const SiteIconRef.badgeV2();
  return const SiteIconRef.fallback();
}

/// 站点小徽章：按当前图标包与单站自定义登记画图。
///
/// 默认包时直接画调用方给的 [fallback]（旧口径首字色块，一行不改）；
/// 新版徽章包时画本地渐变 + 首字；有本地文件（自定义 / 已下载包）时
/// 画文件图。三种本地形态都不联网——联网取规则 icon / favicon 的旧
/// 路只在默认包、且调用方自己传图时才发生，本件不碰。
class SiteIconBadge extends StatelessWidget {
  const SiteIconBadge({
    super.key,
    required this.siteKey,
    required this.name,
    required this.fallback,
    this.borderRadius,
  });

  final String siteKey;
  final String name;
  final Widget fallback;
  final BorderRadiusGeometry? borderRadius;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SiteIconPackService.instance.activePackId,
      builder: (context, _, _) {
        return ValueListenableBuilder<int>(
          valueListenable: SourceIconStore.instance.version,
          builder: (context, _, _) {
            final ref = resolveSiteIconRef(
              siteKey: siteKey,
              customIconPath: SourceIconStore.instance.customIconFor(siteKey),
              downloadedIconPath: SiteIconPackService.instance
                  .downloadedIconPath(siteKey),
              useBadgeV2: SiteIconPackService.instance.useBadgeV2,
            );
            return switch (ref.kind) {
              SiteIconRefKind.file => ClipRRect(
                borderRadius: borderRadius ?? BorderRadius.zero,
                child: Image.file(
                  File(ref.path!),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => fallback,
                ),
              ),
              SiteIconRefKind.badgeV2 => _BadgeV2Tile(
                name: name,
                siteKey: siteKey,
              ),
              SiteIconRefKind.fallback => fallback,
            };
          },
        );
      },
    );
  }
}

/// 新版徽章：站点键哈希取一档固定渐变 + 站名首字，白字粗体。
///
/// 纯本地绘制，不读任何网络图片；色板档位由 [badgeV2GradientIndex]
/// 算，同一站每次同一档。
class _BadgeV2Tile extends StatelessWidget {
  const _BadgeV2Tile({required this.name, required this.siteKey});

  final String name;
  final String siteKey;

  @override
  Widget build(BuildContext context) {
    final gradient = badgeV2Gradients[badgeV2GradientIndex(siteKey)];
    final firstChar = name.isEmpty ? '?' : name.characters.first;
    return Container(
      key: const ValueKey('site-icon-badge-v2'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [gradient.$1, gradient.$2],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        firstChar,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
