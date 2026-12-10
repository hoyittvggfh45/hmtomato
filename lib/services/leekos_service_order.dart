/// 服务中心卡片顺序持久化（fanqie-leekos-1280）：长按拖动排序的落盘层。
///
/// 规整口径见 [resolveLeekosServiceOrder]（lib/services/
/// leekos_structure.dart）：未知 id 丢弃，缺失的默认卡按默认相对
/// 顺序补到末尾。
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'leekos_structure.dart';

const String kLeekosServiceOrderKey = 'leekos_service_order_v1';

/// 服务中心卡片顺序：读盘规整、移动即落盘。
class LeekosServiceOrderPrefs extends ChangeNotifier {
  LeekosServiceOrderPrefs({Future<SharedPreferences> Function()? prefsFactory})
    : _prefsFactory = prefsFactory ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefsFactory;

  List<String> _order = List<String>.of(kLeekosServiceCardIds);
  bool _loaded = false;

  List<String> get order => List<String>.unmodifiable(_order);
  bool get loaded => _loaded;

  Future<List<String>> load() async {
    if (_loaded) return order;
    final prefs = await _prefsFactory();
    _order = resolveLeekosServiceOrder(
      prefs.getStringList(kLeekosServiceOrderKey),
    );
    _loaded = true;
    notifyListeners();
    return order;
  }

  Future<void> _persist() async {
    final prefs = await _prefsFactory();
    await prefs.setStringList(kLeekosServiceOrderKey, _order);
  }

  /// 把 [id] 移到 [newIndex]（越界夹取；未知 id 不动）。
  Future<void> move(String id, int newIndex) async {
    final from = _order.indexOf(id);
    if (from < 0) return;
    final target = newIndex.clamp(0, _order.length - 1);
    if (target == from) return;
    final next = [..._order]
      ..removeAt(from)
      ..insert(target, id);
    _order = next;
    await _persist();
    notifyListeners();
  }
}
