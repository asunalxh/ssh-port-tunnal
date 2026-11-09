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
    // 关闭 Nagle：隧道里多为小包（交互式 SSH / RDP / 数据库），
    // 默认的 40ms 合并会明显拖慢响应，看起来就像「卡」。
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    SSHForwardChannel channel;
    try {
      channel = await client.forwardLocal(remoteHost, remotePort);
    } catch (e) {
      error = '转发失败：${_friendly(e)}';
      socket.destroy();
      _notify();
      return;
    }

    error = null;
    connections++;
    _sockets.add(socket);
    _channels.add(channel);
    _notify();

    var upDone = false;
    var downDone = false;
    var removed = false;
    void remove() {
      if (removed) return;
      removed = true;
      _sockets.remove(socket);
      _channels.remove(channel);
    }

    // 用 pipe 而不是手动 add：dartssh2 的通道窗口 / 背压会一路传回本地
    // socket，远端来不及接收时本端会暂停读取，避免数据在内存里无限堆积
    // 导致卡死、断流（大文件 / 大流量时尤其明显）。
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
  /// 只有展示实时计数的小组件订阅它。
  final ValueNotifier<int> traffic = ValueNotifier<int>(0);

  /// 新发现端口默认不转发的列表（由设置页维护），只影响后续扫描出的新端口。
  Set<int> defaultOffPorts = <int>{};

  /// 连续无数据多少分钟后自动断开；0 表示关闭。
  int idleTimeoutMinutes = 0;

  SSHClient? _client;
  SshSecrets _secrets = const SshSecrets();
  Timer? _ticker;
  Timer? _retry;
  int _attempt = 0;
  bool _stopped = true;
  bool _disposed = false;
  bool _hostKeyRejected = false;
  DateTime? _lastActivityAt;
  DateTime? _lastPingAt;
  bool _pingInFlight = false;
  int _lastTickUp = 0;
  int _lastTickDown = 0;
  int _lastTickConns = 0;
  int _lastTickErrors = 0;
  int _trafficTick = 0;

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
    _hostKeyRejected = false;
    _setState(LinkState.connecting);
    _secrets = await loadSecrets(profile.id);

    // 密码模式下如果安全存储里没有密码（例如首次写入失败 / 换了签名导致
    // Keychain 条目读不到），直接给出明确提示，避免误报成「认证失败」。
    if (profile.authMode == AuthMode.password &&
        (_secrets.password == null || _secrets.password!.isEmpty)) {
      _setState(LinkState.error, '未保存密码，请编辑连接重新填写后保存');
      return;
    }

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
        // 部分服务器的 sshd 只开放 keyboard-interactive（PAM 提示密码），
        // 不注册这个回调就会「密码正确但认证失败」。OpenSSH 命令行会自动走它。
        onUserInfoRequest: profile.authMode == AuthMode.password
            ? _userInfoRequest
            : null,
        onVerifyHostKey: (type, fingerprint) async {
          final ok = await verifyHostKey(
            profile.host,
            profile.port,
            type,
            utf8.decode(fingerprint),
          );
          if (!ok) _hostKeyRejected = true;
          return ok;
        },
        // 关闭库自带的 keepalive，改由下面的心跳做「带超时的」健康检查：
        // 库的 keepalive 只发 ping 不检测回包，笔记本睡眠/唤醒后连接已死
        // 也不会主动发现，表现为「一直显示已连接但实际断流」。
        keepAliveInterval: null,
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
      );

      _client = client;
      await client.authenticated;
      _attempt = 0;

      // 先用上次已知端口把隧道拉起来，尽量缩短「断线 -> 恢复」的空窗期；
      // 新建连接时 tunnels 为空，这一步相当于空操作。
      _setState(LinkState.online);
      await _syncTunnels();
      _startTicker();
      unawaited(_watch(client));

      // 再扫描刷新端口列表。扫描失败不影响已经恢复的隧道，避免一次
      // 扫描异常把正在转发的隧道全部拆掉（表现为「传输中突然断流」）。
      _setState(LinkState.scanning);
      try {
        await _scan();
        // 先切回 online 再同步：_syncTunnels 里 !isOnline 会被当成「停隧道」，
        // 顺序反了会导致扫描出来的端口一直停在「等待启动」。
        _setState(LinkState.online);
        await _syncTunnels();
      } catch (e) {
        _setState(LinkState.online, '端口扫描失败：${_describe(e)}');
      }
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

  /// 主机指纹是否已被拒绝（等待用户决定是否重新信任）。
  bool get hostKeyRejected => _hostKeyRejected;

  /// 清除已记录的主机指纹并重新连接。
  Future<void> retrustHostKey() async {
    await forgetHostKey(profile.host, profile.port);
    await connect();
  }

  Future<void> rescan() async {
    if (!isOnline) return;
    _lastActivityAt = DateTime.now();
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

  /// keyboard-interactive 认证：把保存的密码回填到密码提示上。
  ///
  /// 只有一个提示时（绝大多数 sshd 都是单个 "Password: "）直接回填密码；
  /// 多个提示（如 密码 + 动态口令）时只填看起来是密码的那个，其余留空。
  List<String>? _userInfoRequest(SSHUserInfoRequest request) {
    final password = _secrets.password;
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
        // 死连接上 close 可能迟迟不返回，加超时避免卡住重连流程。
        await client.close().timeout(const Duration(seconds: 5));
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

    // 扫描结果为空时不做「下线」处理：更可能是命令超时/失败而不是端口真的
    // 全部消失。否则一次异常扫描会把正在转发的端口全部拆掉（传输中突然断流）。
    if (found.isNotEmpty) {
      final vanished = tunnels
          .where((t) => !seen.contains(t.remotePort))
          .toList();
      for (final tunnel in vanished) {
        tunnels.remove(tunnel);
        unawaited(tunnel.stop());
      }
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
    _lastTickUp = bytesUp;
    _lastTickDown = bytesDown;
    _lastTickConns = _totalConnections;
    _lastTickErrors = _errorTunnels;
    _lastActivityAt = DateTime.now();
    _lastPingAt = null;
    _pingInFlight = false;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !isOnline) return;

      final up = bytesUp;
      final down = bytesDown;
      final conns = _totalConnections;
      final errors = _errorTunnels;
      final changed = up != _lastTickUp ||
          down != _lastTickDown ||
          conns != _lastTickConns ||
          errors != _lastTickErrors;

      if (changed) {
        _lastTickUp = up;
        _lastTickDown = down;
        _lastTickConns = conns;
        _lastTickErrors = errors;
        _lastActivityAt = DateTime.now();
        // 只通知「实时计数」订阅者，不触发整棵界面重建。
        _trafficTick++;
        traffic.value = _trafficTick;
      }

      // 空闲自动断开：即使没有任何流量也要检查（这正是空闲的场景）。
      final idleMinutes = idleTimeoutMinutes;
      final last = _lastActivityAt;
      if (idleMinutes > 0 && last != null) {
        if (DateTime.now().difference(last) >=
            Duration(minutes: idleMinutes)) {
          unawaited(_disconnectIdle());
          return;
        }
      }

      // 连接健康检查：空闲时定期 ping，超时视为连接已死并重连。
      _checkAlive();
    });
  }

  /// 空闲时的存活探测。
  ///
  /// 只在最近一段时间没有流量时发 ping，避免在高速传输时因主 isolate 忙、
  /// 回包延迟而误判。ping 超时说明 TCP 连接实际已断（常见于笔记本睡眠 /
  /// 唤醒、Wi-Fi 切换），此时强制重连，而不是一直显示「已连接」。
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
          unawaited(_recoverDeadConnection());
        });
  }

  Future<void> _recoverDeadConnection() async {
    if (_stopped || _disposed) return;
    await _teardownClient();
    _scheduleRetry('连接无响应，正在重连');
  }

  Future<void> _disconnectIdle() async {
    // disconnect() 会置 _stopped，从而阻止自动重连。
    final minutes = idleTimeoutMinutes;
    await disconnect();
    if (_disposed) return;
    message = '空闲 $minutes 分钟，已自动断开';
    _notify();
  }

  int get _totalConnections =>
      tunnels.fold(0, (sum, t) => sum + t.connections);

  int get _errorTunnels => tunnels.where((t) => t.error != null).length;

  void _setState(LinkState value, [String? msg]) {
    state = value;
    message = msg;
    _notify();
  }

  void _fail(Object error) {
    final reason = _describe(error);
    _setState(LinkState.error, reason);
    // 指纹被拒绝需要用户决定，不自动重连，否则会反复弹窗。
    if (_hostKeyRejected) return;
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
    if (_hostKeyRejected) {
      return '主机指纹已变更（可能重装系统），已拒绝连接';
    }
    final text = error.toString();
    if (text.contains('SocketException')) {
      return '无法连接 ${profile.host}:${profile.port}';
    }
    if (text.contains('SSHHostkeyError') || text.contains('Hostkey')) {
      return '主机指纹校验失败，已拒绝连接';
    }
    // 指纹被拒绝时 dartssh2 会抛 SSHAuthAbortError，不能当成密码错误。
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
    traffic.dispose();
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
