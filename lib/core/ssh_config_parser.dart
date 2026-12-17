import 'dart:convert';
import 'dart:io';

/// 从本机 `~/.ssh/config` 解析出的单条主机配置。
class SshConfigEntry {
  const SshConfigEntry({
    required this.alias,
    required this.hostName,
    required this.port,
    required this.user,
    this.identityFile,
  });

  final String alias;
  final String hostName;
  final int port;
  final String user;
  final String? identityFile;
}

/// 本地发现的私钥文件信息。
class LocalPrivateKey {
  const LocalPrivateKey({required this.name, required this.path});

  final String name;
  final String path;
}

String get _userHome =>
    Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';

String get _defaultUser =>
    Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? 'root';

/// 展开路径中的 `~`。
String expandHomePath(String raw) {
  final trimmed = raw.trim().replaceAll('"', '');
  if (trimmed == '~') return _userHome;
  if (trimmed.startsWith('~/') || trimmed.startsWith(r'~\')) {
    return '$_userHome${Platform.pathSeparator}${trimmed.substring(2)}';
  }
  return trimmed;
}

/// 纯函数解析 `~/.ssh/config` 文本，忽略通配符 Host 块（`*` / `?`）。
List<SshConfigEntry> parseSshConfigText(
  String content, {
  String fallbackUser = 'root',
}) {
  final entries = <SshConfigEntry>[];
  var currentAliases = <String>[];
  String? hostName;
  int? port;
  String? user;
  String? identityFile;

  void flush() {
    if (currentAliases.isEmpty) return;
    for (final alias in currentAliases) {
      if (alias.contains('*') || alias.contains('?') || alias.startsWith('!')) {
        continue;
      }
      final h = hostName;
      final p = port;
      final u = user;
      final resolvedHost = (h != null && h.isNotEmpty) ? h : alias;
      entries.add(
        SshConfigEntry(
          alias: alias,
          hostName: resolvedHost,
          port: (p != null && p >= 1 && p <= 65535) ? p : 22,
          user: (u != null && u.isNotEmpty) ? u : fallbackUser,
          identityFile: identityFile,
        ),
      );
    }
  }

  for (final rawLine in const LineSplitter().convert(content)) {
    var line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    // 去掉行尾注释（简单场景，不在引号内）。
    final hashIdx = line.indexOf(' #');
    if (hashIdx != -1) line = line.substring(0, hashIdx).trim();
    if (line.isEmpty) continue;

    final match = RegExp(r'^([A-Za-z0-9]+)(?:\s*=\s*|\s+)(.+)$').firstMatch(line);
    if (match == null) continue;
    final key = match.group(1)!.toLowerCase();
    final value = match.group(2)!.trim();

    if (key == 'host') {
      flush();
      currentAliases = value.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
      hostName = null;
      port = null;
      user = null;
      identityFile = null;
      continue;
    }

    if (currentAliases.isEmpty) continue;
    switch (key) {
      case 'hostname':
        hostName ??= value.replaceAll('"', '');
      case 'port':
        port ??= int.tryParse(value);
      case 'user':
        user ??= value.replaceAll('"', '');
      case 'identityfile':
        identityFile ??= value.replaceAll('"', '');
    }
  }
  flush();
  return entries;
}

/// 读取当前用户的 `~/.ssh/config`。不存在或无权读取时返回空列表。
Future<List<SshConfigEntry>> loadLocalSshConfig() async {
  final home = _userHome;
  if (home.isEmpty) return const [];
  final file = File(
    '$home${Platform.pathSeparator}.ssh${Platform.pathSeparator}config',
  );
  try {
    if (!await file.exists()) return const [];
    final content = await file.readAsString();
    return parseSshConfigText(content, fallbackUser: _defaultUser);
  } catch (_) {
    return const [];
  }
}

/// 扫描 `~/.ssh/` 目录下的私钥文件（仅探测前 64 字节判断是否包含 PEM/OpenSSH 头）。
Future<List<LocalPrivateKey>> listLocalPrivateKeys() async {
  final home = _userHome;
  if (home.isEmpty) return const [];
  final dir = Directory('$home${Platform.pathSeparator}.ssh');
  try {
    if (!await dir.exists()) return const [];
    final keys = <LocalPrivateKey>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? entity.path
          : entity.uri.pathSegments.last;
      final lower = name.toLowerCase();
      if (lower.endsWith('.pub') ||
          lower == 'config' ||
          lower.startsWith('known_hosts') ||
          lower.startsWith('authorized_keys')) {
        continue;
      }
      try {
        final stat = await entity.stat();
        // 私钥文件通常只有几 KB，跳过过大文件避免阻塞。
        if (stat.size <= 0 || stat.size > 64 * 1024) continue;
        final header = await entity.openRead(0, 64).transform(utf8.decoder).join();
        if (header.contains('-----BEGIN') && header.contains('PRIVATE KEY')) {
          keys.add(LocalPrivateKey(name: name, path: entity.path));
        }
      } catch (_) {}
    }
    keys.sort((a, b) => a.name.compareTo(b.name));
    return keys;
  } catch (_) {
    return const [];
  }
}

/// 读取私钥文件内容，自动展开 `~`。
Future<String?> readPrivateKeyFile(String path) async {
  try {
    final file = File(expandHomePath(path));
    if (!await file.exists()) return null;
    final stat = await file.stat();
    if (stat.size <= 0 || stat.size > 64 * 1024) return null;
    return await file.readAsString();
  } catch (_) {
    return null;
  }
}
