import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core/autostart.dart';
import 'state/controller.dart';
import 'theme.dart';
import 'ui/home_page.dart';

class SshTunnalApp extends StatelessWidget {
  const SshTunnalApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: MaterialApp(
        title: 'SSH Tunnal',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        home: const _Shell(),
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

  @override
  void initState() {
    super.initState();
    if (isDesktop) {
      _initDesktop();
    }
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
