import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import '../core/autostart.dart';
import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../data/credential_vault.dart';
import '../data/store.dart';
import '../models.dart';

/// 关闭主窗口时的桌面行为。
enum CloseWindowBehavior { tray, floating, exit }

/// 应用级状态：配置列表、全局开关、以及每条配置对应的 [SshSession]。
class AppController extends ChangeNotifier {
  AppController(this.store);

  final Store store;
  final List<SshSession> sessions = <SshSession>[];

  /// 全局聚合流量/速率通知，与 [notifyListeners] 分离，避免每秒触发整棵树重建。
  final ValueNotifier<int> globalTraffic = ValueNotifier<int>(0);

  /// 主机指纹与记录不一致时询问用户是否信任新指纹；未设置则一律拒绝。
  Future<bool> Function(String host, int port, String fingerprint)?
      confirmHostKeyChange;

  bool autostart = false;
  bool startHeadless = true;
  bool minimizeToTray = true;
  CloseWindowBehavior closeBehavior = CloseWindowBehavior.tray;
  bool compactPortView = false;
  bool floatingMode = false;
  double floatingScale = 1.0;
  ThemeMode themeMode = ThemeMode.system;
  Set<int> defaultOffPorts = <int>{22};
  bool skipEphemeralPorts = true;
  SecretStorageMode secretStorageMode = SecretStorageMode.plaintext;
  String updateToken = '';
  int idleTimeoutMinutes = 0;

  /// 由桌面外壳（app.dart）注册，用于把窗口切换进/出悬浮窗模式。
  Future<void> Function(bool enabled)? onToggleFloatingMode;

  /// 由桌面外壳注册，用于在悬浮窗缩放比例改变时同步窗口尺寸。
  Future<void> Function(double scale)? onFloatingScaleChanged;

  /// 供 UI 调用：切换悬浮窗模式。
  Future<void> setFloatingMode(bool enabled) async {
    if (floatingMode == enabled) return;
    floatingMode = enabled;
    notifyListeners();
    await onToggleFloatingMode?.call(enabled);
  }

  /// 调整悬浮窗缩放比例并持久化。
  Future<void> setFloatingScale(double scale) async {
    final clamped = scale.clamp(0.75, 1.5);
    if ((floatingScale - clamped).abs() < 0.001) return;
    floatingScale = clamped;
    await store.setFloatingScale(clamped);
    notifyListeners();
    await onFloatingScaleChanged?.call(clamped);
  }

  void _onSessionTraffic() {
    globalTraffic.value++;
  }

  Future<void> init() async {
    autostart = store.autostart;
    // 与系统实际状态对齐（用户可能在外部增删了登录项）。
    if (isDesktop && Autostart.systemProbe) {
      final actual = await Autostart.isEnabled();
      if (actual != autostart) {
        autostart = actual;
        await store.setAutostart(actual);
      }
    }
    startHeadless = store.startHeadless;
    minimizeToTray = store.minimizeToTray;
    closeBehavior = CloseWindowBehavior.values.firstWhere(
      (b) => b.name == store.closeBehavior,
      orElse: () =>
          minimizeToTray ? CloseWindowBehavior.tray : CloseWindowBehavior.exit,
    );
    compactPortView = store.compactPortView;
    floatingScale = store.floatingScale;
    themeMode = store.themeMode;
    defaultOffPorts = store.defaultOffPorts;
    skipEphemeralPorts = store.skipEphemeralPorts;
    secretStorageMode = store.secretStorageMode;
    updateToken = store.updateToken;
    idleTimeoutMinutes = store.idleTimeoutMinutes;

    // 预热局域网 IP 缓存，避免界面首次渲染时闪烁。
    unawaited(localLanIpv4());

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
    session.traffic.addListener(_onSessionTraffic);
    session.defaultOffPorts = defaultOffPorts;
    session.skipEphemeralPorts = skipEphemeralPorts;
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

  Future<SshProfile?> duplicateProfile(String id) async {
    final source = sessionById(id);
    if (source == null) return null;
    final newId = DateTime.now().microsecondsSinceEpoch.toString();
    final copy = source.profile.duplicateWithId(newId);
    final secrets = await store.loadSecrets(id);
    await saveProfile(copy, secrets);
    return copy;
  }

  Future<int> importProfiles(List<SshProfile> incoming) async {
    var added = 0;
    final existingIds = sessions.map((s) => s.profile.id).toSet();
    for (final item in incoming) {
      var id = item.id;
      if (existingIds.contains(id)) {
        id = '${DateTime.now().microsecondsSinceEpoch}-$added';
      }
      existingIds.add(id);
      final profile = SshProfile(
        id: id,
        name: item.name.isEmpty ? item.host : item.name,
        host: item.host,
        port: item.port,
        username: item.username,
        authMode: item.authMode,
        autoForward: item.autoForward,
        autoConnect: item.autoConnect,
        autoReconnect: item.autoReconnect,
        localBindAddress: item.localBindAddress,
        scanCommand: item.scanCommand,
        autoScanIntervalSeconds: item.autoScanIntervalSeconds,
        rules: item.rules.map((r) => r.copy()).toList(),
      );
      _attach(profile);
      added++;
    }
    if (added > 0) {
      await persistProfiles();
      notifyListeners();
    }
    return added;
  }

  String exportProfilesJson() =>
      Store.exportProfilesJson(sessions.map((s) => s.profile).toList());

  Future<void> removeProfile(String id) async {
    final session = sessionById(id);
    if (session == null) return;
    session.removeListener(notifyListeners);
    session.traffic.removeListener(_onSessionTraffic);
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
      ..autoScanIntervalSeconds = from.autoScanIntervalSeconds
      ..rules.clear()
      ..rules.addAll(from.rules.map((r) => r.copy()));
  }

  // -------------------------------------------------------------- Known Hosts

  List<KnownHostEntry> listKnownHosts() => store.listKnownHosts();

  Future<void> forgetKnownHost(String hostPort) async {
    await store.forgetHostByKey(hostPort);
    notifyListeners();
  }

  Future<void> clearKnownHosts() async {
    await store.clearKnownHosts();
    notifyListeners();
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
    if (Autostart.systemProbe && isDesktop) {
      final actual = await Autostart.setEnabled(value, headless: startHeadless);
      autostart = actual;
      await store.setAutostart(actual);
    }
    notifyListeners();
  }

  Future<void> setStartHeadless(bool value) async {
    startHeadless = value;
    await store.setStartHeadless(value);
    // 已启用开机自启时同步更新系统启动项参数。
    if (autostart && Autostart.systemProbe && isDesktop) {
      await Autostart.setEnabled(true, headless: value);
    }
    notifyListeners();
  }

  Future<void> setMinimizeToTray(bool value) async {
    minimizeToTray = value;
    closeBehavior =
        value ? CloseWindowBehavior.tray : CloseWindowBehavior.exit;
    await store.setCloseBehavior(closeBehavior.name);
    notifyListeners();
  }

  Future<void> setCloseBehavior(CloseWindowBehavior behavior) async {
    closeBehavior = behavior;
    minimizeToTray = behavior == CloseWindowBehavior.tray;
    await store.setCloseBehavior(behavior.name);
    notifyListeners();
  }

  Future<void> setCompactPortView(bool value) async {
    compactPortView = value;
    await store.setCompactPortView(value);
    notifyListeners();
  }

  /// 一键把端口加入「默认关闭端口」。
  Future<void> addDefaultOffPort(int port) async {
    if (defaultOffPorts.contains(port)) return;
    await setDefaultOffPorts({...defaultOffPorts, port});
  }

  /// 一键重新扫描所有在线节点。
  void rescanAllOnline() {
    for (final session in sessions) {
      if (session.state == LinkState.online) {
        unawaited(session.rescan());
      }
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    await store.setThemeMode(mode);
    notifyListeners();
  }

  /// 更新「默认关闭临时端口」开关，只影响之后新发现的端口。
  Future<void> setSkipEphemeralPorts(bool value) async {
    skipEphemeralPorts = value;
    await store.setSkipEphemeralPorts(value);
    for (final session in sessions) {
      session.skipEphemeralPorts = value;
    }
    notifyListeners();
  }

  /// 切换 SSH 密钥/密码存储方式，并自动迁移全部现有节点的凭据。
  Future<void> setSecretStorageMode(SecretStorageMode mode) async {
    if (secretStorageMode == mode) return;
    await store.migrateSecretStorage(
      mode,
      sessions.map((s) => s.profile.id).toList(),
    );
    secretStorageMode = mode;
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
  bool get anyActive => sessions.any((s) => s.isActive);
  int get activeTunnelCount =>
      sessions.fold(0, (sum, s) => sum + s.activeTunnels);
  int get totalBytesUpPerSec =>
      sessions.fold(0, (sum, s) => sum + s.bytesUpPerSec);
  int get totalBytesDownPerSec =>
      sessions.fold(0, (sum, s) => sum + s.bytesDownPerSec);
  int get totalActiveConnections =>
      sessions.fold(0, (sum, s) => sum + s.activeConnections);

  @override
  void dispose() {
    for (final session in sessions) {
      session.removeListener(notifyListeners);
      session.traffic.removeListener(_onSessionTraffic);
      session.dispose();
    }
    sessions.clear();
    globalTraffic.dispose();
    super.dispose();
  }
}
