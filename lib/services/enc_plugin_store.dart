import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// .webox.enc 插件（WBXJS1 加密 JS 包，2026-12-09 用户样本鉴定）：
/// 文件为 ASCII 文本，前缀 `WBXJS1.` + base64url 密文；解码后首字节
/// 为版本号 0x01，其余为宿主 App 私有密钥加密的 JS 载荷（无公开
/// 协议、无密钥不可解密）。本店负责识别/校验/安装登记/卸载，载荷
/// 原样保存；解密运行时待拿到宿主密钥或协议后接 idj 运行时播放。
const String kEncPluginPrefix = 'WBXJS1.';
const String _prefsKey = 'enc_plugins_v1';

class EncPluginInfo {
  const EncPluginInfo({
    required this.id,
    required this.name,
    required this.size,
    required this.installedAt,
  });
  final String id;
  final String name;
  final int size;
  final int installedAt;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    'installedAt': installedAt,
  };
  static EncPluginInfo fromJson(Map<String, dynamic> j) => EncPluginInfo(
    id: '${j['id']}',
    name: '${j['name']}',
    size: (j['size'] as num?)?.toInt() ?? 0,
    installedAt: (j['installedAt'] as num?)?.toInt() ?? 0,
  );
}

/// 纯函数校验：返回密文字节数，非法抛 FormatException（中文）。
int validateEncPluginText(String text) {
  final s = text.trim();
  if (!s.startsWith(kEncPluginPrefix)) {
    throw const FormatException('不是 enc 插件包（缺 WBXJS1 头）');
  }
  final body = s.substring(kEncPluginPrefix.length);
  List<int> bytes;
  try {
    bytes = base64Url.decode(base64Url.normalize(body));
  } catch (_) {
    throw const FormatException('enc 插件包内容损坏（base64 解码失败）');
  }
  if (bytes.length < 32 || bytes.first != 0x01) {
    throw const FormatException('enc 插件包版本不支持');
  }
  return bytes.length;
}

bool looksLikeEncPlugin(String name, List<int> head) {
  if (name.toLowerCase().endsWith('.enc')) return true;
  return String.fromCharCodes(head.take(7)) == kEncPluginPrefix;
}

class EncPluginStore {
  EncPluginStore._();
  static final EncPluginStore instance = EncPluginStore._();

  /// 装 / 卸后通知登记侧对账（`main.dart` 里接到
  /// `SourceRegistry.syncEncPluginSites`）。未接线时只改登记，
  /// 调用方（插件区界面）自己刷新列表。
  static void Function()? onInstalledChanged;

  Future<Map<String, dynamic>> _read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  Future<List<EncPluginInfo>> list() async {
    final all = await _read();
    return [
      for (final v in all.values)
        EncPluginInfo.fromJson((v as Map).cast<String, dynamic>()),
    ]..sort((a, b) => b.installedAt.compareTo(a.installedAt));
  }

  Future<EncPluginInfo> installBytes(
    List<int> bytes, {
    String name = '',
  }) async {
    final text = utf8.decode(bytes).trim();
    validateEncPluginText(text);
    final id = sha256.convert(bytes).toString().substring(0, 16);
    final info = EncPluginInfo(
      id: id,
      name: name.isEmpty ? 'enc插件-$id' : name,
      size: bytes.length,
      installedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final all = await _read();
    all[id] = {...info.toJson(), 'payload': text};
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(all));
    onInstalledChanged?.call();
    return info;
  }

  Future<void> uninstall(String id) async {
    final all = await _read()
      ..remove(id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(all));
    onInstalledChanged?.call();
  }
}
