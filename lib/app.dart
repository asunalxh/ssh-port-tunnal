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
  size: Size(880, 640),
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

  // ThemeData 构造成本不低，缓存静态实例避免重复构建。
  static final ThemeData _light = AppTheme.light();
  static final ThemeData _dark = AppTheme.dark();

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      // 仅在 themeMode 变化时重建 MaterialApp，避免连接状态/端口变更导致整棵应用树重建。
      child: Selector<AppController, ThemeMode>(
        selector: (_, state) => state.themeMode,
        builder: (context, themeMode, child) => ValueListenableBuilder<bool>(
          valueListenable: appActive,
          builder: (context, active, innerChild) => TickerMode(
            enabled: active,
            child: innerChild!,
          ),
          child: MaterialApp(
            title: 'SSH Tunnal',
            debugShowCheckedModeBanner: false,
            theme: _light,
            darkTheme: _dark,
            themeMode: themeMode,
            home: child,
          ),
        ),
        child: const _Shell(),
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
  String? _lastTraySignature;

  @override
  void initState() {
    super.initState();
    _controller = context.read<AppController>();
    _controller.confirmHostKeyChange = _confirmHostKeyChange;
    if (isDesktop) {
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
    final p = context.palette;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: p.warning, size: 22),
            const SizedBox(width: 8),
            const Text('主机指纹已变更'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$host:$port 的主机密钥与上次记录的不一致，可能是对方重装了系统。',
              style: TextStyle(fontSize: 13.5, color: p.text, height: 1.5),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: p.surfaceHigh,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.outline),
              ),
              child: SelectableText(
                fingerprint,
                style: AppTheme.monoStyle(fontSize: 12, color: p.accent),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '确认这是你的服务器再继续，否则可能存在中间人攻击。',
              style: TextStyle(fontSize: 12.5, color: p.textDim, height: 1.5),
            ),
          ],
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
      _refreshTrayMenu(force: true);
    } catch (_) {
      // 托盘 / 窗口能力不可用时忽略，应用仍可正常使用。
    }
  }

  /// 按当前配置与连接状态重建托盘菜单（带轻量签名去重，避免无关状态变化反复重建原生菜单）。
  void _refreshTrayMenu({bool force = false}) {
    if (!isDesktop) return;
    final sessions = _controller.sessions;
    final online = _controller.onlineCount;
    final anyActive = _controller.anyActive;
    final activeTunnels = _controller.activeTunnelCount;
    final total = sessions.length;

    final sig = '$total|$online|$anyActive|$activeTunnels|'
        '${sessions.map((s) => '${s.profile.id}:${s.profile.name}:${s.isActive}').join(',')}';
    if (!force && sig == _lastTraySignature) return;
    _lastTraySignature = sig;

    final tooltip = online > 0
        ? 'SSH Tunnal · $online 在线 · $activeTunnels 隧道'
        : 'SSH Tunnal';
    trayManager.setToolTip(tooltip).catchError((Object _) {});

    final nodeItems = <MenuItem>[
      if (sessions.isEmpty)
        MenuItem(label: '暂无连接', disabled: true)
      else
        for (final session in sessions)
          MenuItem.checkbox(
            key: 'node:${session.profile.id}',
            label: session.profile.name,
            checked: session.isActive,
            onClick: (item) {
              final connect = !session.isActive;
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
        MenuItem(key: 'disconnect', label: '全部断开', disabled: !anyActive),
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
    try {
      await windowManager.hide();
    } catch (_) {}
    for (final session in _controller.sessions) {
      unawaited(session.disconnect());
    }
    try {
      await trayManager.destroy().timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    try {
      await windowManager.destroy().timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    exit(0);
  }

  @override
  Widget build(BuildContext context) => const HomePage();
}
