import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models.dart';
import 'ssh_engine.dart';

enum LinkState { idle, connecting, scanning, online, retrying, error }

/// 单个本地监听端口的「视图」。
///
/// 真正的监听 socket / SSH 通道在后台 isolate 里（见 ssh_engine.dart），
/// 这里只保存供 UI 渲染的快照字段。
class TunnelRuntime {
  TunnelRuntime({
    required this.remotePort,
    this.remoteHost = '127.0.0.1',
    this.process,
    this.enabled = true,
    int? localPort,
  }) : _localPort = localPort;

  final int remotePort;
  String? process;
  String remoteHost;
  bool enabled;
  int? _localPort;

  bool active = false;
  String? error;
  int connections = 0;
  int bytesUp = 0;
  int bytesDown = 0;

  int get localPort => _localPort ?? remotePort;

  void setLocalPort(int? value) => _localPort = value;

  void apply(Map<String, dynamic> map) {
    remoteHost = map['remoteHost'] as String? ?? remoteHost;
    process = map['process'] as String?;
    enabled = map['enabled'] as bool? ?? enabled;
    _localPort = (map['localPort'] as num?)?.toInt();
    active = map['active'] as bool? ?? false;
    error = map['error'] as String?;
    connections = (map['connections'] as num?)?.toInt() ?? 0;
    bytesUp = (map['bytesUp'] as num?)?.toInt() ?? 0;
    bytesDown = (map['bytesDown'] as num?)?.toInt() ?? 0;
  }
}

/// 一个配置对应的一条 SSH 连接（含自动扫描与全部隧道）。
///
/// 本类是主 isolate 上的**代理**：真正的 SSH 客户端、加解密和端口转发都跑在
/// 后台 isolate（[sshEngineMain]），这里只下发命令并接收状态/流量快照。
/// 这样大流量传输时不会占用 UI isolate，界面保持流畅。
class SshSession extends ChangeNotifier {
  SshSession(
    this.profile, {
    required this.loadSecrets,
    required this.verifyHostKey,
    required this.forgetHostKey,
    required this.onProfileDirty,
  });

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
  final List<TunnelRuntime> tunnels = <TunnelRuntime>[];

  /// 纯流量/连接数变化的通知。与 [notifyListeners]（结构变化：状态、
  /// 端口增删、开关）分开，避免传输数据时把整个列表每秒重建一遍。
  final ValueNotifier<int> traffic = ValueNotifier<int>(0);

  Set<int> _defaultOffPorts = <int>{};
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

  /// 用户是否希望保持连接。引擎意外退出 / 卡死需要重建时，用它决定是否
  /// 自动重连，避免把用户主动断开的连接又拉起来。
  bool _wantConnected = false;

  /// 连接请求代次。connect() 中间要读凭据、启动 isolate，期间用户可能已经
  /// 点了断开；旧请求恢复后不能再把连接建立起来。
  int _connectRequest = 0;

  /// 引擎心跳与看门狗。
  ///
  /// 引擎每秒发一次 beat；超过 [_engineSilence] 没收到任何事件就认为后台
  /// isolate 已经卡死/退出，直接杀掉重建，避免界面停在「已连接」但所有
  /// 命令都发不进去（也就是用户看到的「无法重连」）。
  Timer? _healthTimer;
  DateTime _lastEngineEventAt = DateTime.now();
  DateTime _lastHealthTick = DateTime.now();
  bool _restarting = false;

  /// 防崩溃循环：短时间反复重建引擎时逐步放弃，避免无限重启拖垮界面。
  DateTime? _lastRestartAt;
  int _restartBurst = 0;

  /// 每次 spawn 递增。旧 isolate 迟到的消息 / 退出通知一律忽略。
  int _engineGeneration = 0;

  static const Duration _engineSilence = Duration(seconds: 10);

  /// 引擎长时间没有任何状态变化时的兜底计时器。
  ///
  /// 后台 isolate 里只要有一个 SSH 操作卡死，UI 就会一直停在「连接中」。
  /// 引擎侧已经给命令加了超时，这里再做一层界面兜底：确认没动静就把状态
  /// 落到「连接失败」，让用户可以重新点连接，而不是永远转圈。
  Timer? _stallWatchdog;

  static const Duration _stallTimeout = Duration(seconds: 75);

  bool get isOnline => state == LinkState.online;
  bool get isBusy =>
      state == LinkState.connecting || state == LinkState.scanning;
  bool get hostKeyRejected => _hostKeyRejected;

  int get activeTunnels => tunnels.where((t) => t.active).length;
  int get enabledTunnels => tunnels.where((t) => t.enabled).length;
  int get bytesUp => tunnels.fold(0, (sum, t) => sum + t.bytesUp);
  int get bytesDown => tunnels.fold(0, (sum, t) => sum + t.bytesDown);

  /// 新发现端口默认不转发的列表（由设置页维护）。
  Set<int> get defaultOffPorts => _defaultOffPorts;
  set defaultOffPorts(Set<int> value) {
    _defaultOffPorts = <int>{...value};
    _sendConfig();
  }

  /// 连续无数据多少分钟后自动断开；0 表示关闭。
  int get idleTimeoutMinutes => _idleTimeoutMinutes;
  set idleTimeoutMinutes(int value) {
    _idleTimeoutMinutes = value;
    _sendConfig();
  }

  // --------------------------------------------------------------- lifecycle

  Future<void> connect() async {
    // 不再因为「正在连接」就直接忽略用户的重连请求：后台引擎收到新的
    // connect 会立刻打断旧的一轮，这比让用户干等一个卡死的连接更容易恢复。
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
    // 期间用户点了断开，或又发起了一次新的连接：这次请求已经过期。
    if (request != _connectRequest || !_wantConnected || _disposed) return;
    // 每次连接前同步最新配置，避免编辑过后引擎仍用旧规则。
    _send(<String, dynamic>{'cmd': 'refresh', 'profile': profile.toJson()});
    _send(<String, dynamic>{'cmd': 'connect', 'secrets': secrets.toJson()});
  }

  Future<void> disconnect() async {
    _connectRequest++;
    _wantConnected = false;
    _stallWatchdog?.cancel();
    if (_toEngine != null) {
      _send(<String, dynamic>{'cmd': 'disconnect'});
    }
    _setState(LinkState.idle);
  }

  /// 清除已记录的主机指纹并重新连接。
  Future<void> retrustHostKey() async {
    _hostKeyRejected = false;
    await forgetHostKey(profile.host, profile.port);
    await connect();
  }

  Future<void> rescan() async {
    if (!isOnline) return;
    _send(<String, dynamic>{'cmd': 'rescan'});
  }

  /// 配置被编辑后重新对齐隧道。
  Future<void> refreshFromProfile() async {
    for (final tunnel in tunnels) {
      final rule = profile.ruleFor(tunnel.remotePort);
      if (rule == null) continue;
      tunnel
        ..enabled = rule.enabled
        ..setLocalPort(rule.localPort);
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
    final rule = profile.ensureRule(remotePort);
    rule.localPort = localPort;
    _tunnelFor(remotePort)?.setLocalPort(localPort);
    onProfileDirty();
    notifyListeners();
    _send(
      <String, dynamic>{
        'cmd': 'setLocalPort',
        'port': remotePort,
        'localPort': localPort,
      },
    );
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
        // addOnExitListener 发 null；addErrorListener 发 [error, stack]。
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
    // 引擎 isolate 意外退出 / 出现未捕获错误时，主 isolate 能第一时间知道。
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

  /// 引擎心跳看门狗。每 2 秒检查一次：
  /// - 主 isolate 自己的计时器也停顿了很久 → 系统刚睡眠唤醒，先让引擎自检；
  /// - 期望连接但引擎超过 10 秒没有任何事件 → 引擎卡死/退出，杀掉重建。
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
        // 主 isolate 的计时器同样停了很久：这是系统睡眠唤醒，不是引擎卡死。
        _lastEngineEventAt = now;
        _send(<String, dynamic>{'cmd': 'probe'});
        return;
      }
      if (!_wantConnected) return;
      if (now.difference(_lastEngineEventAt) <= _engineSilence) return;
      unawaited(_restartEngine('后台连接引擎无响应，已自动重启'));
    });
  }

  /// 彻底重建后台引擎（旧 isolate 可能已经卡死，只能杀掉）。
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
      // 引擎反复崩溃（多半是代码/环境问题），不再无限重建，交给用户处理。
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
      // 先换代次，旧 isolate 迟到的消息 / 退出通知全部作废。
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
      // 用户本来就在用，直接重建并重连，不需要手动再点一次。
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
      case 'beat':
        // 纯心跳，只用来刷新 _lastEngineEventAt。
        break;
      case 'engineError':
        // 引擎内部有未捕获错误但仍能发心跳：继续使用；真失联会由看门狗重建。
        break;
    }
  }

  void _onState(Map<String, dynamic> msg) {
    final name = msg['state'] as String? ?? 'idle';
    final next = LinkState.values.firstWhere(
      (value) => value.name == name,
      orElse: () => LinkState.idle,
    );
    state = next;
    message = msg['message'] as String?;
    if (next == LinkState.online) _hostKeyRejected = false;
    _lastState = next;
    // 引擎还在推进（连接 / 扫描）就重新计时；一旦落到最终状态就撤掉兜底。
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
      tunnel.bytesUp = (map['up'] as num?)?.toInt() ?? tunnel.bytesUp;
      tunnel.bytesDown = (map['down'] as num?)?.toInt() ?? tunnel.bytesDown;
    }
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

  /// 把引擎发现/变更的规则同步回本地 profile，便于持久化。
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

  /// 供调试/状态查询：上一次的引擎状态（避免与展示状态混淆）。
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
    super.dispose();
  }
}
