import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../core/autostart.dart';
import '../core/net_info.dart';
import '../core/port_mapping.dart';
import '../core/ssh_session.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'context_menu.dart';
import 'widgets.dart';

/// 悬浮窗形态枚举。
enum FloatingPanelMode {
  /// 极简圆形悬浮球，实时展示上下行速度与在线状态。
  compact,

  /// 点击/右键圆形球后展开的快捷菜单（含缩放比例、节点开关入口与窗口操作）。
  menu,

  /// 完整快捷控制面板（节点开关 + 活动端口一键复制/打开）。
  expanded,
}

/// 悬浮窗可选缩放预设。
const List<({double scale, String label})> kFloatingScalePresets =
    <({double scale, String label})>[
  (scale: 0.85, label: '85%'),
  (scale: 1.0, label: '100%'),
  (scale: 1.15, label: '115%'),
  (scale: 1.3, label: '130%'),
];

/// 悬浮窗 100% 基准逻辑尺寸（四周预留安全透明边距，彻底避免任意 DPI / 缩放下缺角）：
/// - 圆形悬浮球：82 × 82（内含 74px 正圆球体 + 4px 抗锯齿安全边距）
/// - 展开菜单：256 × 316
/// - 完整面板：308 × 384
const Size kFloatingOrbSize = Size(82, 82);
const Size kFloatingCompactSize = kFloatingOrbSize;
const Size kFloatingMenuSize = Size(256, 316);
const Size kFloatingExpandedSize = Size(308, 384);

/// 根据悬浮窗形态与缩放比例计算实际窗口尺寸。
Size floatingWindowSizeFor(FloatingPanelMode mode, double scale) {
  final base = switch (mode) {
    FloatingPanelMode.compact => kFloatingOrbSize,
    FloatingPanelMode.menu => kFloatingMenuSize,
    FloatingPanelMode.expanded => kFloatingExpandedSize,
  };
  final s = scale.clamp(0.75, 1.5);
  return Size(
    (base.width * s).roundToDouble(),
    (base.height * s).roundToDouble(),
  );
}

/// 圆形球内紧凑速度格式化（如 `0B`、`12K`、`1.4M`、`1.2G`）。
String formatOrbSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '0B';
  if (bytesPerSec < 1024) return '${bytesPerSec}B';
  final kb = bytesPerSec / 1024;
  if (kb < 10) return '${kb.toStringAsFixed(1)}K';
  if (kb < 1024) return '${kb.toStringAsFixed(0)}K';
  final mb = kb / 1024;
  if (mb < 10) return '${mb.toStringAsFixed(1)}M';
  if (mb < 1024) return '${mb.toStringAsFixed(0)}M';
  return '${(mb / 1024).toStringAsFixed(1)}G';
}

/// 圆形桌面悬浮窗 HUD：
/// - 采用 `BoxFit.contain` 居中正比例渲染 + 透明安全边距，绝不因 Windows 最小宽度或
///   小数 DPI 缩放产生拉伸与缺角；
/// - 全部交互元素（圆形球、缩放档位、菜单行、图标按钮、端口行）均具备即时 hover 与点击反馈。
class FloatingOverlayView extends StatefulWidget {
  const FloatingOverlayView({
    super.key,
    required this.onRestoreMain,
    required this.onModeChanged,
    required this.onHideToTray,
    required this.onExit,
  });

  final VoidCallback onRestoreMain;
  final ValueChanged<FloatingPanelMode> onModeChanged;
  final VoidCallback onHideToTray;
  final VoidCallback onExit;

  @override
  State<FloatingOverlayView> createState() => _FloatingOverlayViewState();
}

class _FloatingOverlayViewState extends State<FloatingOverlayView> {
  FloatingPanelMode _mode = FloatingPanelMode.compact;
  int _tab = 0; // 0 = 节点, 1 = 活动端口
  bool _orbHovered = false;
  bool _orbPressed = false;
  bool _showMiniQuickAdd = false;
  String? _quickAddNodeId;
  String? _quickAddError;
  final TextEditingController _quickAddCtrl = TextEditingController();

  @override
  void dispose() {
    _quickAddCtrl.dispose();
    super.dispose();
  }

  void _setMode(FloatingPanelMode next) {
    if (_mode == next) return;
    setState(() {
      _mode = next;
      _orbHovered = false;
      _orbPressed = false;
      if (next != FloatingPanelMode.expanded) {
        _showMiniQuickAdd = false;
        _quickAddError = null;
      }
    });
    widget.onModeChanged(next);
  }

  void _toggleMenu() {
    _setMode(
      _mode == FloatingPanelMode.menu
          ? FloatingPanelMode.compact
          : FloatingPanelMode.menu,
    );
  }

  void _startWindowDrag() {
    if (isDesktop) {
      windowManager.startDragging().catchError((Object _) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final p = context.palette;
    final online = controller.onlineCount;
    final total = controller.sessions.length;
    final anyOnline = online > 0;
    final anyError =
        controller.sessions.any((s) => s.state == LinkState.error);
    final anyBusy = controller.sessions.any((s) => s.isBusy);

    final statusColor = anyOnline
        ? p.success
        : anyBusy
            ? p.warning
            : anyError
                ? p.danger
                : p.textDim;

    final baseSize = switch (_mode) {
      FloatingPanelMode.compact => kFloatingOrbSize,
      FloatingPanelMode.menu => kFloatingMenuSize,
      FloatingPanelMode.expanded => kFloatingExpandedSize,
    };

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SizedBox.expand(
        // 使用 BoxFit.contain 保持严格正比例，彻底杜绝 Windows 最小窗口宽度导致的拉伸或裁剪缺角。
        child: FittedBox(
          fit: BoxFit.contain,
          alignment: Alignment.center,
          child: SizedBox(
            width: baseSize.width,
            height: baseSize.height,
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: _mode == FloatingPanelMode.compact
                  ? _buildOrb(
                      context,
                      controller,
                      statusColor: statusColor,
                      anyOnline: anyOnline,
                      anyBusy: anyBusy,
                      online: online,
                      total: total,
                    )
                  : _buildCardShell(
                      context,
                      controller,
                      statusColor: statusColor,
                      anyOnline: anyOnline,
                      anyBusy: anyBusy,
                      online: online,
                      total: total,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  // ----------------------------------------------------------- 圆形悬浮球

  Widget _buildOrb(
    BuildContext context,
    AppController controller, {
    required Color statusColor,
    required bool anyOnline,
    required bool anyBusy,
    required int online,
    required int total,
  }) {
    final p = context.palette;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _orbHovered = true),
      onExit: (_) => setState(() {
        _orbHovered = false;
        _orbPressed = false;
      }),
      child: Tooltip(
        message: '单击/右键展开菜单 · 拖拽移动',
        waitDuration: const Duration(milliseconds: 700),
        child: AnimatedScale(
          scale: _orbPressed ? 0.93 : 1.0,
          duration: const Duration(milliseconds: 80),
          curve: Curves.easeOut,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) {
              if (_orbPressed) setState(() => _orbPressed = false);
              _startWindowDrag();
            },
            onSecondaryTapDown: (_) => _toggleMenu(),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _toggleMenu,
                onHighlightChanged: (v) {
                  if (_orbPressed != v) setState(() => _orbPressed = v);
                },
                hoverColor: p.brand.withValues(alpha: p.isDark ? 0.14 : 0.08),
                highlightColor:
                    p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14),
                splashColor: p.accent.withValues(alpha: 0.28),
                child: ValueListenableBuilder<int>(
                  valueListenable: controller.globalTraffic,
                  builder: (context, _, __) {
                    final up = controller.totalBytesUpPerSec;
                    final down = controller.totalBytesDownPerSec;
                    final totalSpeed = up + down;
                    final activityRatio = !anyOnline
                        ? 0.0
                        : totalSpeed <= 0
                            ? 0.22
                            : (0.25 +
                                    (math.log(totalSpeed + 1) /
                                            math.log(50 * 1024 * 1024)) *
                                        0.75)
                                .clamp(0.25, 1.0);

                    return RepaintBoundary(
                      child: CustomPaint(
                        painter: _OrbRingPainter(
                          isDark: p.isDark,
                          surfaceColor: p.surface,
                          surfaceHigh: p.surfaceHigh,
                          ringColor: statusColor,
                          brandColor: p.brand,
                          accentColor: p.accent,
                          outlineColor: _orbHovered ? p.brand : p.outlineStrong,
                          active: anyOnline || anyBusy,
                          hovered: _orbHovered,
                          activityRatio: activityRatio,
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: anyOnline
                                ? Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 5.5,
                                            height: 5.5,
                                            decoration: BoxDecoration(
                                              color: statusColor,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            '${controller.activeTunnelCount}口',
                                            style: AppTheme.monoStyle(
                                              fontSize: 8.5,
                                              weight: AppWeight.bold,
                                              color: p.success,
                                              height: 1.0,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        '↓${formatOrbSpeed(down)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.clip,
                                        style: AppTheme.monoStyle(
                                          fontSize: 11.5,
                                          weight: AppWeight.bold,
                                          color: down > 0 ? p.accent : p.text,
                                          height: 1.05,
                                        ),
                                      ),
                                      const SizedBox(height: 1.5),
                                      Text(
                                        '↑${formatOrbSpeed(up)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.clip,
                                        style: AppTheme.monoStyle(
                                          fontSize: 9.5,
                                          color: up > 0 ? p.brand : p.textDim,
                                          height: 1.05,
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        anyBusy
                                            ? Icons.sync_rounded
                                            : Icons.hub_rounded,
                                        size: 18,
                                        color: anyBusy ? p.warning : p.brand,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        anyBusy ? '连接中' : '0 B/s',
                                        style: AppTheme.monoStyle(
                                          fontSize: 9.5,
                                          weight: AppWeight.bold,
                                          color: anyBusy ? p.warning : p.text,
                                          height: 1.05,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        total == 0 ? '未配置' : '0/$total',
                                        style: AppTheme.monoStyle(
                                          fontSize: 8.5,
                                          color: p.textDim,
                                          height: 1.05,
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------- 展开菜单 / 完整面板

  Widget _buildCardShell(
    BuildContext context,
    AppController controller, {
    required Color statusColor,
    required bool anyOnline,
    required bool anyBusy,
    required int online,
    required int total,
  }) {
    final p = context.palette;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) {
        if (_mode == FloatingPanelMode.expanded) {
          _showExpandedContextMenu(context, d.globalPosition, controller);
        } else {
          _setMode(FloatingPanelMode.compact);
        }
      },
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: anyOnline
                ? p.brand.withValues(alpha: p.isDark ? 0.55 : 0.42)
                : p.outlineStrong,
            width: 1.2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            _buildExpandedHeader(
              context,
              controller,
              statusColor: statusColor,
              anyOnline: anyOnline,
              anyBusy: anyBusy,
              online: online,
              total: total,
            ),
            const Divider(),
            Expanded(
              child: _mode == FloatingPanelMode.menu
                  ? _buildQuickMenuBody(context, controller)
                  : _buildExpandedBody(context, controller),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpandedHeader(
    BuildContext context,
    AppController controller, {
    required Color statusColor,
    required bool anyOnline,
    required bool anyBusy,
    required int online,
    required int total,
  }) {
    final p = context.palette;
    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            // 迷你圆球徽章（带清晰 hover 与点击反馈，点击一键收起回圆形悬浮球）
            Tooltip(
              message: '收起为圆形悬浮球',
              child: Material(
                color: anyOnline ? p.brand : p.surfaceHigh,
                shape: CircleBorder(
                  side: BorderSide(
                    color: anyOnline ? p.success : p.outlineStrong,
                    width: 1.2,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _setMode(FloatingPanelMode.compact),
                  mouseCursor: SystemMouseCursors.click,
                  hoverColor: Colors.white.withValues(alpha: 0.18),
                  splashColor: Colors.white.withValues(alpha: 0.30),
                  child: SizedBox(
                    width: 30,
                    height: 30,
                    child: Icon(
                      Icons.hub_rounded,
                      size: 15,
                      color: anyOnline ? Colors.white : p.textDim,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // 中部可拖拽区域 + 实时速度
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => _startWindowDrag(),
                onDoubleTap: widget.onRestoreMain,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            anyOnline
                                ? '在线 $online/$total · ${controller.activeTunnelCount}口'
                                : (anyBusy ? '连接中…' : '未连接 ($total)'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              weight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    ValueListenableBuilder<int>(
                      valueListenable: controller.globalTraffic,
                      builder: (context, _, __) => Row(
                        children: [
                          Flexible(
                            child: Text(
                              '↓${formatOrbSpeed(controller.totalBytesDownPerSec)}/s',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.monoStyle(
                                fontSize: 10,
                                color: p.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '↑${formatOrbSpeed(controller.totalBytesUpPerSec)}/s',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.monoStyle(
                                fontSize: 10,
                                color: p.brand,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_mode == FloatingPanelMode.expanded)
              TactileIconButton(
                icon: Icons.tune_rounded,
                tooltip: '缩放与快捷菜单',
                size: 26,
                iconSize: 15,
                onTap: () => _setMode(FloatingPanelMode.menu),
              ),
            TactileIconButton(
              icon: Icons.open_in_full_rounded,
              tooltip: '返回主界面',
              size: 26,
              iconSize: 15,
              onTap: widget.onRestoreMain,
            ),
            TactileIconButton(
              icon: Icons.close_rounded,
              tooltip: '收起为圆形悬浮球',
              size: 26,
              iconSize: 15,
              onTap: () => _setMode(FloatingPanelMode.compact),
            ),
          ],
        ),
      ),
    );
  }

  /// 展开菜单主体：缩放比例选择 + 常用快捷操作（全部带 hover & ripple）。
  Widget _buildQuickMenuBody(BuildContext context, AppController controller) {
    final p = context.palette;
    final currentScale = controller.floatingScale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.zoom_in_rounded, size: 13.5, color: p.textDim),
                  const SizedBox(width: 5),
                  Text(
                    '悬浮窗缩放',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: AppWeight.bold,
                      color: p.textDim,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  for (var i = 0; i < kFloatingScalePresets.length; i++) ...[
                    if (i > 0) const SizedBox(width: 5),
                    Expanded(
                      child: _scaleChip(
                        context,
                        label: kFloatingScalePresets[i].label,
                        selected:
                            (currentScale - kFloatingScalePresets[i].scale)
                                    .abs() <
                                0.03,
                        onTap: () => controller
                            .setFloatingScale(kFloatingScalePresets[i].scale),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _menuRow(
                  context,
                  icon: Icons.dashboard_outlined,
                  label: '展开节点与活动端口面板',
                  onTap: () => _setMode(FloatingPanelMode.expanded),
                ),
                _menuRow(
                  context,
                  icon: controller.anyActive
                      ? Icons.power_settings_new_rounded
                      : Icons.bolt_rounded,
                  label: controller.anyActive ? '全部断开' : '全部连接',
                  color: controller.anyActive ? p.danger : p.brand,
                  enabled: controller.sessions.isNotEmpty,
                  onTap: () {
                    if (controller.anyActive) {
                      controller.disconnectAll();
                    } else {
                      controller.connectAll();
                    }
                    _setMode(FloatingPanelMode.compact);
                  },
                ),
                _menuRow(
                  context,
                  icon: Icons.refresh_rounded,
                  label: '全部重新扫描端口',
                  enabled: controller.onlineCount > 0,
                  onTap: () {
                    controller.rescanAllOnline();
                    _setMode(FloatingPanelMode.compact);
                  },
                ),
                _menuRow(
                  context,
                  icon: Icons.open_in_full_rounded,
                  label: '返回主界面',
                  color: p.accent,
                  onTap: widget.onRestoreMain,
                ),
                _menuRow(
                  context,
                  icon: Icons.visibility_off_outlined,
                  label: '隐藏到系统托盘',
                  onTap: () {
                    _setMode(FloatingPanelMode.compact);
                    widget.onHideToTray();
                  },
                ),
                _menuRow(
                  context,
                  icon: Icons.exit_to_app_rounded,
                  label: '退出程序',
                  color: p.danger,
                  onTap: widget.onExit,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _scaleChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final p = context.palette;
    return TactileSurface(
      onTap: onTap,
      radius: 8,
      color: selected
          ? p.brand.withValues(alpha: p.isDark ? 0.28 : 0.16)
          : p.surfaceHigh,
      borderColor: selected ? p.brand : p.outline,
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Center(
        child: Text(
          label,
          style: AppTheme.monoStyle(
            fontSize: 10.5,
            weight: selected ? AppWeight.bold : AppWeight.regular,
            color: selected ? p.brand : p.textDim,
          ),
        ),
      ),
    );
  }

  Widget _menuRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? color,
    bool enabled = true,
  }) {
    final p = context.palette;
    final fg = !enabled
        ? p.textDim.withValues(alpha: 0.4)
        : (color ?? p.text);
    return TactileSurface(
      onTap: enabled ? onTap : null,
      radius: 8,
      hoverColor: (color ?? p.brand).withValues(alpha: p.isDark ? 0.16 : 0.10),
      splashColor: (color ?? p.brand).withValues(alpha: p.isDark ? 0.26 : 0.18),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 15, color: fg),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: fg),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpandedBody(BuildContext context, AppController controller) {
    final p = context.palette;
    final total = controller.sessions.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(
            children: [
              _tabPill(
                context,
                label: '节点 ($total)',
                selected: _tab == 0,
                onTap: () => setState(() => _tab = 0),
              ),
              const SizedBox(width: 6),
              _tabPill(
                context,
                label: '活动端口 (${controller.activeTunnelCount})',
                selected: _tab == 1,
                onTap: () => setState(() => _tab = 1),
              ),
              const Spacer(),
              if (controller.sessions.isNotEmpty) ...[
                TactileIconButton(
                  icon: _showMiniQuickAdd
                      ? Icons.close_rounded
                      : Icons.add_link_rounded,
                  tooltip: _showMiniQuickAdd ? '收起快速映射' : '快速添加自定义端口映射',
                  size: 26,
                  iconSize: 15,
                  color: p.brand,
                  backgroundColor: p.brand.withValues(
                    alpha: _showMiniQuickAdd ? 0.24 : 0.12,
                  ),
                  onTap: () => setState(() {
                    _showMiniQuickAdd = !_showMiniQuickAdd;
                    _quickAddError = null;
                  }),
                ),
                const SizedBox(width: 5),
              ],
              TactileIconButton(
                icon: controller.anyActive
                    ? Icons.power_settings_new_rounded
                    : Icons.bolt_rounded,
                tooltip: controller.anyActive ? '全部断开' : '全部连接',
                size: 26,
                iconSize: 15,
                color: controller.anyActive ? p.danger : p.brand,
                backgroundColor:
                    (controller.anyActive ? p.danger : p.brand).withValues(
                  alpha: 0.12,
                ),
                onTap: controller.sessions.isEmpty
                    ? null
                    : () {
                        if (controller.anyActive) {
                          controller.disconnectAll();
                        } else {
                          controller.connectAll();
                        }
                      },
              ),
            ],
          ),
        ),
        if (_showMiniQuickAdd && controller.sessions.isNotEmpty)
          _buildMiniQuickAddStrip(context, controller),
        Expanded(
          child: _tab == 0
              ? _buildNodesList(context, controller)
              : _buildActivePortsList(context, controller),
        ),
      ],
    );
  }

  Widget _buildMiniQuickAddStrip(
    BuildContext context,
    AppController controller,
  ) {
    final p = context.palette;
    final sessions = controller.sessions;
    final target = sessions.firstWhere(
      (s) => s.profile.id == _quickAddNodeId,
      orElse: () => sessions.firstWhere(
        (s) => s.isOnline,
        orElse: () => sessions.first,
      ),
    );

    Future<void> submit() async {
      final parsed = parseQuickPortMapping(_quickAddCtrl.text);
      if (parsed == null) {
        setState(() => _quickAddError = '格式如 3306->13306 或 8080');
        return;
      }
      await target.addManualPort(
        remotePort: parsed.remotePort,
        remoteHost: parsed.remoteHost,
        localPort: parsed.localPort,
        alias: parsed.alias,
      );
      if (!mounted) return;
      _quickAddCtrl.clear();
      setState(() {
        _quickAddError = null;
        _showMiniQuickAdd = false;
        _tab = 1;
      });
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
        decoration: BoxDecoration(
          color: p.surfaceHigh,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.brand.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (sessions.length > 1) ...[
              SizedBox(
                height: 22,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: sessions.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 4),
                  itemBuilder: (context, index) {
                    final s = sessions[index];
                    final selected = s.profile.id == target.profile.id;
                    return TactileSurface(
                      radius: 6,
                      color: selected
                          ? p.brand.withValues(alpha: p.isDark ? 0.28 : 0.16)
                          : p.surface,
                      borderColor: selected ? p.brand : p.outline,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      onTap: () =>
                          setState(() => _quickAddNodeId = s.profile.id),
                      child: Center(
                        child: Text(
                          s.profile.name,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: selected
                                ? AppWeight.bold
                                : AppWeight.regular,
                            color: selected ? p.brand : p.textDim,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 5),
            ],
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 30,
                    child: TextField(
                      controller: _quickAddCtrl,
                      autofocus: true,
                      style: AppTheme.monoStyle(fontSize: 11.5, color: p.text),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: p.surface,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        hintText: '远端->本地 如 3306->13306',
                        hintStyle: TextStyle(fontSize: 10.5, color: p.textDim),
                      ),
                      onChanged: (_) {
                        if (_quickAddError != null) {
                          setState(() => _quickAddError = null);
                        }
                      },
                      onSubmitted: (_) => submit(),
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                TactileIconButton(
                  icon: Icons.check_rounded,
                  tooltip: '添加并启用映射',
                  size: 30,
                  iconSize: 16,
                  radius: 8,
                  color: Colors.white,
                  backgroundColor: p.brand,
                  onTap: submit,
                ),
              ],
            ),
            if (_quickAddError != null) ...[
              const SizedBox(height: 4),
              Text(
                _quickAddError!,
                style: TextStyle(fontSize: 10, color: p.danger),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNodesList(BuildContext context, AppController controller) {
    final p = context.palette;
    final sessions = controller.sessions;
    if (sessions.isEmpty) {
      return Center(
        child: Text(
          '暂无节点，点击右上角返回主界面新建',
          style: TextStyle(fontSize: 12, color: p.textDim),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 3, 10, 10),
      itemCount: sessions.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final session = sessions[index];
        final color = linkStateColor(session.state, p);
        final active = session.isOnline || session.isBusy;
        return GestureDetector(
          onSecondaryTapDown: (d) =>
              _showNodeQuickMenu(context, d.globalPosition, session),
          child: TactileSurface(
            color: p.surfaceHigh,
            borderColor: session.isOnline
                ? p.success.withValues(alpha: 0.34)
                : p.outline,
            radius: 11,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            onTap: () {
              if (active) {
                session.disconnect();
              } else {
                session.connect();
              }
            },
            child: Row(
              children: [
                StatusDot(
                  color: color,
                  size: 7.5,
                  pulsing: session.isBusy || session.state == LinkState.retrying,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        session.profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: AppWeight.bold,
                          color: p.text,
                        ),
                      ),
                      Text(
                        session.isOnline
                            ? '${session.activeTunnels}/${session.tunnels.length} 端口'
                                '${session.rttMs != null ? ' · ${session.rttMs}ms' : ''}'
                            : (session.message ??
                                linkStateLabel(session.state)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.monoStyle(
                          fontSize: 10,
                          color: session.isOnline ? p.textDim : color,
                        ),
                      ),
                    ],
                  ),
                ),
                Transform.scale(
                  scale: 0.72,
                  child: Switch(
                    value: active,
                    onChanged: (v) {
                      if (v) {
                        session.connect();
                      } else {
                        session.disconnect();
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildActivePortsList(BuildContext context, AppController controller) {
    final p = context.palette;
    final items = <({SshSession session, TunnelRuntime tunnel})>[];
    for (final s in controller.sessions) {
      for (final t in s.tunnels) {
        if (t.active) items.add((session: s, tunnel: t));
      }
    }
    if (items.isEmpty) {
      return Center(
        child: Text(
          '当前没有运行中的转发端口',
          style: TextStyle(fontSize: 12, color: p.textDim),
        ),
      );
    }
    return LanIpBuilder(
      builder: (context, lanIp) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(10, 3, 10, 10),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final item = items[index];
          final t = item.tunnel;
          final s = item.session;
          final lanEnabled = !isLoopbackBind(s.profile.localBindAddress);
          final addr =
              '${lanEnabled ? (lanIp ?? '0.0.0.0') : '127.0.0.1'}:${t.localPort}';
          final title = (t.alias != null && t.alias!.isNotEmpty)
              ? t.alias!
              : (t.process ?? '端口 ${t.remotePort}');
          final url =
              '${browserSchemeForPort(t.remotePort)}://127.0.0.1:${t.localPort}';

          return GestureDetector(
            onSecondaryTapDown: (d) => showAppContextMenu(
              context,
              d.globalPosition,
              [
                ContextMenuAction(
                  label: '复制 $addr',
                  icon: Icons.copy_rounded,
                  onTap: () => copyTextWithFeedback(context, addr),
                ),
                ContextMenuAction(
                  label: '在浏览器打开',
                  icon: Icons.open_in_new_rounded,
                  onTap: () => openUrlInBrowser(context, url),
                ),
                const ContextMenuDivider(),
                ContextMenuAction(
                  label: '关闭该端口转发',
                  icon: Icons.stop_circle_outlined,
                  danger: true,
                  onTap: () => s.togglePort(t.remotePort, false),
                ),
              ],
            ),
            child: TactileSurface(
              color: p.surfaceHigh,
              borderColor: p.outline,
              radius: 11,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              onTap: () => copyTextWithFeedback(context, addr),
              child: Row(
                children: [
                  Icon(
                    inferServiceIcon(t.remotePort, t.process),
                    size: 14.5,
                    color: p.success,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$title · ${s.profile.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: AppWeight.bold,
                            color: p.text,
                          ),
                        ),
                        Text(
                          t.hasCustomLocalPort
                              ? ':${t.remotePort} → $addr'
                              : addr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            color: t.hasCustomLocalPort ? p.brand : p.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TactileIconButton(
                    icon: Icons.open_in_new_rounded,
                    tooltip: '浏览器打开',
                    size: 26,
                    iconSize: 15,
                    color: p.accent,
                    onTap: () => openUrlInBrowser(context, url),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _tabPill(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final p = context.palette;
    return TactileSurface(
      onTap: onTap,
      radius: 8,
      color: selected
          ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
          : p.surfaceHigh,
      borderColor: selected ? p.brand : p.outline,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: selected ? AppWeight.bold : AppWeight.regular,
          color: selected ? p.brand : p.textDim,
        ),
      ),
    );
  }

  void _showExpandedContextMenu(
    BuildContext context,
    Offset pos,
    AppController controller,
  ) {
    final cur = controller.floatingScale;
    showAppContextMenu(context, pos, [
      ContextMenuAction(
        label: '收起为圆形悬浮球',
        icon: Icons.radio_button_checked_rounded,
        onTap: () => _setMode(FloatingPanelMode.compact),
      ),
      ContextMenuAction(
        label: '返回主界面',
        icon: Icons.open_in_full_rounded,
        highlight: true,
        onTap: widget.onRestoreMain,
      ),
      const ContextMenuDivider(),
      for (final preset in kFloatingScalePresets)
        ContextMenuAction(
          label: '缩放 ${preset.label}',
          icon: (cur - preset.scale).abs() < 0.03
              ? Icons.check_rounded
              : Icons.zoom_in_rounded,
          highlight: (cur - preset.scale).abs() < 0.03,
          onTap: () => controller.setFloatingScale(preset.scale),
        ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '隐藏到系统托盘',
        icon: Icons.visibility_off_outlined,
        onTap: widget.onHideToTray,
      ),
      ContextMenuAction(
        label: '退出程序',
        icon: Icons.exit_to_app_rounded,
        danger: true,
        onTap: widget.onExit,
      ),
    ]);
  }

  void _showNodeQuickMenu(
    BuildContext context,
    Offset pos,
    SshSession session,
  ) {
    final active = session.isOnline || session.isBusy;
    showAppContextMenu(context, pos, [
      ContextMenuAction(
        label: active ? '断开连接' : '连接',
        icon: active ? Icons.link_off_rounded : Icons.bolt_rounded,
        highlight: !active,
        onTap: () {
          if (active) {
            session.disconnect();
          } else {
            session.connect();
          }
        },
      ),
      ContextMenuAction(
        label: '重新扫描端口',
        icon: Icons.refresh_rounded,
        enabled: session.state == LinkState.online,
        onTap: session.rescan,
      ),
      ContextMenuAction(
        label: '复制 SSH 命令',
        icon: Icons.terminal_rounded,
        onTap: () => copyTextWithFeedback(
          context,
          buildSshCommand(session.profile),
        ),
      ),
    ]);
  }
}

/// 圆形悬浮球专属画笔：径向质感球面 + 动态速度光环 + 柔和内高光。
class _OrbRingPainter extends CustomPainter {
  _OrbRingPainter({
    required this.isDark,
    required this.surfaceColor,
    required this.surfaceHigh,
    required this.ringColor,
    required this.brandColor,
    required this.accentColor,
    required this.outlineColor,
    required this.active,
    required this.hovered,
    required this.activityRatio,
  });

  final bool isDark;
  final Color surfaceColor;
  final Color surfaceHigh;
  final Color ringColor;
  final Color brandColor;
  final Color accentColor;
  final Color outlineColor;
  final bool active;
  final bool hovered;
  final double activityRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 1.5;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // 1. 球体背景径向渐变
    final bgGrad = RadialGradient(
      center: const Alignment(-0.32, -0.35),
      radius: 1.05,
      colors: isDark
          ? [
              Color.alphaBlend(
                (active ? brandColor : outlineColor).withValues(alpha: 0.24),
                surfaceHigh,
              ),
              surfaceColor,
            ]
          : [
              Colors.white,
              Color.alphaBlend(
                (active ? brandColor : outlineColor).withValues(alpha: 0.08),
                surfaceHigh,
              ),
            ],
    );
    canvas.drawCircle(center, radius, Paint()..shader = bgGrad.createShader(rect));

    // 2. 底座细环
    canvas.drawCircle(
      center,
      radius - 1.2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = hovered ? 2.6 : 2.0
        ..color = outlineColor.withValues(alpha: hovered ? 0.90 : 0.50),
    );

    // 3. 在线时的动态梯度速率光环
    if (active && activityRatio > 0) {
      final arcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = hovered ? 3.2 : 2.6
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: -math.pi / 2,
          endAngle: math.pi * 1.5,
          colors: [brandColor, accentColor, ringColor, brandColor],
        ).createShader(rect);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius - 1.2),
        -math.pi / 2,
        math.pi * 2 * activityRatio,
        false,
        arcPaint,
      );
    }

    // 4. 顶部柔和玻璃高光弧
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius - 4),
      -math.pi * 0.82,
      math.pi * 0.64,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: isDark ? 0.14 : 0.65),
    );
  }

  @override
  bool shouldRepaint(_OrbRingPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.ringColor != ringColor ||
      oldDelegate.outlineColor != outlineColor ||
      oldDelegate.active != active ||
      oldDelegate.hovered != hovered ||
      (oldDelegate.activityRatio - activityRatio).abs() > 0.01;
}
