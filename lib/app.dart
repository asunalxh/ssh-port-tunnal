import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core/autostart.dart';
import 'state/controller.dart';
import 'theme.dart';
import 'ui/home_page.dart';

/// 主窗口配置。
///
/// 刻意不设置 [WindowOptions.backgroundColor]：Windows 上该选项会让插件调用
/// `SetWindowCompositionAttribute(ACCENT_ENABLE_GRADIENT)`，把整个非客户区
/// 一起重绘，导致最小化 / 最大化 / 关闭按钮不可见。标题栏明暗改由
/// [WindowManager.setBrightness]（`DWMWA_USE_IMMERSIVE_DARK_MODE`）处理。
const WindowOptions kWindowOptions = WindowOptions(
  size: Size(860, 640),
  minimumSize: Size(700, 520),
  center: true,
  title: 'SSH Tunnal',
  titleBarStyle: TitleBarStyle.normal,
);

/// 窗口是否处于前台/可见。
///
/// 失焦或最小化时把 [TickerMode] 关掉，暂停所有动画（状态点呼吸等），
/// 降低笔记本上的 CPU/电量消耗，回到前台自动恢复。
final ValueNotifier<bool> appActive = ValueNotifier<bool>(true);

class SshTunnalApp extends StatelessWidget {
  const SshTunnalApp({super.key, required this.controller});

  final AppController controller;

  // ThemeData 构造成本不低，而 controller 每秒都会通知一次，这里缓存。
  static final ThemeData _light = AppTheme.light();
  static final ThemeData _dark = AppTheme.dark();

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: Consumer<AppController>(
        builder: (context, state, _) => ValueListenableBuilder<bool>(
          valueListenable: appActive,
          builder: (context, active, child) => TickerMode(
            enabled: active,
            child: child!,
          ),
          child: MaterialApp(
            title: 'SSH Tunnal',
            debugShowCheckedModeBanner: false,
            theme: _light,
            darkTheme: _dark,
            themeMode: state.themeMode,
            home: const _Shell(),
          ),
        ),
      ),
    );
  }
}

class _Shell extends StatefulWidget {
  const _Shell();

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> with TrayListener, WindowListener {
  late final AppController _controller;

  Brightness? _windowBrightness;

  @override
  void initState() {
    super.initState();
    _controller = context.read<AppController>();
    _controller.confirmHostKeyChange = _confirmHostKeyChange;
    if (isDesktop) {
      // 连接状态变化时同步刷新托盘菜单。
      _controller.addListener(_refreshTrayMenu);
      _initDesktop();
    }
  }

  /// 对端主机指纹变化（常见于重装系统）时让用户确认。
  Future<bool> _confirmHostKeyChange(
    String host,
    int port,
    String fingerprint,
  ) async {
    if (!mounted) return false;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('主机指纹已变更'),
        content: Text(
          '$host:$port 的主机密钥与上次记录的不一致，可能是对方重装了系统。\n\n'
          '新指纹：\n$fingerprint\n\n'
          '确认这是你的服务器再继续，否则可能存在中间人攻击。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('信任并继续'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!isDesktop) return;
    // 主题切换时同步原生标题栏明暗。
    // 注意不要用 setBackgroundColor：它在 Windows 上会重绘整个非客户区，
    // 把最小化 / 最大化 / 关闭按钮一并盖掉。
    final brightness = Theme.of(context).brightness;
    if (_windowBrightness == brightness) return;
    _windowBrightness = brightness;
    windowManager.setBrightness(brightness).catchError((Object _) {});
  }

  Future<void> _initDesktop() async {
    try {
      windowManager.setPreventClose(true);
      windowManager.addListener(this);
      trayManager.addListener(this);
      await trayManager.setIcon(
        Platform.isWindows ? 'assets/tray.ico' : 'assets/tray.png',
      );
      await trayManager.setToolTip('SSH Tunnal');
      _refreshTrayMenu();
    } catch (_) {
      // 托盘 / 窗口能力不可用时忽略，应用仍可正常使用。
    }
  }

  /// 按当前配置与连接状态重建托盘菜单。
  ///
  /// 每个节点是一个复选项（勾选=已连接/连接中），点击即单独连接/断开该节点；
  /// 节点统一收进「节点」子菜单，避免节点多时主菜单过长。状态变化由
  /// controller 监听自动刷新（流量变化不再触发，避免频繁重建）。
  void _refreshTrayMenu() {
    if (!isDesktop) return;
    final sessions = _controller.sessions;
    final online = sessions.where((s) => s.isOnline).length;
    final total = sessions.length;

    final nodeItems = <MenuItem>[
      if (sessions.isEmpty)
        MenuItem(label: '暂无连接', disabled: true)
      else
        for (final session in sessions)
          MenuItem.checkbox(
            key: 'node:${session.profile.id}',
            label: session.profile.name,
            checked: session.isOnline || session.isBusy,
            onClick: (item) {
              final connect = !(session.isOnline || session.isBusy);
              item.checked = connect;
              if (connect) {
                session.connect();
              } else {
                session.disconnect();
              }
            },
          ),
    ];

    final menu = Menu(
      items: [
        MenuItem(key: 'show', label: '显示主界面'),
        MenuItem.separator(),
        MenuItem.submenu(
          label: total == 0 ? '节点' : '节点（在线 $online/$total）',
          submenu: Menu(items: nodeItems),
        ),
        MenuItem.separator(),
        MenuItem(key: 'connect', label: '全部连接', disabled: sessions.isEmpty),
        MenuItem(key: 'disconnect', label: '全部断开', disabled: online == 0),
        MenuItem.separator(),
        MenuItem(key: 'exit', label: '退出'),
      ],
    );
    trayManager.setContextMenu(menu).catchError((Object _) {});
  }

  @override
  void dispose() {
    if (isDesktop) {
      _controller.removeListener(_refreshTrayMenu);
      trayManager.removeListener(this);
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onTrayIconMouseDown() => _showWindow();

  @override
  void onTrayIconRightMouseDown() {
    // Windows 上 TrackPopupMenu 之前必须先把窗口设为前台，否则点击其它
    // 地方时菜单不会自动关闭（焦点丢失后仍停留）。
    // ignore: deprecated_member_use
    trayManager.popUpContextMenu(bringAppToFront: true);
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        _showWindow();
      case 'connect':
        _controller.connectAll();
      case 'disconnect':
        _controller.disconnectAll();
      case 'exit':
        _exit();
    }
  }

  @override
  void onWindowClose() {
    if (_controller.minimizeToTray) {
      _setActive(false);
      windowManager.hide();
    } else {
      _exit();
    }
  }

  @override
  void onWindowFocus() => _setActive(true);

  @override
  void onWindowBlur() => _setActive(false);

  @override
  void onWindowMinimize() => _setActive(false);

  @override
  void onWindowRestore() => _setActive(true);

  void _setActive(bool value) {
    if (appActive.value != value) appActive.value = value;
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
    _setActive(true);
  }

  Future<void> _exit() async {
    // 先隐藏窗口给用户即时反馈，再快速收尾；不等后台 SSH 引擎慢慢断开。
    try {
      await windowManager.hide();
    } catch (_) {}
    for (final session in _controller.sessions) {
      unawaited(session.disconnect());
    }
    try {
      await trayManager
          .destroy()
          .timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    try {
      await windowManager
          .destroy()
          .timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    // 后台 isolate / socket 随进程退出一起回收。
    exit(0);
  }

  @override
  Widget build(BuildContext context) => const HomePage();
}
