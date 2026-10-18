import 'dart:io';

/// 桌面端单实例控制。
///
/// 用操作系统维护的独占文件锁判断是否已有实例：
/// - [RandomAccessFile.lock] 是进程级锁，进程退出（包括崩溃）时由系统自动
///   释放，不会像 PID 文件那样留下「僵尸锁」；
/// - 比扫描进程名 / PID 更可靠：不受同名程序、PID 复用、权限和本地化输出影响。
///
/// 回环端口只用于把「显示窗口」请求发给已有实例，**不再承担首启判断**，
/// 因此端口被其它程序占用也不会导致应用起不来。
class SingleInstance {
  SingleInstance._();

  static const int _port = 47831;

  /// "STN" 的字节，避免把误连到该端口的其它程序当成自己的实例。
  static const List<int> _magic = <int>[0x53, 0x54, 0x4E];

  static RandomAccessFile? _lock;
  static ServerSocket? _server;

  /// 返回 true 表示本进程是主实例，应继续启动；
  /// 返回 false 表示已有实例（已尽力通知它显示窗口），调用方应退出。
  static Future<bool> acquire({
    required File lockFile,
    Future<void> Function()? onShow,
  }) async {
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
      return true;
    }

    try {
      await lockFile.parent.create(recursive: true);
      final raf = await lockFile.open(mode: FileMode.append);
      // 非阻塞独占锁：已被其它实例持有时抛 FileSystemException。
      await raf.lock(FileLock.exclusive);
      _lock = raf;
    } on FileSystemException {
      await _notifyExisting();
      return false;
    }

    _startIpc(onShow);
    return true;
  }

  static void _startIpc(Future<void> Function()? onShow) {
    ServerSocket.bind(InternetAddress.loopbackIPv4, _port, shared: false)
        .then((server) {
      _server = server;
      server.listen(
        (socket) {
          final received = <int>[];
          socket.listen(
            (data) {
              received.addAll(data);
              if (_hasMagic(received)) {
                onShow?.call();
                socket.destroy();
              }
            },
            onError: (_) {},
            onDone: () => socket.destroy(),
            cancelOnError: true,
          );
        },
        onError: (_) {},
      );
    }).catchError((Object _) {
      // 端口被其它程序占用：不影响单实例判断，只是无法被后续实例唤醒窗口。
    });
  }

  static bool _hasMagic(List<int> data) {
    if (data.length < _magic.length) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return true;
  }

  static Future<void> _notifyExisting() async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _port,
        timeout: const Duration(seconds: 2),
      );
      socket.add(_magic);
      await socket.flush();
      await socket.close();
    } catch (_) {
      // 已有实例可能没成功监听端口（端口被占用），忽略即可。
    }
  }

  static Future<void> dispose() async {
    await _server?.close();
    _server = null;
    final lock = _lock;
    _lock = null;
    if (lock != null) {
      try {
        await lock.unlock();
      } catch (_) {}
      await lock.close();
    }
  }
}
