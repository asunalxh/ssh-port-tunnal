import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models.dart';
import 'net_info.dart';
import 'ssh_engine.dart';

enum LinkState { idle, connecting, scanning, online, retrying, error }

/// 单条实时流量采样点（用于迷你波形图）。
class TrafficSample {
  const TrafficSample(this.upPerSec, this.downPerSec);

  final int upPerSec;
  final int downPerSec;
}

/// 引擎实时日志条目。
class SessionLogEntry {
  const SessionLogEntry({
    required this.timestamp,
    required this.level,
    required this.message,
  });

  final DateTime timestamp;

  /// `'info'` / `'warn'` / `'error'`
  final String level;
  final String message;
}

/// 单个本地监听端口的「视图」。
///
/// 真正的监听 socket / SSH 通道在后台 isolate 里（见 ssh_engine.dart），
/// 这里只保存供 UI 渲染的快照字段。
class TunnelRuntime {
  TunnelRuntime({
    required this.remotePort,
    this.remoteHost = '127.0.0.1',
    this.process,
    this.alias,
    this.pinned = false,
    this.manual = false,
    this.enabled = true,
    int? localPort,
  }) : _localPort = localPort;

  final int remotePort;
  String? process;
  String? alias;
  bool pinned;
  bool manual;
  String remoteHost;
  bool enabled;

  /// 用户配置的期望本地端口（null 表示同远端端口）。
  int? _localPort;

  /// 实际 OS 绑定的本地端口（端口冲突自动回退时与期望值不同）。
  int? boundPort;
  bool portFallback = false;

  bool active = false;
  String? error;
  int connections = 0;
  int activeConnections = 0;
  int bytesUp = 0;
  int bytesDown = 0;
  int bytesUpPerSec = 0;
  int bytesDownPerSec = 0;

  int get desiredLocalPort => _localPort ?? remotePort;
  int get localPort => boundPort ?? _localPort ?? remotePort;
  int? get configuredLocalPort => _localPort;
  bool get hasCustomLocalPort => _localPort != null && _localPort != remotePort;

  void setLocalPort(int? value) => _localPort = value;

  void apply(Map<String, dynamic> map) {
    remoteHost = map['remoteHost'] as String? ?? remoteHost;
    process = map['process'] as String?;
    alias = map['alias'] as String?;
    pinned = map['pinned'] as bool? ?? pinned;
    manual = map['manual'] as bool? ?? manual;
    enabled = map['enabled'] as bool? ?? enabled;
    _localPort = (map['localPort'] as num?)?.toInt();
    boundPort = (map['boundPort'] as num?)?.toInt();
    portFallback = map['portFallback'] as bool? ?? false;
    active = map['active'] as bool? ?? false;
    error = map['error'] as String?;
    connections = (map['connections'] as num?)?.toInt() ?? 0;
    activeConnections = (map['activeConnections'] as num?)?.toInt() ?? 0;
    bytesUp = (map['bytesUp'] as num?)?.toInt() ?? 0;
    bytesDown = (map['bytesDown'] as num?)?.toInt() ?? 0;
    bytesUpPerSec = (map['bytesUpPerSec'] as num?)?.toInt() ?? 0;
    bytesDownPerSec = (map['bytesDownPerSec'] as num?)?.toInt() ?? 0;
  }
}

/// 一个配置对应的一条 SSH 连接（含自动扫描与全部隧道）。
///
/// 本类是主 isolate 上的**代理**：真正的 SSH 客户端、加解密和端口转发都跑在
/// 后台 isolate（[sshEngineMain]），这里只下发命令并接收状态/流量快照。
class SshSession extends ChangeNotifier {
  SshSession(
    this.profile, {
    required this.loadSecrets,
    required this.verifyHostKey,
    required this.forgetHostKey,
    required this.onProfileDirty,
  }) {
    // 预先根据已保存规则填充端口列表，未连接时也能预览和编辑手动规则。
    for (final rule in profile.rules) {
      if (rule.manual) {
        tunnels.add(
          TunnelRuntime(
            remotePort: rule.remotePort,
            remoteHost: rule.remoteHost,
            process: rule.process,
            alias: rule.alias,
            pinned: rule.pinned,
            manual: true,
            enabled: rule.enabled,
            localPort: rule.localPort,
          ),
        );
      }
    }
  }

  final SshProfile profile;
  final Future<SshSecrets> Function(String profileId) loadSecrets;
  final Future<bool> Function(
    String host,
    int port,
    String type,
    String fingerprint,
  ) verifyHostKey;

  /// 清除已记录的主机指纹（用于「重新信任主机」）。
  final Future<void> Function(String host, int port) forgetHostKey;
  final VoidCallback onProfileDirty;

  LinkState state = LinkState.idle;
  String? message;
  DateTime? lastScanAt;
  DateTime? connectedAt;
  int? rttMs;
  int bytesUpPerSec = 0;
  int bytesDownPerSec = 0;
  final List<TunnelRuntime> tunnels = <TunnelRuntime>[];

  /// 最近 48 次速率采样，供实时流量波形图使用。
  static const int _maxHistory = 48;
  final List<TrafficSample> trafficHistory = <TrafficSample>[];

  /// 最近 200 条诊断日志，供内置日志面板查看。
  static const int _maxLogs = 200;
  final List<SessionLogEntry> logs = <SessionLogEntry>[];

  /// 纯流量/速率/RTT 变化的通知，避免每秒重建整棵界面树。
  final ValueNotifier<int> traffic = ValueNotifier<int>(0);

  /// 日志流变化通知。
  final ValueNotifier<int> logsVersion = ValueNotifier<int>(0);

  Set<int> _defaultOffPorts = <int>{};
  bool _skipEphemeralPorts = true;
  int _idleTimeoutMinutes = 0;

  Isolate? _isolate;
  ReceivePort? _receive;
  SendPort? _toEngine;
  Future<void>? _spawn;
  final List<Map<String, dynamic>> _pending = <Map<String, dynamic>>[];

  bool _disposed = false;
  bool _hostKeyRejected = false;
  int _trafficTick = 0;
  LinkState _lastState = LinkState.idle;

  bool _wantConnected = false;
  int _connectRequest = 0;

  Timer? _healthTimer;
  DateTime _lastEngineEventAt = DateTime.now();
  DateTime _lastHealthTick = DateTime.now();
  bool _restarting = false;

  DateTime? _lastRestartAt;
  int _restartBurst = 0;
  int _engineGeneration = 0;

  static const Duration _engineSilence = Duration(seconds: 10);

  Timer? _stallWatchdog;
  static const Duration _stallTimeout = Duration(seconds: 85);

  /// SSH 连接已建立（扫描端口阶段 SSH 与已有隧道同样处于在线状态，
  /// 将 scanning 计入 isOnline 可彻底避免扫描时 Header / 托盘 / 波形图闪烁）。
  bool get isOnline => state == LinkState.online || state == LinkState.scanning;
  bool get isScanning => state == LinkState.scanning;
  bool get isConnecting => state == LinkState.connecting;
  bool get isBusy =>
      state == LinkState.connecting || state == LinkState.scanning;
  bool get isActive => state != LinkState.idle;
  bool get hostKeyRejected => _hostKeyRejected;

  int get activeTunnels => tunnels.where((t) => t.active).length;
  int get enabledTunnels => tunnels.where((t) => t.enabled).length;
  int get errorTunnels => tunnels.where((t) => t.error != null).length;
  int get activeConnections =>
      tunnels.fold(0, (sum, t) => sum + t.activeConnections);
  int get totalConnections => tunnels.fold(0, (sum, t) => sum + t.connections);
  int get bytesUp => tunnels.fold(0, (sum, t) => sum + t.bytesUp);
  int get bytesDown => tunnels.fold(0, (sum, t) => sum + t.bytesDown);

  /// 新发现端口默认不转发的列表（由设置页维护）。
  Set<int> get defaultOffPorts => _defaultOffPorts;
  set defaultOffPorts(Set<int> value) {
    _defaultOffPorts = <int>{...value};
    _sendConfig();
  }

  /// 是否默认跳过临时端口（>= 32768）。
  bool get skipEphemeralPorts => _skipEphemeralPorts;
  set skipEphemeralPorts(bool value) {
    _skipEphemeralPorts = value;
    _sendConfig();
  }

  /// 连续无数据多少分钟后自动断开；0 表示关闭。
  int get idleTimeoutMinutes => _idleTimeoutMinutes;
  set idleTimeoutMinutes(int value) {
    _idleTimeoutMinutes = value;
    _sendConfig();
  }

  void clearLogs() {
    logs.clear();
    logsVersion.value++;
  }

  void _appendLog(SessionLogEntry entry) {
    logs.add(entry);
    if (logs.length > _maxLogs) {
      logs.removeRange(0, logs.length - _maxLogs);
    }
    logsVersion.value++;
  }

  // --------------------------------------------------------------- lifecycle

  Future<void> connect() async {
    final request = ++_connectRequest;
    _wantConnected = true;
    _hostKeyRejected = false;
    _lastEngineEventAt = DateTime.now();
    _setState(LinkState.connecting);
    _armStallWatchdog();

    SshSecrets secrets;
    try {
      secrets = await loadSecrets(profile.id);
    } catch (e) {
      if (request != _connectRequest) return;
      _stallWatchdog?.cancel();
      _setState(LinkState.error, '读取凭据失败：$e');
      return;
    }
    if (request != _connectRequest || !_wantConnected) return;

    if (profile.authMode == AuthMode.password &&
        (secrets.password == null || secrets.password!.isEmpty)) {
      _stallWatchdog?.cancel();
      _setState(LinkState.error, '未保存密码，请编辑连接重新填写后保存');
      return;
    }

    try {
      await _ensureEngine();
    } catch (e) {
      if (request != _connectRequest) return;
      _spawn = null;
      _stallWatchdog?.cancel();
      _setState(LinkState.error, '后台引擎启动失败：$e');
      return;
    }
    if (request != _connectRequest || !_wantConnected || _disposed) return;
    _send(<String, dynamic>{'cmd': 'refresh', 'profile': profile.toJson()});
    _send(<String, dynamic>{'cmd': 'connect', 'secrets': secrets.toJson()});
  }

  Future<void> disconnect() async {
    _connectRequest++;
    _wantConnected = false;
    _stallWatchdog?.cancel();
    connectedAt = null;
    rttMs = null;
    bytesUpPerSec = 0;
    bytesDownPerSec = 0;
    trafficHistory.clear();
    if (_toEngine != null) {
      _send(<String, dynamic>{'cmd': 'disconnect'});
    }
    _setState(LinkState.idle);
    _bumpTraffic();
  }

  /// 清除已记录的主机指纹并重新连接。
  Future<void> retrustHostKey() async {
    _hostKeyRejected = false;
    await forgetHostKey(profile.host, profile.port);
    await connect();
  }

  Future<void> rescan() async {
    if (state != LinkState.online) return;
    if (!isLoopbackBind(profile.localBindAddress)) {
      invalidateLanIpCache();
    }
    _send(<String, dynamic>{'cmd': 'rescan'});
  }

  /// 配置被编辑后重新对齐隧道。
  Future<void> refreshFromProfile() async {
    for (final tunnel in tunnels) {
      final rule = profile.ruleFor(tunnel.remotePort);
      if (rule == null) continue;
      tunnel
        ..enabled = rule.enabled
        ..remoteHost = rule.remoteHost
        ..alias = rule.alias
        ..pinned = rule.pinned
        ..manual = rule.manual
        ..setLocalPort(rule.localPort);
    }
    if (!isLoopbackBind(profile.localBindAddress)) {
      invalidateLanIpCache();
    }
    _send(<String, dynamic>{'cmd': 'refresh', 'profile': profile.toJson()});
    notifyListeners();
  }

  Future<void> togglePort(int remotePort, bool enabled) async {
    final rule = profile.ensureRule(remotePort);
    rule.enabled = enabled;
    final tunnel = _tunnelFor(remotePort);
    tunnel?.enabled = enabled;
    onProfileDirty();
    notifyListeners();
    _send(
      <String, dynamic>{
        'cmd': 'toggle',
        'port': remotePort,
        'enabled': enabled,
      },
    );
  }

  Future<void> setLocalPort(int remotePort, int? localPort) async {
    final normalized = (localPort == null || localPort == remotePort)
        ? null
        : localPort;
    final rule = profile.ensureRule(remotePort);
    rule.localPort = normalized;
    _tunnelFor(remotePort)?.setLocalPort(normalized);
    onProfileDirty();
    notifyListeners();
    _send(
      <String, dynamic>{
        'cmd': 'setLocalPort',
        'port': remotePort,
        'localPort': normalized,
      },
    );
  }

  Future<void> updatePortRule(
    int remotePort, {
    int? localPort,
    bool updateLocalPort = false,
    String? remoteHost,
    String? alias,
    bool updateAlias = false,
    bool? pinned,
  }) async {
    final rule = profile.ensureRule(remotePort);
    final payload = <String, dynamic>{'cmd': 'updateRule', 'port': remotePort};

    if (updateLocalPort) {
      final normalized = (localPort == null || localPort == remotePort)
          ? null
          : localPort;
      rule.localPort = normalized;
      payload['updateLocalPort'] = true;
      payload['localPort'] = normalized;
    }
    if (remoteHost != null && remoteHost.trim().isNotEmpty) {
      rule.remoteHost = remoteHost.trim();
      payload['remoteHost'] = rule.remoteHost;
    }
    if (updateAlias) {
      final cleaned = alias?.trim();
      rule.alias = (cleaned == null || cleaned.isEmpty) ? null : cleaned;
      payload['alias'] = rule.alias;
    }
    if (pinned != null) {
      rule.pinned = pinned;
      payload['pinned'] = pinned;
    }

    final tunnel = _tunnelFor(remotePort);
    if (tunnel != null) {
      if (updateLocalPort) tunnel.setLocalPort(rule.localPort);
      if (remoteHost != null && remoteHost.trim().isNotEmpty) {
        tunnel.remoteHost = rule.remoteHost;
      }
      if (updateAlias) tunnel.alias = rule.alias;
      if (pinned != null) tunnel.pinned = rule.pinned;
    }

    onProfileDirty();
    notifyListeners();
    if (_toEngine != null) _send(payload);
  }

  /// 添加一条手动静态转发规则（即使服务端扫描未列出也会持久化并生效）。
  Future<void> addManualPort({
    required int remotePort,
    String remoteHost = '127.0.0.1',
    int? localPort,
    String? alias,
  }) async {
    final host = remoteHost.trim().isEmpty ? '127.0.0.1' : remoteHost.trim();
    final cleanedAlias = alias?.trim();
    final finalAlias =
        (cleanedAlias == null || cleanedAlias.isEmpty) ? null : cleanedAlias;
    final normalizedLocal = (localPort == null || localPort == remotePort)
        ? null
        : localPort;

    final rule = profile.ensureRule(remotePort, defaultEnabled: true)
      ..enabled = true
      ..remoteHost = host
      ..localPort = normalizedLocal
      ..manual = true;
    if (finalAlias != null) {
      rule.alias = finalAlias;
    }

    final existing = _tunnelFor(remotePort);
    if (existing == null) {
      tunnels.add(
        TunnelRuntime(
          remotePort: remotePort,
          remoteHost: host,
          alias: rule.alias,
          manual: true,
          enabled: true,
          localPort: normalizedLocal,
        ),
      );
      tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));
    } else {
      existing
        ..remoteHost = host
        ..alias = rule.alias
        ..manual = true
        ..enabled = rule.enabled
        ..setLocalPort(normalizedLocal);
    }

    onProfileDirty();
    notifyListeners();
    if (_toEngine != null) {
      _send(<String, dynamic>{
        'cmd': 'addManualRule',
        'port': remotePort,
        'remoteHost': host,
        'localPort': normalizedLocal,
        'alias': rule.alias,
      });
    }
  }

  /// 删除一条手动静态转发规则。
  Future<void> removeManualPort(int remotePort) async {
    profile.removeRule(remotePort);
    tunnels.removeWhere((t) => t.remotePort == remotePort);
    onProfileDirty();
    notifyListeners();
    if (_toEngine != null) {
      _send(<String, dynamic>{'cmd': 'removeRule', 'port': remotePort});
    }
  }

  Future<void> setAllEnabled(bool enabled) async {
    for (final tunnel in tunnels) {
      profile.ensureRule(tunnel.remotePort).enabled = enabled;
      tunnel.enabled = enabled;
    }
    onProfileDirty();
    notifyListeners();
    _send(<String, dynamic>{'cmd': 'setAll', 'enabled': enabled});
  }

  // ------------------------------------------------------------- isolate 通信

  Future<void> _ensureEngine() => _spawn ??= _spawnEngine();

  Future<void> _spawnEngine() async {
    final receive = ReceivePort();
    final generation = ++_engineGeneration;
    _receive = receive;
    final ready = Completer<void>();

    receive.listen((dynamic message) {
      if (_disposed || generation != _engineGeneration) return;
      if (message is! Map) {
        if (_restarting) return;
        if (message == null) {
          unawaited(_restartEngine('后台连接引擎已退出，正在重建'));
        } else {
          final text = '$message';
          unawaited(
            _restartEngine(
              '后台引擎异常：${text.length > 80 ? '${text.substring(0, 80)}…' : text}',
            ),
          );
        }
        return;
      }
      final map = message.cast<String, dynamic>();
      if (map['evt'] == 'ready') {
        _toEngine = map['port'] as SendPort;
        _send(
          <String, dynamic>{
            'cmd': 'init',
            'profile': profile.toJson(),
            'defaultOffPorts': _defaultOffPorts.toList(),
            'skipEphemeralPorts': _skipEphemeralPorts,
            'idleTimeoutMinutes': _idleTimeoutMinutes,
          },
        );
        for (final pending in _pending) {
          _toEngine!.send(pending);
        }
        _pending.clear();
        if (!ready.isCompleted) ready.complete();
        return;
      }
      _onMessage(map);
    });

    final isolate = await Isolate.spawn(
      sshEngineMain,
      <Object>[receive.sendPort],
      debugName: 'ssh-engine:${profile.id}',
    );
    _isolate = isolate;
    isolate.addErrorListener(receive.sendPort);
    isolate.addOnExitListener(receive.sendPort);

    try {
      await ready.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      try {
        isolate.kill(priority: Isolate.immediate);
      } catch (_) {}
      receive.close();
      if (identical(_receive, receive)) {
        _receive = null;
        _isolate = null;
      }
      rethrow;
    }
    _startHealthTimer();
  }

  void _startHealthTimer() {
    _lastHealthTick = DateTime.now();
    _lastEngineEventAt = DateTime.now();
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_disposed || _restarting) return;
      final now = DateTime.now();
      final tickGap = now.difference(_lastHealthTick);
      _lastHealthTick = now;
      if (tickGap > const Duration(seconds: 10)) {
        _lastEngineEventAt = now;
        invalidateLanIpCache();
        _send(<String, dynamic>{'cmd': 'probe'});
        return;
      }
      if (!_wantConnected) return;
      if (now.difference(_lastEngineEventAt) <= _engineSilence) return;
      unawaited(_restartEngine('后台连接引擎无响应，已自动重启'));
    });
  }

  Future<void> _restartEngine(String reason) async {
    if (_disposed || _restarting) return;
    final now = DateTime.now();
    final last = _lastRestartAt;
    if (last != null && now.difference(last) < const Duration(seconds: 30)) {
      _restartBurst++;
    } else {
      _restartBurst = 1;
    }
    _lastRestartAt = now;
    if (_restartBurst > 5) {
      _restarting = true;
      try {
        _engineGeneration++;
        final oldReceive = _receive;
        final oldIsolate = _isolate;
        _receive = null;
        _isolate = null;
        _toEngine = null;
        _spawn = null;
        _pending.clear();
        oldReceive?.close();
        if (oldIsolate != null) {
          try {
            oldIsolate.kill(priority: Isolate.immediate);
          } catch (_) {}
        }
        _wantConnected = false;
        _stallWatchdog?.cancel();
        _setState(LinkState.error, '后台连接引擎反复异常，已停止自动重启，请手动连接');
      } finally {
        _restarting = false;
      }
      return;
    }
    _restarting = true;
    try {
      _engineGeneration++;
      final oldReceive = _receive;
      final oldIsolate = _isolate;
      _receive = null;
      _isolate = null;
      _toEngine = null;
      _spawn = null;
      _pending.clear();
      oldReceive?.close();
      if (oldIsolate != null) {
        try {
          oldIsolate.kill(priority: Isolate.immediate);
        } catch (_) {}
      }
      _lastEngineEventAt = DateTime.now();
      _stallWatchdog?.cancel();
      if (!_wantConnected) {
        if (state != LinkState.idle) _setState(LinkState.idle);
        return;
      }
      _hostKeyRejected = false;
      _setState(LinkState.error, reason);
      await connect();
    } finally {
      _restarting = false;
    }
  }

  void _send(Map<String, dynamic> message) {
    final port = _toEngine;
    if (port != null) {
      port.send(message);
    } else {
      _pending.add(message);
    }
  }

  void _sendConfig() {
    _send(
      <String, dynamic>{
        'cmd': 'config',
        'defaultOffPorts': _defaultOffPorts.toList(),
        'skipEphemeralPorts': _skipEphemeralPorts,
        'idleTimeoutMinutes': _idleTimeoutMinutes,
      },
    );
  }

  void _onMessage(Map<String, dynamic> msg) {
    if (_disposed) return;
    _lastEngineEventAt = DateTime.now();
    switch (msg['evt']) {
      case 'state':
        _onState(msg);
      case 'tunnels':
        _onTunnels(msg);
      case 'traffic':
        _onTraffic(msg);
      case 'hostkey':
        unawaited(_onHostKey(msg));
      case 'log':
        _onLog(msg);
      case 'beat':
        break;
      case 'engineError':
        _appendLog(
          SessionLogEntry(
            timestamp: DateTime.now(),
            level: 'error',
            message: 'engineError: ${msg['error']}',
          ),
        );
    }
  }

  void _onLog(Map<String, dynamic> msg) {
    final ts = (msg['ts'] as num?)?.toInt();
    _appendLog(
      SessionLogEntry(
        timestamp: ts != null
            ? DateTime.fromMillisecondsSinceEpoch(ts)
            : DateTime.now(),
        level: msg['level'] as String? ?? 'info',
        message: msg['msg'] as String? ?? '',
      ),
    );
  }

  void _onState(Map<String, dynamic> msg) {
    final name = msg['state'] as String? ?? 'idle';
    final next = LinkState.values.firstWhere(
      (value) => value.name == name,
      orElse: () => LinkState.idle,
    );
    state = next;
    message = msg['message'] as String?;
    final connectedMs = (msg['connectedAt'] as num?)?.toInt();
    connectedAt = connectedMs != null
        ? DateTime.fromMillisecondsSinceEpoch(connectedMs)
        : null;
    if (next == LinkState.online) {
      _hostKeyRejected = false;
      if (!isLoopbackBind(profile.localBindAddress)) {
        invalidateLanIpCache();
      }
    } else if (next == LinkState.idle || next == LinkState.error) {
      rttMs = null;
      bytesUpPerSec = 0;
      bytesDownPerSec = 0;
    }
    _lastState = next;
    if (next == LinkState.connecting || next == LinkState.scanning) {
      _armStallWatchdog();
    } else {
      _stallWatchdog?.cancel();
    }
    notifyListeners();
  }

  void _armStallWatchdog() {
    _stallWatchdog?.cancel();
    _stallWatchdog = Timer(_stallTimeout, () {
      if (_disposed) return;
      if (state == LinkState.connecting || state == LinkState.scanning) {
        _setState(LinkState.error, '连接超时，后台引擎无响应，请重新连接');
      }
    });
  }

  void _onTunnels(Map<String, dynamic> msg) {
    final raw = (msg['tunnels'] as List<dynamic>? ?? const []);
    final next = <TunnelRuntime>[];
    for (final item in raw) {
      final map = (item as Map).cast<String, dynamic>();
      final port = (map['remotePort'] as num).toInt();
      final view = _tunnelFor(port) ?? TunnelRuntime(remotePort: port);
      view.apply(map);
      next.add(view);
    }
    tunnels
      ..clear()
      ..addAll(next);

    _syncRules(msg['rules'] as List<dynamic>? ?? const []);
    final scannedAt = msg['lastScanAt'] as num?;
    if (scannedAt != null) {
      lastScanAt = DateTime.fromMillisecondsSinceEpoch(scannedAt.toInt());
    }
    notifyListeners();
  }

  void _onTraffic(Map<String, dynamic> msg) {
    final raw = (msg['tunnels'] as List<dynamic>? ?? const []);
    for (final item in raw) {
      final map = (item as Map).cast<String, dynamic>();
      final tunnel = _tunnelFor((map['port'] as num).toInt());
      if (tunnel == null) continue;
      tunnel.connections =
          (map['connections'] as num?)?.toInt() ?? tunnel.connections;
      tunnel.activeConnections = (map['activeConnections'] as num?)?.toInt() ??
          tunnel.activeConnections;
      tunnel.bytesUp = (map['up'] as num?)?.toInt() ?? tunnel.bytesUp;
      tunnel.bytesDown = (map['down'] as num?)?.toInt() ?? tunnel.bytesDown;
      tunnel.bytesUpPerSec = (map['upPerSec'] as num?)?.toInt() ?? 0;
      tunnel.bytesDownPerSec = (map['downPerSec'] as num?)?.toInt() ?? 0;
    }
    bytesUpPerSec = (msg['upPerSec'] as num?)?.toInt() ?? 0;
    bytesDownPerSec = (msg['downPerSec'] as num?)?.toInt() ?? 0;
    rttMs = (msg['rttMs'] as num?)?.toInt() ?? rttMs;

    trafficHistory.add(TrafficSample(bytesUpPerSec, bytesDownPerSec));
    if (trafficHistory.length > _maxHistory) {
      trafficHistory.removeRange(0, trafficHistory.length - _maxHistory);
    }
    _bumpTraffic();
  }

  void _bumpTraffic() {
    _trafficTick++;
    traffic.value = _trafficTick;
  }

  Future<void> _onHostKey(Map<String, dynamic> msg) async {
    final id = (msg['id'] as num).toInt();
    var ok = false;
    try {
      ok = await verifyHostKey(
        msg['host'] as String? ?? profile.host,
        (msg['port'] as num?)?.toInt() ?? profile.port,
        msg['type'] as String? ?? '',
        msg['fingerprint'] as String? ?? '',
      );
    } catch (_) {
      ok = false;
    }
    if (!ok) _hostKeyRejected = true;
    _send(<String, dynamic>{'cmd': 'hostkeyResult', 'id': id, 'ok': ok});
    notifyListeners();
  }

  void _syncRules(List<dynamic> raw) {
    var changed = false;
    for (final item in raw) {
      final map = (item as Map).cast<String, dynamic>();
      final port = (map['port'] as num).toInt();
      final rule = profile.ensureRule(
        port,
        defaultEnabled: map['enabled'] as bool? ?? true,
      );
      final enabled = map['enabled'] as bool? ?? rule.enabled;
      final localPort = (map['localPort'] as num?)?.toInt();
      final remoteHost = map['remoteHost'] as String?;
      final process = map['process'] as String?;
      final alias = map['alias'] as String?;
      final pinned = map['pinned'] as bool?;
      final manual = map['manual'] as bool?;
      if (rule.enabled != enabled) {
        rule.enabled = enabled;
        changed = true;
      }
      if (rule.localPort != localPort) {
        rule.localPort = localPort;
        changed = true;
      }
      if (remoteHost != null && rule.remoteHost != remoteHost) {
        rule.remoteHost = remoteHost;
        changed = true;
      }
      if (process != null && rule.process != process) {
        rule.process = process;
        changed = true;
      }
      if (alias != rule.alias) {
        rule.alias = alias;
        changed = true;
      }
      if (pinned != null && rule.pinned != pinned) {
        rule.pinned = pinned;
        changed = true;
      }
      if (manual != null && rule.manual != manual) {
        rule.manual = manual;
        changed = true;
      }
    }
    if (changed) onProfileDirty();
  }

  TunnelRuntime? _tunnelFor(int remotePort) {
    for (final tunnel in tunnels) {
      if (tunnel.remotePort == remotePort) return tunnel;
    }
    return null;
  }

  void _setState(LinkState value, [String? msg]) {
    if (value != LinkState.connecting && value != LinkState.scanning) {
      _stallWatchdog?.cancel();
    }
    state = value;
    message = msg;
    _lastState = value;
    notifyListeners();
  }

  LinkState get lastEngineState => _lastState;

  @override
  void dispose() {
    _disposed = true;
    _wantConnected = false;
    _engineGeneration++;
    _stallWatchdog?.cancel();
    _healthTimer?.cancel();
    _send(<String, dynamic>{'cmd': 'dispose'});
    _receive?.close();
    final isolate = _isolate;
    if (isolate != null) {
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 150),
          () => isolate.kill(priority: Isolate.immediate),
        ),
      );
    }
    traffic.dispose();
    logsVersion.dispose();
    super.dispose();
  }
}
