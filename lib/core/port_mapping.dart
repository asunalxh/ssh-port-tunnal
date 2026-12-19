import 'ssh_session.dart';

/// 快速添加自定义端口映射的解析结果。
class QuickPortMapping {
  const QuickPortMapping({
    required this.remotePort,
    this.localPort,
    this.remoteHost = '127.0.0.1',
    this.alias,
  });

  final int remotePort;

  /// 目标本地端口；为 null 或等于 [remotePort] 时代表同远端端口。
  final int? localPort;
  final String remoteHost;
  final String? alias;

  int get effectiveLocalPort => localPort ?? remotePort;
  bool get hasCustomLocalPort => localPort != null && localPort != remotePort;
}

/// 常用开发服务一键映射预设。
class QuickPortPreset {
  const QuickPortPreset({
    required this.label,
    required this.remotePort,
    required this.localPort,
    required this.alias,
  });

  final String label;
  final int remotePort;
  final int localPort;
  final String alias;
}

const List<QuickPortPreset> kQuickPortPresets = <QuickPortPreset>[
  QuickPortPreset(label: 'Web 80→8080', remotePort: 80, localPort: 8080, alias: 'Web'),
  QuickPortPreset(label: 'MySQL 3306→13306', remotePort: 3306, localPort: 13306, alias: 'MySQL'),
  QuickPortPreset(label: 'PG 5432→15432', remotePort: 5432, localPort: 15432, alias: 'PostgreSQL'),
  QuickPortPreset(label: 'Redis 6379→16379', remotePort: 6379, localPort: 16379, alias: 'Redis'),
  QuickPortPreset(label: 'App 3000→13000', remotePort: 3000, localPort: 13000, alias: 'Web App'),
  QuickPortPreset(label: 'Jupyter 8888', remotePort: 8888, localPort: 8888, alias: 'Jupyter'),
];

/// 本地端口占用冲突信息（跨服务器检测）。
class LocalPortConflict {
  const LocalPortConflict({
    required this.sessionId,
    required this.sessionName,
    required this.remotePort,
    required this.localPort,
    required this.active,
  });

  final String sessionId;
  final String sessionName;
  final int remotePort;
  final int localPort;
  final bool active;

  String describe({required String currentSessionId}) {
    final prefix = sessionId == currentSessionId ? '当前节点' : '「$sessionName」';
    final stateText = active ? '正在运行' : '已配置';
    return '$prefix的远端 :$remotePort $stateText占用本地 :$localPort';
  }
}

bool isValidPort(int? port) => port != null && port >= 1 && port <= 65535;

/// 解析用户输入的一行快捷端口映射表达式。
///
/// 支持格式（均可附带末尾空格 + 备注名）：
/// - `8080` → 远端 `127.0.0.1:8080` → 本地 `8080`
/// - `8080->18080` / `8080=>18080` / `8080:18080` → 远端 `127.0.0.1:8080` → 本地 `18080`
/// - `192.168.1.5:3306->13306` / `192.168.1.5:3306:13306` → 远端 `192.168.1.5:3306` → 本地 `13306`
/// - `192.168.1.5:3306` → 远端 `192.168.1.5:3306` → 本地 `3306`
/// - `3306 13306 MySQL` / `3306->13306 MySQL` → 附带备注 `MySQL`
QuickPortMapping? parseQuickPortMapping(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  // 允许用中文冒号/全角箭头，减少输入法切换摩擦。
  final normalized = trimmed
      .replaceAll('：', ':')
      .replaceAll('→', '->')
      .replaceAll('=>', '->')
      .replaceAll('－>', '->')
      .replaceAll('—>', '->');

  // 如果包含 `->`，先按箭头切分左右两端（右侧允许带空格备注）。
  final arrowIdx = normalized.indexOf('->');
  if (arrowIdx != -1) {
    final left = normalized.substring(0, arrowIdx).trim();
    final right = normalized.substring(arrowIdx + 2).trim();
    final remote = _parseHostAndPort(left);
    if (remote == null) return null;
    if (right.isEmpty) {
      return QuickPortMapping(
        remoteHost: remote.host,
        remotePort: remote.port,
      );
    }
    final rightParts = right.split(RegExp(r'\s+'));
    final localPort = int.tryParse(rightParts.first.replaceFirst(':', ''));
    if (!isValidPort(localPort)) return null;
    final alias = rightParts.length > 1
        ? rightParts.sublist(1).join(' ').trim()
        : null;
    return QuickPortMapping(
      remoteHost: remote.host,
      remotePort: remote.port,
      localPort: localPort == remote.port ? null : localPort,
      alias: (alias == null || alias.isEmpty) ? null : alias,
    );
  }

  // 不含箭头时按空白分词：
  // 1) `<remoteSpec> <localPort> [alias...]`
  // 2) `<remoteSpec> [alias...]`（其中 remoteSpec 可能是 `8080:18080` 或 `host:3306:13306`）
  final tokens = normalized.split(RegExp(r'\s+'));
  final first = tokens.first;

  // 尝试把第一个 token 解析为 `remote:local` 或 `host:remote:local`
  final colonParts = first.split(':');
  if (colonParts.length == 2) {
    final p1 = int.tryParse(colonParts[0]);
    final p2 = int.tryParse(colonParts[1]);
    if (isValidPort(p1) && isValidPort(p2)) {
      final alias = tokens.length > 1 ? tokens.sublist(1).join(' ').trim() : null;
      return QuickPortMapping(
        remotePort: p1!,
        localPort: p2 == p1 ? null : p2,
        alias: (alias == null || alias.isEmpty) ? null : alias,
      );
    }
  } else if (colonParts.length == 3) {
    final host = colonParts[0].trim();
    final rp = int.tryParse(colonParts[1]);
    final lp = int.tryParse(colonParts[2]);
    if (host.isNotEmpty && isValidPort(rp) && isValidPort(lp)) {
      final alias = tokens.length > 1 ? tokens.sublist(1).join(' ').trim() : null;
      return QuickPortMapping(
        remoteHost: host,
        remotePort: rp!,
        localPort: lp == rp ? null : lp,
        alias: (alias == null || alias.isEmpty) ? null : alias,
      );
    }
  }

  // 否则把第一个 token 当作 `remotePort` 或 `remoteHost:remotePort`
  final remote = _parseHostAndPort(first);
  if (remote == null) return null;

  int? localPort;
  var aliasStart = 1;
  if (tokens.length >= 2) {
    final secondPort = int.tryParse(tokens[1].replaceFirst(':', ''));
    if (isValidPort(secondPort)) {
      localPort = secondPort == remote.port ? null : secondPort;
      aliasStart = 2;
    }
  }
  final alias = tokens.length > aliasStart
      ? tokens.sublist(aliasStart).join(' ').trim()
      : null;

  return QuickPortMapping(
    remoteHost: remote.host,
    remotePort: remote.port,
    localPort: localPort,
    alias: (alias == null || alias.isEmpty) ? null : alias,
  );
}

({String host, int port})? _parseHostAndPort(String token) {
  final t = token.trim();
  if (t.isEmpty) return null;
  final purePort = int.tryParse(t.replaceFirst(':', ''));
  if (isValidPort(purePort)) {
    return (host: '127.0.0.1', port: purePort!);
  }
  final idx = t.lastIndexOf(':');
  if (idx <= 0 || idx == t.length - 1) return null;
  final host = t.substring(0, idx).trim();
  final port = int.tryParse(t.substring(idx + 1).trim());
  if (host.isEmpty || !isValidPort(port)) return null;
  return (host: host, port: port!);
}

/// 收集全部节点已启用/已配置规则占用的期望本地端口集合（可排除正在编辑的那条规则）。
Set<int> collectUsedLocalPorts(
  Iterable<SshSession> sessions, {
  String? excludeSessionId,
  int? excludeRemotePort,
}) {
  final used = <int>{};
  for (final s in sessions) {
    for (final t in s.tunnels) {
      if (!t.enabled && !t.active) continue;
      if (s.profile.id == excludeSessionId &&
          t.remotePort == excludeRemotePort) {
        continue;
      }
      used.add(t.desiredLocalPort);
      if (t.boundPort != null) used.add(t.boundPort!);
    }
    for (final r in s.profile.rules) {
      if (!r.enabled) continue;
      if (s.profile.id == excludeSessionId &&
          r.remotePort == excludeRemotePort) {
        continue;
      }
      used.add(r.bindPort);
    }
  }
  return used;
}

/// 检测目标 [localPort] 是否与其它节点的已启用/运行中规则冲突。
LocalPortConflict? findLocalPortConflict(
  Iterable<SshSession> sessions, {
  required int localPort,
  String? excludeSessionId,
  int? excludeRemotePort,
}) {
  for (final s in sessions) {
    for (final t in s.tunnels) {
      if (!t.enabled && !t.active) continue;
      if (s.profile.id == excludeSessionId &&
          t.remotePort == excludeRemotePort) {
        continue;
      }
      if (t.desiredLocalPort == localPort || t.boundPort == localPort) {
        return LocalPortConflict(
          sessionId: s.profile.id,
          sessionName: s.profile.name,
          remotePort: t.remotePort,
          localPort: localPort,
          active: t.active,
        );
      }
    }
    for (final r in s.profile.rules) {
      if (!r.enabled) continue;
      if (s.profile.id == excludeSessionId &&
          r.remotePort == excludeRemotePort) {
        continue;
      }
      if (r.bindPort == localPort) {
        return LocalPortConflict(
          sessionId: s.profile.id,
          sessionName: s.profile.name,
          remotePort: r.remotePort,
          localPort: localPort,
          active: false,
        );
      }
    }
  }
  return null;
}

/// 根据期望端口与当前已用端口集合，推荐一个顺手且未冲突的本地端口。
int suggestAvailableLocalPort(int preferred, Set<int> usedPorts) {
  final base = preferred.clamp(1, 65535);
  if (!usedPorts.contains(base) && base >= 1024) return base;

  // 对特权端口（<1024）优先推荐 80->8080, 443->8443 等易记映射，其次 +10000 / +1000
  final candidates = <int>[
    if (base == 80) 8080,
    if (base == 443) 8443,
    if (base < 1024 && base + 8000 <= 65535) base + 8000,
    if (base + 10000 <= 65535) base + 10000,
    if (base + 1000 <= 65535) base + 1000,
    if (base + 100 <= 65535) base + 100,
  ];
  for (final c in candidates) {
    if (c >= 1024 && c <= 65535 && !usedPorts.contains(c)) {
      return c;
    }
  }

  // 否则从 preferred + 1 开始顺延查找（优先非特权高位端口）
  var probe = base < 1024 ? 10000 + base : base + 1;
  for (var i = 0; i < 65535; i++) {
    if (probe > 65535) probe = 10000;
    if (!usedPorts.contains(probe)) return probe;
    probe++;
  }
  return base;
}
