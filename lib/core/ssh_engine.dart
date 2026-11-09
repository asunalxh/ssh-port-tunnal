import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models.dart';
import 'remote_scanner.dart';

/// 后台 SSH 引擎 isolate 的入口。
///
/// 参数：[SendPort, ...]：第一个参数是主 isolate 的回传端口。
///
/// 所有 SSH 连接、加解密、Socket 转发都在这里运行，主 isolate 只负责 UI 和
/// 接收轻量的状态 / 流量快照，因此大流量时不会阻塞界面。
void sshEngineMain(List<dynamic> args) {
  final toMain = args[0] as SendPort;
  final receive = ReceivePort();
  toMain.send(<String, dynamic>{'evt': 'ready', 'port': receive.sendPort});
  final engine = _Engine(toMain);
  receive.listen((dynamic message) {
    if (message is Map) {
      engine.handle(message.cast<String, dynamic>());
    }
  });
}

class _Rule {
  _Rule(this.port, {this.enabled = true, this.localPort});

  final int port;
  bool enabled;
  int? localPort;
  String remoteHost = '127.0.0.1';
  String? process;
}

class _Tunnel {
  _Tunnel({
    required this.remotePort,
    required this.remoteHost,
    this.process,
    this.enabled = true,
    int? localPort,
    this.onStructural,
  }) : _localPort = localPort;

  final int remotePort;
  String? process;
  String remoteHost;
  bool enabled;
  int? _localPort;

  String? error;
  int connections = 0;
  int bytesUp = 0;
  int bytesDown = 0;

  ServerSocket? _server;
  final List<Socket> _sockets = <Socket>[];
  final List<SSHForwardChannel> _channels = <SSHForwardChannel>[];

  /// 结构变化（连接数、错误、启停）回调，用于让引擎推送 tunnels 事件。
  final void Function()? onStructural;

  int get localPort => _localPort ?? remotePort;
  int? get localPortOverride => _localPort;
  bool get active => _server != null;

  void setLocalPortValue(int? value) => _localPort = value;

  Future<void> start(SSHClient client, String bindAddress) async {
    await stop();
    error = null;
    try {
      _server = await ServerSocket.bind(bindAddress, localPort);
    } on SocketException {
      // 本地端口被占用时自动改用空闲端口。
      try {
        _server = await ServerSocket.bind(bindAddress, 0);
      } catch (e) {
        error = _friendly(e);
        onStructural?.call();
        return;
      }
    }
    _localPort = _server!.port;
    _server!.listen(
      (socket) => _handle(client, socket),
      onError: (Object e) {
        error = _friendly(e);
        onStructural?.call();
      },
    );
    onStructural?.call();
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close();
      } catch (_) {}
    }
    for (final socket in _sockets) {
      socket.destroy();
    }
    _sockets.clear();
    for (final channel in _channels) {
      channel.destroy();
    }
    _channels.clear();
  }

  Future<void> _handle(SSHClient client, Socket socket) async {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    SSHForwardChannel channel;
    try {
      channel = await client.forwardLocal(remoteHost, remotePort);
    } catch (e) {
      error = '转发失败：${_friendly(e)}';
      socket.destroy();
      onStructural?.call();
      return;
    }

    error = null;
    connections++;
    _sockets.add(socket);
    _channels.add(channel);
    onStructural?.call();

    var upDone = false;
    var downDone = false;
    var removed = false;
    void remove() {
      if (removed) return;
      removed = true;
      _sockets.remove(socket);
      _channels.remove(channel);
    }

    // pipe 传递背压：远端来不及收时暂停读取本地 socket，避免内存堆积。
    unawaited(
      socket
          .map<List<int>>((data) {
            bytesUp += data.length;
            return data;
          })
          .pipe(channel.sink)
          .catchError((Object _) {
            try {
              channel.destroy();
            } catch (_) {}
          })
          .whenComplete(() {
            upDone = true;
            if (downDone) remove();
          }),
    );

    unawaited(
      channel.stream
          .map<List<int>>((data) {
            bytesDown += data.length;
            return data;
          })
          .pipe(socket)
          .catchError((Object _) {
            try {
              socket.destroy();
            } catch (_) {}
          })
          .whenComplete(() {
            downDone = true;
            if (upDone) remove();
          }),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'remotePort': remotePort,
        'remoteHost': remoteHost,
        'process': process,
        'enabled': enabled,
        'localPort': _localPort,
        'active': active,
        'error': error,
        'connections': connections,
        'bytesUp': bytesUp,
        'bytesDown': bytesDown,
      };
}

class _Engine {
  _Engine(this._toMain);

  final SendPort _toMain;

  SshProfile? _profile;
  Set<int> _defaultOffPorts = <int>{};
  int _idleTimeoutMinutes = 0;
  SshSecrets _secrets = const SshSecrets();

  final Map<int, _Rule> _rules = <int, _Rule>{};
  final List<_Tunnel> _tunnels = <_Tunnel>[];

  String _state = 'idle';
  String? _message;
  DateTime? _lastScanAt;

  SSHClient? _client;
  bool _connected = false;
  Timer? _ticker;
  Timer? _retry;
  int _attempt = 0;
  bool _stopped = true;
  bool _disposed = false;
  bool _hostKeyRejected = false;

  DateTime? _lastActivityAt;
  DateTime? _lastPingAt;
  bool _pingInFlight = false;
  int _lastUp = 0;
  int _lastDown = 0;
  int _lastConns = 0;

  int _hostkeySeq = 0;
  final Map<int, Completer<bool>> _pendingHostKey = <int, Completer<bool>>{};

  // ------------------------------------------------------------------ 消息

  /// 命令串行队列：connect / disconnect 等会改连接状态的操作必须一个执行
  /// 完再执行下一个，否则快速「断开→重连」时，旧的 teardown 可能在新连接
  /// 建立后才跑完，把新连接一并拆掉（表现为显示已连接但实际不可用）。
  Future<void> _queue = Future<void>.value();

  void handle(Map<String, dynamic> msg) {
    final cmd = msg['cmd'];
    // 主机指纹回包必须立即处理：connect 正阻塞等待它，排队会死锁。
    if (cmd == 'hostkeyResult') {
      final id = (msg['id'] as num).toInt();
      _pendingHostKey.remove(id)?.complete(msg['ok'] as bool? ?? false);
      return;
    }
    // 断开请求先置 _stopped，让正在进行的 connect/scan 在下一个 await
    // 返回后尽快中止，而不是傻等它跑完再处理断开。
    if (cmd == 'disconnect') {
      _stopped = true;
      _retry?.cancel();
    }
    _queue = _queue
        .then((_) => _handleCommand(msg))
        .catchError((Object _) {});
  }

  Future<void> _handleCommand(Map<String, dynamic> msg) async {
    switch (msg['cmd']) {
      case 'init':
        _applyProfile((msg['profile'] as Map).cast<String, dynamic>());
        _applyConfig(msg);
        _sendState();
        _sendTunnels();
      case 'connect':
        _secrets = SshSecrets.fromJson(
          (msg['secrets'] as Map? ?? const {}).cast<String, dynamic>(),
        );
        await connect();
      case 'disconnect':
        await disconnect();
      case 'rescan':
        await rescan();
      case 'toggle':
        await toggle(
          (msg['port'] as num).toInt(),
          msg['enabled'] as bool? ?? false,
        );
      case 'setLocalPort':
        await setLocalPort(
          (msg['port'] as num).toInt(),
          (msg['localPort'] as num?)?.toInt(),
        );
      case 'setAll':
        await setAll(msg['enabled'] as bool? ?? false);
      case 'refresh':
        await refresh((msg['profile'] as Map).cast<String, dynamic>());
      case 'config':
        _applyConfig(msg);
      case 'dispose':
        await dispose();
    }
  }

  void _applyProfile(Map<String, dynamic> json) {
    final profile = SshProfile.fromJson(json);
    _profile = profile;
    _rules.clear();
    for (final rule in profile.rules) {
      _rules[rule.remotePort] = _Rule(
        rule.remotePort,
        enabled: rule.enabled,
        localPort: rule.localPort,
      );
    }
  }

  void _applyConfig(Map<String, dynamic> msg) {
    final ports = msg['defaultOffPorts'];
    if (ports is List) {
      _defaultOffPorts = ports.map((e) => (e as num).toInt()).toSet();
    }
    final idle = msg['idleTimeoutMinutes'];
    if (idle is num) _idleTimeoutMinutes = idle.toInt();
  }

  void _send(Map<String, dynamic> message) => _toMain.send(message);

  void _sendState() {
    _send(<String, dynamic>{
      'evt': 'state',
      'state': _state,
      'message': _message,
    });
  }

  void _sendTunnels() {
    _send(<String, dynamic>{
      'evt': 'tunnels',
      'tunnels': [for (final t in _tunnels) t.toMap()],
      'rules': [
        for (final r in _rules.values)
          <String, dynamic>{
            'port': r.port,
            'enabled': r.enabled,
            'localPort': r.localPort,
            'remoteHost': r.remoteHost,
            'process': r.process,
          }
      ],
      'lastScanAt': _lastScanAt?.millisecondsSinceEpoch,
    });
  }

  void _sendTraffic() {
    _send(<String, dynamic>{
      'evt': 'traffic',
      'up': _bytesUp,
      'down': _bytesDown,
      'tunnels': [
        for (final t in _tunnels)
          <String, dynamic>{
            'port': t.remotePort,
            'connections': t.connections,
            'up': t.bytesUp,
            'down': t.bytesDown,
          }
      ],
    });
  }

  void _setState(String value, [String? msg]) {
    _state = value;
    _message = msg;
    _sendState();
  }

  int get _bytesUp => _tunnels.fold(0, (sum, t) => sum + t.bytesUp);
  int get _bytesDown => _tunnels.fold(0, (sum, t) => sum + t.bytesDown);
  int get _totalConnections =>
      _tunnels.fold(0, (sum, t) => sum + t.connections);

  // --------------------------------------------------------------- lifecycle

  Future<void> connect() async {
    final profile = _profile;
    if (profile == null) return;
    if (_state == 'connecting' || _state == 'scanning') return;
    _stopped = false;
    _retry?.cancel();
    await _teardown();
    _hostKeyRejected = false;
    _setState('connecting');
    final secrets = _secrets;

    if (profile.authMode == AuthMode.password &&
        (secrets.password == null || secrets.password!.isEmpty)) {
      _setState('error', '未保存密码，请编辑连接重新填写后保存');
      return;
    }

    SSHClient? client;
    try {
      final socket = await SSHSocket.connect(
        profile.host,
        profile.port,
        timeout: const Duration(seconds: 15),
      );
      // 期间用户点了断开：不要再继续建连。
      if (_stopped) {
        try {
          await socket.close();
        } catch (_) {}
        return;
      }

      List<SSHIdentity>? identities;
      if (profile.authMode == AuthMode.key) {
        final pem = secrets.privateKey;
        if (pem != null && pem.trim().isNotEmpty) {
          identities = SSHKeyPair.fromPem(pem, secrets.passphrase);
        }
      }

      client = SSHClient(
        socket,
        username: profile.username,
        identities: identities,
        onPasswordRequest: profile.authMode == AuthMode.password
            ? () => secrets.password
            : null,
        onUserInfoRequest: profile.authMode == AuthMode.password
            ? (request) => _userInfo(request, secrets)
            : null,
        onVerifyHostKey: _verifyHostKey,
        // 由本引擎的空闲健康检查统一处理保活与超时检测。
        keepAliveInterval: null,
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
      );

      _client = client;
      await client.authenticated;
      if (_stopped) {
        await _teardown();
        return;
      }
      _connected = true;
      _attempt = 0;

      // 先用上次已知端口恢复隧道，再扫描刷新。
      _setState('online');
      await _syncTunnels();
      if (_stopped) return;
      _startTicker();
      unawaited(_watch(client));

      _setState('scanning');
      try {
        await _scan();
        if (_stopped) return;
        _setState('online');
        await _syncTunnels();
      } catch (e) {
        _setState('online', '端口扫描失败：${_describe(e)}');
      }
      _sendTunnels();
    } catch (e) {
      await _teardown();
      _fail(e);
    }
  }

  Future<void> disconnect() async {
    _stopped = true;
    _retry?.cancel();
    _retry = null;
    _ticker?.cancel();
    _ticker = null;
    await _teardown();
    _attempt = 0;
    _setState('idle');
    _sendTunnels();
  }

  Future<void> rescan() async {
    if (!_connected) return;
    _lastActivityAt = DateTime.now();
    _setState('scanning');
    try {
      await _scan();
      _setState('online');
      await _syncTunnels();
    } catch (e) {
      _setState('online', _describe(e));
    }
  }

  Future<void> refresh(Map<String, dynamic> profileJson) async {
    _applyProfile(profileJson);
    for (final tunnel in _tunnels) {
      final rule = _rules[tunnel.remotePort];
      if (rule == null) continue;
      tunnel
        ..enabled = rule.enabled
        ..setLocalPortValue(rule.localPort);
    }
    if (_connected) await _syncTunnels();
    _sendTunnels();
  }

  Future<void> toggle(int port, bool enabled) async {
    _ensureRule(port).enabled = enabled;
    final tunnel = _tunnelFor(port);
    if (tunnel != null) tunnel.enabled = enabled;
    _sendTunnels();
    if (_connected) await _syncTunnels();
  }

  Future<void> setLocalPort(int port, int? localPort) async {
    _ensureRule(port).localPort = localPort;
    final tunnel = _tunnelFor(port);
    if (tunnel != null) {
      final wasActive = tunnel.active;
      tunnel.setLocalPortValue(localPort);
      final client = _client;
      final profile = _profile;
      if (wasActive && _connected && client != null && profile != null) {
        await tunnel.stop();
        await tunnel.start(client, profile.localBindAddress);
      }
    }
    _sendTunnels();
  }

  Future<void> setAll(bool enabled) async {
    for (final tunnel in _tunnels) {
      _ensureRule(tunnel.remotePort).enabled = enabled;
      tunnel.enabled = enabled;
    }
    _sendTunnels();
    if (_connected) await _syncTunnels();
  }

  Future<void> dispose() async {
    _disposed = true;
    _stopped = true;
    _retry?.cancel();
    _ticker?.cancel();
    await _teardown();
    for (final completer in _pendingHostKey.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingHostKey.clear();
  }

  // ------------------------------------------------------------------ 内部

  Future<bool> _verifyHostKey(String type, Uint8List fingerprint) async {
    final profile = _profile;
    final id = _hostkeySeq++;
    final completer = Completer<bool>();
    _pendingHostKey[id] = completer;
    _send(<String, dynamic>{
      'evt': 'hostkey',
      'id': id,
      'host': profile?.host ?? '',
      'port': profile?.port ?? 22,
      'type': type,
      'fingerprint': utf8.decode(fingerprint),
    });
    final ok = await completer.future;
    if (!ok) _hostKeyRejected = true;
    return ok;
  }

  List<String>? _userInfo(SSHUserInfoRequest request, SshSecrets secrets) {
    final password = secrets.password;
    if (password == null || password.isEmpty) return null;
    final prompts = request.prompts;
    if (prompts.length == 1) return <String>[password];
    return prompts.map((prompt) {
      final text = prompt.promptText.toLowerCase();
      return (text.contains('password') || text.contains('密码'))
          ? password
          : '';
    }).toList();
  }

  Future<void> _watch(SSHClient client) async {
    try {
      await client.done;
    } catch (_) {}
    if (_stopped || _disposed || _client != client) return;
    // 串行化：避免与并发的 connect/disconnect 互相拆台。
    _enqueue(() async {
      if (_stopped || _disposed || _client != client) return;
      await _teardown();
      _scheduleRetry('连接已断开');
    });
  }

  /// 把异步恢复动作追加到命令队列末尾。
  void _enqueue(Future<void> Function() action) {
    _queue = _queue.then((_) => action()).catchError((Object _) {});
  }

  Future<void> _teardown() async {
    _connected = false;
    _ticker?.cancel();
    _ticker = null;
    for (final tunnel in _tunnels) {
      await tunnel.stop();
    }
    final client = _client;
    _client = null;
    if (client != null) {
      try {
        await client.close().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
  }

  Future<void> _scan() async {
    final client = _client;
    if (client == null) throw StateError('未连接');
    final profile = _profile!;
    final custom = profile.scanCommand?.trim();
    final command =
        (custom != null && custom.isNotEmpty) ? custom : kDefaultScanCommand;

    final session = await client.execute(command);
    session.stderr.listen((_) {}, onError: (_) {});
    final buffer = StringBuffer();
    try {
      await for (final data in session.stdout.timeout(
        const Duration(seconds: 25),
        onTimeout: (sink) => sink.close(),
      )) {
        buffer.write(utf8.decode(data, allowMalformed: true));
      }
    } finally {
      session.close();
    }

    final found = await _detectPorts(client, buffer.toString());
    _mergePorts(found);
    _lastScanAt = DateTime.now();
    _sendTunnels();
  }

  Future<List<RemotePort>> _detectPorts(
    SSHClient client,
    String output,
  ) async {
    final parsed = parseListeningPorts(output);
    final custom = _profile?.scanCommand?.trim();
    if (parsed.isNotEmpty || (custom != null && custom.isNotEmpty)) {
      return parsed;
    }
    try {
      final raw = await client.run(kFallbackScanCommand);
      return parseListeningPorts(utf8.decode(raw, allowMalformed: true));
    } catch (_) {
      return parsed;
    }
  }

  void _mergePorts(List<RemotePort> found) {
    final seen = <int>{};
    final profile = _profile!;
    for (final remote in found) {
      seen.add(remote.port);
      final rule = _ensureRule(
        remote.port,
        defaultEnabled:
            profile.autoForward && !_defaultOffPorts.contains(remote.port),
      );
      rule
        ..remoteHost = remote.connectHost
        ..process = remote.process;

      final tunnel = _tunnelFor(remote.port);
      if (tunnel == null) {
        _tunnels.add(
          _Tunnel(
            remotePort: remote.port,
            remoteHost: remote.connectHost,
            process: remote.process,
            enabled: rule.enabled,
            localPort: rule.localPort,
            onStructural: _sendTunnels,
          ),
        );
      } else {
        tunnel
          ..remoteHost = remote.connectHost
          ..process = remote.process
          ..enabled = rule.enabled
          ..setLocalPortValue(rule.localPort);
      }
    }
    _tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));

    // 扫描结果为空时不做下线，避免一次异常扫描把正在转发的端口全拆掉。
    if (found.isNotEmpty) {
      final vanished =
          _tunnels.where((t) => !seen.contains(t.remotePort)).toList();
      for (final tunnel in vanished) {
        _tunnels.remove(tunnel);
        unawaited(tunnel.stop());
      }
    }
    _sendTunnels();
  }

  Future<void> _syncTunnels() async {
    final client = _client;
    final profile = _profile;
    for (final tunnel in _tunnels) {
      final rule = _rules[tunnel.remotePort];
      if (rule != null) {
        tunnel
          ..enabled = rule.enabled
          ..setLocalPortValue(rule.localPort);
      }
      if (client == null || !_connected || profile == null) {
        if (tunnel.active) await tunnel.stop();
        continue;
      }
      if (tunnel.enabled) {
        if (!tunnel.active) await tunnel.start(client, profile.localBindAddress);
      } else if (tunnel.active) {
        await tunnel.stop();
      }
    }
    _sendTunnels();
  }

  _Rule _ensureRule(int port, {bool defaultEnabled = true}) {
    return _rules.putIfAbsent(
      port,
      () => _Rule(port, enabled: defaultEnabled),
    );
  }

  _Tunnel? _tunnelFor(int remotePort) {
    for (final tunnel in _tunnels) {
      if (tunnel.remotePort == remotePort) return tunnel;
    }
    return null;
  }

  void _startTicker() {
    _ticker?.cancel();
    _lastUp = _bytesUp;
    _lastDown = _bytesDown;
    _lastConns = _totalConnections;
    _lastActivityAt = DateTime.now();
    _lastPingAt = null;
    _pingInFlight = false;

    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !_connected) return;

      final up = _bytesUp;
      final down = _bytesDown;
      final conns = _totalConnections;
      if (up != _lastUp || down != _lastDown || conns != _lastConns) {
        _lastUp = up;
        _lastDown = down;
        _lastConns = conns;
        _lastActivityAt = DateTime.now();
        _sendTraffic();
      }

      final idleMinutes = _idleTimeoutMinutes;
      final last = _lastActivityAt;
      if (idleMinutes > 0 &&
          last != null &&
          DateTime.now().difference(last) >= Duration(minutes: idleMinutes)) {
        _enqueue(_idleDisconnect);
        return;
      }

      _checkAlive();
    });
  }

  void _checkAlive() {
    final client = _client;
    if (client == null || _pingInFlight) return;
    final now = DateTime.now();
    final last = _lastActivityAt;
    if (last == null || now.difference(last) < const Duration(seconds: 20)) {
      return;
    }
    final lastPing = _lastPingAt;
    if (lastPing != null &&
        now.difference(lastPing) < const Duration(seconds: 25)) {
      return;
    }
    _lastPingAt = now;
    _pingInFlight = true;
    client
        .ping()
        .timeout(const Duration(seconds: 15))
        .then((_) {
          _pingInFlight = false;
        })
        .catchError((Object _) {
          _pingInFlight = false;
          if (_stopped || _disposed) return;
          _enqueue(_recoverDeadConnection);
        });
  }

  Future<void> _recoverDeadConnection() async {
    if (_stopped || _disposed) return;
    await _teardown();
    _scheduleRetry('连接无响应，正在重连');
  }

  Future<void> _idleDisconnect() async {
    final minutes = _idleTimeoutMinutes;
    await disconnect();
    if (_disposed) return;
    _setState('idle', '空闲 $minutes 分钟，已自动断开');
  }

  void _fail(Object error) {
    final reason = _describe(error);
    _setState('error', reason);
    if (_hostKeyRejected) return;
    _scheduleRetry(reason);
  }

  void _scheduleRetry(String reason) {
    if (_stopped || _disposed) return;
    final profile = _profile;
    if (profile == null || !profile.autoReconnect) {
      _setState('error', reason);
      return;
    }
    _attempt = _attempt >= 6 ? 1 : _attempt + 1;
    const delays = <int>[2, 3, 5, 8, 13, 21];
    final seconds = delays[(_attempt - 1).clamp(0, delays.length - 1)];
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), () {
      if (!_stopped && !_disposed) _enqueue(connect);
    });
    _setState('retrying', '$reason · $seconds 秒后重连');
  }

  String _describe(Object error) {
    if (_hostKeyRejected) {
      return '主机指纹已变更（可能重装系统），已拒绝连接';
    }
    final text = error.toString();
    if (text.contains('SocketException')) {
      final profile = _profile;
      return '无法连接 ${profile?.host}:${profile?.port}';
    }
    if (text.contains('SSHHostkeyError') || text.contains('Hostkey')) {
      return '主机指纹校验失败，已拒绝连接';
    }
    if (text.contains('Connection closed before authentication')) {
      return '连接在认证前被关闭（主机指纹被拒绝或网络中断）';
    }
    if (text.contains('auth') || text.contains('Auth')) {
      return '认证失败，请检查用户名与密码/密钥';
    }
    if (text.contains('handshake') || text.contains('Handshake')) {
      return 'SSH 握手失败，可能是主机指纹已变更';
    }
    final cleaned = text.replaceFirst(
      RegExp(r'^\s*\w*(Exception|Error):\s*'),
      '',
    );
    return cleaned.length > 140 ? '${cleaned.substring(0, 140)}…' : cleaned;
  }
}

String _friendly(Object error) {
  final text = error
      .toString()
      .replaceFirst('SocketException: ', '')
      .replaceFirst(RegExp(r'^\w*(Exception|Error):\s*'), '');
  return text.length > 120 ? '${text.substring(0, 120)}…' : text;
}
