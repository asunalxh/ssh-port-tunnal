import 'dart:convert';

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

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static Future<Store> open() async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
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
}
