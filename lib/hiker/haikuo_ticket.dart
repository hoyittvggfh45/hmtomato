import 'dart:math';

/// MY_TICKET / MY_PRE_LINE / putMyVar 内存语义（官方 JSEngine 口径）。
///
/// 官方侧（hikerView `JSEngine.java`）：
/// - `MY_TICKET` 是每次 `getMyRule` 生成的 UUID，进程内票据缓存
///   `ticketCache`（UUID → 规则标题，3 分钟未访问过期）反查标题；
///   查不到时回落成票据本身。JS 侧永远看不到、也无法伪造规则标题。
/// - `putMyVar/getMyVar/clearMyVar` 的键是 `<规则标题>@<键>`，存在
///   进程内 `varMap`（`HashMap`，内存变量），重启即失。
/// - `MY_PRE_LINE` 是业务前导的行数（`appendLineVar` 统计后前置），
///   `setError` 用它把报错行号换算回用户规则真实行号
///   （`N - MY_PRE_LINE - 1`，仅 sourceName 不含 eval 且差值为正时）。
///
/// 咱们侧的对应修法：
/// - 票据按 program（安装条目）稳定发放：同一条规则在进程内始终
///   同一把票据（跨求值 myVar 不丢），同名不同体的两条规则票据不同
///   （不再用 `MY_RULE.title` 作存储命名空间，不串仓）。
/// - myVar 表由 [HaikuoMyVarStore] 在进程内存里按票据保管，永不落盘；
///   旧版已持久化进 `site_vars/<id>.json` 的变量由 [HaikuoVarsStore]
///   的迁移一次丢弃（见 `haikuo_site_client.dart`），不再幽灵复活。

class _TicketEntry {
  _TicketEntry(this.programId, this.title) : lastAccess = DateTime.now();

  final String programId;
  final String title;
  DateTime lastAccess;
}

/// 进程内票据登记：票据 UUID ↔（programId，规则标题）。
class HaikuoTicketRegistry {
  HaikuoTicketRegistry._();

  static final HaikuoTicketRegistry instance = HaikuoTicketRegistry._();

  /// 官方 `ticketCache` 口径：3 分钟未访问过期。
  static const Duration ticketTtl = Duration(minutes: 3);

  final Map<String, _TicketEntry> _byTicket = {};
  final Map<String, String> _byProgram = {};
  final Random _random = Random.secure();

  /// 给一条 program 发票据：进程内稳定，同一 programId 始终同一把。
  String ticketForProgram(String programId, String title) {
    final existing = _byProgram[programId];
    if (existing != null) {
      final entry = _byTicket[existing];
      if (entry != null) {
        entry.lastAccess = DateTime.now();
        return existing;
      }
    }
    final ticket = _newUuid();
    _byTicket[ticket] = _TicketEntry(programId, title);
    _byProgram[programId] = ticket;
    _sweepExpired();
    return ticket;
  }

  /// 发一把一次性票据（无 program 上下文的调用方用，如裸脚本组装）。
  String issueTicket(String title) {
    final ticket = _newUuid();
    _byTicket[ticket] = _TicketEntry('', title);
    _sweepExpired();
    return ticket;
  }

  /// 票据反查规则标题：过期或未知票据回落成票据本身（官方口径）。
  String titleForTicket(String ticket) {
    final entry = _byTicket[ticket];
    if (entry == null) return ticket;
    if (DateTime.now().difference(entry.lastAccess) > ticketTtl) {
      _byTicket.remove(ticket);
      if (entry.programId.isNotEmpty && _byProgram[entry.programId] == ticket) {
        _byProgram.remove(entry.programId);
      }
      return ticket;
    }
    entry.lastAccess = DateTime.now();
    return entry.title;
  }

  /// 登记的票据数（测试用）。
  int get size => _byTicket.length;

  /// 仅测试用：强制一把票据过期。
  void expireForTest(String ticket) {
    final entry = _byTicket[ticket];
    if (entry != null) {
      entry.lastAccess = DateTime.now().subtract(
        ticketTtl + const Duration(seconds: 1),
      );
    }
  }

  /// 仅测试用：清空全部登记（模拟进程重启）。
  void clearForTest() {
    _byTicket.clear();
    _byProgram.clear();
  }

  void _sweepExpired() {
    final now = DateTime.now();
    final expired = <String>[];
    for (final e in _byTicket.entries) {
      if (now.difference(e.value.lastAccess) > ticketTtl) expired.add(e.key);
    }
    for (final ticket in expired) {
      final entry = _byTicket.remove(ticket);
      if (entry != null &&
          entry.programId.isNotEmpty &&
          _byProgram[entry.programId] == ticket) {
        _byProgram.remove(entry.programId);
      }
    }
  }

  String _newUuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }
}

/// 进程内 myVar 表：票据 →（键 → 值）。只活在内存里，永不落盘；
/// 进程重启（新实例）即空表，旧变量不复活。
class HaikuoMyVarStore {
  HaikuoMyVarStore();

  final Map<String, Map<String, String>> _tables = {};

  /// 取某票据的 myVar 快照（调用方改不动内部表）。
  Map<String, String> snapshot(String ticket) {
    final table = _tables[ticket];
    if (table == null) return const {};
    return Map.of(table);
  }

  /// 用求值回传的整表替换某票据的 myVar（信封 `myVars` 字段）。
  void replace(String ticket, Map<String, dynamic> vars) {
    _tables[ticket] = {
      for (final e in vars.entries) e.key: '${e.value}',
    };
  }

  /// 某票据有没有 myVar（测试用）。
  bool hasVars(String ticket) => (_tables[ticket]?.isNotEmpty ?? false);

  /// 仅测试用：清空全部 myVar 表（模拟进程重启）。
  void clearForTest() => _tables.clear();
}

/// 进程共享的 myVar 表（与官方进程级 `varMap` 同级）。
final HaikuoMyVarStore haikuoMyVarStore = HaikuoMyVarStore();

/// 报错行号换算（官方 `MY_PRE_LINE` 口径）：
/// sourceName 含 eval 时原样，否则 `N - MY_PRE_LINE - 1`，差值须为正。
int haikuoRealLineNumber(
  int reported,
  int preLine, {
  String sourceName = '',
}) {
  if (sourceName.contains('eval')) return reported;
  final real = reported - preLine - 1;
  return real > 0 ? real : reported;
}

/// 把一段报错文本里的行号按 [preLine] 换算回用户规则真实行号。
/// 只改 `line N` 与栈帧 `file:N:C` 两种形态；含 `eval` 的文本
/// （懒解析等 eval 场景，官方口径不换算）原样返回；`preLine <= 0`
/// 时无前导可换算，原样返回。
String haikuoAdjustErrorLine(String message, int preLine) {
  if (preLine <= 0) return message;
  if (message.toLowerCase().contains('eval')) return message;
  String convert(String text) {
    var out = text.replaceAllMapped(RegExp(r'line (\d+)'), (m) {
      final n = int.tryParse(m.group(1) ?? '') ?? 0;
      return 'line ${haikuoRealLineNumber(n, preLine)}';
    });
    out = out.replaceAllMapped(
      RegExp(r'([^\s:(][^:\s]*):(\d+):(\d+)'),
      (m) {
        final file = m.group(1) ?? '';
        if (file.contains('://')) return m.group(0)!;
        final n = int.tryParse(m.group(2) ?? '') ?? 0;
        return '$file:${haikuoRealLineNumber(n, preLine)}:${m.group(3)}';
      },
    );
    return out;
  }

  return convert(message);
}
