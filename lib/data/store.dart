import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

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

  // ---------------------------------------------------------------- settings

  bool get autostart => _prefs.getBool(_kAutostart) ?? false;
  Future<void> setAutostart(bool value) => _prefs.setBool(_kAutostart, value);

  /// 开机自启时以无 GUI 方式在后台运行。
  bool get startHeadless => _prefs.getBool(_kHeadless) ?? true;
  Future<void> setStartHeadless(bool value) => _prefs.setBool(_kHeadless, value);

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
}
