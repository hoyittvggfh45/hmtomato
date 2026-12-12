/// 站点回收站（2026-12-12 用户令）：源检测自动删除与长按卸载
/// 的站先软删进回收站——站点列表不再显示，源文件/登记不动；
/// 恢复即回原区原顺序（布局覆盖与顺序从未动过）；清空回收站
/// 确认后才真删（导入站删登记+文件、内置站真删模块、海阔站
/// 走卸载回调）。入口在站点列表，点开弹窗口列表恢复/清空。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SiteRecycleEntry {
  const SiteRecycleEntry({
    required this.id,
    required this.name,
    required this.zone,
    required this.group,
    required this.origin,
    required this.deletedAtMs,
  });

  final String id;
  final String name;

  /// SiteGridZone 名（builtin/import/plugin）。
  final String zone;

  /// SiteGridGroup 名。
  final String group;

  /// 来源：源检测自动删除 / 长按卸载 / 批量删除。
  final String origin;
  final int deletedAtMs;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'zone': zone,
    'group': group,
    'origin': origin,
    'deletedAtMs': deletedAtMs,
  };

  factory SiteRecycleEntry.fromJson(Map<String, dynamic> json) =>
      SiteRecycleEntry(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        zone: '${json['zone'] ?? 'import'}',
        group: '${json['group'] ?? 'video'}',
        origin: '${json['origin'] ?? ''}',
        deletedAtMs: (json['deletedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class SiteRecycleBin {
  SiteRecycleBin._();
  static final SiteRecycleBin instance = SiteRecycleBin._();

  static const _key = 'site_recycle_bin_v1';

  final ValueNotifier<List<SiteRecycleEntry>> entries = ValueNotifier(const []);
  bool _loaded = false;

  Set<String> get ids => {for (final entry in entries.value) entry.id};
  int get count => entries.value.length;

  Future<List<SiteRecycleEntry>> load() async {
    if (_loaded) return entries.value;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          entries.value = [
            for (final item in decoded)
              if (item is Map<String, dynamic>) SiteRecycleEntry.fromJson(item),
          ].where((entry) => entry.id.isNotEmpty).toList();
        }
      }
    } catch (_) {}
    _loaded = true;
    return entries.value;
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([for (final entry in entries.value) entry.toJson()]),
      );
    } catch (_) {}
  }

  /// 移入回收站（同 id 已在回收站则更新来源/时间，不重复）。
  Future<void> addAll(List<SiteRecycleEntry> added) async {
    await load();
    final byId = {for (final entry in entries.value) entry.id: entry};
    for (final entry in added) {
      byId[entry.id] = entry;
    }
    entries.value = byId.values.toList()
      ..sort((a, b) => b.deletedAtMs.compareTo(a.deletedAtMs));
    await _save();
  }

  Future<void> add(SiteRecycleEntry entry) => addAll([entry]);

  /// 恢复（移出回收站，列表重新显示，回原区原顺序）。
  Future<void> restore(Iterable<String> restoreIds) async {
    await load();
    final remove = restoreIds.toSet();
    entries.value = entries.value
        .where((entry) => !remove.contains(entry.id))
        .toList();
    await _save();
  }

  /// 清空记录（真删由调用方先执行，成功后调这里清记录；
  /// [onlyIds] 给定时只清这些，失败的留回收站）。
  Future<void> clearRecords([Iterable<String>? onlyIds]) async {
    await load();
    if (onlyIds == null) {
      entries.value = const [];
    } else {
      final remove = onlyIds.toSet();
      entries.value = entries.value
          .where((entry) => !remove.contains(entry.id))
          .toList();
    }
    await _save();
  }
}
