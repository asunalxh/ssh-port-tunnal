import 'dart:convert';

import '../models.dart';

/// 在被穿透端本地执行的扫描命令。
///
/// 依次尝试 `ss` / `netstat` / `lsof`，取第一个能列出监听端口的工具结果。
/// 之所以在服务端执行，是因为客户端通常无法直接探测服务端的监听端口。
const String kDefaultScanCommand = r'''
for c in "ss -Htlnp" "ss -tlnp" "ss -tln" "netstat -tlnp" "netstat -tln" "netstat -an" "lsof -nP -iTCP -sTCP:LISTEN"; do
  bin=${c%% *}
  command -v "$bin" >/dev/null 2>&1 || continue
  out=$($c 2>/dev/null)
  if [ -n "$out" ] && printf '%s' "$out" | grep -qi listen; then
    printf '%s\n' "$out"
    break
  fi
done
''';

/// 非 POSIX shell（例如 Windows OpenSSH 默认的 cmd）下的兜底扫描命令。
const String kFallbackScanCommand = 'netstat -ano';

final RegExp _listenRe = RegExp(r'\bLISTEN(?:ING)?\b', caseSensitive: false);
final RegExp _ipv4Re = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}(?:%[A-Za-z0-9_.\-]+)?$');
final RegExp _ssProcessRe = RegExp(r'\("([^"]+)"');
final RegExp _pProcessRe = RegExp(r'(?:^|\s)\d+/([A-Za-z0-9_.@\-]+)');

/// 解析 `ss` / `netstat` / `lsof` 的输出，返回去重后的监听端口列表。
List<RemotePort> parseListeningPorts(String output) {
  final Map<int, RemotePort> byPort = <int, RemotePort>{};

  for (final rawLine in const LineSplitter().convert(output)) {
    final line = rawLine.trim();
    if (line.isEmpty || !_listenRe.hasMatch(line)) continue;

    final tokens = line.split(RegExp(r'\s+'));
    if (tokens.isEmpty) continue;

    final firstLower = tokens.first.toLowerCase();
    if (firstLower.startsWith('udp') || firstLower.startsWith('unix')) continue;

    final proto = (firstLower == 'listen' ||
            firstLower == 'listening' ||
            (!firstLower.startsWith('tcp') &&
                (line.contains('TCP ') || line.contains('IPv'))))
        ? 'tcp'
        : firstLower;

    String? address;
    int? port;

    for (final token in tokens) {
      final parsed = _parseAddressPort(token);
      if (parsed == null) continue;
      address = parsed.$1;
      port = parsed.$2;
      break;
    }

    if (address == null || port == null) continue;

    final process = _extractProcess(line, tokens);
    final host = address.replaceAll('[', '').replaceAll(']', '');
    final candidate = RemotePort(
      port: port,
      address: host,
      process: process,
      protocol: proto,
    );

    final existing = byPort[port];
    // 同一端口有多个绑定地址时，优先保留能识别出进程名的记录，
    // 其次优先非回环地址（0.0.0.0 / :: 可同时覆盖回环与局域网监听）。
    if (existing == null ||
        (existing.process == null && process != null) ||
        (existing.address.startsWith('127.') && !host.startsWith('127.'))) {
      byPort[port] = candidate;
    }
  }

  return byPort.values.toList()..sort((a, b) => a.port.compareTo(b.port));
}

/// 从单个 token 解析出 `(address, port)`。
///
/// 相比宽松正则，这里明确区分「真正的地址:端口 / 地址.端口」和
/// 「带版本号的进程名」（例如 lsof 第一列的 `python3.11`、`node20.1`），
/// 避免把 `python3.11` 误识别为端口 11。
(String, int)? _parseAddressPort(String token) {
  if (token.isEmpty) return null;

  // 1) 优先处理 `:` 分隔形式：`0.0.0.0:22`、`[::1]:8000`、`:::8080`、`*:22`、`127.0.0.53%lo:53`
  final colonIdx = token.lastIndexOf(':');
  if (colonIdx > 0 && colonIdx < token.length - 1) {
    final hostPart = token.substring(0, colonIdx);
    final portPart = token.substring(colonIdx + 1);
    final port = _validPort(portPart);
    if (port != null && _isValidColonHost(hostPart)) {
      return (hostPart, port);
    }
  }

  // 2) 再处理 BSD / macOS `netstat -an` 的 `.` 分隔形式：
  //    `127.0.0.1.631`、`::1.5000`、`*.5900`、`fe80::1%lo0.53`
  //    严格要求 host 部分是 `*`、IPv4 或含 `:` 的 IPv6，绝不匹配 `python3.11`。
  final dotIdx = token.lastIndexOf('.');
  if (dotIdx > 0 && dotIdx < token.length - 1) {
    final hostPart = token.substring(0, dotIdx);
    final portPart = token.substring(dotIdx + 1);
    final port = _validPort(portPart);
    if (port != null && _isValidDotHost(hostPart)) {
      return (hostPart, port);
    }
  }

  return null;
}

int? _validPort(String s) {
  if (s.isEmpty || s.length > 5) return null;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c < 48 || c > 57) return null;
  }
  final parsed = int.tryParse(s);
  if (parsed == null || parsed <= 0 || parsed > 65535) return null;
  return parsed;
}

bool _isValidColonHost(String host) {
  if (host == '*' || host == 'localhost') return true;
  if (_ipv4Re.hasMatch(host)) return true;
  // IPv6 形式：`[::]`, `[::1]`, `::`, `::1`, `::ffff:127.0.0.1`, `fe80::1%eth0`
  if (host.startsWith('[') && host.endsWith(']')) {
    return host.contains(':');
  }
  if (host.contains(':')) {
    // 排除 lsof 里的 `0x...` 或包含非地址字符的片段
    return RegExp(r'^[0-9A-Fa-f:.\-%]+$').hasMatch(host);
  }
  return false;
}

bool _isValidDotHost(String host) {
  if (host == '*') return true;
  if (_ipv4Re.hasMatch(host)) return true;
  if (host.contains(':') && RegExp(r'^[0-9A-Fa-f:.\-%\[\]]+$').hasMatch(host)) {
    return true;
  }
  return false;
}

String? _extractProcess(String line, List<String> tokens) {
  final ssMatch = _ssProcessRe.firstMatch(line);
  if (ssMatch != null) return _clean(ssMatch.group(1));

  final pMatch = _pProcessRe.firstMatch(line);
  if (pMatch != null) return _clean(pMatch.group(1));

  // lsof 输出：COMMAND PID USER FD TYPE ... TCP *:22 (LISTEN)
  if (line.contains('IPv4') || line.contains('IPv6')) {
    if (tokens.isNotEmpty) return _clean(tokens.first);
  }
  return null;
}

String? _clean(String? value) {
  if (value == null) return null;
  final cleaned = value.replaceAll(RegExp(r'^[:\s]+|[:\s]+$'), '');
  if (cleaned.isEmpty) return null;
  return cleaned;
}
