import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models.dart';
import 'remote_scanner.dart';

/// 加密算法优先级。
///
/// 关键：纯 Dart 的 AES-GCM 在 dartssh2 里是「每发一个包重新 new 一次
/// GCMBlockCipher 并 init」，实测吞吐只有约 1.7 MB/s（~13 Mbps），远低于
/// 网络带宽；而 ChaCha20-Poly1305 约 90 MB/s，AES-CTR + HMAC 约 60 MB/s。
/// 因此把 GCM 放到最后，只在服务端不支持前两者时才会用到。
const _sshAlgorithms = SSHAlgorithms(
  cipher: <SSHCipherType>[
    SSHCipherType.chacha20poly1305,
    SSHCipherType.aes128ctr,
    SSHCipherType.aes192ctr,
    SSHCipherType.aes256ctr,
    SSHCipherType.aes128gcm,
    SSHCipherType.aes256gcm,
  ],
);

/// 带 TCP_NODELAY 的 SSH socket：dartssh2 默认不做这个设置，
/// 小包/交互式流量容易被 Nagle + 延迟 ACK 拖慢。
Future<SSHSocket> _connectSshSocket(
  String host,
  int port, {
  Duration? timeout,
}) async {
  final socket = await Socket.connect(host, port, timeout: timeout);
  try {
    socket.setOption(SocketOption.tcpNoDelay, true);
  } catch (_) {}
  return _TunedSshSocket(socket);
}

class _TunedSshSocket implements SSHSocket {
  _TunedSshSocket(this._socket);

  final Socket _socket;

  @override
  Stream<Uint8List> get stream => _socket;

  @override
  StreamSink<List<int>> get sink => _socket;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> close() => _socket.close();

  @override
  void destroy() => _socket.destroy();

  @override
  Future<void> flush() => _socket.flush();
}

/// 引擎日志文件所在路径（各平台标准日志目录）。
String? resolveEngineLogPath() {
  final env = Platform.environment;
  String? dir;
  if (Platform.isWindows) {
    final base = env['LOCALAPPDATA'];
    if (base != null) {
      dir = '$base${Platform.pathSeparator}ssh_tunnal';
    }
  } else if (Platform.isMacOS) {
    final home = env['HOME'];
    if (home != null) {
      dir =
          '$home${Platform.pathSeparator}Library${Platform.pathSeparator}Logs${Platform.pathSeparator}ssh_tunnal';
    }
  } else {
    final state = env['XDG_STATE_HOME'];
    final home = env['HOME'];
    if (state != null) {
      dir = '$state${Platform.pathSeparator}ssh_tunnal';
    } else if (home != null) {
      dir =
          '$home${Platform.pathSeparator}.local${Platform.pathSeparator}state${Platform.pathSeparator}ssh_tunnal';
    }
  }
  if (dir == null) return null;
  return '$dir${Platform.pathSeparator}engine.log';
}

/// 单次连接测试结果（用于在保存配置前验证连通性与认证）。
class ConnectionTestResult {
  const ConnectionTestResult({
    required this.ok,
    required this.message,
    this.rttMs,
    this.hostKeyFingerprint,
  });

  final bool ok;
  final String message;
  final int? rttMs;
  final String? hostKeyFingerprint;
}

/// 在后台独立 Isolate 中测试 SSH 连通性与认证，不阻塞 UI。
Future<ConnectionTestResult> testSshConnection({
  required String host,
  required int port,
  required String username,
  required AuthMode authMode,
  required SshSecrets secrets,
}) async {
  try {
    final map = await Isolate.run(() => _runConnectionTest(
          host: host,
          port: port,
          username: username,
          authMode: authMode.name,
          password: secrets.password,
          privateKey: secrets.privateKey,
          passphrase: secrets.passphrase,
        ));
    return ConnectionTestResult(
      ok: map['ok'] as bool? ?? false,
      message: map['message'] as String? ?? '测试完成',
      rttMs: (map['rttMs'] as num?)?.toInt(),
      hostKeyFingerprint: map['fingerprint'] as String?,
    );
  } catch (e) {
    return ConnectionTestResult(ok: false, message: '测试失败：${_friendly(e)}');
  }
}

Future<Map<String, dynamic>> _runConnectionTest({
  required String host,
  required int port,
  required String username,
  required String authMode,
  String? password,
  String? privateKey,
  String? passphrase,
}) async {
  final sw = Stopwatch()..start();
  SSHClient? client;
  String? fingerprint;
  try {
    final socket = await _connectSshSocket(
      host,
      port,
      timeout: const Duration(seconds: 10),
    );
    List<SSHIdentity>? identities;
    if (authMode == AuthMode.key.name) {
      if (privateKey == null || privateKey.trim().isEmpty) {
        await socket.close();
        return <String, dynamic>{'ok': false, 'message': '请先填写或选择私钥内容'};
      }
      identities = SSHKeyPair.fromPem(privateKey, passphrase);
    } else if (password == null || password.isEmpty) {
      await socket.close();
      return <String, dynamic>{'ok': false, 'message': '请先填写密码'};
    }

    client = SSHClient(
      socket,
      username: username,
      identities: identities,
      algorithms: _sshAlgorithms,
      onPasswordRequest:
          authMode == AuthMode.password.name ? () => password : null,
      onUserInfoRequest: authMode == AuthMode.password.name
          ? (request) {
              if (request.prompts.length == 1) return <String>[password!];
              return request.prompts.map((p) {
                final text = p.promptText.toLowerCase();
                return (text.contains('password') || text.contains('密码'))
                    ? password!
                    : '';
              }).toList();
            }
          : null,
      onVerifyHostKey: (type, fp) {
        fingerprint = '$type ${utf8.decode(fp)}';
        return true;
      },
      keepAliveInterval: null,
      handshakeTimeout: const Duration(seconds: 10),
      authTimeout: const Duration(seconds: 12),
    );

    await client.authenticated.timeout(const Duration(seconds: 18));
    sw.stop();
    final rtt = sw.elapsedMilliseconds;
    await client.close().timeout(const Duration(seconds: 3)).catchError((_) {});
    return <String, dynamic>{
      'ok': true,
      'message': '连接与认证成功（耗时 ${rtt}ms）',
      'rttMs': rtt,
      'fingerprint': fingerprint,
    };
  } catch (e) {
    try {
      await client
          ?.close()
          .timeout(const Duration(seconds: 2))
          .catchError((_) {});
    } catch (_) {}
    final text = e.toString();
    String msg;
    if (text.contains('SocketException') || e is TimeoutException) {
      msg = '无法连接 $host:$port（网络不可达或超时）';
    } else if (text.contains('auth') || text.contains('Auth')) {
      msg = '认证失败，请检查用户名与密码/私钥';
    } else if (text.contains('PEM') || text.contains('key')) {
      msg = '私钥格式或口令无效：${_friendly(e)}';
    } else {
      msg = '连接失败：${_friendly(e)}';
    }
    return <String, dynamic>{'ok': false, 'message': msg};
  }
}

/// 后台 SSH 引擎 isolate 的入口。
///
/// 参数：[SendPort, ...]：第一个参数是主 isolate 的回传端口。
///
/// 所有 SSH 连接、加解密、Socket 转发都在这里运行，主 isolate 只负责 UI 和
/// 接收轻量的状态 / 流量快照，因此大流量时不会阻塞界面。
void sshEngineMain(List<dynamic> args) {
  final toMain = args[0] as SendPort;
  // 后台引擎里任何一个漏网的异步错误都会直接杀掉整个 isolate，界面就会停在
  // 「已连接 / 连接中」但所有命令都没有响应。用 runZonedGuarded 兜住，并把
  // 错误回报给主 isolate，引擎继续工作。
  runZonedGuarded(
    () {
      final receive = ReceivePort();
      toMain.send(<String, dynamic>{'evt': 'ready', 'port': receive.sendPort});
      final engine = _Engine(toMain);
      receive.listen((dynamic message) {
        if (message is! Map) return;
        try {
          engine.handle(message.cast<String, dynamic>());
        } catch (e, st) {
          toMain.send(<String, dynamic>{
            'evt': 'engineError',
            'error': '$e',
            'stack': '$st',
          });
        }
      });
    },
    (error, stack) {
      toMain.send(<String, dynamic>{
        'evt': 'engineError',
        'error': '$error',
        'stack': '$stack',
      });
    },
  );
}

class _Rule {
  _Rule(
    this.port, {
    this.enabled = true,
    this.localPort,
    this.remoteHost = '127.0.0.1',
    this.process,
    this.alias,
    this.pinned = false,
    this.manual = false,
  });

  final int port;
  bool enabled;
  int? localPort;
  String remoteHost;
  String? process;
  String? alias;
  bool pinned;
  bool manual;
}

class _Tunnel {
  _Tunnel({
    required this.remotePort,
    required this.remoteHost,
    this.process,
    this.alias,
    this.pinned = false,
    this.manual = false,
    this.enabled = true,
    int? localPort,
    this.onStructural,
    this.onForwardFailure,
  }) : _preferredLocalPort = localPort;

  final int remotePort;
  String? process;
  String? alias;
  bool pinned;
  bool manual;
  String remoteHost;
  bool enabled;

  /// 用户期望的本地端口（null 表示与 remotePort 一致）。
  int? _preferredLocalPort;

  /// 实际 OS 绑定的本地端口（可能因端口冲突回退到系统分配的空闲端口）。
  int? _boundPort;

  String? error;
  int connections = 0;
  int bytesUp = 0;
  int bytesDown = 0;

  // 用于计算每秒速率的快照值。
  int lastSampleUp = 0;
  int lastSampleDown = 0;
  int bytesUpPerSec = 0;
  int bytesDownPerSec = 0;

  ServerSocket? _server;
  final Set<Socket> _sockets = <Socket>{};
  final Set<SSHForwardChannel> _channels = <SSHForwardChannel>{};

  /// 结构变化（连接数、错误、启停）回调，用于让引擎推送 tunnels 事件。
  final void Function()? onStructural;

  /// 连续拿不到转发通道时的回调：说明 SSH 连接可能已经半死（TCP 没断，
  /// 但对端不再回应），让引擎主动做一次存活探测。
  final void Function()? onForwardFailure;

  int get desiredLocalPort => _preferredLocalPort ?? remotePort;
  int get effectiveLocalPort => _boundPort ?? desiredLocalPort;
  int? get localPortOverride => _preferredLocalPort;
  int? get boundPort => _boundPort;
  bool get portFallback => _boundPort != null && _boundPort != desiredLocalPort;
  bool get active => _server != null;
  int get activeConnections => _sockets.length;

  void setPreferredLocalPort(int? value) => _preferredLocalPort = value;

  Future<void> start(SSHClient client, String bindAddress) async {
    await stop();
    error = null;
    try {
      _server = await ServerSocket.bind(bindAddress, desiredLocalPort);
    } on SocketException {
      // 本地端口被占用时自动改用空闲端口，同时保留用户期望端口以便识别回退。
      try {
        _server = await ServerSocket.bind(bindAddress, 0);
      } catch (e) {
        error = _friendly(e);
        onStructural?.call();
        return;
      }
    }
    _boundPort = _server!.port;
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
    _boundPort = null;
    bytesUpPerSec = 0;
    bytesDownPerSec = 0;
    if (server != null) {
      try {
        // close 本身也可能因为底层 socket 异常而迟迟不返回，这里的超时是
        // 为了让 stop 永远能推进：它跑在命令队列里，卡住会连累整个引擎。
        await server.close().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
    for (final channel in _channels.toList()) {
      channel.destroy();
    }
    _channels.clear();
  }

  Future<void> _handle(SSHClient client, Socket socket) async {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    SSHForwardChannel channel;
    final forward = client.forwardLocal(remoteHost, remotePort);
    try {
      // 必须在有限时间内拿到转发通道。TCP 半死（睡眠唤醒、Wi-Fi 切换、
      // 对端防火墙丢会话）时库会一直等待 channel open，本地客户端就只能
      // 干等，表现为「界面显示已连接，但端口怎么都访问不了」。
      channel = await forward.timeout(const Duration(seconds: 12));
    } on TimeoutException {
      // 通道要是迟到建好了，立刻销毁，避免占着服务端的会话数。
      unawaited(
        forward.then(
          (lateChannel) {
            try {
              lateChannel.destroy();
            } catch (_) {}
          },
          onError: (Object _) {},
        ),
      );
      error = '转发通道无响应（SSH 连接可能已断开）';
      socket.destroy();
      onStructural?.call();
      onForwardFailure?.call();
      return;
    } catch (e) {
      error = '转发失败：${_friendly(e)}';
      socket.destroy();
      onStructural?.call();
      onForwardFailure?.call();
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
    Timer? forceClose;

    void remove() {
      if (removed) return;
      removed = true;
      forceClose?.cancel();
      forceClose = null;
      _sockets.remove(socket);
      _channels.remove(channel);
    }

    // 任一端正常结束后，如果另一端迟迟不结束（对端异常、中间设备静默丢
    // 会话、本地应用半关闭后不读），socket / channel 会永久挂着。长时间
    // 运行后句柄和服务端通道被慢慢耗尽，表现就是「还能 ping 通，但新建
    // 转发怎么都不通」，断开重连才恢复。给一个宽限期后强制回收。
    void finishOne() {
      if (upDone && downDone) {
        try {
          socket.destroy();
        } catch (_) {}
        try {
          channel.destroy();
        } catch (_) {}
        remove();
        return;
      }
      forceClose ??= Timer(const Duration(seconds: 90), () {
        try {
          socket.destroy();
        } catch (_) {}
        try {
          channel.destroy();
        } catch (_) {}
        remove();
      });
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
            finishOne();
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
            finishOne();
          }),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'remotePort': remotePort,
        'remoteHost': remoteHost,
        'process': process,
        'alias': alias,
        'pinned': pinned,
        'manual': manual,
        'enabled': enabled,
        'localPort': _preferredLocalPort,
        'boundPort': _boundPort,
        'portFallback': portFallback,
        'active': active,
        'error': error,
        'connections': connections,
        'activeConnections': activeConnections,
        'bytesUp': bytesUp,
        'bytesDown': bytesDown,
        'bytesUpPerSec': bytesUpPerSec,
        'bytesDownPerSec': bytesDownPerSec,
      };
}

class _Engine {
  _Engine(this._toMain) {
    // 每秒向主 isolate 发一次心跳。主 isolate 据此判断后台引擎是否还活着；
    // 超过若干秒没有心跳就重建 isolate，避免界面停在「已连接」但引擎已死。
    _beat = Timer.periodic(const Duration(seconds: 1), (_) {
      _send(<String, dynamic>{
        'evt': 'beat',
        'state': _state,
        'connected': _connected,
        'closed': _client?.isClosed ?? true,
      });
    });
    _log(
      'engine started pid=$pid tcpNoDelay=on '
      'cipher=chacha20-poly1305/aes-ctr/aes-gcm',
    );
  }

  final SendPort _toMain;
  Timer? _beat;

  // 轻量诊断日志：记录连接生命周期和健康检查结果（不含密码/密钥），
  // 同时实时推送给主 isolate 供内置日志面板展示，并异步落盘。
  File? _logFile;
  bool _logUnavailable = false;
  int _logWrites = 0;
  Future<void> _logQueue = Future<void>.value();
  final String _logTag =
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  void _log(String message, {String level = 'info'}) {
    final now = DateTime.now();
    _send(<String, dynamic>{
      'evt': 'log',
      'ts': now.millisecondsSinceEpoch,
      'level': level,
      'msg': message,
    });
    if (_logUnavailable) return;
    final line = '${now.toIso8601String()} [$_logTag] [$level] $message\n';
    _logQueue = _logQueue.then((_) => _writeLogLine(line)).catchError((_) {});
  }

  Future<void> _writeLogLine(String line) async {
    if (_logUnavailable) return;
    try {
      var file = _logFile;
      if (file == null) {
        final path = resolveEngineLogPath();
        if (path == null) {
          _logUnavailable = true;
          return;
        }
        file = File(path);
        if (!await file.parent.exists()) {
          await file.parent.create(recursive: true);
        }
        _logFile = file;
      }
      _logWrites++;
      if (_logWrites % 50 == 0 &&
          await file.exists() &&
          await file.length() > 2 * 1024 * 1024) {
        final text = await file.readAsString();
        await file.writeAsString(text.substring(text.length ~/ 2));
        _logWrites = 1;
      }
      await file.writeAsString(line, mode: FileMode.append, flush: false);
    } catch (_) {
      _logUnavailable = true;
    }
  }

  SshProfile? _profile;
  Set<int> _defaultOffPorts = <int>{};
  bool _skipEphemeralPorts = true;
  int _idleTimeoutMinutes = 0;
  SshSecrets _secrets = const SshSecrets();

  final Map<int, _Rule> _rules = <int, _Rule>{};
  final List<_Tunnel> _tunnels = <_Tunnel>[];

  String _state = 'idle';
  String? _message;
  DateTime? _lastScanAt;
  DateTime? _connectedAt;
  int? _rttMs;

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
  DateTime? _lastAutoScanAt;

  /// 上一次健康计时器触发的墙钟时间。两次触发间隔异常大说明系统刚从睡眠 /
  /// 休眠唤醒，此时旧 TCP 连接大概率已经半死，需要立刻探测。
  DateTime? _lastTickAt;
  bool _pingInFlight = false;
  int _pingFailures = 0;
  bool _probeInFlight = false;
  int _probeFailures = 0;

  /// 上一次「通道级」探测的时间。ping 只验证 SSH 控制通道，长时间运行后
  /// 可能出现「keepalive 正常但开不了新的转发通道」，所以还要定期真正
  /// 打开一次 direct-tcpip 通道来验证数据面。
  DateTime? _lastChannelProbeAt;

  /// 实际转发失败计数：本地应用连续拿不到转发通道时，直接做通道探测，
  /// 而不是只 ping（ping 成功并不代表还能开通道）。
  int _forwardFailures = 0;
  DateTime? _lastForwardFailureAt;

  /// 上一次「强制探测」的时间：本地并发连接可能同时失败，强制探测也要
  /// 限速，否则会把串行命令队列塞满。
  DateTime? _lastForcedProbeAt;

  /// 服务端不回复 keepalive 全局请求时置为 true：之后不再用 ping 做空闲
  /// 探测，改为「转发失败 + 通道探测」，避免误判导致反复断线重连。
  bool _keepAliveUnsupported = false;
  int _lastUp = 0;
  int _lastDown = 0;
  int _lastConns = 0;
  int _lastActiveConns = 0;
  int _lastUpRate = 0;
  int _lastDownRate = 0;
  int? _lastSentRtt;

  int _hostkeySeq = 0;
  final Map<int, Completer<bool>> _pendingHostKey = <int, Completer<bool>>{};

  /// 命令代次：每次连接、断开、超时重置都会 +1。
  int _epoch = 0;

  // ------------------------------------------------------------------ 消息

  Future<void> _queue = Future<void>.value();
  Completer<void>? _abort;
  Timer? _guardTimer;

  void handle(Map<String, dynamic> msg) {
    final cmd = msg['cmd'] as String?;
    // 主机指纹回包必须立即处理：connect 正阻塞等待它，排队会死锁。
    if (cmd == 'hostkeyResult') {
      final id = (msg['id'] as num).toInt();
      _pendingHostKey.remove(id)?.complete(msg['ok'] as bool? ?? false);
      return;
    }
    if (cmd == 'disconnect' || cmd == 'dispose') {
      _stopped = true;
      _retry?.cancel();
      _preempt();
    } else if (cmd == 'connect') {
      _retry?.cancel();
      _preempt();
    }
    _queue = _queue.then((_) => _runCommand(msg)).catchError((Object _) {});
  }

  Future<void> _runCommand(Map<String, dynamic> msg) async {
    await _guard(_handleCommand(msg), msg['cmd'] as String? ?? '');
  }

  Future<void> _guard(Future<void> action, String cmd) async {
    final abort = Completer<void>();
    final timeout = Completer<void>();
    var timedOut = false;
    final timer = Timer(_commandTimeout(cmd), () {
      timedOut = true;
      if (!timeout.isCompleted) timeout.complete();
    });
    _abort = abort;
    _guardTimer = timer;
    try {
      final tracked = action.then<void>((_) {}, onError: (Object _) {});
      await Future.any<void>([tracked, abort.future, timeout.future]);
    } finally {
      timer.cancel();
      if (identical(_abort, abort)) _abort = null;
      if (identical(_guardTimer, timer)) _guardTimer = null;
    }
    if (abort.isCompleted || !timedOut) return;
    _epoch++;
    await _teardown()
        .timeout(const Duration(seconds: 10))
        .catchError((Object _) {});
    if (_disposed) return;
    final label = _commandLabel(cmd);
    if (cmd == 'disconnect' || cmd == 'dispose') {
      _setState('idle', '$label超时，已强制重置');
      return;
    }
    _setState('error', '$label超时，已重置连接');
    if (cmd == 'connect' || cmd == 'rescan') {
      _scheduleRetry('$label超时');
    }
  }

  void _enqueueConnect() {
    _queue = _queue
        .then((_) => _guard(connect(), 'connect'))
        .catchError((Object _) {});
  }

  Duration _commandTimeout(String cmd) {
    switch (cmd) {
      case 'connect':
        return const Duration(seconds: 75);
      case 'rescan':
        return const Duration(seconds: 60);
      case 'disconnect':
      case 'dispose':
        return const Duration(seconds: 20);
      default:
        return const Duration(seconds: 30);
    }
  }

  String _commandLabel(String cmd) {
    switch (cmd) {
      case 'connect':
        return '连接';
      case 'disconnect':
        return '断开';
      case 'rescan':
        return '端口扫描';
      default:
        return '操作';
    }
  }

  void _preempt() {
    _epoch++;
    _abort?.complete();
    _abort = null;
    _guardTimer?.cancel();
    _guardTimer = null;
    // 清理挂起的主机指纹确认，避免旧 connect 滞留等待。
    for (final completer in _pendingHostKey.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingHostKey.clear();

    final client = _client;
    _client = null;
    _connected = false;
    _connectedAt = null;
    _rttMs = null;
    _pingInFlight = false;
    _probeInFlight = false;
    _probeFailures = 0;
    _forwardFailures = 0;
    _lastChannelProbeAt = null;
    _pingFailures = 0;
    _lastPingAt = null;
    _lastForcedProbeAt = null;
    _ticker?.cancel();
    _ticker = null;
    if (client != null) {
      unawaited(
        client
            .close()
            .timeout(const Duration(seconds: 5))
            .catchError((Object _) {}),
      );
    }
  }

  bool _isStale(int epoch) => _disposed || epoch != _epoch;

  void _setStateFor(int epoch, String value, [String? msg]) {
    if (_isStale(epoch)) return;
    _setState(value, msg);
  }

  Future<void> _handleCommand(Map<String, dynamic> msg) async {
    switch (msg['cmd']) {
      case 'init':
        _applyProfile((msg['profile'] as Map).cast<String, dynamic>());
        _applyConfig(msg);
        _seedTunnelsFromRules();
        _log(
          'init profile=${_profile?.name} ${_profile?.host}:${_profile?.port}',
        );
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
      case 'updateRule':
        await updateRule(msg);
      case 'addManualRule':
        await addManualRule(msg);
      case 'removeRule':
        await removeRule((msg['port'] as num).toInt());
      case 'setAll':
        await setAll(msg['enabled'] as bool? ?? false);
      case 'refresh':
        await refresh((msg['profile'] as Map).cast<String, dynamic>());
      case 'config':
        _applyConfig(msg);
      case 'probe':
        final client = _client;
        if (client != null) {
          _enqueue(() => _onProbeRequest(client));
        }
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
        remoteHost: rule.remoteHost,
        process: rule.process,
        alias: rule.alias,
        pinned: rule.pinned,
        manual: rule.manual,
      );
    }
  }

  /// 用已保存的规则预填充隧道视图，连接建立后可立即恢复上次端口与静态规则。
  void _seedTunnelsFromRules() {
    for (final rule in _rules.values) {
      final existing = _tunnelFor(rule.port);
      if (existing == null) {
        _tunnels.add(
          _Tunnel(
            remotePort: rule.port,
            remoteHost: rule.remoteHost,
            process: rule.process,
            alias: rule.alias,
            pinned: rule.pinned,
            manual: rule.manual,
            enabled: rule.enabled,
            localPort: rule.localPort,
            onStructural: _sendTunnels,
            onForwardFailure: _onForwardFailure,
          ),
        );
      } else {
        existing
          ..remoteHost = rule.remoteHost
          ..process = rule.process ?? existing.process
          ..alias = rule.alias
          ..pinned = rule.pinned
          ..manual = rule.manual
          ..enabled = rule.enabled
          ..setPreferredLocalPort(rule.localPort);
      }
    }
    _tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));
  }

  void _applyConfig(Map<String, dynamic> msg) {
    final ports = msg['defaultOffPorts'];
    if (ports is List) {
      _defaultOffPorts = ports.map((e) => (e as num).toInt()).toSet();
    }
    final skipEph = msg['skipEphemeralPorts'];
    if (skipEph is bool) _skipEphemeralPorts = skipEph;
    final idle = msg['idleTimeoutMinutes'];
    if (idle is num) _idleTimeoutMinutes = idle.toInt();
  }

  void _send(Map<String, dynamic> message) => _toMain.send(message);

  void _sendState() {
    _send(<String, dynamic>{
      'evt': 'state',
      'state': _state,
      'message': _message,
      'connectedAt': _connectedAt?.millisecondsSinceEpoch,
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
            'alias': r.alias,
            'pinned': r.pinned,
            'manual': r.manual,
          }
      ],
      'lastScanAt': _lastScanAt?.millisecondsSinceEpoch,
    });
  }

  void _sendTraffic(int upRate, int downRate) {
    _send(<String, dynamic>{
      'evt': 'traffic',
      'up': _bytesUp,
      'down': _bytesDown,
      'upPerSec': upRate,
      'downPerSec': downRate,
      'rttMs': _rttMs,
      'tunnels': [
        for (final t in _tunnels)
          <String, dynamic>{
            'port': t.remotePort,
            'connections': t.connections,
            'activeConnections': t.activeConnections,
            'up': t.bytesUp,
            'down': t.bytesDown,
            'upPerSec': t.bytesUpPerSec,
            'downPerSec': t.bytesDownPerSec,
          }
      ],
    });
  }

  void _setState(String value, [String? msg]) {
    if (_state != value) {
      final level = value == 'error'
          ? 'error'
          : (value == 'retrying' ? 'warn' : 'info');
      _log(
        'state: $_state -> $value${msg == null ? '' : ' ($msg)'}',
        level: level,
      );
    }
    _state = value;
    _message = msg;
    _sendState();
  }

  int get _bytesUp => _tunnels.fold(0, (sum, t) => sum + t.bytesUp);
  int get _bytesDown => _tunnels.fold(0, (sum, t) => sum + t.bytesDown);
  int get _totalConnections =>
      _tunnels.fold(0, (sum, t) => sum + t.connections);
  int get _totalActiveConnections =>
      _tunnels.fold(0, (sum, t) => sum + t.activeConnections);

  // --------------------------------------------------------------- lifecycle

  Future<void> connect() async {
    final profile = _profile;
    if (profile == null) return;
    final epoch = ++_epoch;
    _stopped = false;
    _retry?.cancel();
    _keepAliveUnsupported = false;
    _probeFailures = 0;
    _forwardFailures = 0;
    _lastChannelProbeAt = null;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _hostKeyRejected = false;
    _setStateFor(epoch, 'connecting');
    _log('connect ${profile.host}:${profile.port} user=${profile.username}');
    final secrets = _secrets;

    if (profile.authMode == AuthMode.password &&
        (secrets.password == null || secrets.password!.isEmpty)) {
      _setStateFor(epoch, 'error', '未保存密码，请编辑连接重新填写后保存');
      return;
    }

    SSHClient? client;
    try {
      final connectSw = Stopwatch()..start();
      final socket = await _connectSshSocket(
        profile.host,
        profile.port,
        timeout: const Duration(seconds: 15),
      );
      if (_stopped || _isStale(epoch)) {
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
        algorithms: _sshAlgorithms,
        onPasswordRequest: profile.authMode == AuthMode.password
            ? () => secrets.password
            : null,
        onUserInfoRequest: profile.authMode == AuthMode.password
            ? (request) => _userInfo(request, secrets)
            : null,
        onVerifyHostKey: _verifyHostKey,
        keepAliveInterval: null,
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
      );

      _client = client;
      await client.authenticated.timeout(const Duration(seconds: 45));
      if (_stopped || _isStale(epoch)) {
        await _recycle(client);
        return;
      }
      connectSw.stop();
      _connected = true;
      _connectedAt = DateTime.now();
      _attempt = 0;
      _rttMs = connectSw.elapsedMilliseconds;
      _log(
        'authenticated ${profile.host}:${profile.port} (${connectSw.elapsedMilliseconds}ms)',
      );

      // 先用已知规则（含手动静态规则）恢复隧道，再进入扫描阶段。
      // 直接从 connecting -> scanning -> online，避免 online -> scanning -> online
      // 来回切换导致界面顶部卡片闪烁。
      _seedTunnelsFromRules();
      _setStateFor(epoch, 'scanning');
      await _syncTunnels();
      if (_stopped || _isStale(epoch)) return;
      _startTicker();
      unawaited(_watch(client));

      try {
        await _scan();
        if (_stopped || _isStale(epoch)) return;
        _setStateFor(epoch, 'online');
        await _syncTunnels();
      } catch (e) {
        if (_isStale(epoch)) return;
        _log('port scan failed: ${_describe(e)}', level: 'warn');
        _setStateFor(epoch, 'online', '端口扫描失败：${_describe(e)}');
      }
      _sendTunnels();
    } catch (e) {
      if (_isStale(epoch)) return;
      await _teardown(epoch: epoch);
      _fail(e);
    }
  }

  Future<void> _recycle(SSHClient client) async {
    if (!identical(_client, client)) return;
    await _teardown();
  }

  Future<void> disconnect() async {
    final epoch = ++_epoch;
    _stopped = true;
    _retry?.cancel();
    _retry = null;
    _ticker?.cancel();
    _ticker = null;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _attempt = 0;
    _setState('idle');
  }

  Future<void> rescan({bool silent = false}) async {
    if (!_connected) return;
    final epoch = _epoch;
    _lastActivityAt = DateTime.now();
    _lastAutoScanAt = DateTime.now();
    if (!silent) _setState('scanning');
    try {
      await _scan();
      if (_isStale(epoch)) return;
      if (!silent) _setState('online');
      await _syncTunnels();
    } catch (e) {
      if (_isStale(epoch)) return;
      _log('rescan failed: ${_describe(e)}', level: 'warn');
      if (!silent) _setState('online', _describe(e));
    }
  }

  Future<void> refresh(Map<String, dynamic> profileJson) async {
    final previousBind = _profile?.localBindAddress;
    _applyProfile(profileJson);
    final bindChanged = previousBind != _profile?.localBindAddress;

    // 同步规则变化到隧道；本地监听地址/期望本地端口/远端目标变化时重启该隧道。
    for (final tunnel in _tunnels.toList()) {
      final rule = _rules[tunnel.remotePort];
      if (rule == null) {
        if (tunnel.manual) {
          _tunnels.remove(tunnel);
          await tunnel.stop();
        }
        continue;
      }
      final portChanged = tunnel.localPortOverride != rule.localPort;
      final hostChanged = tunnel.remoteHost != rule.remoteHost;
      tunnel
        ..enabled = rule.enabled
        ..remoteHost = rule.remoteHost
        ..alias = rule.alias
        ..pinned = rule.pinned
        ..manual = rule.manual
        ..setPreferredLocalPort(rule.localPort);
      if (_connected &&
          tunnel.active &&
          (bindChanged || portChanged || hostChanged)) {
        await tunnel.stop();
      }
    }
    _seedTunnelsFromRules();
    if (_connected) {
      await _syncTunnels();
    }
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
      tunnel.setPreferredLocalPort(localPort);
      final client = _client;
      final profile = _profile;
      if (wasActive && _connected && client != null && profile != null) {
        await tunnel.stop();
        await tunnel.start(client, profile.localBindAddress);
      }
    }
    _sendTunnels();
  }

  Future<void> updateRule(Map<String, dynamic> msg) async {
    final port = (msg['port'] as num).toInt();
    final rule = _ensureRule(port);
    var needRebind = false;

    if (msg['updateLocalPort'] == true) {
      final nextLocal = (msg['localPort'] as num?)?.toInt();
      if (rule.localPort != nextLocal) {
        rule.localPort = nextLocal;
        needRebind = true;
      }
    }
    if (msg.containsKey('remoteHost')) {
      final host = (msg['remoteHost'] as String?)?.trim();
      if (host != null && host.isNotEmpty && rule.remoteHost != host) {
        rule.remoteHost = host;
        needRebind = true;
      }
    }
    if (msg.containsKey('alias')) {
      final alias = (msg['alias'] as String?)?.trim();
      rule.alias = (alias == null || alias.isEmpty) ? null : alias;
    }
    if (msg.containsKey('pinned')) {
      rule.pinned = msg['pinned'] as bool? ?? false;
    }

    final tunnel = _tunnelFor(port);
    if (tunnel != null) {
      tunnel
        ..setPreferredLocalPort(rule.localPort)
        ..remoteHost = rule.remoteHost
        ..alias = rule.alias
        ..pinned = rule.pinned;
      final client = _client;
      final profile = _profile;
      if (needRebind &&
          tunnel.active &&
          _connected &&
          client != null &&
          profile != null) {
        await tunnel.stop();
        await tunnel.start(client, profile.localBindAddress);
      }
    }
    _sendTunnels();
  }

  Future<void> addManualRule(Map<String, dynamic> msg) async {
    final port = (msg['port'] as num).toInt();
    final hostRaw = (msg['remoteHost'] as String?)?.trim();
    final remoteHost =
        (hostRaw == null || hostRaw.isEmpty) ? '127.0.0.1' : hostRaw;
    final localPort = (msg['localPort'] as num?)?.toInt();
    final aliasRaw = (msg['alias'] as String?)?.trim();
    final alias = (aliasRaw == null || aliasRaw.isEmpty) ? null : aliasRaw;

    final rule = _ensureRule(port, defaultEnabled: true)
      ..enabled = true
      ..remoteHost = remoteHost
      ..localPort = localPort
      ..alias = alias
      ..manual = true;

    var tunnel = _tunnelFor(port);
    if (tunnel == null) {
      tunnel = _Tunnel(
        remotePort: port,
        remoteHost: remoteHost,
        alias: alias,
        manual: true,
        enabled: true,
        localPort: localPort,
        onStructural: _sendTunnels,
        onForwardFailure: _onForwardFailure,
      );
      _tunnels.add(tunnel);
      _tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));
    } else {
      final changed = tunnel.localPortOverride != localPort ||
          tunnel.remoteHost != remoteHost;
      tunnel
        ..remoteHost = remoteHost
        ..alias = alias ?? tunnel.alias
        ..manual = true
        ..enabled = rule.enabled
        ..setPreferredLocalPort(localPort);
      if (changed && tunnel.active) {
        await tunnel.stop();
      }
    }
    _log('added manual rule $remoteHost:$port -> :${localPort ?? port}');
    if (_connected) {
      await _syncTunnels();
    } else {
      _sendTunnels();
    }
  }

  Future<void> removeRule(int port) async {
    _rules.remove(port);
    final tunnel = _tunnelFor(port);
    if (tunnel != null) {
      _tunnels.remove(tunnel);
      await tunnel.stop();
    }
    _log('removed rule :$port');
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
    _epoch++;
    _beat?.cancel();
    _beat = null;
    _retry?.cancel();
    _ticker?.cancel();
    _abort?.complete();
    _abort = null;
    _guardTimer?.cancel();
    _guardTimer = null;
    _pingInFlight = false;
    _pingFailures = 0;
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
    final ok = await completer.future.timeout(
      const Duration(seconds: 55),
      onTimeout: () => false,
    );
    _pendingHostKey.remove(id);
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
    if (_stopped || _disposed || !identical(_client, client)) return;
    _enqueue(() async {
      if (_stopped || _disposed || !identical(_client, client)) return;
      final epoch = ++_epoch;
      await _teardown(epoch: epoch);
      if (_isStale(epoch)) return;
      _scheduleRetry('连接已断开');
    });
  }

  void _enqueue(Future<void> Function() action) {
    _queue = _queue.then((_) => action()).catchError((Object _) {});
  }

  Future<void> _teardown({int? epoch}) async {
    _log('teardown');
    final client = _client;
    _client = null;
    _connected = false;
    _connectedAt = null;
    _rttMs = null;
    _pingInFlight = false;
    _probeInFlight = false;
    _probeFailures = 0;
    _forwardFailures = 0;
    _lastChannelProbeAt = null;
    _pingFailures = 0;
    _lastPingAt = null;
    _ticker?.cancel();
    _ticker = null;
    for (final tunnel in _tunnels) {
      if (epoch != null && _isStale(epoch)) break;
      await tunnel.stop();
    }
    if (client != null) {
      try {
        await client.close().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    _sendTunnels();
  }

  Future<void> _scan() async {
    final client = _client;
    if (client == null) throw StateError('未连接');
    final profile = _profile!;
    final custom = profile.scanCommand?.trim();
    final command =
        (custom != null && custom.isNotEmpty) ? custom : kDefaultScanCommand;

    final output = await _capture(
      client,
      command,
      execTimeout: const Duration(seconds: 12),
      readTimeout: const Duration(seconds: 15),
      maxRead: const Duration(seconds: 20),
    );

    if (!identical(_client, client)) throw StateError('连接已切换');
    _lastActivityAt = DateTime.now();
    final found = await _detectPorts(client, output);
    if (!identical(_client, client) || !_connected) return;
    _mergePorts(found);
    _log('scan found ${found.length} port(s)');
    _lastScanAt = DateTime.now();
    _sendTunnels();
  }

  Future<String> _capture(
    SSHClient client,
    String command, {
    required Duration execTimeout,
    required Duration readTimeout,
    required Duration maxRead,
  }) async {
    final exec = client.execute(command);
    final session = await exec.timeout(
      execTimeout,
      onTimeout: () {
        unawaited(
          exec.then(
            (lateSession) {
              try {
                lateSession.close();
              } catch (_) {}
            },
            onError: (Object _) {},
          ),
        );
        throw TimeoutException('打开会话超时');
      },
    );
    session.stderr.listen((_) {}, onError: (_) {});
    final buffer = StringBuffer();
    final deadline = DateTime.now().add(maxRead);
    try {
      await for (final data in session.stdout.timeout(readTimeout)) {
        buffer.write(utf8.decode(data, allowMalformed: true));
        _lastActivityAt = DateTime.now();
        if (DateTime.now().isAfter(deadline)) {
          throw TimeoutException('扫描输出过长');
        }
      }
    } finally {
      session.close();
    }
    return buffer.toString();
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
      final raw = await client
          .run(kFallbackScanCommand)
          .timeout(const Duration(seconds: 12));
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
        defaultEnabled: profile.autoForward &&
            !_defaultOffPorts.contains(remote.port) &&
            !(_skipEphemeralPorts && remote.port >= 32768),
      );
      // 手动规则的自定义 remoteHost 不被扫描结果覆盖。
      if (!rule.manual) {
        rule.remoteHost = remote.connectHost;
      }
      rule.process = remote.process ?? rule.process;

      final tunnel = _tunnelFor(remote.port);
      if (tunnel == null) {
        _tunnels.add(
          _Tunnel(
            remotePort: remote.port,
            remoteHost: rule.remoteHost,
            process: rule.process,
            alias: rule.alias,
            pinned: rule.pinned,
            manual: rule.manual,
            enabled: rule.enabled,
            localPort: rule.localPort,
            onStructural: _sendTunnels,
            onForwardFailure: _onForwardFailure,
          ),
        );
      } else {
        tunnel
          ..remoteHost = rule.remoteHost
          ..process = rule.process
          ..alias = rule.alias
          ..pinned = rule.pinned
          ..manual = rule.manual
          ..enabled = rule.enabled
          ..setPreferredLocalPort(rule.localPort);
      }
    }
    _tunnels.sort((a, b) => a.remotePort.compareTo(b.remotePort));

    // 扫描结果为空时不做下线；手动静态规则永不因扫描下线。
    if (found.isNotEmpty) {
      final vanished = _tunnels
          .where((t) => !t.manual && !seen.contains(t.remotePort))
          .toList();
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
      if (!identical(client, _client)) return;
      final rule = _rules[tunnel.remotePort];
      if (rule != null) {
        tunnel
          ..enabled = rule.enabled
          ..alias = rule.alias
          ..pinned = rule.pinned
          ..manual = rule.manual
          ..setPreferredLocalPort(rule.localPort);
      }
      if (client == null || !_connected || profile == null) {
        if (tunnel.active) await tunnel.stop();
        continue;
      }
      if (tunnel.enabled) {
        if (!tunnel.active) {
          await tunnel.start(client, profile.localBindAddress);
        }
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
    _lastActiveConns = _totalActiveConnections;
    _lastUpRate = 0;
    _lastDownRate = 0;
    _lastSentRtt = null;
    for (final t in _tunnels) {
      t.lastSampleUp = t.bytesUp;
      t.lastSampleDown = t.bytesDown;
      t.bytesUpPerSec = 0;
      t.bytesDownPerSec = 0;
    }
    final now = DateTime.now();
    _lastActivityAt = now;
    _lastPingAt = now;
    _lastTickAt = now;
    _lastAutoScanAt = now;
    _pingInFlight = false;
    _pingFailures = 0;
    _probeInFlight = false;
    _probeFailures = 0;
    _forwardFailures = 0;
    _lastChannelProbeAt = now;
    _lastForcedProbeAt = null;

    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !_connected) return;

      final now = DateTime.now();
      final tickGap = _lastTickAt == null
          ? const Duration(seconds: 1)
          : now.difference(_lastTickAt!);
      _lastTickAt = now;

      final client = _client;
      if (client == null || client.isClosed) {
        _ticker?.cancel();
        _ticker = null;
        _enqueue(_recoverClosedClient);
        return;
      }

      if (tickGap > const Duration(seconds: 10)) {
        _log('system wake detected (gap=${tickGap.inSeconds}s), probing',
            level: 'warn');
        _lastActivityAt = now;
        _lastPingAt = null;
        _pingInFlight = false;
        _pingFailures = 0;
        _checkAlive(force: true);
        return;
      }

      final elapsedSec =
          (tickGap.inMilliseconds / 1000.0).clamp(0.25, 10.0);
      var totalUpRate = 0;
      var totalDownRate = 0;
      for (final t in _tunnels) {
        final dUp = t.bytesUp - t.lastSampleUp;
        final dDown = t.bytesDown - t.lastSampleDown;
        t.lastSampleUp = t.bytesUp;
        t.lastSampleDown = t.bytesDown;
        t.bytesUpPerSec = dUp > 0 ? (dUp / elapsedSec).round() : 0;
        t.bytesDownPerSec = dDown > 0 ? (dDown / elapsedSec).round() : 0;
        totalUpRate += t.bytesUpPerSec;
        totalDownRate += t.bytesDownPerSec;
      }

      final up = _bytesUp;
      final down = _bytesDown;
      final conns = _totalConnections;
      final activeConns = _totalActiveConnections;

      final dataChanged = up != _lastUp ||
          down != _lastDown ||
          conns != _lastConns ||
          activeConns != _lastActiveConns;
      final rateChanged =
          totalUpRate != _lastUpRate || totalDownRate != _lastDownRate;
      final rttChanged = _rttMs != _lastSentRtt;

      if (dataChanged) {
        _lastActivityAt = now;
      }
      if (dataChanged || rateChanged || rttChanged) {
        _lastUp = up;
        _lastDown = down;
        _lastConns = conns;
        _lastActiveConns = activeConns;
        _lastUpRate = totalUpRate;
        _lastDownRate = totalDownRate;
        _lastSentRtt = _rttMs;
        _sendTraffic(totalUpRate, totalDownRate);
      }

      final idleMinutes = _idleTimeoutMinutes;
      final last = _lastActivityAt;
      if (idleMinutes > 0 &&
          last != null &&
          now.difference(last) >= Duration(minutes: idleMinutes)) {
        _enqueue(_idleDisconnect);
        return;
      }

      // 定时自动扫描远端新端口。
      final scanInterval = _profile?.autoScanIntervalSeconds ?? 0;
      if (scanInterval > 0 &&
          (_lastAutoScanAt == null ||
              now.difference(_lastAutoScanAt!) >=
                  Duration(seconds: scanInterval))) {
        _lastAutoScanAt = now;
        _enqueue(() => rescan(silent: true));
      }

      _checkAlive();
    });
  }

  void _checkAlive({bool force = false}) {
    final client = _client;
    if (client == null || !_connected) return;
    if (client.isClosed) {
      _ticker?.cancel();
      _ticker = null;
      _enqueue(_recoverClosedClient);
      return;
    }
    final now = DateTime.now();
    if (force) {
      final lastForced = _lastForcedProbeAt;
      if (lastForced != null &&
          now.difference(lastForced) < const Duration(seconds: 20)) {
        return;
      }
      _lastForcedProbeAt = now;
    }
    if (_keepAliveUnsupported) {
      _maybeChannelProbe(now, client, force: force);
      return;
    }
    _maybeChannelProbe(now, client, force: force);
    if (_pingInFlight) return;
    if (!force) {
      final lastPing = _lastPingAt;
      if (lastPing != null &&
          now.difference(lastPing) < const Duration(seconds: 10)) {
        return;
      }
    }
    _lastPingAt = now;
    _pingInFlight = true;
    final sw = Stopwatch()..start();
    client
        .ping()
        .timeout(const Duration(seconds: 12))
        .then((_) {
          sw.stop();
          _pingInFlight = false;
          _pingFailures = 0;
          if (identical(_client, client) && _connected) {
            _rttMs = sw.elapsedMilliseconds;
          }
        })
        .catchError((Object _) {
          _pingInFlight = false;
          if (_stopped || _disposed) return;
          _pingFailures++;
          _log('ping timeout #$_pingFailures', level: 'warn');
          if (_pingFailures < 2) {
            _lastPingAt = null;
            return;
          }
          _enqueue(() => _verifyOrRecover(client));
        });
  }

  void _maybeChannelProbe(
    DateTime now,
    SSHClient client, {
    bool force = false,
  }) {
    if (_probeInFlight) return;
    if (!force) {
      final last = _lastChannelProbeAt;
      if (last != null &&
          now.difference(last) < const Duration(seconds: 20)) {
        return;
      }
    }
    _lastChannelProbeAt = now;
    _probeInFlight = true;
    _enqueue(() => _onProbeRequest(client));
  }

  void _onForwardFailure() {
    final now = DateTime.now();
    final last = _lastForwardFailureAt;
    if (last == null || now.difference(last) > const Duration(seconds: 60)) {
      _forwardFailures = 0;
    }
    _lastForwardFailureAt = now;
    _forwardFailures++;
    _log('forward failure #$_forwardFailures', level: 'warn');
    if (_forwardFailures < 2) return;
    _forwardFailures = 0;
    final client = _client;
    if (client == null || !_connected) return;
    final lastForced = _lastForcedProbeAt;
    if (lastForced != null &&
        now.difference(lastForced) < const Duration(seconds: 15)) {
      return;
    }
    _lastForcedProbeAt = now;
    _maybeChannelProbe(now, client, force: true);
  }

  Future<void> _verifyOrRecover(SSHClient client) async {
    if (_stopped || _disposed || !identical(_client, client)) return;
    if (await _probeChannel(client)) {
      _keepAliveUnsupported = true;
      _pingFailures = 0;
      _probeFailures = 0;
      _log('keepalive unsupported by server, switching to channel probes');
      return;
    }
    if (_stopped || _disposed || !identical(_client, client)) return;
    _log('recovering: keepalive unresponsive', level: 'warn');
    final epoch = ++_epoch;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _scheduleRetry('连接无响应，正在重连');
  }

  Future<void> _onProbeRequest(SSHClient client) async {
    try {
      if (_stopped || _disposed || !identical(_client, client)) return;
      final sw = Stopwatch()..start();
      if (await _probeChannel(client)) {
        sw.stop();
        if (_keepAliveUnsupported && identical(_client, client)) {
          _rttMs = sw.elapsedMilliseconds;
        }
        if (_probeFailures > 0) _log('channel probe recovered');
        _pingFailures = 0;
        _probeFailures = 0;
        return;
      }
      if (_stopped || _disposed || !identical(_client, client)) return;
      _probeFailures++;
      _log('channel probe failed #$_probeFailures', level: 'warn');
      _lastChannelProbeAt = null;
      if (_probeFailures < 2) return;
      _log('recovering: data plane unresponsive', level: 'error');
      final epoch = ++_epoch;
      await _teardown(epoch: epoch);
      if (_isStale(epoch)) return;
      _scheduleRetry('转发通道无响应，正在重连');
    } finally {
      _probeInFlight = false;
    }
  }

  Future<void> _recoverClosedClient() async {
    if (_stopped || _disposed) return;
    final client = _client;
    if (client != null && !client.isClosed) return;
    _log('transport closed, recovering', level: 'warn');
    final epoch = ++_epoch;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _scheduleRetry('连接已断开');
  }

  Future<bool> _probeChannel(SSHClient client) async {
    if (client.isClosed) return false;
    try {
      final channel = await client
          .forwardLocal('127.0.0.1', 1)
          .timeout(const Duration(seconds: 8));
      channel.destroy();
      return true;
    } on TimeoutException {
      return false;
    } catch (e) {
      if (client.isClosed) return false;
      if (e is SSHSocketError ||
          e is SSHAuthAbortError ||
          e is SSHPacketError ||
          e is SSHDisconnectError ||
          e is SSHInternalError) {
        return false;
      }
      if (e is SSHStateError) {
        final text = e.message.toLowerCase();
        if (text.contains('closed') ||
            text.contains('transport') ||
            text.contains('connection')) {
          return false;
        }
      }
      return true;
    }
  }

  Future<void> _idleDisconnect() async {
    final minutes = _idleTimeoutMinutes;
    _log('idle timeout reached (${minutes}m), disconnecting');
    await disconnect();
    if (_disposed || _state != 'idle') return;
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
      if (!_stopped && !_disposed) _enqueueConnect();
    });
    _log('retry in ${seconds}s: $reason', level: 'warn');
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
