import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../models.dart';
import 'remote_scanner.dart';

enum LinkState { idle, connecting, scanning, online, retrying, error }

/// 单个本地监听端口的运行时状态。
class TunnelRuntime extends ChangeNotifier {
  TunnelRuntime({
    required this.remotePort,
    required this.remoteHost,
    this.process,
    this.enabled = true,
    int? localPort,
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

  int get localPort => _localPort ?? remotePort;
  bool get active => _server != null;

  void configure({
    String? remoteHost,
    String? process,
    bool? enabled,
    int? localPort,
  }) {
    if (remoteHost != null) this.remoteHost = remoteHost;
    if (process != null) this.process = process;
    if (enabled != null) this.enabled = enabled;
    if (localPort != null) _localPort = localPort;
  }

  void setLocalPort(int? value) => _localPort = value;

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
        _notify();
        return;
      }
    }
    _localPort = _server!.port;
    _server!.listen(
      (socket) => _handle(client, socket),
      onError: (Object e) {
        error = _friendly(e);
        _notify();
      },
    );
    _notify();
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
    _notify();
  }

  Future<void> _handle(SSHClient client, Socket socket) async {
    SSHForwardChannel channel;
    try {
      channel = await client.forwardLocal(remoteHost, remotePort);
    } catch (e) {
      error = '转发失败：${_friendly(e)}';
      socket.destroy();
      _notify();
      return;
    }

    connections++;
    _sockets.add(socket);
    _channels.add(channel);
    _notify();

    socket.listen(
      (data) {
        bytesUp += data.length;
        try {
          channel.sink.add(data);
        } catch (_) {}
      },
      onDone: () => channel.close(),
      onError: (_) => channel.destroy(),
      cancelOnError: true,
    );

    channel.stream.listen(
      (data) {
        bytesDown += data.length;
        try {
          socket.add(data);
        } catch (_) {}
      },
      onDone: () => socket.destroy(),
      onError: (_) => socket.destroy(),
      cancelOnError: true,
    );

    channel.done.whenComplete(() {
      socket.destroy();
      _sockets.remove(socket);
      _channels.remove(channel);
    });
  }

  void _notify() {
    try {
      notifyListeners();
    } catch (_) {}
  }
}

/// 一个配置对应的一条 SSH 连接（含自动扫描与全部隧道）。
class SshSession extends ChangeNotifier {
  SshSession(
    this.profile, {
    required this.loadSecrets,
    required this.verifyHostKey,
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
  final VoidCallback onProfileDirty;

  LinkState state = LinkState.idle;
  String? message;
  DateTime? lastScanAt;
  final List<TunnelRuntime> tunnels = <TunnelRuntime>[];

  /// 新发现端口默认不转发的列表（由设置页维护），只影响后续扫描出的新端口。
  Set<int> defaultOffPorts = <int>{};

  SSHClient? _client;
  SshSecrets _secrets = const SshSecrets();
  Timer? _ticker;
  Timer? _retry;
  int _attempt = 0;
  bool _stopped = true;
  bool _disposed = false;

  bool get isOnline => state == LinkState.online;
  bool get isBusy =>
      state == LinkState.connecting || state == LinkState.scanning;
  int get activeTunnels => tunnels.where((t) => t.active).length;
  int get enabledTunnels => tunnels.where((t) => t.enabled).length;
  int get bytesUp =>
      tunnels.fold(0, (sum, t) => sum + t.bytesUp);
  int get bytesDown =>
      tunnels.fold(0, (sum, t) => sum + t.bytesDown);

  // --------------------------------------------------------------- lifecycle

  Future<void> connect() async {
    if (isBusy) return;
    _stopped = false;
    _retry?.cancel();
    await _teardownClient();
    _setState(LinkState.connecting);
    _secrets = await loadSecrets(profile.id);

    SSHClient? client;
    try {
      final socket = await SSHSocket.connect(
        profile.host,
        profile.port,
        timeout: const Duration(seconds: 15),
      );

      List<SSHIdentity>? identities;
      if (profile.authMode == AuthMode.key) {
        final pem = _secrets.privateKey;
        if (pem != null && pem.trim().isNotEmpty) {
          identities = SSHKeyPair.fromPem(pem, _secrets.passphrase);
        }
      }

      client = SSHClient(
        socket,
        username: profile.username,
        identities: identities,
        onPasswordRequest: profile.authMode == AuthMode.password
            ? _passwordRequest
            : null,
        onVerifyHostKey: (type, fingerprint) => verifyHostKey(
          profile.host,
          profile.port,
          type,
          utf8.decode(fingerprint),
        ),
        keepAliveInterval: const Duration(seconds: 15),
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
      );

      _client = client;
      await client.authenticated;
      _attempt = 0;

      _setState(LinkState.scanning);
      await _scan();
      _setState(LinkState.online);
      await _syncTunnels();
      _startTicker();
      unawaited(_watch(client));
    } catch (e) {
      await _teardownClient();
      _fail(e);
    }
  }

  Future<void> disconnect() async {
    _stopped = true;
    _retry?.cancel();
    _retry = null;
    _ticker?.cancel();
    _ticker = null;
    await _teardownClient();
    _attempt = 0;
    _setState(LinkState.idle, null);
  }

  Future<void> rescan() async {
    if (!isOnline) return;
    final previous = state;
    _setState(LinkState.scanning);
    try {
      await _scan();
      _setState(LinkState.online);
      await _syncTunnels();
    } catch (e) {
      _setState(previous, _describe(e));
    }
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
    if (isOnline) await _syncTunnels();
    _notify();
  }

  String? _passwordRequest() {
    final password = _secrets.password;
    return (password == null || password.isEmpty) ? null : password;
  }

  Future<void> _watch(SSHClient client) async {
    try {
      await client.done;
    } catch (_) {}
    if (_stopped || _disposed || _client != client) return;
    await _teardownClient();
    _scheduleRetry('连接已断开');
  }

  Future<void> _teardownClient() async {
    _ticker?.cancel();
    _ticker = null;
    for (final tunnel in tunnels) {
      await tunnel.stop();
    }
    final client = _client;
    _client = null;
    if (client != null) {
      try {
        await client.close();
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------------ 扫描

  Future<void> _scan() async {
    final client = _client;
    if (client == null) throw StateError('未连接');

    final custom = profile.scanCommand?.trim();
    final command =
        (custom != null && custom.isNotEmpty) ? custom : kDefaultScanCommand;

    final session = await client.execute(command);
    // 防止 stderr 堆积阻塞通道。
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
    lastScanAt = DateTime.now();
  }

  Future<List<RemotePort>> _detectPorts(
    SSHClient client,
    String output,
  ) async {
    final parsed = parseListeningPorts(output);
    final custom = profile.scanCommand?.trim();
    if (parsed.isNotEmpty || (custom != null && custom.isNotEmpty)) {
      return parsed;
    }
    // POSIX shell 不可用（例如 Windows OpenSSH 默认的 cmd）时退回 netstat。
    try {
      final raw = await client.run(kFallbackScanCommand);
      return parseListeningPorts(utf8.decode(raw, allowMalformed: true));
    } catch (_) {
      return parsed;
    }
  }

  void _mergePorts(List<RemotePort> found) {
    final seen = <int>{};
    final ruleCountBefore = profile.rules.length;
    for (final remote in found) {
      seen.add(remote.port);
      final rule = profile.ensureRule(
        remote.port,
        // 默认关闭列表（如 22）内的端口不自动开启转发。
        defaultEnabled:
            profile.autoForward && !defaultOffPorts.contains(remote.port),
      );
      rule
        ..remoteHost = remote.connectHost
        ..process = remote.process;

      final tunnel = _tunnelFor(remote.port);
      if (tunnel == null) {
        tunnels.add(
          TunnelRuntime(
            remotePort: remote.port,
            remoteHost: remote.connectHost,
            process: remote.process,
            enabled: rule.enabled,
            localPort: rule.localPort,
          ),
        );
      } else {
        tunnel.configure(
          remoteHost: remote.connectHost,
          process: remote.process,
          enabled: rule.enabled,
          localPort: rule.localPort,
        );
      }
    }
    tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));

    final vanished = tunnels.where((t) => !seen.contains(t.remotePort)).toList();
    for (final tunnel in vanished) {
      tunnels.remove(tunnel);
      unawaited(tunnel.stop());
    }
    // 有新发现的端口时把规则写回配置。
    if (profile.rules.length != ruleCountBefore) onProfileDirty();
    _notify();
  }

  // ------------------------------------------------------------------ 隧道

  Future<void> _syncTunnels() async {
    final client = _client;
    for (final tunnel in tunnels) {
      final rule = profile.ruleFor(tunnel.remotePort);
      if (rule != null) {
        tunnel
          ..enabled = rule.enabled
          ..setLocalPort(rule.localPort);
      }
      if (client == null || !isOnline) {
        if (tunnel.active) await tunnel.stop();
        continue;
      }
      if (tunnel.enabled) {
        if (!tunnel.active) await tunnel.start(client, profile.localBindAddress);
      } else if (tunnel.active) {
        await tunnel.stop();
      }
    }
    _notify();
  }

  Future<void> togglePort(int remotePort, bool enabled) async {
    final rule = profile.ensureRule(remotePort);
    rule.enabled = enabled;
    final tunnel = _tunnelFor(remotePort);
    tunnel?.enabled = enabled;
    onProfileDirty();
    _notify();
    if (isOnline) await _syncTunnels();
  }

  Future<void> setLocalPort(int remotePort, int? localPort) async {
    final rule = profile.ensureRule(remotePort);
    rule.localPort = localPort;
    final tunnel = _tunnelFor(remotePort);
    if (tunnel != null) {
      final wasActive = tunnel.active;
      tunnel.setLocalPort(localPort);
      if (wasActive && isOnline) {
        await tunnel.stop();
        await tunnel.start(_client!, profile.localBindAddress);
      }
    }
    onProfileDirty();
    _notify();
  }

  Future<void> setAllEnabled(bool enabled) async {
    for (final tunnel in tunnels) {
      profile.ensureRule(tunnel.remotePort).enabled = enabled;
      tunnel.enabled = enabled;
    }
    onProfileDirty();
    _notify();
    if (isOnline) await _syncTunnels();
  }

  TunnelRuntime? _tunnelFor(int remotePort) {
    for (final tunnel in tunnels) {
      if (tunnel.remotePort == remotePort) return tunnel;
    }
    return null;
  }

  // ------------------------------------------------------------------ 状态

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_disposed && isOnline) _notify();
    });
  }

  void _setState(LinkState value, [String? msg]) {
    state = value;
    message = msg;
    _notify();
  }

  void _fail(Object error) {
    final reason = _describe(error);
    _setState(LinkState.error, reason);
    _scheduleRetry(reason);
  }

  void _scheduleRetry(String reason) {
    if (_stopped || _disposed) return;
    if (!profile.autoReconnect) {
      _setState(LinkState.error, reason);
      return;
    }
    _attempt = _attempt >= 6 ? 1 : _attempt + 1;
    const delays = <int>[2, 3, 5, 8, 13, 21];
    final seconds = delays[(_attempt - 1).clamp(0, delays.length - 1)];
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), () {
      if (!_stopped && !_disposed) connect();
    });
    _setState(LinkState.retrying, '$reason · $seconds 秒后重连');
  }

  String _describe(Object error) {
    final text = error.toString();
    if (text.contains('SocketException')) {
      return '无法连接 ${profile.host}:${profile.port}';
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

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopped = true;
    _retry?.cancel();
    _ticker?.cancel();
    for (final tunnel in tunnels) {
      unawaited(tunnel.stop());
      tunnel.dispose();
    }
    final client = _client;
    if (client != null) unawaited(client.close());
    super.dispose();
  }
}

String _friendly(Object error) {
  final text = error
      .toString()
      .replaceFirst('SocketException: ', '')
      .replaceFirst(RegExp(r'^\w*(Exception|Error):\s*'), '');
  return text.length > 120 ? '${text.substring(0, 120)}…' : text;
}
