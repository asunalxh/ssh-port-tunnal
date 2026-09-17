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
        builder: (context, state, _) => MaterialApp(
          title: 'SSH Tunnal',
          debugShowCheckedModeBanner: false,
          theme: _light,
          darkTheme: _dark,
          themeMode: state.themeMode,
          home: const _Shell(),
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
  AppController get _controller => context.read<AppController>();

  Brightness? _windowBrightness;

  @override
  void initState() {
    super.initState();
    if (isDesktop) {
      _initDesktop();
    }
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
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: '显示主界面'),
            MenuItem.separator(),
            MenuItem(key: 'connect', label: '连接全部'),
            MenuItem(key: 'disconnect', label: '断开全部'),
            MenuItem.separator(),
            MenuItem(key: 'exit', label: '退出'),
          ],
        ),
      );
    } catch (_) {
      // 托盘 / 窗口能力不可用时忽略，应用仍可正常使用。
    }
  }

  @override
  void dispose() {
    if (isDesktop) {
      trayManager.removeListener(this);
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onTrayIconMouseDown() => _showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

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
      windowManager.hide();
    } else {
      _exit();
    }
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> _exit() async {
    await _controller.disconnectAll();
    await trayManager.destroy();
    await windowManager.destroy();
  }

  @override
  Widget build(BuildContext context) => const HomePage();
}
