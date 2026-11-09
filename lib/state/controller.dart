import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/foundation.dart';

import '../data/store.dart';
import '../models.dart';
import '../core/autostart.dart';
import '../core/ssh_session.dart';

/// 应用级状态：配置列表、全局开关、以及每条配置对应的 [SshSession]。
class AppController extends ChangeNotifier {
  AppController(this.store);

  final Store store;
  final List<SshSession> sessions = <SshSession>[];

  /// 主机指纹与记录不一致时询问用户是否信任新指纹；未设置则一律拒绝。
  Future<bool> Function(String host, int port, String fingerprint)?
      confirmHostKeyChange;

  bool autostart = false;
  bool startHeadless = true;
  bool minimizeToTray = true;
  ThemeMode themeMode = ThemeMode.system;
  Set<int> defaultOffPorts = <int>{22};
  String updateToken = '';
  int idleTimeoutMinutes = 0;

  Future<void> init() async {
    autostart = store.autostart;
    // 与系统实际状态对齐（用户可能在外部增删了登录项）。
    if (isDesktop) {
      final actual = await Autostart.isEnabled();
      if (actual != autostart) {
        autostart = actual;
        await store.setAutostart(actual);
      }
    }
    startHeadless = store.startHeadless;
    minimizeToTray = store.minimizeToTray;
    themeMode = store.themeMode;
    defaultOffPorts = store.defaultOffPorts;
    updateToken = store.updateToken;
    idleTimeoutMinutes = store.idleTimeoutMinutes;

    for (final profile in store.loadProfiles()) {
      _attach(profile);
    }
    notifyListeners();

    for (final session in sessions) {
      if (session.profile.autoConnect) {
        unawaited(session.connect());
      }
    }
  }

  void _attach(SshProfile profile) {
    final session = SshSession(
      profile,
      loadSecrets: store.loadSecrets,
      verifyHostKey: _verifyHostKey,
      forgetHostKey: store.forgetHost,
      onProfileDirty: persistProfiles,
    );
    session.addListener(notifyListeners);
    session.defaultOffPorts = defaultOffPorts;
    session.idleTimeoutMinutes = idleTimeoutMinutes;
    sessions.add(session);
  }

  Future<bool> _verifyHostKey(
    String host,
    int port,
    String type,
    String fingerprint,
  ) async {
    final known = store.knownHostFingerprint(host, port);
    if (known == null) {
      await store.trustHost(host, port, fingerprint);
      return true;
    }
    if (known == fingerprint) return true;
    // 指纹变化（例如对端重装系统）：让用户确认，确认后覆盖记录。
    final accept =
        await confirmHostKeyChange?.call(host, port, fingerprint) ?? false;
    if (accept) {
      await store.trustHost(host, port, fingerprint);
      return true;
    }
    return false;
  }

  // ------------------------------------------------------------------ 配置

  SshProfile? profileById(String id) {
    for (final session in sessions) {
      if (session.profile.id == id) return session.profile;
    }
    return null;
  }

  SshSession? sessionById(String id) {
    for (final session in sessions) {
      if (session.profile.id == id) return session;
    }
    return null;
  }

  Future<void> saveProfile(SshProfile draft, SshSecrets secrets) async {
    await store.saveSecrets(draft.id, secrets);
    final existing = sessionById(draft.id);
    if (existing == null) {
      _attach(draft);
    } else {
      _copyProfile(draft, existing.profile);
      await existing.refreshFromProfile();
    }
    await persistProfiles();
    notifyListeners();
  }

  Future<void> removeProfile(String id) async {
    final session = sessionById(id);
    if (session == null) return;
    session.removeListener(notifyListeners);
    sessions.remove(session);
    session.dispose();
    await store.deleteSecrets(id);
    await persistProfiles();
    notifyListeners();
  }

  Future<SshSecrets> secretsFor(String id) => store.loadSecrets(id);

  Future<void> persistProfiles() =>
      store.saveProfiles(sessions.map((s) => s.profile).toList());

  void _copyProfile(SshProfile from, SshProfile to) {
    to
      ..name = from.name
      ..host = from.host
      ..port = from.port
      ..username = from.username
      ..authMode = from.authMode
      ..autoForward = from.autoForward
      ..autoConnect = from.autoConnect
      ..autoReconnect = from.autoReconnect
      ..localBindAddress = from.localBindAddress
      ..scanCommand = from.scanCommand
      ..rules
          .clear()
      ..rules.addAll(from.rules);
  }

  // ------------------------------------------------------------------ 全局

  void connectAll() {
    for (final session in sessions) {
      unawaited(session.connect());
    }
  }

  Future<void> disconnectAll() async {
    for (final session in sessions) {
      await session.disconnect();
    }
  }

  Future<void> setAutostart(bool value) async {
    autostart = value;
    await store.setAutostart(value);
    await Autostart.setEnabled(value);
    notifyListeners();
  }

  Future<void> setStartHeadless(bool value) async {
    startHeadless = value;
    await store.setStartHeadless(value);
    notifyListeners();
  }

  Future<void> setMinimizeToTray(bool value) async {
    minimizeToTray = value;
    await store.setMinimizeToTray(value);
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    await store.setThemeMode(mode);
    notifyListeners();
  }

  /// 更新「默认关闭端口」列表，只影响之后新发现的端口。
  Future<void> setDefaultOffPorts(Set<int> ports) async {
    defaultOffPorts = <int>{...ports};
    await store.setDefaultOffPorts(defaultOffPorts);
    for (final session in sessions) {
      session.defaultOffPorts = defaultOffPorts;
    }
    notifyListeners();
  }

  Future<void> setUpdateToken(String value) async {
    updateToken = value.trim();
    await store.setUpdateToken(updateToken);
    notifyListeners();
  }

  /// 连续无数据多少分钟后自动断开；0 表示关闭。
  Future<void> setIdleTimeoutMinutes(int value) async {
    idleTimeoutMinutes = value < 0 ? 0 : value;
    await store.setIdleTimeoutMinutes(idleTimeoutMinutes);
    for (final session in sessions) {
      session.idleTimeoutMinutes = idleTimeoutMinutes;
    }
    notifyListeners();
  }

  int get onlineCount => sessions.where((s) => s.isOnline).length;
  int get activeTunnelCount =>
      sessions.fold(0, (sum, s) => sum + s.activeTunnels);

  @override
  void dispose() {
    for (final session in sessions) {
      session.removeListener(notifyListeners);
      session.dispose();
    }
    sessions.clear();
    super.dispose();
  }
}
