import 'dart:io';

/// 桌面端单实例控制。
///
/// 用本机固定端口做锁：
/// - 第一个实例绑定成功，并监听后续实例发来的「显示窗口」请求；
/// - 后续实例绑定失败，则连接该端口发出请求，然后由调用方退出。
///
/// 端口只监听回环地址，不会暴露到局域网；macOS 沙盒下已开启
/// `com.apple.security.network.server`，可正常绑定。
class SingleInstance {
  SingleInstance._();

  static const int _port = 47831;

  /// "STN" 的字节，避免把误连到该端口的其它程序当成自己的实例。
  static const List<int> _magic = <int>[0x53, 0x54, 0x4E];

  static ServerSocket? _server;

  /// 返回 true 表示本进程是主实例，应继续启动；
  /// 返回 false 表示已有实例（已通知它显示窗口），调用方应退出。
  static Future<bool> acquire({
    Future<void> Function()? onShow,
  }) async {
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
      return true;
    }

    try {
      final server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        _port,
        shared: false,
      );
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
      return true;
    } on SocketException {
      await _notifyExisting();
      return false;
    }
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
      // 端口被其它程序占用等情况：忽略，仍按已存在实例处理。
    }
  }

  static Future<void> dispose() async {
    await _server?.close();
    _server = null;
  }
}
