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
final RegExp _addrRe = RegExp(r'^([0-9A-Za-z_.:\[\]*%\-]+)[:.](\d{1,5})$');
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

    final proto = tokens.first.toLowerCase();
    if (proto.startsWith('udp')) continue;

    String? address;
    int? port;

    for (final token in tokens) {
      final match = _addrRe.firstMatch(token);
      if (match == null) continue;
      final parsed = int.tryParse(match.group(2)!);
      if (parsed == null || parsed <= 0 || parsed > 65535) continue;
      address = match.group(1)!;
      port = parsed;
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
    // 同一端口有多个绑定地址时，优先保留能识别出进程名的记录。
    if (existing == null ||
        (existing.process == null && process != null) ||
        (existing.address.startsWith('127.') && !host.startsWith('127.'))) {
      byPort[port] = candidate;
    }
  }

  return byPort.values.toList()..sort((a, b) => a.port.compareTo(b.port));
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
