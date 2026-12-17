import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'context_menu.dart';
import 'widgets.dart';

/// 悬浮窗尺寸常量（预留充足边距以兼容 125% / 150% DPI 缩放，绝不溢出）。
const Size kFloatingCompactSize = Size(312, 72);
const Size kFloatingExpandedSize = Size(340, 412);

/// 桌面悬浮窗 HUD：常驻屏幕顶层，实时监控流量与在线状态，
/// 支持一键展开快捷控制节点与复制/打开活动端口，以及完整右键菜单。
class FloatingOverlayView extends StatefulWidget {
  const FloatingOverlayView({
    super.key,
    required this.onRestoreMain,
    required this.onExpandedChanged,
    required this.onHideToTray,
    required this.onExit,
  });

  final VoidCallback onRestoreMain;
  final ValueChanged<bool> onExpandedChanged;
  final VoidCallback onHideToTray;
  final VoidCallback onExit;

  @override
  State<FloatingOverlayView> createState() => _FloatingOverlayViewState();
}

class _FloatingOverlayViewState extends State<FloatingOverlayView> {
  bool _expanded = false;
  int _tab = 0; // 0 = 节点, 1 = 活动端口

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged(next);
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

    return Scaffold(
      backgroundColor: p.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (details) => _showFloatingMenu(
          context,
          details.globalPosition,
          controller,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: p.surface,
            border: Border.all(
              color: anyOnline
                  ? p.brand.withValues(alpha: p.isDark ? 0.55 : 0.45)
                  : p.outlineStrong,
              width: 1.2,
            ),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: anyOnline
                  ? [
                      p.surface,
                      Color.alphaBlend(
                        p.brand.withValues(alpha: p.isDark ? 0.12 : 0.06),
                        p.surface,
                      ),
                    ]
                  : [p.surface, p.surface],
            ),
          ),
          child: Column(
            children: [
              // 顶部迷你 HUD 条：左/中部支持拖拽移动与双击还原，右侧按钮独立响应无手势冲突
              SizedBox(
                height: 64,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: DragToMoveArea(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onDoubleTap: widget.onRestoreMain,
                            child: Row(
                              children: [
                                StatusDot(
                                  color: statusColor,
                                  size: 10,
                                  pulsing: anyOnline || anyBusy,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            anyOnline
                                                ? '在线 $online/$total'
                                                : (anyBusy
                                                    ? '连接中…'
                                                    : '未连接 ($total)'),
                                            style: AppTheme.monoStyle(
                                              fontSize: 12.5,
                                              weight: AppWeight.bold,
                                              color: p.text,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: p.accent
                                                  .withValues(alpha: 0.14),
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                            ),
                                            child: Text(
                                              '${controller.activeTunnelCount} 隧道',
                                              style: AppTheme.monoStyle(
                                                fontSize: 10,
                                                weight: AppWeight.bold,
                                                color: p.accent,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      ValueListenableBuilder<int>(
                                        valueListenable:
                                            controller.globalTraffic,
                                        builder: (context, _, __) => Row(
                                          children: [
                                            Icon(
                                              Icons.arrow_upward_rounded,
                                              size: 11,
                                              color: p.brand,
                                            ),
                                            const SizedBox(width: 2),
                                            Text(
                                              formatSpeed(
                                                controller.totalBytesUpPerSec,
                                              ),
                                              style: AppTheme.monoStyle(
                                                fontSize: 11,
                                                color: p.textDim,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Icon(
                                              Icons.arrow_downward_rounded,
                                              size: 11,
                                              color: p.accent,
                                            ),
                                            const SizedBox(width: 2),
                                            Expanded(
                                              child: Text(
                                                formatSpeed(
                                                  controller
                                                      .totalBytesDownPerSec,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: AppTheme.monoStyle(
                                                  fontSize: 11,
                                                  color: p.textDim,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _miniBtn(
                        context,
                        icon: _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        tooltip: _expanded ? '收起悬浮面板' : '展开快捷面板',
                        onTap: _toggleExpanded,
                      ),
                      const SizedBox(width: 2),
                      _miniBtn(
                        context,
                        icon: Icons.open_in_full_rounded,
                        tooltip: '返回主界面',
                        onTap: widget.onRestoreMain,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded) ...[
                const Divider(),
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
            ],
          ),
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
          '暂无 SSH 节点，双击顶部返回主界面新建',
          style: TextStyle(fontSize: 12, color: p.textDim),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      itemCount: sessions.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final session = sessions[index];
        final color = linkStateColor(session.state, p);
        final active = session.isOnline || session.isBusy;
        return GestureDetector(
          onSecondaryTapDown: (d) => _showNodeQuickMenu(
            context,
            d.globalPosition,
            session,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: p.surfaceHigh,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: session.isOnline
                    ? p.success.withValues(alpha: 0.32)
                    : p.outline,
              ),
            ),
            child: Row(
              children: [
                StatusDot(color: color, size: 8, pulsing: active),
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
                          fontSize: 10.5,
                          color: session.isOnline ? p.textDim : color,
                        ),
                      ),
                    ],
                  ),
                ),
                Transform.scale(
                  scale: 0.74,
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
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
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
                  label: '复制地址 $addr',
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
              borderRadius: BorderRadius.circular(11),
              onTap: () => copyTextWithFeedback(context, addr),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: p.surfaceHigh,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: p.outline),
                ),
                child: Row(
                  children: [
                    Icon(
                      inferServiceIcon(t.remotePort, t.process),
                      size: 15,
                      color: p.success,
                    ),
                    const SizedBox(width: 8),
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
                            addr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: p.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _miniBtn(
                      context,
                      icon: Icons.copy_rounded,
                      tooltip: '复制地址',
                      onTap: () => copyTextWithFeedback(context, addr),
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
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
              : p.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? p.brand : p.outline),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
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
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 16,
            color: onTap == null
                ? p.textDim.withValues(alpha: 0.35)
                : (color ?? p.textDim),
          ),
        ),
      ),
    );
  }

  void _showFloatingMenu(
    BuildContext context,
    Offset pos,
    AppController controller,
  ) {
    showAppContextMenu(context, pos, [
      ContextMenuAction(
        label: _expanded ? '收起为迷你悬浮条' : '展开快捷控制面板',
        icon: _expanded ? Icons.unfold_less_rounded : Icons.unfold_more_rounded,
        onTap: _toggleExpanded,
      ),
      ContextMenuAction(
        label: '返回主界面',
        icon: Icons.open_in_full_rounded,
        highlight: true,
        onTap: widget.onRestoreMain,
      ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '全部连接',
        icon: Icons.bolt_rounded,
        enabled: controller.sessions.isNotEmpty,
        onTap: controller.connectAll,
      ),
      ContextMenuAction(
        label: '全部断开',
        icon: Icons.power_settings_new_rounded,
        enabled: controller.anyActive,
        onTap: controller.disconnectAll,
      ),
      ContextMenuAction(
        label: '全部重新扫描',
        icon: Icons.refresh_rounded,
        enabled: controller.onlineCount > 0,
        onTap: controller.rescanAllOnline,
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
