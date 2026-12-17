import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

/// 已信任主机指纹记录。
class KnownHostEntry {
  const KnownHostEntry({required this.hostPort, required this.fingerprint});

  final String hostPort;
  final String fingerprint;
}

/// 配置与凭据持久化。
///
/// 普通配置写在 [SharedPreferences]，密码/私钥写在 App 数据目录下的
/// `secrets.json`。**不使用系统钥匙串**（macOS 上会反复弹权限框），
/// 因此该文件只是做了一层轻量混淆，并非真正的加密；其安全性依赖
/// 应用数据目录的访问权限（macOS 沙盒容器为 0700）。
class Store {
  Store(this._prefs, this._secretsFile, this._secrets);

  static const String _kProfiles = 'profiles';
  static const String _kAutostart = 'autostart';
  static const String _kHeadless = 'start_headless';
  static const String _kTray = 'minimize_to_tray';
  static const String _kHostKeyPrefix = 'hostkey:';
  static const String _kThemeMode = 'theme_mode';
  static const String _kDefaultOffPorts = 'default_off_ports';
  static const String _kUpdateToken = 'update_token';
  static const String _kIdleTimeout = 'idle_timeout_minutes';
  static const String _kCloseBehavior = 'close_behavior';
  static const String _kCompactPortView = 'compact_port_view';
  static const String _kFloatingX = 'floating_x';
  static const String _kFloatingY = 'floating_y';
  static const String _kSecretsFileName = 'secrets.json';

  /// 轻量混淆用的固定密钥（防止文件被直接肉眼读走，不构成加密）。
  static const String _obfuscationKey = 'ssh-tunnal-local-secret-v1';

  final SharedPreferences _prefs;
  final File? _secretsFile;

  /// profileId -> 混淆后的 [SshSecrets] JSON。
  final Map<String, String> _secrets;

  static Future<Store> open() async {
    final prefs = await SharedPreferences.getInstance();
    File? file;
    final secrets = <String, String>{};
    try {
      final dir = await getApplicationSupportDirectory();
      file = File('${dir.path}/$_kSecretsFileName');
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          decoded.forEach((key, value) {
            secrets['$key'] = '$value';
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

  Future<SshSecrets> loadSecrets(String profileId) async {
    final raw = _secrets[profileId];
    if (raw == null || raw.isEmpty) return const SshSecrets();
    try {
      return SshSecrets.fromJson(
        jsonDecode(_deobfuscate(raw)) as Map<String, dynamic>,
      );
    } catch (_) {
      return const SshSecrets();
    }
  }

  Future<void> saveSecrets(String profileId, SshSecrets secrets) async {
    _secrets[profileId] = _obfuscate(jsonEncode(secrets.toJson()));
    await _flushSecrets();
  }

  Future<void> deleteSecrets(String profileId) async {
    _secrets.remove(profileId);
    await _flushSecrets();
  }

  Future<void> _flushSecrets() async {
    final file = _secretsFile;
    if (file == null) return;
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(_secrets), flush: true);
  }

  String _obfuscate(String value) {
    final data = utf8.encode(value);
    final key = utf8.encode(_obfuscationKey);
    final out = List<int>.generate(
      data.length,
      (i) => data[i] ^ key[i % key.length],
    );
    return base64Encode(out);
  }

  String _deobfuscate(String value) {
    final data = base64Decode(value);
    final key = utf8.encode(_obfuscationKey);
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

  /// 访问私有仓库 Release 用的 GitHub Token（可空）。
  String get updateToken => _prefs.getString(_kUpdateToken) ?? '';
  Future<void> setUpdateToken(String value) =>
      _prefs.setString(_kUpdateToken, value.trim());

  /// 连续无数据多少分钟后自动断开连接；0 表示关闭。
  int get idleTimeoutMinutes => _prefs.getInt(_kIdleTimeout) ?? 0;
  Future<void> setIdleTimeoutMinutes(int value) =>
      _prefs.setInt(_kIdleTimeout, value);

  /// 关闭主窗口时的行为：`'tray'`（默认）/ `'floating'` / `'exit'`。
  /// 兼容旧版本的 `minimize_to_tray` 开关。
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
}
