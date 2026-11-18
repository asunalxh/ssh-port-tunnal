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
    this.onForwardFailure,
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

  /// 连续拿不到转发通道时的回调：说明 SSH 连接可能已经半死（TCP 没断，
  /// 但对端不再回应），让引擎主动做一次存活探测。
  final void Function()? onForwardFailure;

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
        // close 本身也可能因为底层 socket 异常而迟迟不返回，这里的超时是
        // 为了让 stop 永远能推进：它跑在命令队列里，卡住会连累整个引擎。
        await server.close().timeout(const Duration(seconds: 3));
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

  // 轻量诊断日志：只记录连接生命周期和健康检查结果，不记录密码/密钥。
  // 长时间才复现的问题没有日志很难定位，文件超过 2MB 会截半。
  File? _logFile;
  bool _logUnavailable = false;
  int _logWrites = 0;
  final String _logTag =
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  void _log(String message) {
    if (_logUnavailable) return;
    try {
      var file = _logFile;
      if (file == null) {
        String? dir;
        final env = Platform.environment;
        if (Platform.isWindows) {
          final base = env['LOCALAPPDATA'];
          if (base != null) {
            dir = '$base${Platform.pathSeparator}ssh_tunnal';
          }
        } else if (Platform.isMacOS) {
          final home = env['HOME'];
          if (home != null) {
            dir = '$home${Platform.pathSeparator}Library${Platform.pathSeparator}Logs${Platform.pathSeparator}ssh_tunnal';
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
        if (dir == null) {
          _logUnavailable = true;
          return;
        }
        final directory = Directory(dir);
        if (!directory.existsSync()) directory.createSync(recursive: true);
        file = File('$dir${Platform.pathSeparator}engine.log');
        _logFile = file;
      }
      _logWrites++;
      if (_logWrites % 50 == 0 &&
          file.existsSync() &&
          file.lengthSync() > 2 * 1024 * 1024) {
        // 只保留后半段，避免日志无限增长。
        final text = file.readAsStringSync();
        file.writeAsStringSync(text.substring(text.length ~/ 2));
        _logWrites = 1;
      }
      file.writeAsStringSync(
        '${DateTime.now().toIso8601String()} [$_logTag] $message\n',
        mode: FileMode.append,
        flush: false,
      );
    } catch (_) {
      _logUnavailable = true;
    }
  }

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

  int _hostkeySeq = 0;
  final Map<int, Completer<bool>> _pendingHostKey = <int, Completer<bool>>{};

  /// 命令代次：每次连接、断开、超时重置都会 +1。
  ///
  /// 被放弃的旧命令（超时、或被新的连接/断开打断）在 await 返回后可能继续
  /// 往下跑，它们必须不能再改新连接的状态，否则会出现「显示已连接但实际
  /// 不可用」，或者界面永远停在「连接中」。
  int _epoch = 0;

  // ------------------------------------------------------------------ 消息

  /// 命令串行队列：connect / disconnect 等会改连接状态的操作必须一个执行
  /// 完再执行下一个，否则快速「断开→重连」时，旧的 teardown 可能在新连接
  /// 建立后才跑完，把新连接一并拆掉（表现为显示已连接但实际不可用）。
  Future<void> _queue = Future<void>.value();

  /// 正在执行的命令的「中止开关」。新的 connect / disconnect 到来时立即
  /// 完成它，让队列不用傻等一个卡住的 SSH 操作自然结束。
  Completer<void>? _abort;

  /// 当前命令的硬超时计时器。被 preempt 时取消，避免旧命令的超时逻辑
  /// 在新连接建立后才触发、把新连接拆掉。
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
      // 断开请求先置 _stopped，并立刻打断在途命令，让正在进行的
      // connect/scan 在下一个 await 处尽快返回，而不是傻等它跑完再处理断开。
      _stopped = true;
      _retry?.cancel();
      _preempt();
    } else if (cmd == 'connect') {
      // 新的一次连接请求：先打断可能卡住的旧命令，否则它会一直占着队列，
      // 这次连接命令根本轮不到执行。
      _retry?.cancel();
      _preempt();
    }
    _queue = _queue.then((_) => _runCommand(msg)).catchError((Object _) {});
  }

  /// 执行一条命令，并给它加硬超时。
  Future<void> _runCommand(Map<String, dynamic> msg) async {
    await _guard(_handleCommand(msg), msg['cmd'] as String? ?? '');
  }

  /// 带硬超时地执行一个动作，且可以被新命令立即打断。
  ///
  /// 卡住的 SSH 操作（认证、打开通道、扫描）会让整条命令队列停摆，之后的
  /// disconnect / connect 都执行不到，界面就会永远停在「连接中」。
  /// - 超时：拆掉连接并给出可重试的状态；
  /// - 被 [_preempt] 打断：立刻放行队列，旧动作由 [_epoch] 作废。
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
      // action 自身的错误由各命令内部处理；这里统一吞掉，避免未捕获错误
      // 让整个引擎 isolate 退出。
      final tracked = action.then<void>((_) {}, onError: (Object _) {});
      await Future.any<void>([tracked, abort.future, timeout.future]);
    } finally {
      timer.cancel();
      if (identical(_abort, abort)) _abort = null;
      if (identical(_guardTimer, timer)) _guardTimer = null;
    }
    // 被新的 connect / disconnect 打断：旧动作已经作废，交给 epoch 检查。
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

  /// 自动重连也要走同一个超时保护，否则一次卡住的重连同样会堵死队列。
  void _enqueueConnect() {
    _queue = _queue
        .then((_) => _guard(connect(), 'connect'))
        .catchError((Object _) {});
  }

  Duration _commandTimeout(String cmd) {
    switch (cmd) {
      case 'connect':
        return const Duration(seconds: 60);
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

  /// 立即打断正在执行的命令，不等它自然结束。
  ///
  /// 关闭 client 会让卡在认证 / 打开通道上的 await 马上抛错返回；完成
  /// [_abort] 让命令队列立刻放行；同时递增 [_epoch]，让旧命令的后续代码
  /// 失去改动状态的资格。
  void _preempt() {
    _epoch++;
    _abort?.complete();
    _abort = null;
    _guardTimer?.cancel();
    _guardTimer = null;
    final client = _client;
    _client = null;
    _connected = false;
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

  /// 只有命令仍然有效时才更新状态，避免旧命令把新连接的状态改坏。
  void _setStateFor(int epoch, String value, [String? msg]) {
    if (_isStale(epoch)) return;
    _setState(value, msg);
  }

  Future<void> _handleCommand(Map<String, dynamic> msg) async {
    switch (msg['cmd']) {
      case 'init':
        _applyProfile((msg['profile'] as Map).cast<String, dynamic>());
        _applyConfig(msg);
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
      case 'setAll':
        await setAll(msg['enabled'] as bool? ?? false);
      case 'refresh':
        await refresh((msg['profile'] as Map).cast<String, dynamic>());
      case 'config':
        _applyConfig(msg);
      case 'probe':
        final client = _client;
        if (client != null) {
          // 系统唤醒后由主 isolate 触发一次自检：通道能建起来就说明连接还活着。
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
    if (_state != value) {
      _log('state: $_state -> $value${msg == null ? '' : ' ($msg)'}');
    }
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
    // 每次连接都换一代：上一次（可能卡住的）连接即便稍后返回，也不能再把
    // 状态改回 online，或者拆掉这一次建立的连接。
    final epoch = ++_epoch;
    _stopped = false;
    _retry?.cancel();
    // 上一次连接可能被判定为「服务端不支持 keepalive」，新连接重新评估。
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
      final socket = await _connectSshSocket(
        profile.host,
        profile.port,
        timeout: const Duration(seconds: 15),
      );
      // 期间用户点了断开：不要再继续建连。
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
        // 由本引擎的空闲健康检查统一处理保活与超时检测。
        keepAliveInterval: null,
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
      );

      _client = client;
      // 库自身的超时计时器未必覆盖所有半开场景，这里再兜一层硬超时。
      await client.authenticated.timeout(const Duration(seconds: 45));
      if (_stopped || _isStale(epoch)) {
        await _recycle(client);
        return;
      }
      _connected = true;
      _attempt = 0;
      _log('authenticated ${profile.host}:${profile.port}');

      // 先用上次已知端口恢复隧道，再扫描刷新。
      _setStateFor(epoch, 'online');
      await _syncTunnels();
      if (_stopped || _isStale(epoch)) return;
      _startTicker();
      unawaited(_watch(client));

      _setStateFor(epoch, 'scanning');
      try {
        await _scan();
        if (_stopped || _isStale(epoch)) return;
        _setStateFor(epoch, 'online');
        await _syncTunnels();
      } catch (e) {
        if (_isStale(epoch)) return;
        _setStateFor(epoch, 'online', '端口扫描失败：${_describe(e)}');
      }
      _sendTunnels();
    } catch (e) {
      // 已经被新的 connect / disconnect 取代：绝不能碰新连接。
      if (_isStale(epoch)) return;
      await _teardown(epoch: epoch);
      _fail(e);
    }
  }

  /// 仅当 [client] 仍是当前连接时才拆掉它。
  ///
  /// 旧命令返回时当前连接可能已经换成新的，直接 teardown 会把新连接一起
  /// 拆掉（表现为刚连上就被断开）。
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
    // 收尾期间用户可能已经发起了新的连接；不能再把新连接的状态改成 idle。
    if (_isStale(epoch)) return;
    _attempt = 0;
    _setState('idle');
  }

  Future<void> rescan() async {
    if (!_connected) return;
    final epoch = _epoch;
    _lastActivityAt = DateTime.now();
    _setState('scanning');
    try {
      await _scan();
      if (_isStale(epoch)) return;
      _setState('online');
      await _syncTunnels();
    } catch (e) {
      if (_isStale(epoch)) return;
      _setState('online', _describe(e));
    }
  }

  Future<void> refresh(Map<String, dynamic> profileJson) async {
    final previousBind = _profile?.localBindAddress;
    _applyProfile(profileJson);
    for (final tunnel in _tunnels) {
      final rule = _rules[tunnel.remotePort];
      if (rule == null) continue;
      tunnel
        ..enabled = rule.enabled
        ..setLocalPortValue(rule.localPort);
    }
    if (_connected) {
      // 监听地址变了（例如刚打开「允许局域网访问」），必须重新绑定，
      // 否则已在监听的 socket 仍然只绑定在旧地址上。
      if (previousBind != _profile?.localBindAddress) {
        for (final tunnel in _tunnels) {
          await tunnel.stop();
        }
      }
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
      const Duration(seconds: 60),
      onTimeout: () => false,
    );
    // 无论结果如何都清掉等待项；onTimeout 返回的是 false 而不是完成
    // completer，这样迟到的 hostkeyResult 不会重复 complete。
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
    // 串行化：避免与并发的 connect/disconnect 互相拆台。
    _enqueue(() async {
      if (_stopped || _disposed || !identical(_client, client)) return;
      final epoch = ++_epoch;
      await _teardown(epoch: epoch);
      if (_isStale(epoch)) return;
      _scheduleRetry('连接已断开');
    });
  }

  /// 把异步恢复动作追加到命令队列末尾。
  void _enqueue(Future<void> Function() action) {
    _queue = _queue.then((_) => action()).catchError((Object _) {});
  }

  Future<void> _teardown({int? epoch}) async {
    // 先同步摘掉 client，再慢慢关：这样即便接下来有一个新的 connect 立刻
    // 建立连接，也不会被这里的收尾逻辑误关掉。
    _log('teardown');
    final client = _client;
    _client = null;
    _connected = false;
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
      // 收尾过程中如果已经换成了新的连接，绝不能再停新连接的隧道。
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

    // 扫描必须是「要么完整、要么抛错」。拿到半截结果就去合并，会把没出现
    // 在半截结果里的隧道全部拆掉——也就是刚连上还好用、几十秒后突然访问
    // 不了。所有超时路径都抛异常，调用方据此跳过合并。
    final output = await _capture(
      client,
      command,
      execTimeout: const Duration(seconds: 12),
      readTimeout: const Duration(seconds: 15),
      maxRead: const Duration(seconds: 20),
    );

    // 扫描期间连接可能已经被新的 connect / disconnect 替换。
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
        // 通道要是迟到建好了，立刻关掉，避免泄漏。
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
      // 没有 onTimeout：静默超时会往流里塞一个 TimeoutException，
      // 让下面的 await for 抛错，而不是悄悄正常结束。
      await for (final data in session.stdout.timeout(readTimeout)) {
        buffer.write(utf8.decode(data, allowMalformed: true));
        // 扫描期间有数据说明连接是活的，别让空闲健康检查误判为断线。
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
            onForwardFailure: _onForwardFailure,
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
      // 旧连接的命令可能在 preempt 之后才恢复执行，不能再对新连接的隧道
      // 做启停操作（否则会把刚恢复的转发又拆掉）。
      if (!identical(client, _client)) return;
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
    _lastPingAt = DateTime.now();
    _lastTickAt = DateTime.now();
    _pingInFlight = false;
    _pingFailures = 0;
    _probeInFlight = false;
    _probeFailures = 0;
    _forwardFailures = 0;
    _lastChannelProbeAt = DateTime.now();
    _lastForcedProbeAt = null;

    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !_connected) return;

      final now = DateTime.now();
      final tickGap = _lastTickAt == null
          ? Duration.zero
          : now.difference(_lastTickAt!);
      _lastTickAt = now;

      final client = _client;
      if (client == null || client.isClosed) {
        // 传输层已经明确关闭：不要继续停留在「已连接」的假象里。
        _ticker?.cancel();
        _ticker = null;
        _enqueue(_recoverClosedClient);
        return;
      }

      if (tickGap > const Duration(seconds: 10)) {
        // 计时器长时间没跑，说明系统刚从睡眠 / 休眠唤醒。此时旧 TCP 连接
        // 大概率已经半死（对端或 NAT 早就丢了会话），立刻强制探测一次。
        _lastActivityAt = now;
        _lastPingAt = null;
        _pingInFlight = false;
        _pingFailures = 0;
        _checkAlive(force: true);
        return;
      }

      final up = _bytesUp;
      final down = _bytesDown;
      final conns = _totalConnections;
      if (up != _lastUp || down != _lastDown || conns != _lastConns) {
        _lastUp = up;
        _lastDown = down;
        _lastConns = conns;
        _lastActivityAt = now;
        _sendTraffic();
      }

      final idleMinutes = _idleTimeoutMinutes;
      final last = _lastActivityAt;
      if (idleMinutes > 0 &&
          last != null &&
          now.difference(last) >= Duration(minutes: idleMinutes)) {
        _enqueue(_idleDisconnect);
        return;
      }

      _checkAlive();
    });
  }

  /// 连接存活探测。
  ///
  /// 分两层：
  /// 1. **控制面**：定期 ping，判断 TCP / SSH 是否还活着；
  /// 2. **数据面**：定期真正打开一次 direct-tcpip 通道，判断还能不能转发。
  ///
  /// 第 2 层很关键：长时间运行后可能出现「keepalive 正常、界面显示已连接，
  /// 但新的转发通道开不出来」的情况，只靠 ping 永远发现不了。
  ///
  /// [force] 为 true 时（例如连续两次拿不到转发通道、系统刚唤醒）立刻探测。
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
      // 该服务端不回复 keepalive：改用通道探测做存活判断。
      _maybeChannelProbe(now, client, force: force);
      return;
    }
    // 通道探测与 ping 相互独立：ping 正常也照样定期验证数据面。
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
    client
        .ping()
        .timeout(const Duration(seconds: 12))
        .then((_) {
          _pingInFlight = false;
          _pingFailures = 0;
        })
        .catchError((Object _) {
          _pingInFlight = false;
          if (_stopped || _disposed) return;
          _pingFailures++;
          _log('ping timeout #$_pingFailures');
          // 单次失败可能只是网络抖动：立刻复测一次再下结论。
          // 即使是唤醒 / 转发失败触发的 force，也要求连续两次失败，避免
          // 一次丢包就把本来正常的连接拆掉。
          if (_pingFailures < 2) {
            _lastPingAt = null;
            return;
          }
          _enqueue(() => _verifyOrRecover(client));
        });
  }

  /// 定期做一次通道级探测（默认 20 秒一次）。
  ///
  /// 与 ping 的区别：ping 只能证明对端还愿意回 keepalive；通道探测能证明
  /// 「现在还能为本地端口建立一条新的 SSH 转发通道」。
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

  /// 本地转发连续失败时的回调。
  ///
  /// 这时不能只 ping：ping 成功并不代表还能开转发通道。直接做一次通道
  /// 探测，探测失败就重建连接。
  void _onForwardFailure() {
    final now = DateTime.now();
    final last = _lastForwardFailureAt;
    if (last == null || now.difference(last) > const Duration(seconds: 60)) {
      _forwardFailures = 0;
    }
    _lastForwardFailureAt = now;
    _forwardFailures++;
    _log('forward failure #$_forwardFailures');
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

  /// ping 失败后的裁决：通道还能建起来说明连接活着，否则重建连接。
  Future<void> _verifyOrRecover(SSHClient client) async {
    if (_stopped || _disposed || !identical(_client, client)) return;
    if (await _probeChannel(client)) {
      // 有回应说明只是不回复 keepalive，别再让 ping 误杀连接。
      _keepAliveUnsupported = true;
      _pingFailures = 0;
      _probeFailures = 0;
      return;
    }
    if (_stopped || _disposed || !identical(_client, client)) return;
    _log('recovering: keepalive unresponsive');
    final epoch = ++_epoch;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _scheduleRetry('连接无响应，正在重连');
  }

  /// 主动自检（系统唤醒、服务端不回复 keepalive、定期数据面检查时使用）。
  ///
  /// 与 [_verifyOrRecover] 的区别是：这里不会把服务端标记成「不支持
  /// keepalive」，因为调用方本来就没有用 ping 来判断。
  Future<void> _onProbeRequest(SSHClient client) async {
    try {
      if (_stopped || _disposed || !identical(_client, client)) return;
      if (await _probeChannel(client)) {
        if (_probeFailures > 0) _log('channel probe recovered');
        _pingFailures = 0;
        _probeFailures = 0;
        return;
      }
      if (_stopped || _disposed || !identical(_client, client)) return;
      _probeFailures++;
      _log('channel probe failed #$_probeFailures');
      // 不等到下一个 20 秒周期，下一次 tick 立刻复测。
      _lastChannelProbeAt = null;
      // 单次通道打开超时可能只是服务端一时繁忙；连续两次才重建。
      if (_probeFailures < 2) return;
      _log('recovering: data plane unresponsive');
      final epoch = ++_epoch;
      await _teardown(epoch: epoch);
      if (_isStale(epoch)) return;
      _scheduleRetry('转发通道无响应，正在重连');
    } finally {
      _probeInFlight = false;
    }
  }

  /// 传输层已关闭时的恢复入口。
  Future<void> _recoverClosedClient() async {
    if (_stopped || _disposed) return;
    final client = _client;
    if (client != null && !client.isClosed) return;
    _log('transport closed, recovering');
    final epoch = ++_epoch;
    await _teardown(epoch: epoch);
    if (_isStale(epoch)) return;
    _scheduleRetry('连接已断开');
  }

  /// 用「开一个转发通道」确认连接是否还能用。
  ///
  /// 端口转发是本应用的核心能力，比 keepalive 全局请求更贴近真实用途。
  /// 服务端只要回了 channel open 的响应（成功或被拒绝）就说明连接是活的；
  /// 完全没回应（超时）或客户端/传输已经关闭才算死。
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
      // 之前这里一律 return true，于是「客户端已关闭」的错误被当成
      // 「服务端不支持 keepalive」，从此再也不重连 —— 正是假在线的来源。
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
      // 通道被服务端拒绝（SSHChannelOpenError）等情况反而证明连接是活的。
      return true;
    }
  }

  Future<void> _idleDisconnect() async {
    final minutes = _idleTimeoutMinutes;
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
    _log('retry in ${seconds}s: $reason');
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
