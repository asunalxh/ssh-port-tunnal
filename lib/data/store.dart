import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';
import 'credential_vault.dart';

/// 临时端口起始阈值（覆盖 Linux 32768-60999 与 IANA/Windows/macOS 49152-65535）。
const int kEphemeralPortStart = 32768;

/// 判断端口号是否属于操作系统临时（动态）端口范围。
bool isEphemeralPort(int port) => port >= kEphemeralPortStart;

/// 已信任主机指纹记录。
class KnownHostEntry {
  const KnownHostEntry({required this.hostPort, required this.fingerprint});

  final String hostPort;
  final String fingerprint;
}

/// 配置与凭据持久化。
///
/// 普通配置写在 [SharedPreferences]；SSH 密码与私钥支持两种存储模式：
/// - [SecretStorageMode.system]：写入系统原生密码管理器（Windows 凭据管理器 /
///   macOS 钥匙串 / Linux 密钥环）；
/// - [SecretStorageMode.plaintext]：以明文 JSON 写入应用数据目录的 `secrets.json`
///   （兼容读取旧版轻量混淆格式）。
class Store {
  Store(
    this._prefs,
    this._secretsFile,
    Map<String, dynamic> plainSecrets,
  ) : _plainSecrets = Map<String, dynamic>.from(plainSecrets);

  static const String _kProfiles = 'profiles';
  static const String _kAutostart = 'autostart';
  static const String _kHeadless = 'start_headless';
  static const String _kTray = 'minimize_to_tray';
  static const String _kHostKeyPrefix = 'hostkey:';
  static const String _kThemeMode = 'theme_mode';
  static const String _kDefaultOffPorts = 'default_off_ports';
  static const String _kSkipEphemeralPorts = 'skip_ephemeral_ports';
  static const String _kUpdateToken = 'update_token';
  static const String _kIdleTimeout = 'idle_timeout_minutes';
  static const String _kCloseBehavior = 'close_behavior';
  static const String _kCompactPortView = 'compact_port_view';
  static const String _kFloatingX = 'floating_x';
  static const String _kFloatingY = 'floating_y';
  static const String _kFloatingScale = 'floating_scale';
  static const String _kSecretStorageMode = 'secret_storage_mode';
  static const String _kSecretsFileName = 'secrets.json';

  /// 仅用于向后兼容读取旧版本混淆过的 `secrets.json`。
  static const String _legacyObfuscationKey = 'ssh-tunnal-local-secret-v1';

  final SharedPreferences _prefs;
  final File? _secretsFile;

  /// profileId -> 明文 [SshSecrets]（或旧版混淆字符串，由 [_decodeEntry] 自动兼容）。
  final Map<String, dynamic> _plainSecrets;

  String? get secretsFilePath => _secretsFile?.path;

  static Future<Store> open() async {
    final prefs = await SharedPreferences.getInstance();
    File? file;
    final secrets = <String, dynamic>{};
    try {
      final dir = await getApplicationSupportDirectory();
      file = File('${dir.path}${Platform.pathSeparator}$_kSecretsFileName');
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          decoded.forEach((key, value) {
            secrets['$key'] = value;
          });
        }
      }
    } catch (_) {
      // 目录不可用或文件损坏时退化为内存态，不阻塞启动。
    }
    return Store(prefs, file, secrets);
  }

  // ---------------------------------------------------------------- profiles

  List<SshProfile> loadProfiles() {
    final raw = _prefs.getStringList(_kProfiles) ?? const <String>[];
    final result = <SshProfile>[];
    for (final item in raw) {
      try {
        result.add(SshProfile.decode(item));
      } catch (_) {
        // 跳过损坏的配置
      }
    }
    return result;
  }

  Future<void> saveProfiles(List<SshProfile> profiles) {
    return _prefs.setStringList(
      _kProfiles,
      profiles.map((p) => p.encode()).toList(),
    );
  }

  /// 将连接配置导出为格式化 JSON（刻意不包含密码与私钥，确保安全）。
  static String exportProfilesJson(List<SshProfile> profiles) {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(<String, dynamic>{
      'schema': 'ssh-tunnal-profiles-v1',
      'exportedAt': DateTime.now().toIso8601String(),
      'profiles': profiles.map((p) => p.toJson()).toList(),
    });
  }

  /// 解析导出的配置 JSON，支持对象包装格式或纯数组格式。
  static List<SshProfile> parseImportedProfilesJson(String raw) {
    final decoded = jsonDecode(raw);
    List<dynamic> list;
    if (decoded is Map<String, dynamic> && decoded['profiles'] is List) {
      list = decoded['profiles'] as List<dynamic>;
    } else if (decoded is List) {
      list = decoded;
    } else {
      throw const FormatException('JSON 格式不正确，需要包含 profiles 数组');
    }
    final result = <SshProfile>[];
    for (final item in list) {
      if (item is! Map) continue;
      final map = item.cast<String, dynamic>();
      if ((map['host'] as String? ?? '').trim().isEmpty ||
          (map['username'] as String? ?? '').trim().isEmpty) {
        continue;
      }
      final copyMap = Map<String, dynamic>.from(map);
      if ((copyMap['id'] as String? ?? '').trim().isEmpty) {
        copyMap['id'] =
            '${DateTime.now().microsecondsSinceEpoch}-${result.length}';
      }
      result.add(SshProfile.fromJson(copyMap));
    }
    return result;
  }

  // ----------------------------------------------------------------- secrets

  SecretStorageMode get secretStorageMode {
    switch (_prefs.getString(_kSecretStorageMode)) {
      case 'system':
        return SecretStorageMode.system;
      default:
        return SecretStorageMode.plaintext;
    }
  }

  Future<void> setSecretStorageMode(SecretStorageMode mode) =>
      _prefs.setString(_kSecretStorageMode, mode.name);

  Future<SshSecrets> loadSecrets(String profileId) async {
    if (secretStorageMode == SecretStorageMode.system) {
      try {
        final raw = await SystemCredentialVault.read(profileId);
        if (raw != null && raw.isNotEmpty) {
          return SshSecrets.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        }
      } catch (_) {}
      // 兜底：若系统密码库里尚未迁移，尝试读取本地旧凭据。
      return _loadPlainEntry(profileId);
    }
    return _loadPlainEntry(profileId);
  }

  Future<void> saveSecrets(String profileId, SshSecrets secrets) async {
    if (secretStorageMode == SecretStorageMode.system) {
      if (secrets.hasAnything) {
        await SystemCredentialVault.write(
          profileId,
          jsonEncode(secrets.toJson()),
        );
      } else {
        await SystemCredentialVault.delete(profileId);
      }
      // 切换到系统密码管理后确保本地明文文件不再留存该条目。
      if (_plainSecrets.remove(profileId) != null) {
        await _flushPlainSecrets();
      }
      return;
    }
    if (secrets.hasAnything) {
      _plainSecrets[profileId] = secrets.toJson();
    } else {
      _plainSecrets.remove(profileId);
    }
    await _flushPlainSecrets();
  }

  Future<void> deleteSecrets(String profileId) async {
    if (_plainSecrets.remove(profileId) != null) {
      await _flushPlainSecrets();
    }
    try {
      await SystemCredentialVault.delete(profileId);
    } catch (_) {}
  }

  /// 在「系统密码管理」与「直接明文存储」之间无缝迁移全部节点的凭据。
  ///
  /// 写入目标存储失败时不会删除源凭据，确保零数据丢失。
  Future<void> migrateSecretStorage(
    SecretStorageMode target,
    List<String> profileIds,
  ) async {
    final current = secretStorageMode;
    if (current == target) return;

    if (target == SecretStorageMode.system) {
      final ok = await SystemCredentialVault.isAvailable();
      if (!ok) {
        throw StateError(
          '${SystemCredentialVault.platformBackendName}不可用，无法切换到系统密码管理',
        );
      }
    }

    // 1. 先从当前存储读取全部凭据快照
    final snapshot = <String, SshSecrets>{};
    for (final id in profileIds) {
      final s = await loadSecrets(id);
      if (s.hasAnything) snapshot[id] = s;
    }

    // 2. 写入新存储后端
    if (target == SecretStorageMode.system) {
      for (final entry in snapshot.entries) {
        await SystemCredentialVault.write(
          entry.key,
          jsonEncode(entry.value.toJson()),
        );
      }
      await setSecretStorageMode(target);
      // 3. 确认全部写入成功后清空本地明文文件
      _plainSecrets.clear();
      await _flushPlainSecrets();
    } else {
      for (final entry in snapshot.entries) {
        _plainSecrets[entry.key] = entry.value.toJson();
      }
      await _flushPlainSecrets();
      await setSecretStorageMode(target);
      // 3. 清理系统密码库里的旧条目
      for (final id in snapshot.keys) {
        try {
          await SystemCredentialVault.delete(id);
        } catch (_) {}
      }
    }
  }

  SshSecrets _loadPlainEntry(String profileId) {
    final raw = _plainSecrets[profileId];
    if (raw == null) return const SshSecrets();
    try {
      if (raw is Map) {
        return SshSecrets.fromJson(raw.cast<String, dynamic>());
      }
      if (raw is String && raw.isNotEmpty) {
        final trimmed = raw.trim();
        if (trimmed.startsWith('{')) {
          return SshSecrets.fromJson(
            jsonDecode(trimmed) as Map<String, dynamic>,
          );
        }
        return SshSecrets.fromJson(
          jsonDecode(_deobfuscateLegacy(trimmed)) as Map<String, dynamic>,
        );
      }
    } catch (_) {}
    return const SshSecrets();
  }

  Future<void> _flushPlainSecrets() async {
    final file = _secretsFile;
    if (file == null) return;
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString(encoder.convert(_plainSecrets), flush: true);
  }

  String _deobfuscateLegacy(String value) {
    final data = base64Decode(value);
    final key = utf8.encode(_legacyObfuscationKey);
    final out = List<int>.generate(
      data.length,
      (i) => data[i] ^ key[i % key.length],
    );
    return utf8.decode(out);
  }

  // -------------------------------------------------------------- known hosts

  String? knownHostFingerprint(String host, int port) {
    return _prefs.getString('$_kHostKeyPrefix$host:$port');
  }

  Future<void> trustHost(String host, int port, String fingerprint) {
    return _prefs.setString('$_kHostKeyPrefix$host:$port', fingerprint);
  }

  Future<void> forgetHost(String host, int port) {
    return _prefs.remove('$_kHostKeyPrefix$host:$port');
  }

  List<KnownHostEntry> listKnownHosts() {
    final result = <KnownHostEntry>[];
    for (final key in _prefs.getKeys()) {
      if (!key.startsWith(_kHostKeyPrefix)) continue;
      final fp = _prefs.getString(key);
      if (fp == null || fp.isEmpty) continue;
      result.add(
        KnownHostEntry(
          hostPort: key.substring(_kHostKeyPrefix.length),
          fingerprint: fp,
        ),
      );
    }
    result.sort((a, b) => a.hostPort.compareTo(b.hostPort));
    return result;
  }

  Future<void> forgetHostByKey(String hostPort) {
    return _prefs.remove('$_kHostKeyPrefix$hostPort');
  }

  Future<void> clearKnownHosts() async {
    final keys = _prefs
        .getKeys()
        .where((k) => k.startsWith(_kHostKeyPrefix))
        .toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }

  // ---------------------------------------------------------------- settings

  bool get autostart => _prefs.getBool(_kAutostart) ?? false;
  Future<void> setAutostart(bool value) => _prefs.setBool(_kAutostart, value);

  /// 开机自启时以无 GUI 方式在后台运行。
  bool get startHeadless => _prefs.getBool(_kHeadless) ?? true;
  Future<void> setStartHeadless(bool value) =>
      _prefs.setBool(_kHeadless, value);

  /// 点击关闭窗口时最小化到托盘而不是退出。
  bool get minimizeToTray => _prefs.getBool(_kTray) ?? true;
  Future<void> setMinimizeToTray(bool value) => _prefs.setBool(_kTray, value);

  /// 主题：默认跟随系统。
  ThemeMode get themeMode {
    switch (_prefs.getString(_kThemeMode)) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) =>
      _prefs.setString(_kThemeMode, mode.name);

  /// 新发现端口默认不转发的列表，默认关闭 22（SSH 自身端口）。
  Set<int> get defaultOffPorts {
    final raw = _prefs.getStringList(_kDefaultOffPorts);
    if (raw == null) return <int>{22};
    return raw.map(int.tryParse).whereType<int>().toSet();
  }

  Future<void> setDefaultOffPorts(Set<int> ports) {
    final sorted = ports.toList()..sort();
    return _prefs.setStringList(
      _kDefaultOffPorts,
      sorted.map((p) => '$p').toList(),
    );
  }

  /// 默认不自动转发操作系统临时端口（>= 32768），默认开启。
  bool get skipEphemeralPorts => _prefs.getBool(_kSkipEphemeralPorts) ?? true;
  Future<void> setSkipEphemeralPorts(bool value) =>
      _prefs.setBool(_kSkipEphemeralPorts, value);

  /// 访问私有仓库 Release 用的 GitHub Token（可空）。
  String get updateToken => _prefs.getString(_kUpdateToken) ?? '';
  Future<void> setUpdateToken(String value) =>
      _prefs.setString(_kUpdateToken, value.trim());

  /// 连续无数据多少分钟后自动断开连接；0 表示关闭。
  int get idleTimeoutMinutes => _prefs.getInt(_kIdleTimeout) ?? 0;
  Future<void> setIdleTimeoutMinutes(int value) =>
      _prefs.setInt(_kIdleTimeout, value);

  /// 关闭主窗口时的行为：`'tray'`（默认）/ `'floating'` / `'exit'`。
  String get closeBehavior {
    final stored = _prefs.getString(_kCloseBehavior);
    if (stored != null &&
        (stored == 'tray' || stored == 'floating' || stored == 'exit')) {
      return stored;
    }
    return minimizeToTray ? 'tray' : 'exit';
  }

  Future<void> setCloseBehavior(String value) async {
    await _prefs.setString(_kCloseBehavior, value);
    await _prefs.setBool(_kTray, value == 'tray');
  }

  /// 端口列表是否使用紧凑表格视图。
  bool get compactPortView => _prefs.getBool(_kCompactPortView) ?? false;
  Future<void> setCompactPortView(bool value) =>
      _prefs.setBool(_kCompactPortView, value);

  /// 悬浮窗上次停留的位置。
  (double, double)? get floatingPosition {
    final x = _prefs.getDouble(_kFloatingX);
    final y = _prefs.getDouble(_kFloatingY);
    if (x == null || y == null) return null;
    return (x, y);
  }

  Future<void> setFloatingPosition(double x, double y) async {
    await _prefs.setDouble(_kFloatingX, x);
    await _prefs.setDouble(_kFloatingY, y);
  }

  /// 悬浮窗缩放比例（0.85 / 1.0 / 1.15 / 1.3），默认 1.0。
  double get floatingScale {
    final v = _prefs.getDouble(_kFloatingScale) ?? 1.0;
    return v.clamp(0.75, 1.5);
  }

  Future<void> setFloatingScale(double value) =>
      _prefs.setDouble(_kFloatingScale, value.clamp(0.75, 1.5));
}
