import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core/autostart.dart';
import 'core/net_info.dart';
import 'core/ssh_session.dart';
import 'core/window_shape.dart';
import 'state/controller.dart';
import 'theme.dart';
import 'ui/context_menu.dart';
import 'ui/floating_widget.dart';
import 'ui/home_page.dart';
import 'ui/widgets.dart';

/// 主窗口配置。
///
/// 刻意不设置 [WindowOptions.backgroundColor]：Windows 上该选项会让插件调用
/// `SetWindowCompositionAttribute(ACCENT_ENABLE_GRADIENT)`，把整个非客户区
/// 一起重绘，导致最小化 / 最大化 / 关闭按钮不可见。标题栏明暗改由
/// [WindowManager.setBrightness]（`DWMWA_USE_IMMERSIVE_DARK_MODE`）处理。
const WindowOptions kWindowOptions = WindowOptions(
  size: Size(900, 640),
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
  Rect? _savedNormalBounds;
  Rect? _orbAnchorRect;
  Offset? _lastProgrammaticFloatingPos;
  FloatingPanelMode _floatingPanelMode = FloatingPanelMode.compact;
  bool _switchingWindow = false;

  @override
  void initState() {
    super.initState();
    _controller = context.read<AppController>();
    _controller.confirmHostKeyChange = _confirmHostKeyChange;
    _controller.onToggleFloatingMode = _applyFloatingMode;
    _controller.onFloatingScaleChanged = _applyFloatingScale;
    if (isDesktop) {
      _controller.addListener(_refreshTrayMenu);
      lanIpv4Notifier.addListener(_refreshTrayMenu);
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

  // ----------------------------------------------------------- 悬浮窗生命周期

  /// 获取所有显示器可用工作区（自动排除任务栏 / Dock / 菜单栏）。
  Future<List<Rect>> _getWorkAreas() async {
    try {
      final displays = await screenRetriever.getAllDisplays();
      final areas = <Rect>[];
      for (final d in displays) {
        final pos = d.visiblePosition ?? Offset.zero;
        final sz = d.visibleSize ?? d.size;
        if (sz.width > 0 && sz.height > 0) {
          areas.add(Rect.fromLTWH(pos.dx, pos.dy, sz.width, sz.height));
        }
      }
      if (areas.isNotEmpty) return areas;
    } catch (_) {}
    try {
      final primary = await screenRetriever.getPrimaryDisplay();
      final pos = primary.visiblePosition ?? Offset.zero;
      final sz = primary.visibleSize ?? primary.size;
      if (sz.width > 0 && sz.height > 0) {
        return [Rect.fromLTWH(pos.dx, pos.dy, sz.width, sz.height)];
      }
    } catch (_) {}
    return const [Rect.fromLTWH(0, 0, 1920, 1040)];
  }

  /// 计算不超出屏幕边界的悬浮窗矩形并一次性原子应用。
  Future<void> _placeFloatingWindow(
    FloatingPanelMode targetMode,
    double scale, {
    required bool collapsingToOrb,
  }) async {
    final targetSize = floatingWindowSizeFor(targetMode, scale);
    final currentBounds = await windowManager.getBounds();
    final workAreas = await _getWorkAreas();

    Rect anchor;
    if (collapsingToOrb) {
      // 如果展开后用户没有手动拖走窗口，收缩回原来的圆球停靠点；若拖过则留在当前位置左上角。
      final expected = _lastProgrammaticFloatingPos;
      final dragged = expected != null &&
          (currentBounds.topLeft - expected).distance > 8;
      final savedOrb = _orbAnchorRect;
      anchor = (!dragged && savedOrb != null)
          ? savedOrb
          : Rect.fromLTWH(
              currentBounds.left,
              currentBounds.top,
              targetSize.width,
              targetSize.height,
            );
    } else {
      anchor = _orbAnchorRect ?? currentBounds;
    }

    final work = pickWorkAreaForPoint(anchor.center, workAreas);
    final clamped = clampFloatingRect(
      anchorRect: anchor,
      targetSize: targetSize,
      workArea: work,
      margin: 10,
    );
    await windowManager.setBounds(clamped);
    _lastProgrammaticFloatingPos = clamped.topLeft;
    if (targetMode == FloatingPanelMode.compact) {
      _orbAnchorRect = clamped;
    }
  }

  Future<void> _applyFloatingMode(bool enabled) async {
    if (!isDesktop || _switchingWindow) return;
    _switchingWindow = true;
    try {
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      if (enabled) {
        try {
          if (await windowManager.isMaximized()) {
            await windowManager.unmaximize();
          }
          _savedNormalBounds = await windowManager.getBounds();
        } catch (_) {}
        _floatingPanelMode = FloatingPanelMode.compact;
        final compactSize = floatingWindowSizeFor(
          _floatingPanelMode,
          _controller.floatingScale,
        );
        if (Platform.isMacOS) {
          await windowManager.setTitleBarStyle(
            TitleBarStyle.hidden,
            windowButtonVisibility: false,
          );
          await windowManager.setHasShadow(false);
          await windowManager.setBackgroundColor(Colors.transparent);
        } else {
          await windowManager.setAsFrameless();
          if (Platform.isWindows) {
            await windowManager.setHasShadow(false);
          }
          await windowManager.setBackgroundColor(Colors.transparent);
        }
        await windowManager.setMinimumSize(const Size(56, 56));
        await windowManager.setResizable(false);
        await windowManager.setAlwaysOnTop(true);

        final workAreas = await _getWorkAreas();
        final savedPos = _controller.store.floatingPosition;
        Rect initialAnchor;
        if (savedPos != null) {
          initialAnchor = Rect.fromLTWH(
            savedPos.$1,
            savedPos.$2,
            compactSize.width,
            compactSize.height,
          );
        } else {
          final primary = workAreas.first;
          initialAnchor = Rect.fromLTWH(
            primary.right - compactSize.width - 20,
            primary.top + 48,
            compactSize.width,
            compactSize.height,
          );
        }
        final work = pickWorkAreaForPoint(initialAnchor.center, workAreas);
        final clamped = clampFloatingRect(
          anchorRect: initialAnchor,
          targetSize: compactSize,
          workArea: work,
          margin: 10,
        );
        await windowManager.setBounds(clamped);
        _orbAnchorRect = clamped;
        _lastProgrammaticFloatingPos = clamped.topLeft;

        await windowManager.show();
        await windowManager.focus();
        _setActive(true);
      } else {
        try {
          final pos = _floatingPanelMode == FloatingPanelMode.compact
              ? await windowManager.getPosition()
              : (_orbAnchorRect?.topLeft ?? await windowManager.getPosition());
          await _controller.store.setFloatingPosition(pos.dx, pos.dy);
        } catch (_) {}
        await windowManager.setAlwaysOnTop(false);
        if (Platform.isWindows) {
          // 清除 DWM Accent 与残留区域，确保主窗口标题栏及最小化/最大化/关闭按钮完好。
          try {
            final hwnd = await windowManager.getId();
            NativeWindowShape.clear(hwnd);
          } catch (_) {}
          await windowManager.setTitleBarStyle(TitleBarStyle.normal);
          await windowManager.setHasShadow(true);
        } else {
          final bg = _windowBrightness == Brightness.dark
              ? AppPalette.dark.bg
              : AppPalette.light.bg;
          await windowManager.setBackgroundColor(bg);
          await windowManager.setTitleBarStyle(TitleBarStyle.normal);
          if (Platform.isMacOS) {
            await windowManager.setHasShadow(true);
          }
        }
        await windowManager.setResizable(true);
        await windowManager.setMinimumSize(kWindowOptions.minimumSize!);
        final bounds = _savedNormalBounds;
        if (bounds != null &&
            bounds.width >= kWindowOptions.minimumSize!.width &&
            bounds.height >= kWindowOptions.minimumSize!.height) {
          await windowManager.setBounds(bounds);
        } else {
          await windowManager.setSize(kWindowOptions.size!);
          await windowManager.center();
        }
        if (_windowBrightness != null) {
          await windowManager
              .setBrightness(_windowBrightness!)
              .catchError((Object _) {});
        }
        await windowManager.show();
        await windowManager.focus();
        _setActive(true);
      }
      _refreshTrayMenu(force: true);
    } catch (_) {
      // 测试环境或不支持部分窗口能力的平台安全忽略。
    } finally {
      _switchingWindow = false;
    }
  }

  Future<void> _onFloatingModeChanged(FloatingPanelMode mode) async {
    final prev = _floatingPanelMode;
    _floatingPanelMode = mode;
    if (!isDesktop || !_controller.floatingMode) return;
    try {
      if (prev == FloatingPanelMode.compact) {
        // 展开前记录圆球此刻最新停靠位置，用于方向判定和收起还原。
        _orbAnchorRect = await windowManager.getBounds();
      }
      await _placeFloatingWindow(
        mode,
        _controller.floatingScale,
        collapsingToOrb: mode == FloatingPanelMode.compact,
      );
    } catch (_) {}
  }

  Future<void> _applyFloatingScale(double scale) async {
    _refreshTrayMenu(force: true);
    if (!isDesktop || !_controller.floatingMode) return;
    try {
      await _placeFloatingWindow(
        _floatingPanelMode,
        scale,
        collapsingToOrb: false,
      );
    } catch (_) {}
  }

  // ----------------------------------------------------------- 升级版托盘右键菜单

  /// 构建升级版系统托盘右键菜单：
  /// - 顶部状态概览行
  /// - 显示主界面 / 悬浮窗模式切换
  /// - 节点子菜单（每节点嵌套启停、重扫、复制 SSH 命令、以及活动端口一键复制）
  /// - 全局活动端口速查（一键复制地址 + 浏览器直接打开）
  /// - 全部连接 / 全部断开 / 全部重扫 / 复制本机局域网 IP / 退出
  void _refreshTrayMenu({bool force = false}) {
    if (!isDesktop) return;
    final sessions = _controller.sessions;
    final online = _controller.onlineCount;
    final anyActive = _controller.anyActive;
    final activeTunnels = _controller.activeTunnelCount;
    final total = sessions.length;
    final floating = _controller.floatingMode;
    final floatingScale = _controller.floatingScale;
    final lanIp = lanIpv4Notifier.value;

    final sigBuf = StringBuffer()
      ..write(
        '$total|$online|$anyActive|$activeTunnels|$floating|${floatingScale.toStringAsFixed(2)}|$lanIp|',
      );
    for (final s in sessions) {
      sigBuf.write(
        '${s.profile.id}:${s.profile.name}:${s.state.name}:${s.profile.localBindAddress}:',
      );
      for (final t in s.tunnels) {
        if (t.active) {
          sigBuf.write('${t.remotePort}=${t.localPort}/${t.alias ?? ''},');
        }
      }
      sigBuf.write(';');
    }
    final sig = sigBuf.toString();
    if (!force && sig == _lastTraySignature) return;
    _lastTraySignature = sig;

    final tooltip = online > 0
        ? 'SSH Tunnal · $online 在线 · $activeTunnels 隧道'
        : 'SSH Tunnal';
    trayManager.setToolTip(tooltip).catchError((Object _) {});

    String stateDot(LinkState st) {
      switch (st) {
        case LinkState.online:
          return '●';
        case LinkState.connecting:
        case LinkState.scanning:
        case LinkState.retrying:
          return '◐';
        case LinkState.error:
          return '✕';
        case LinkState.idle:
          return '○';
      }
    }

    String tunnelAddr(SshSession s, TunnelRuntime t) {
      final lan = !isLoopbackBind(s.profile.localBindAddress);
      return '${lan ? (lanIp ?? '0.0.0.0') : '127.0.0.1'}:${t.localPort}';
    }

    // 节点子菜单：每个节点带二级快捷菜单（启停 / 重扫 / 复制 SSH / 活动端口）
    final nodeItems = <MenuItem>[
      if (sessions.isEmpty)
        MenuItem(label: '暂无连接配置', disabled: true)
      else
        for (final session in sessions)
          MenuItem.submenu(
            label:
                '${stateDot(session.state)} ${session.profile.name}'
                '${session.activeTunnels > 0 ? ' (${session.activeTunnels})' : ''}',
            submenu: Menu(
              items: [
                MenuItem(
                  label: session.isActive ? '断开连接' : '立即连接',
                  onClick: (_) {
                    if (session.isActive) {
                      session.disconnect();
                    } else {
                      session.connect();
                    }
                  },
                ),
                MenuItem(
                  label: '重新扫描端口',
                  disabled: session.state != LinkState.online,
                  onClick: (_) => session.rescan(),
                ),
                MenuItem(
                  label: '复制 SSH 登录命令',
                  onClick: (_) {
                    Clipboard.setData(
                      ClipboardData(text: buildSshCommand(session.profile)),
                    );
                  },
                ),
                if (session.tunnels.any((t) => t.active)) ...[
                  MenuItem.separator(),
                  for (final t
                      in session.tunnels.where((t) => t.active).take(12))
                    MenuItem(
                      label:
                          '复制 ${tunnelAddr(session, t)}'
                          '${(t.alias ?? t.process) != null ? '  (${t.alias ?? t.process})' : ''}',
                      onClick: (_) {
                        Clipboard.setData(
                          ClipboardData(text: tunnelAddr(session, t)),
                        );
                      },
                    ),
                ],
              ],
            ),
          ),
    ];

    // 全局活动端口速查 + 浏览器打开
    final allActive = <({SshSession s, TunnelRuntime t})>[];
    for (final s in sessions) {
      for (final t in s.tunnels) {
        if (t.active) allActive.add((s: s, t: t));
      }
    }
    allActive.sort((a, b) {
      if (a.t.pinned != b.t.pinned) return a.t.pinned ? -1 : 1;
      return a.t.localPort.compareTo(b.t.localPort);
    });

    final statusHeader = online > 0
        ? '● 在线 $online/$total 节点 · $activeTunnels 活动隧道'
        : (anyActive ? '◐ 正在连接…' : '○ 未连接（共 $total 个节点）');

    final menu = Menu(
      items: [
        MenuItem(label: statusHeader, disabled: true),
        MenuItem.separator(),
        MenuItem(key: 'show', label: '显示主界面'),
        MenuItem.checkbox(
          key: 'floating',
          label: '悬浮窗模式',
          checked: floating,
          onClick: (_) => _controller.setFloatingMode(!_controller.floatingMode),
        ),
        MenuItem.submenu(
          label: '悬浮窗缩放（${(floatingScale * 100).round()}%）',
          submenu: Menu(
            items: [
              for (final preset in kFloatingScalePresets)
                MenuItem.checkbox(
                  label: preset.label,
                  checked: (floatingScale - preset.scale).abs() < 0.03,
                  onClick: (_) => _controller.setFloatingScale(preset.scale),
                ),
            ],
          ),
        ),
        MenuItem.separator(),
        MenuItem.submenu(
          label: total == 0 ? '节点' : '节点（在线 $online/$total）',
          submenu: Menu(items: nodeItems),
        ),
        if (allActive.isNotEmpty)
          MenuItem.submenu(
            label: '快捷复制端口（${allActive.length}）',
            submenu: Menu(
              items: [
                for (final item in allActive.take(16))
                  MenuItem(
                    label:
                        '${tunnelAddr(item.s, item.t)}  ·  ${item.t.alias ?? item.t.process ?? item.s.profile.name}',
                    onClick: (_) {
                      Clipboard.setData(
                        ClipboardData(text: tunnelAddr(item.s, item.t)),
                      );
                    },
                  ),
                MenuItem.separator(),
                MenuItem.submenu(
                  label: '在浏览器打开…',
                  submenu: Menu(
                    items: [
                      for (final item in allActive.take(12))
                        MenuItem(
                          label:
                              '${browserSchemeForPort(item.t.remotePort)}://127.0.0.1:${item.t.localPort}'
                              ' (${item.t.alias ?? item.t.process ?? item.s.profile.name})',
                          onClick: (_) => _launchUrlQuiet(
                            '${browserSchemeForPort(item.t.remotePort)}://127.0.0.1:${item.t.localPort}',
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        MenuItem.separator(),
        MenuItem(key: 'connect', label: '全部连接', disabled: sessions.isEmpty),
        MenuItem(key: 'disconnect', label: '全部断开', disabled: !anyActive),
        MenuItem(
          key: 'rescan_all',
          label: '全部重新扫描',
          disabled: online == 0,
        ),
        if (lanIp != null)
          MenuItem(
            key: 'copy_lan',
            label: '复制本机局域网 IP ($lanIp)',
            onClick: (_) => Clipboard.setData(ClipboardData(text: lanIp)),
          ),
        MenuItem.separator(),
        MenuItem(key: 'exit', label: '退出'),
      ],
    );
    trayManager.setContextMenu(menu).catchError((Object _) {});
  }

  Future<void> _launchUrlQuiet(String url) async {
    try {
      if (Platform.isWindows) {
        await Process.start(
          'cmd',
          <String>['/c', 'start', '', url],
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isMacOS) {
        await Process.start('open', <String>[url]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[url]);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    if (_controller.onToggleFloatingMode == _applyFloatingMode) {
      _controller.onToggleFloatingMode = null;
    }
    if (_controller.onFloatingScaleChanged == _applyFloatingScale) {
      _controller.onFloatingScaleChanged = null;
    }
    if (isDesktop) {
      _controller.removeListener(_refreshTrayMenu);
      lanIpv4Notifier.removeListener(_refreshTrayMenu);
      trayManager.removeListener(this);
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onTrayIconMouseDown() => _showMainWindow();

  @override
  void onTrayIconRightMouseDown() {
    // ignore: deprecated_member_use
    trayManager.popUpContextMenu(bringAppToFront: true);
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        _showMainWindow();
      case 'connect':
        _controller.connectAll();
      case 'disconnect':
        _controller.disconnectAll();
      case 'rescan_all':
        _controller.rescanAllOnline();
      case 'exit':
        _exit();
    }
  }

  @override
  void onWindowClose() {
    if (_controller.floatingMode) {
      if (_controller.closeBehavior == CloseWindowBehavior.exit) {
        _exit();
      } else {
        _hideToTray();
      }
      return;
    }
    switch (_controller.closeBehavior) {
      case CloseWindowBehavior.tray:
        _hideToTray();
      case CloseWindowBehavior.floating:
        _controller.setFloatingMode(true);
      case CloseWindowBehavior.exit:
        _exit();
    }
  }

  @override
  void onWindowFocus() => _setActive(true);

  @override
  void onWindowBlur() {
    // 悬浮窗置顶时仍保持可见，仅在普通窗口失焦时关闭 TickerMode。
    if (!_controller.floatingMode) _setActive(false);
  }

  @override
  void onWindowMoved() {
    if (_controller.floatingMode &&
        _floatingPanelMode == FloatingPanelMode.compact) {
      unawaited(
        windowManager.getBounds().then((b) {
          _orbAnchorRect = b;
        }).catchError((Object _) {}),
      );
    }
  }

  @override
  void onWindowMinimize() => _setActive(false);

  @override
  void onWindowRestore() => _setActive(true);

  void _setActive(bool value) {
    if (appActive.value != value) appActive.value = value;
  }

  Future<void> _hideToTray() async {
    _setActive(false);
    try {
      await windowManager.hide();
    } catch (_) {}
  }

  Future<void> _showMainWindow() async {
    if (_controller.floatingMode) {
      await _controller.setFloatingMode(false);
      return;
    }
    await windowManager.show();
    await windowManager.focus();
    _setActive(true);
  }

  Future<void> _exit() async {
    try {
      if (_controller.floatingMode) {
        final pos = await windowManager.getPosition();
        await _controller.store.setFloatingPosition(pos.dx, pos.dy);
      }
    } catch (_) {}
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
  Widget build(BuildContext context) {
    return Selector<AppController, bool>(
      selector: (_, c) => c.floatingMode,
      builder: (context, floating, _) {
        if (floating) {
          return FloatingOverlayView(
            onRestoreMain: () => _controller.setFloatingMode(false),
            onModeChanged: _onFloatingModeChanged,
            onHideToTray: _hideToTray,
            onExit: _exit,
          );
        }
        return const HomePage();
      },
    );
  }
}
