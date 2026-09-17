import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

/// 配置与凭据持久化。
///
/// 普通配置写在 [SharedPreferences]，密码/私钥写入系统安全存储。
class Store {
  Store(this._prefs, this._secure);

  static const String _kProfiles = 'profiles';
  static const String _kAutostart = 'autostart';
  static const String _kHeadless = 'start_headless';
  static const String _kTray = 'minimize_to_tray';
  static const String _kSecretPrefix = 'secret:';
  static const String _kHostKeyPrefix = 'hostkey:';
  static const String _kThemeMode = 'theme_mode';
  static const String _kDefaultOffPorts = 'default_off_ports';

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static Future<Store> open() async {
    final prefs = await SharedPreferences.getInstance();
    // macOS 上插件默认启用 Data Protection Keychain（kSecUseDataProtectionKeychain），
    // 该模式要求应用带 keychain-access-groups 权限并用正式证书 + 描述文件签名。
    // 本工程是沙盒 + ad-hoc 签名，用它会返回 errSecMissingEntitlement(-34018)，
    // 写入直接抛异常。关闭后回退到旧版 Keychain，无需额外权限即可读写。
    final secure = FlutterSecureStorage(
      mOptions: defaultTargetPlatform == TargetPlatform.macOS
          ? const MacOsOptions(usesDataProtectionKeychain: false)
          : MacOsOptions.defaultOptions,
    );
    return Store(prefs, secure);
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
    final raw = await _secure.read(key: '$_kSecretPrefix$profileId');
    if (raw == null || raw.isEmpty) return const SshSecrets();
    try {
      return SshSecrets.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const SshSecrets();
    }
  }

  Future<void> saveSecrets(String profileId, SshSecrets secrets) {
    return _secure.write(
      key: '$_kSecretPrefix$profileId',
      value: jsonEncode(secrets.toJson()),
    );
  }

  Future<void> deleteSecrets(String profileId) {
    return _secure.delete(key: '$_kSecretPrefix$profileId');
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
}
