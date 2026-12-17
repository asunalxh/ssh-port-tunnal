import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'context_menu.dart';
import 'widgets.dart';

/// 悬浮窗形态枚举。
enum FloatingPanelMode {
  /// 极致小巧的迷你胶囊条。
  compact,

  /// 右键/快捷按钮展开的内置缩放与操作菜单（彻底避免小窗口裁剪系统菜单）。
  menu,

  /// 完整快捷控制面板（节点开关 + 活动端口速查）。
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

/// 悬浮窗 100% 基准逻辑尺寸。
const Size kFloatingCompactSize = Size(236, 46);
const Size kFloatingMenuSize = Size(236, 252);
const Size kFloatingExpandedSize = Size(296, 352);

/// 根据悬浮窗形态与缩放比例计算实际窗口尺寸。
Size floatingWindowSizeFor(FloatingPanelMode mode, double scale) {
  final base = switch (mode) {
    FloatingPanelMode.compact => kFloatingCompactSize,
    FloatingPanelMode.menu => kFloatingMenuSize,
    FloatingPanelMode.expanded => kFloatingExpandedSize,
  };
  final s = scale.clamp(0.75, 1.5);
  return Size((base.width * s).roundToDouble(), (base.height * s).roundToDouble());
}

/// 紧凑速率格式化，适配极小悬浮窗（如 `0B`、`12K`、`1.4M`）。
String _compactSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '0B';
  if (bytesPerSec < 1024) return '${bytesPerSec}B';
  final kb = bytesPerSec / 1024;
  if (kb < 100) return '${kb.toStringAsFixed(0)}K';
  if (kb < 1024) return '${kb.toStringAsFixed(0)}K';
  final mb = kb / 1024;
  if (mb < 10) return '${mb.toStringAsFixed(1)}M';
  if (mb < 1024) return '${mb.toStringAsFixed(0)}M';
  return '${(mb / 1024).toStringAsFixed(1)}G';
}

/// 极简美观的桌面置顶悬浮窗 HUD，支持缩放菜单、内置右键菜单与可展开节点/端口面板。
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

  void _setMode(FloatingPanelMode next) {
    if (_mode == next) return;
    setState(() => _mode = next);
    widget.onModeChanged(next);
  }

  void _toggleExpanded() {
    _setMode(
      _mode == FloatingPanelMode.expanded
          ? FloatingPanelMode.compact
          : FloatingPanelMode.expanded,
    );
  }

  void _toggleMenu() {
    _setMode(
      _mode == FloatingPanelMode.menu
          ? FloatingPanelMode.compact
          : FloatingPanelMode.menu,
    );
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
      FloatingPanelMode.compact => kFloatingCompactSize,
      FloatingPanelMode.menu => kFloatingMenuSize,
      FloatingPanelMode.expanded => kFloatingExpandedSize,
    };

    return Scaffold(
      backgroundColor: p.bg,
      body: FittedBox(
        fit: BoxFit.fill,
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: baseSize.width,
          height: baseSize.height,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onSecondaryTapDown: (d) {
              if (_mode == FloatingPanelMode.expanded) {
                _showExpandedContextMenu(context, d.globalPosition, controller);
              } else {
                _toggleMenu();
              }
            },
            child: Container(
              decoration: BoxDecoration(
                color: p.surface,
                border: Border.all(
                  color: anyOnline
                      ? p.brand.withValues(alpha: p.isDark ? 0.58 : 0.45)
                      : p.outlineStrong,
                  width: 1,
                ),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: anyOnline
                      ? [
                          p.surface,
                          Color.alphaBlend(
                            p.brand.withValues(alpha: p.isDark ? 0.14 : 0.06),
                            p.surface,
                          ),
                        ]
                      : [p.surface, p.surface],
                ),
              ),
              child: Column(
                children: [
                  _buildCompactBar(
                    context,
                    controller,
                    statusColor: statusColor,
                    anyOnline: anyOnline,
                    anyBusy: anyBusy,
                    online: online,
                    total: total,
                  ),
                  if (_mode == FloatingPanelMode.menu)
                    Expanded(child: _buildQuickMenuBody(context, controller)),
                  if (_mode == FloatingPanelMode.expanded)
                    Expanded(child: _buildExpandedBody(context, controller)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactBar(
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
      height: 44,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Row(
          children: [
            // 左/中部拖拽区（双击返回主界面，右键弹出内置菜单）
            Expanded(
              child: DragToMoveArea(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: widget.onRestoreMain,
                  child: Row(
                    children: [
                      StatusDot(
                        color: statusColor,
                        size: 8,
                        pulsing: anyOnline || anyBusy,
                      ),
                      const SizedBox(width: 4),
                      // 紧凑状态胶囊：在线/隧道
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: (anyOnline ? p.success : p.textDim)
                              .withValues(alpha: p.isDark ? 0.16 : 0.11),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          anyOnline
                              ? '$online/$total·${controller.activeTunnelCount}'
                              : (anyBusy ? '连…' : '0/$total'),
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            weight: AppWeight.bold,
                            color: anyOnline ? p.success : p.textDim,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // 实时上下行速率
                      Expanded(
                        child: ValueListenableBuilder<int>(
                          valueListenable: controller.globalTraffic,
                          builder: (context, _, __) => Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.arrow_upward_rounded,
                                    size: 9.5,
                                    color: p.brand,
                                  ),
                                  const SizedBox(width: 1.5),
                                  Expanded(
                                    child: Text(
                                      _compactSpeed(
                                        controller.totalBytesUpPerSec,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.monoStyle(
                                        fontSize: 9.5,
                                        color: p.text,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 1),
                              Row(
                                children: [
                                  Icon(
                                    Icons.arrow_downward_rounded,
                                    size: 9.5,
                                    color: p.accent,
                                  ),
                                  const SizedBox(width: 1.5),
                                  Expanded(
                                    child: Text(
                                      _compactSpeed(
                                        controller.totalBytesDownPerSec,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.monoStyle(
                                        fontSize: 9.5,
                                        color: p.textDim,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 右侧独立极简按钮（不参与拖拽手势，点击零延迟）
            _miniBtn(
              context,
              icon: _mode == FloatingPanelMode.menu
                  ? Icons.close_rounded
                  : Icons.tune_rounded,
              tooltip: '缩放与快捷菜单（也可右键）',
              color: _mode == FloatingPanelMode.menu ? p.brand : p.textDim,
              onTap: _toggleMenu,
            ),
            _miniBtn(
              context,
              icon: _mode == FloatingPanelMode.expanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              tooltip: _mode == FloatingPanelMode.expanded ? '收起悬浮条' : '展开节点/端口',
              onTap: _toggleExpanded,
            ),
            _miniBtn(
              context,
              icon: Icons.open_in_full_rounded,
              tooltip: '返回主界面',
              onTap: widget.onRestoreMain,
            ),
          ],
        ),
      ),
    );
  }

  /// 内置紧凑菜单（含缩放比例选择器与常用快捷操作）。
  Widget _buildQuickMenuBody(BuildContext context, AppController controller) {
    final p = context.palette;
    final currentScale = controller.floatingScale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.zoom_in_rounded, size: 13, color: p.textDim),
                  const SizedBox(width: 5),
                  Text(
                    '悬浮窗缩放',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: AppWeight.bold,
                      color: p.textDim,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  for (var i = 0; i < kFloatingScalePresets.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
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
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _menuRow(
                  context,
                  icon: Icons.dashboard_outlined,
                  label: '展开节点与端口面板',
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
                  icon: Icons.open_in_full_rounded,
                  label: '返回主界面',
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? p.brand.withValues(alpha: p.isDark ? 0.28 : 0.16)
              : p.surfaceHigh,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: selected ? p.brand : p.outline),
        ),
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
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(7),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
        child: Row(
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: fg),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpandedBody(BuildContext context, AppController controller) {
    final p = context.palette;
    final total = controller.sessions.length;
    return Column(
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 5),
          child: Row(
            children: [
              _tabPill(
                context,
                label: '节点 ($total)',
                selected: _tab == 0,
                onTap: () => setState(() => _tab = 0),
              ),
              const SizedBox(width: 5),
              _tabPill(
                context,
                label: '端口 (${controller.activeTunnelCount})',
                selected: _tab == 1,
                onTap: () => setState(() => _tab = 1),
              ),
              const Spacer(),
              _miniBtn(
                context,
                icon: controller.anyActive
                    ? Icons.power_settings_new_rounded
                    : Icons.bolt_rounded,
                tooltip: controller.anyActive ? '全部断开' : '全部连接',
                color: controller.anyActive ? p.danger : p.brand,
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
        Expanded(
          child: _tab == 0
              ? _buildNodesList(context, controller)
              : _buildActivePortsList(context, controller),
        ),
      ],
    );
  }

  Widget _buildNodesList(BuildContext context, AppController controller) {
    final p = context.palette;
    final sessions = controller.sessions;
    if (sessions.isEmpty) {
      return Center(
        child: Text(
          '暂无节点，双击顶部返回主界面新建',
          style: TextStyle(fontSize: 11.5, color: p.textDim),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(8, 3, 8, 8),
      itemCount: sessions.length,
      separatorBuilder: (_, __) => const SizedBox(height: 5),
      itemBuilder: (context, index) {
        final session = sessions[index];
        final color = linkStateColor(session.state, p);
        final active = session.isOnline || session.isBusy;
        return GestureDetector(
          onSecondaryTapDown: (d) =>
              _showNodeQuickMenu(context, d.globalPosition, session),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: p.surfaceHigh,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: session.isOnline
                    ? p.success.withValues(alpha: 0.32)
                    : p.outline,
              ),
            ),
            child: Row(
              children: [
                StatusDot(color: color, size: 7.5, pulsing: active),
                const SizedBox(width: 5),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        session.profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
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
                  scale: 0.70,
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
          style: TextStyle(fontSize: 11.5, color: p.textDim),
        ),
      );
    }
    return LanIpBuilder(
      builder: (context, lanIp) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(8, 3, 8, 8),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 5),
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
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => copyTextWithFeedback(context, addr),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: p.surfaceHigh,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.outline),
                ),
                child: Row(
                  children: [
                    Icon(
                      inferServiceIcon(t.remotePort, t.process),
                      size: 14,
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
                              fontSize: 11.5,
                              fontWeight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                          Text(
                            addr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 10.5,
                              color: p.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _miniBtn(
                      context,
                      icon: Icons.open_in_new_rounded,
                      tooltip: '浏览器打开',
                      color: p.accent,
                      onTap: () => openUrlInBrowser(context, url),
                    ),
                  ],
                ),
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
              : p.surfaceHigh,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: selected ? p.brand : p.outline),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: selected ? AppWeight.bold : AppWeight.regular,
            color: selected ? p.brand : p.textDim,
          ),
        ),
      ),
    );
  }

  Widget _miniBtn(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    Color? color,
  }) {
    final p = context.palette;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: SizedBox(
          width: 22,
          height: 24,
          child: Icon(
            icon,
            size: 14,
            color: onTap == null
                ? p.textDim.withValues(alpha: 0.35)
                : (color ?? p.textDim),
          ),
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
        label: '收起为迷你悬浮条',
        icon: Icons.unfold_less_rounded,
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
