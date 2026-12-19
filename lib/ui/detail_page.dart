import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/autostart.dart';
import '../core/net_info.dart';
import '../core/port_mapping.dart';
import '../core/ssh_session.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'context_menu.dart';
import 'logs_sheet.dart';
import 'port_mapping_dialog.dart';
import 'widgets.dart';

/// 独立详情页（用于窄屏 / 移动端路由跳转）。
class DetailPage extends StatelessWidget {
  const DetailPage({
    super.key,
    required this.session,
    required this.onEdit,
    required this.onDelete,
    this.onDuplicate,
  });

  final SshSession session;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onDuplicate;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final profile = session.profile;
        return Scaffold(
          appBar: AppBar(
            title: Text(profile.name),
            actions: [
              IconButton(
                tooltip: '诊断日志',
                onPressed: () => LogsSheet.show(context, session),
                icon: const Icon(Icons.terminal_rounded, size: 20),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (value) {
                  if (value == 'edit') onEdit();
                  if (value == 'duplicate') onDuplicate?.call();
                  if (value == 'ssh') {
                    copyTextWithFeedback(context, buildSshCommand(profile));
                  }
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'edit', child: Text('编辑连接')),
                  const PopupMenuItem(value: 'ssh', child: Text('复制 SSH 命令')),
                  if (onDuplicate != null)
                    const PopupMenuItem(value: 'duplicate', child: Text('复制连接')),
                  const PopupMenuItem(value: 'delete', child: Text('删除连接')),
                ],
              ),
            ],
          ),
          body: DetailPane(
            session: session,
            onEdit: onEdit,
            onDelete: onDelete,
            onDuplicate: onDuplicate,
            embedded: false,
          ),
        );
      },
    );
  }
}

enum _PortFilter { all, active, enabled, pinned, manual, error }

/// 可复用的节点详情控制台（宽屏右侧嵌入，窄屏由 [DetailPage] 包裹）。
///
/// 全程采用无闪烁设计：
/// - `isOnline` 在扫描端口阶段保持 true，避免 Header 渐变和指标卡来回闪动；
/// - 局域网 IP 走响应式 [LanIpBuilder]，刷新时保留旧值不闪空；
/// - 流量波形与状态栏采用稳定占位，连接瞬间零跳动。
class DetailPane extends StatefulWidget {
  const DetailPane({
    super.key,
    required this.session,
    required this.onEdit,
    required this.onDelete,
    this.onDuplicate,
    this.embedded = true,
  });

  final SshSession session;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onDuplicate;
  final bool embedded;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  _PortFilter _filter = _PortFilter.all;
  bool _localCompactFallback = false;
  bool _showQuickAdd = false;

  @override
  void didUpdateWidget(DetailPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.profile.id != widget.session.profile.id) {
      _search.clear();
      _query = '';
      _filter = _PortFilter.all;
      _showQuickAdd = false;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  AppController? _maybeController(BuildContext context) {
    try {
      return context.watch<AppController>();
    } catch (_) {
      return null;
    }
  }

  List<TunnelRuntime> _visibleTunnels(SshSession session) {
    final q = _query.trim().toLowerCase();
    final list = session.tunnels.where((t) {
      switch (_filter) {
        case _PortFilter.active:
          if (!t.active) return false;
        case _PortFilter.enabled:
          if (!t.enabled) return false;
        case _PortFilter.pinned:
          if (!t.pinned) return false;
        case _PortFilter.manual:
          if (!t.manual) return false;
        case _PortFilter.error:
          if (t.error == null) return false;
        case _PortFilter.all:
          break;
      }
      if (q.isEmpty) return true;
      return '${t.remotePort}'.contains(q) ||
          '${t.localPort}'.contains(q) ||
          (t.process?.toLowerCase().contains(q) ?? false) ||
          (t.alias?.toLowerCase().contains(q) ?? false) ||
          t.remoteHost.toLowerCase().contains(q);
    }).toList();

    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return a.remotePort.compareTo(b.remotePort);
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _maybeController(context);
    final compactView = controller?.compactPortView ?? _localCompactFallback;
    final session = widget.session;

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final filtered = _visibleTunnels(session);
        return ListView(
          padding: EdgeInsets.fromLTRB(
            widget.embedded ? 22 : 16,
            widget.embedded ? 16 : 6,
            widget.embedded ? 22 : 16,
            36,
          ),
          children: [
            _header(context, session, controller),
            const SizedBox(height: 12),
            _telemetry(context, session),
            const SizedBox(height: 20),
            _sectionTitle(context, session, controller, compactView),
            if (_showQuickAdd) ...[
              const SizedBox(height: 10),
              QuickAddMappingBar(
                session: session,
                allSessions: controller?.sessions ?? <SshSession>[session],
                onOpenFullDialog: () =>
                    _openQuickAddDialog(context, session, controller),
                onClose: () => setState(() => _showQuickAdd = false),
              ),
            ],
            if (session.tunnels.length >= 3 ||
                _query.isNotEmpty ||
                _filter != _PortFilter.all) ...[
              const SizedBox(height: 10),
              _filterBar(context, session),
            ],
            const SizedBox(height: 12),
            ..._tunnelList(context, session, controller, filtered, compactView),
          ],
        );
      },
    );
  }

  Widget _header(
    BuildContext context,
    SshSession session,
    AppController? controller,
  ) {
    final p = context.palette;
    final profile = session.profile;
    final connected = session.isOnline || session.isBusy;
    final color = linkStateColor(session.state, p);
    final lanEnabled = !isLoopbackBind(profile.localBindAddress);

    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: session.isOnline
              ? p.success.withValues(alpha: p.isDark ? 0.42 : 0.36)
              : session.state == LinkState.error
                  ? p.danger.withValues(alpha: 0.45)
                  : p.outline,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                GradientAvatar(
                  label: profile.name,
                  seed: profile.id,
                  heroTag: widget.embedded ? null : 'avatar-${profile.id}',
                  size: 46,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              profile.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: AppWeight.bold,
                                color: p.text,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          StatusDot(
                            color: color,
                            size: 9.5,
                            pulsing: session.isBusy ||
                                session.state == LinkState.retrying,
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      TactileSurface(
                        radius: 6,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1.5,
                        ),
                        onTap: () => copyTextWithFeedback(
                          context,
                          buildSshCommand(profile),
                          message: '已复制 SSH 登录命令',
                        ),
                        child: Text(
                          '${profile.username}@${profile.host}:${profile.port}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.monoStyle(
                            fontSize: 12,
                            color: p.textDim,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (widget.embedded) ...[
                const SizedBox(width: 8),
                if (isDesktop && controller != null)
                  _iconBtn(
                    context,
                    icon: Icons.picture_in_picture_alt_rounded,
                    tooltip: '切换为桌面悬浮窗',
                    onTap: () => controller.setFloatingMode(true),
                  ),
                const SizedBox(width: 4),
                _iconBtn(
                  context,
                  icon: Icons.terminal_rounded,
                  tooltip: '查看诊断日志',
                  onTap: () => LogsSheet.show(context, session),
                ),
                const SizedBox(width: 4),
                _iconBtn(
                  context,
                  icon: Icons.edit_outlined,
                  tooltip: '编辑连接',
                  onTap: widget.onEdit,
                ),
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: p.textDim,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'ssh':
                        copyTextWithFeedback(
                          context,
                          buildSshCommand(profile),
                          message: '已复制 SSH 登录命令',
                        );
                      case 'duplicate':
                        widget.onDuplicate?.call();
                      case 'delete':
                        widget.onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'ssh', child: Text('复制 SSH 命令')),
                    if (widget.onDuplicate != null)
                      const PopupMenuItem(
                        value: 'duplicate',
                        child: Text('复制节点配置'),
                      ),
                    const PopupMenuItem(value: 'delete', child: Text('删除连接')),
                  ],
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          // 第二行：主控操作栏 + 稳定元信息（任意窗口宽度下均宽敞不拥挤）
          Row(
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor:
                      connected ? p.danger.withValues(alpha: 0.14) : p.brand,
                  foregroundColor: connected ? p.danger : Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                ),
                onPressed: () {
                  if (connected) {
                    session.disconnect();
                  } else {
                    session.connect();
                  }
                },
                icon: Icon(
                  connected ? Icons.link_off_rounded : Icons.bolt_rounded,
                  size: 17,
                ),
                label: Text(connected ? '断开' : '连接'),
              ),
              const SizedBox(width: 8),
              _iconBtn(
                context,
                icon: Icons.refresh_rounded,
                tooltip: '重新扫描端口 (Ctrl+R)',
                spinning: session.isBusy,
                onTap:
                    session.state == LinkState.online ? session.rescan : null,
              ),
              const SizedBox(width: 6),
              _iconBtn(
                context,
                icon: Icons.add_link_rounded,
                tooltip: '快速添加自定义端口映射 (Ctrl+Shift+A)',
                onTap: () => _openQuickAddDialog(context, session, controller),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    InfoBadge(
                      label: linkStateLabel(session.state),
                      color: color,
                    ),
                    InfoBadge(
                      label: profile.authMode == AuthMode.key ? '私钥' : '密码',
                      icon: profile.authMode == AuthMode.key
                          ? Icons.key_rounded
                          : Icons.password_rounded,
                      color: p.textDim,
                    ),
                    if (lanEnabled)
                      LanIpBuilder(
                        builder: (context, ip) => InfoBadge(
                          label: ip == null ? '局域网已开' : 'LAN $ip',
                          icon: Icons.lan_outlined,
                          color: p.accent,
                          onTap: ip == null
                              ? null
                              : () => copyTextWithFeedback(
                                    context,
                                    ip,
                                    message: '已复制本机局域网 IP：$ip',
                                  ),
                        ),
                      ),
                    if (profile.autoScanIntervalSeconds > 0)
                      InfoBadge(
                        label: '${profile.autoScanIntervalSeconds}s 扫描',
                        icon: Icons.autorenew_rounded,
                        color: p.brand,
                      ),
                    ValueListenableBuilder<int>(
                      valueListenable: session.traffic,
                      builder: (context, _, __) {
                        final rtt = session.rttMs;
                        final since = session.connectedAt;
                        if (!session.isOnline) return const SizedBox.shrink();
                        return Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            if (rtt != null)
                              InfoBadge(
                                label: '${rtt}ms',
                                icon: Icons.speed_rounded,
                                color: rttColor(rtt, p),
                              ),
                            if (since != null)
                              InfoBadge(
                                label: formatUptime(since),
                                icon: Icons.schedule_rounded,
                                color: p.success,
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (session.message != null ||
              session.lastScanAt != null ||
              session.hostKeyRejected) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    session.message ??
                        (session.isScanning ? '正在扫描远端监听端口…' : '隧道运行正常'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: session.state == LinkState.error
                          ? p.danger
                          : (session.message != null ? color : p.textDim),
                    ),
                  ),
                ),
                if (session.lastScanAt != null)
                  Text(
                    '上次扫描 ${formatRelativeTime(session.lastScanAt!)}',
                    style: TextStyle(fontSize: 11.5, color: p.textDim),
                  ),
              ],
            ),
          ],
          if (session.hostKeyRejected)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: session.retrustHostKey,
                  icon: const Icon(Icons.shield_outlined, size: 17),
                  label: const Text('重新信任主机并连接'),
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }

  Widget _telemetry(BuildContext context, SshSession session) {
    final p = context.palette;
    return ValueListenableBuilder<int>(
      valueListenable: session.traffic,
      builder: (context, _, __) {
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: p.outline),
          ),
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 480;
                  final pills = [
                    StatPill(
                      label: '转发中',
                      value:
                          '${session.activeTunnels}/${session.tunnels.length}',
                      subtitle: '${session.activeConnections} 活跃连接',
                      icon: Icons.hub_rounded,
                      color: session.activeTunnels > 0 ? p.success : p.textDim,
                      compact: compact,
                    ),
                    StatPill(
                      label: '上传速率',
                      value: formatSpeed(session.bytesUpPerSec),
                      subtitle: '累计 ${formatBytes(session.bytesUp)}',
                      icon: Icons.arrow_upward_rounded,
                      color: p.brand,
                      compact: compact,
                    ),
                    StatPill(
                      label: '下载速率',
                      value: formatSpeed(session.bytesDownPerSec),
                      subtitle: '累计 ${formatBytes(session.bytesDown)}',
                      icon: Icons.arrow_downward_rounded,
                      color: p.accent,
                      compact: compact,
                    ),
                  ];
                  return Row(
                    children: [
                      for (var i = 0; i < pills.length; i++) ...[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(child: pills[i]),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 10),
              // 始终保留稳定高度的波形区，避免连接/断开时整个页面上下跳动。
              TrafficSparkline(
                samples: session.trafficHistory,
                revision: session.traffic.value,
                height: 40,
                showPeak: true,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _iconBtn(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool spinning = false,
  }) {
    final p = context.palette;
    return TactileIconButton(
      icon: icon,
      tooltip: tooltip,
      onTap: onTap,
      size: 36,
      iconSize: 18,
      radius: 11,
      color: p.text,
      backgroundColor: p.surfaceHigh,
      borderColor: p.outline,
      spinning: spinning,
    );
  }

  Widget _sectionTitle(
    BuildContext context,
    SshSession session,
    AppController? controller,
    bool compactView,
  ) {
    final p = context.palette;
    final allEnabled =
        session.tunnels.isNotEmpty && session.tunnels.every((t) => t.enabled);
    final activeList = session.tunnels.where((t) => t.active).toList();

    return Row(
      children: [
        Text(
          '转发端口',
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: AppWeight.bold,
            color: p.text,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          session.tunnels.isEmpty ? '等待扫描' : '${session.tunnels.length} 个监听',
          style: TextStyle(fontSize: 12, color: p.textDim),
        ),
        const Spacer(),
        TactileSurface(
          radius: 9,
          color: _showQuickAdd
              ? p.brand.withValues(alpha: p.isDark ? 0.26 : 0.16)
              : p.brand.withValues(alpha: p.isDark ? 0.14 : 0.09),
          borderColor: p.brand.withValues(alpha: _showQuickAdd ? 0.72 : 0.36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          onTap: () => setState(() => _showQuickAdd = !_showQuickAdd),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _showQuickAdd ? Icons.expand_less_rounded : Icons.add_rounded,
                size: 15,
                color: p.brand,
              ),
              const SizedBox(width: 4),
              Text(
                '快速映射',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: AppWeight.bold,
                  color: p.brand,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        if (activeList.isNotEmpty)
          TactileIconButton(
            icon: Icons.copy_all_rounded,
            tooltip: '复制全部活动端口地址',
            size: 32,
            iconSize: 18,
            radius: 9,
            color: p.textDim,
            onTap: () {
              final lanEnabled =
                  !isLoopbackBind(session.profile.localBindAddress);
              final host = lanEnabled
                  ? (lanIpv4Notifier.value ?? '0.0.0.0')
                  : '127.0.0.1';
              final lines = activeList.map((t) {
                final name = t.alias ?? t.process ?? 'port-${t.remotePort}';
                return '$name: $host:${t.localPort}';
              }).join('\n');
              copyTextWithFeedback(
                context,
                lines,
                message: '已复制 ${activeList.length} 个活动端口地址',
              );
            },
          ),
        if (session.tunnels.isNotEmpty) ...[
          const SizedBox(width: 4),
          TactileIconButton(
            icon: compactView
                ? Icons.grid_view_rounded
                : Icons.view_list_rounded,
            tooltip: compactView ? '切换为卡片网格视图' : '切换为紧凑列表视图',
            size: 32,
            iconSize: 18,
            radius: 9,
            color: p.textDim,
            onTap: () {
              if (controller != null) {
                controller.setCompactPortView(!compactView);
              } else {
                setState(() => _localCompactFallback = !_localCompactFallback);
              }
            },
          ),
        ],
        if (session.tunnels.isNotEmpty)
          TextButton(
            onPressed: () => session.setAllEnabled(!allEnabled),
            child: Text(allEnabled ? '全部关闭' : '全部开启'),
          ),
      ],
    );
  }

  Widget _filterBar(BuildContext context, SshSession session) {
    final p = context.palette;
    final pinnedCount = session.tunnels.where((t) => t.pinned).length;
    final manualCount = session.tunnels.where((t) => t.manual).length;
    final errorCount = session.errorTunnels;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v),
          style: TextStyle(fontSize: 13, color: p.text),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            hintText: '搜索端口号、进程名或备注…',
            prefixIcon: Icon(Icons.search_rounded, size: 18, color: p.textDim),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _chip('全部', _PortFilter.all),
            _chip('运行中', _PortFilter.active),
            _chip('已开启', _PortFilter.enabled),
            if (pinnedCount > 0) _chip('置顶 ($pinnedCount)', _PortFilter.pinned),
            if (manualCount > 0) _chip('手动 ($manualCount)', _PortFilter.manual),
            if (errorCount > 0)
              _chip('异常 ($errorCount)', _PortFilter.error, danger: true),
          ],
        ),
      ],
    );
  }

  Widget _chip(String label, _PortFilter value, {bool danger = false}) {
    final p = context.palette;
    final selected = _filter == value;
    final tint = danger ? p.danger : p.brand;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: selected ? AppWeight.bold : AppWeight.regular,
        color: selected ? tint : p.textDim,
      ),
      selectedColor: tint.withValues(alpha: p.isDark ? 0.22 : 0.13),
      backgroundColor: p.surfaceHigh,
      side: BorderSide(color: selected ? tint : p.outline),
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  List<Widget> _tunnelList(
    BuildContext context,
    SshSession session,
    AppController? controller,
    List<TunnelRuntime> filtered,
    bool compactView,
  ) {
    final p = context.palette;
    if (session.tunnels.isEmpty) {
      return [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: p.outline),
          ),
          child: Column(
            children: [
              Icon(
                session.isOnline
                    ? Icons.search_off_rounded
                    : Icons.wifi_tethering_off_rounded,
                color: p.textDim,
                size: 30,
              ),
              const SizedBox(height: 10),
              Text(
                session.isOnline ? '被穿透端未发现监听端口' : '连接后自动扫描端口',
                style: TextStyle(color: p.textDim, fontSize: 13),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () =>
                    _openQuickAddDialog(context, session, controller),
                icon: const Icon(Icons.add_link_rounded, size: 17),
                label: const Text('快速添加自定义映射'),
              ),
            ],
          ),
        ),
      ];
    }

    if (filtered.isEmpty) {
      return [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 28),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.outline),
          ),
          child: Text(
            '没有匹配当前筛选条件的端口',
            style: TextStyle(fontSize: 13, color: p.textDim),
          ),
        ),
      ];
    }

    if (compactView) {
      return [
        Material(
          color: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: p.outline),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < filtered.length; i++) ...[
                if (i > 0) const Divider(),
                TunnelTile(
                  key: ValueKey('row-${filtered[i].remotePort}'),
                  tunnel: filtered[i],
                  session: session,
                  controller: controller,
                  compactRow: true,
                ),
              ],
            ],
          ),
        ),
      ];
    }

    return [
      LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          const minTileWidth = 305.0;
          final maxWidth = constraints.maxWidth;
          var columns =
              ((maxWidth + spacing) / (minTileWidth + spacing)).floor();
          if (columns < 1) columns = 1;
          if (columns > 3) columns = 3;
          final tileWidth =
              (maxWidth - spacing * (columns - 1)) / columns - 0.01;
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final tunnel in filtered)
                SizedBox(
                  width: tileWidth,
                  child: TunnelTile(
                    key: ValueKey('card-${tunnel.remotePort}'),
                    tunnel: tunnel,
                    session: session,
                    controller: controller,
                  ),
                ),
            ],
          );
        },
      ),
    ];
  }

  Future<void> _openQuickAddDialog(
    BuildContext context,
    SshSession session,
    AppController? controller,
  ) async {
    await showQuickAddMappingDialog(
      context,
      initialSession: session,
      allSessions: controller?.sessions ?? <SshSession>[session],
    );
  }
}

/// 单个转发端口组件：支持卡片模式、紧凑行模式、以及完整右键快捷菜单。
class TunnelTile extends StatefulWidget {
  const TunnelTile({
    super.key,
    required this.tunnel,
    required this.session,
    this.controller,
    this.compactRow = false,
    this.showServerBadge = false,
  });

  final TunnelRuntime tunnel;
  final SshSession session;
  final AppController? controller;
  final bool compactRow;
  final bool showServerBadge;

  @override
  State<TunnelTile> createState() => _TunnelTileState();
}

class _TunnelTileState extends State<TunnelTile> {
  bool _hovered = false;

  TunnelRuntime get tunnel => widget.tunnel;
  SshSession get session => widget.session;

  bool get _lanEnabled => !isLoopbackBind(session.profile.localBindAddress);

  String _address([String? lanIp]) =>
      '${_lanEnabled ? (lanIp ?? '0.0.0.0') : '127.0.0.1'}:${tunnel.localPort}';

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => _showContextMenu(context, d.globalPosition),
      child: widget.compactRow ? _buildCompactRow(context) : _buildCard(context),
    );
  }

  Widget _buildCompactRow(BuildContext context) {
    final p = context.palette;
    final active = tunnel.active;
    final lanEnabled = _lanEnabled;
    final accent = tunnel.error != null
        ? p.danger
        : active
            ? p.success
            : p.textDim;
    final titleText = (tunnel.alias != null && tunnel.alias!.isNotEmpty)
        ? tunnel.alias!
        : (tunnel.process ?? 'TCP 端口');

    return LayoutBuilder(
      builder: (context, constraints) {
        final showTrafficCol = constraints.maxWidth >= 500;
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Material(
            color: _hovered
                ? p.surfaceHigh.withValues(alpha: 0.72)
                : p.surface,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    inferServiceIcon(tunnel.remotePort, tunnel.process),
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 52,
                    child: Text(
                      ':${tunnel.remotePort}',
                      style: AppTheme.monoStyle(
                        fontSize: 12.5,
                        weight: AppWeight.bold,
                        color: accent,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Row(
                      children: [
                        if (tunnel.pinned) ...[
                          Icon(
                            Icons.push_pin_rounded,
                            size: 11.5,
                            color: p.warning,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            titleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                        ),
                        if (widget.showServerBadge) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: p.surfaceHigh,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(color: p.outline),
                            ),
                            child: Text(
                              session.profile.name,
                              style: TextStyle(fontSize: 10, color: p.textDim),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: TactileSurface(
                      radius: 6,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      onTap: active
                          ? () => _copyLocal(context)
                          : () => _editLocalPort(context),
                      onLongPress: () => _editLocalPort(context),
                      child: LanIpBuilder(
                        builder: (context, lanIp) => Row(
                          children: [
                            if (lanEnabled) ...[
                              Icon(
                                Icons.lan_outlined,
                                size: 12,
                                color: p.accent,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(
                                _address(lanIp),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.monoStyle(
                                  fontSize: 12,
                                  weight: AppWeight.bold,
                                  color: tunnel.hasCustomLocalPort
                                      ? p.brand
                                      : (active ? p.text : p.textDim),
                                ),
                              ),
                            ),
                            if (tunnel.hasCustomLocalPort) ...[
                              const SizedBox(width: 4),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 0.5,
                                ),
                                decoration: BoxDecoration(
                                  color: p.brand.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '自定义',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: AppWeight.bold,
                                    color: p.brand,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (showTrafficCol) ...[
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 98,
                      child: ValueListenableBuilder<int>(
                        valueListenable: session.traffic,
                        builder: (context, _, __) {
                          final hasRate = tunnel.bytesUpPerSec > 0 ||
                              tunnel.bytesDownPerSec > 0;
                          final txt = tunnel.error != null
                              ? '异常'
                              : active
                                  ? (hasRate
                                      ? '↓${formatSpeed(tunnel.bytesDownPerSec)}'
                                      : '${tunnel.connections} 连接')
                                  : (tunnel.enabled ? '待启动' : '已关闭');
                          return Text(
                            txt,
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: tunnel.error != null
                                  ? p.danger
                                  : (hasRate ? p.accent : p.textDim),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  TactileIconButton(
                    icon: Icons.swap_horiz_rounded,
                    tooltip: '自定义本地端口（当前 :${tunnel.localPort}）',
                    size: 28,
                    iconSize: 16,
                    radius: 8,
                    color: tunnel.hasCustomLocalPort ? p.brand : p.textDim,
                    onTap: () => _editLocalPort(context),
                  ),
                  const SizedBox(width: 2),
                  TactileIconButton(
                    icon: Icons.open_in_new_rounded,
                    tooltip: '在浏览器打开',
                    size: 28,
                    iconSize: 15.5,
                    radius: 8,
                    color: p.accent,
                    onTap: active ? () => _openInBrowser(context) : null,
                  ),
                  const SizedBox(width: 2),
                  TactileIconButton(
                    icon: Icons.tune_rounded,
                    tooltip: '编辑端口与备注',
                    size: 28,
                    iconSize: 15.5,
                    radius: 8,
                    color: p.textDim,
                    onTap: () => _editRule(context),
                  ),
                  Transform.scale(
                    scale: 0.80,
                    child: Switch(
                      value: tunnel.enabled,
                      onChanged: (value) =>
                          session.togglePort(tunnel.remotePort, value),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCard(BuildContext context) {
    final p = context.palette;
    final active = tunnel.active;
    final lanEnabled = _lanEnabled;
    final accent = tunnel.error != null
        ? p.danger
        : active
            ? p.success
            : p.textDim;
    final titleText = (tunnel.alias != null && tunnel.alias!.isNotEmpty)
        ? tunnel.alias!
        : (tunnel.process ?? 'TCP 端口');
    final hasCustomRemoteHost =
        tunnel.remoteHost.isNotEmpty && tunnel.remoteHost != '127.0.0.1';

    return RepaintBoundary(
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          color: _hovered
              ? Color.alphaBlend(
                  p.brand.withValues(alpha: p.isDark ? 0.05 : 0.025),
                  p.surface,
                )
              : p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: tunnel.error != null
                  ? p.danger.withValues(alpha: 0.48)
                  : active
                      ? p.success.withValues(alpha: _hovered ? 0.62 : 0.36)
                      : (_hovered ? p.outlineStrong : p.outline),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 60,
                      padding: const EdgeInsets.symmetric(
                        vertical: 7,
                        horizontal: 5,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? p.success.withValues(alpha: p.isDark ? 0.14 : 0.10)
                            : p.surfaceHigh,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: active
                              ? p.success.withValues(alpha: 0.32)
                              : p.outline,
                        ),
                      ),
                      child: Column(
                        children: [
                          Icon(
                            inferServiceIcon(tunnel.remotePort, tunnel.process),
                            size: 13,
                            color: accent,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${tunnel.remotePort}',
                            style: AppTheme.monoStyle(
                              fontSize: 13.5,
                              weight: AppWeight.bold,
                              color: accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (tunnel.pinned) ...[
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 12,
                                  color: p.warning,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Flexible(
                                child: Text(
                                  titleText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: AppWeight.bold,
                                    color: p.text,
                                  ),
                                ),
                              ),
                              if (widget.showServerBadge) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.surfaceHigh,
                                    borderRadius: BorderRadius.circular(5),
                                    border: Border.all(color: p.outline),
                                  ),
                                  child: Text(
                                    session.profile.name,
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      color: p.textDim,
                                    ),
                                  ),
                                ),
                              ],
                              if (tunnel.manual) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.brand.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    '手动',
                                    style: TextStyle(fontSize: 9.5, color: p.brand),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          TactileSurface(
                            radius: 6,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1.5,
                            ),
                            onTap: active
                                ? () => _copyLocal(context)
                                : () => _editLocalPort(context),
                            onLongPress: () => _editLocalPort(context),
                            child: LanIpBuilder(
                              builder: (context, lanIp) => Row(
                                children: [
                                  Icon(
                                    lanEnabled
                                        ? Icons.lan_outlined
                                        : Icons.arrow_forward_rounded,
                                    size: 12.5,
                                    color: tunnel.hasCustomLocalPort
                                        ? p.brand
                                        : (lanEnabled ? p.accent : p.textDim),
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      _address(lanIp),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.monoStyle(
                                        fontSize: 12.5,
                                        weight: AppWeight.bold,
                                        color: tunnel.hasCustomLocalPort
                                            ? p.brand
                                            : (active ? p.text : p.textDim),
                                      ),
                                    ),
                                  ),
                                  if (active) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.copy_rounded,
                                      size: 11.5,
                                      color: p.textDim.withValues(alpha: 0.7),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    TactileIconButton(
                      icon: Icons.swap_horiz_rounded,
                      tooltip: '自定义本地端口（当前 :${tunnel.localPort}）',
                      size: 28,
                      iconSize: 16,
                      radius: 8,
                      color: tunnel.hasCustomLocalPort ? p.brand : p.textDim,
                      onTap: () => _editLocalPort(context),
                    ),
                    const SizedBox(width: 2),
                    TactileIconButton(
                      icon: Icons.open_in_new_rounded,
                      tooltip:
                          '在浏览器打开 ${browserSchemeForPort(tunnel.remotePort)}://127.0.0.1:${tunnel.localPort}',
                      size: 28,
                      iconSize: 16,
                      radius: 8,
                      color: p.accent,
                      onTap: active ? () => _openInBrowser(context) : null,
                    ),
                    const SizedBox(width: 2),
                    TactileIconButton(
                      icon: Icons.tune_rounded,
                      tooltip: '编辑本地端口与备注',
                      size: 28,
                      iconSize: 16,
                      radius: 8,
                      color: p.textDim,
                      onTap: () => _editRule(context),
                    ),
                    Transform.scale(
                      scale: 0.84,
                      child: Switch(
                        value: tunnel.enabled,
                        onChanged: (value) =>
                            session.togglePort(tunnel.remotePort, value),
                      ),
                    ),
                  ],
                ),
            const SizedBox(height: 6),
            ValueListenableBuilder<int>(
              valueListenable: session.traffic,
              builder: (context, _, __) {
                final hasLiveSpeed =
                    tunnel.bytesUpPerSec > 0 || tunnel.bytesDownPerSec > 0;
                final statusLine = tunnel.error ??
                    (active
                        ? (hasLiveSpeed
                            ? '${tunnel.activeConnections} 活跃 · ↑${formatSpeed(tunnel.bytesUpPerSec)} ↓${formatSpeed(tunnel.bytesDownPerSec)}'
                            : '${tunnel.connections} 次连接 · ↑${formatBytes(tunnel.bytesUp)} ↓${formatBytes(tunnel.bytesDown)}')
                        : (tunnel.enabled ? '等待连接启动' : '已关闭'));
                return Row(
                  children: [
                    if (tunnel.hasCustomLocalPort && !tunnel.portFallback)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: p.brand.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          '自定义 :${tunnel.desiredLocalPort}',
                          style: AppTheme.monoStyle(
                            fontSize: 9.5,
                            weight: AppWeight.bold,
                            color: p.brand,
                          ),
                        ),
                      ),
                    if (tunnel.portFallback)
                      Tooltip(
                        message:
                            '原端口 ${tunnel.desiredLocalPort} 被占用，已自动改用 ${tunnel.localPort}',
                        child: Container(
                          margin: const EdgeInsets.only(right: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: p.warning.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '端口回退',
                            style: TextStyle(fontSize: 9.5, color: p.warning),
                          ),
                        ),
                      ),
                    if (hasCustomRemoteHost)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceHigh,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          tunnel.remoteHost,
                          style: AppTheme.monoStyle(
                            fontSize: 9.5,
                            color: p.textDim,
                          ),
                        ),
                      ),
                    Expanded(
                      child: Text(
                        statusLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.monoStyle(
                          fontSize: 11,
                          color: tunnel.error != null
                              ? p.danger
                              : (hasLiveSpeed ? p.accent : p.textDim),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        ),
      ),
      ),
    );
  }

  void _showContextMenu(BuildContext context, Offset pos) {
    final active = tunnel.active;
    final lanIp = lanIpv4Notifier.value;
    final localAddr = '127.0.0.1:${tunnel.localPort}';
    final lanAddr =
        (_lanEnabled && lanIp != null) ? '$lanIp:${tunnel.localPort}' : null;
    final scheme = browserSchemeForPort(tunnel.remotePort);
    final url = '$scheme://$localAddr';
    final controller = widget.controller;

    showAppContextMenu(context, pos, [
      ContextMenuAction(
        label: tunnel.enabled ? '关闭端口转发' : '开启端口转发',
        icon: tunnel.enabled
            ? Icons.stop_circle_outlined
            : Icons.play_circle_outline_rounded,
        highlight: !tunnel.enabled,
        onTap: () => session.togglePort(tunnel.remotePort, !tunnel.enabled),
      ),
      ContextMenuAction(
        label: '修改本地映射端口…',
        trailing: ':${tunnel.localPort}',
        icon: Icons.swap_horiz_rounded,
        onTap: () => _editLocalPort(context),
      ),
      if (tunnel.hasCustomLocalPort)
        ContextMenuAction(
          label: '恢复默认本地端口',
          trailing: ':${tunnel.remotePort}',
          icon: Icons.restart_alt_rounded,
          onTap: () => session.setLocalPort(tunnel.remotePort, null),
        ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '复制本地地址',
        trailing: localAddr,
        icon: Icons.copy_rounded,
        enabled: active,
        onTap: () => copyTextWithFeedback(context, localAddr),
      ),
      if (lanAddr != null)
        ContextMenuAction(
          label: '复制局域网地址',
          trailing: lanAddr,
          icon: Icons.lan_outlined,
          enabled: active,
          onTap: () => copyTextWithFeedback(context, lanAddr),
        ),
      ContextMenuAction(
        label: '复制访问链接',
        trailing: '$scheme://…',
        icon: Icons.link_rounded,
        enabled: active,
        onTap: () => copyTextWithFeedback(context, url),
      ),
      ContextMenuAction(
        label: '在浏览器打开 (${scheme.toUpperCase()})',
        icon: Icons.open_in_new_rounded,
        enabled: active,
        onTap: () => openUrlInBrowser(context, url),
      ),
      ContextMenuAction(
        label: scheme == 'http' ? '以 HTTPS 在浏览器打开' : '以 HTTP 在浏览器打开',
        icon: Icons.public_rounded,
        enabled: active,
        onTap: () {
          final alt = scheme == 'http' ? 'https' : 'http';
          openUrlInBrowser(context, '$alt://$localAddr');
        },
      ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: tunnel.pinned ? '取消置顶' : '置顶该端口',
        icon: tunnel.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
        onTap: () => session.updatePortRule(
          tunnel.remotePort,
          pinned: !tunnel.pinned,
        ),
      ),
      ContextMenuAction(
        label: '编辑本地端口与备注',
        icon: Icons.tune_rounded,
        onTap: () => _editRule(context),
      ),
      if (controller != null &&
          !controller.defaultOffPorts.contains(tunnel.remotePort))
        ContextMenuAction(
          label: '加入「默认关闭端口」',
          trailing: ':${tunnel.remotePort}',
          icon: Icons.block_rounded,
          onTap: () async {
            await controller.addDefaultOffPort(tunnel.remotePort);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('已将端口 ${tunnel.remotePort} 加入默认关闭列表'),
                  duration: const Duration(milliseconds: 1400),
                ),
              );
            }
          },
        ),
      if (tunnel.manual) ...[
        const ContextMenuDivider(),
        ContextMenuAction(
          label: '删除手动规则',
          icon: Icons.delete_outline_rounded,
          danger: true,
          onTap: () => session.removeManualPort(tunnel.remotePort),
        ),
      ],
    ]);
  }

  Future<void> _copyLocal(BuildContext context) async {
    final lanIp = _lanEnabled ? (lanIpv4Notifier.value ?? await localLanIpv4()) : null;
    if (!context.mounted) return;
    await copyTextWithFeedback(context, _address(lanIp));
  }

  Future<void> _openInBrowser(BuildContext context) async {
    final scheme = browserSchemeForPort(tunnel.remotePort);
    await openUrlInBrowser(context, '$scheme://127.0.0.1:${tunnel.localPort}');
  }

  Future<void> _editLocalPort(BuildContext context) async {
    await showQuickLocalPortDialog(
      context,
      session: session,
      tunnel: tunnel,
      allSessions: widget.controller?.sessions ?? <SshSession>[session],
    );
  }

  Future<void> _editRule(BuildContext context) async {
    final localPortCtrl = TextEditingController(
      text: tunnel.configuredLocalPort?.toString() ?? '',
    );
    final aliasCtrl = TextEditingController(text: tunnel.alias ?? '');
    final remoteHostCtrl = TextEditingController(text: tunnel.remoteHost);
    var pinned = tunnel.pinned;
    String? error;

    try {
      final action = await showDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) {
            final p = context.palette;
            return AlertDialog(
              title: Text('配置端口 :${tunnel.remotePort}'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: aliasCtrl,
                      decoration: InputDecoration(
                        labelText: '自定义备注（可选）',
                        hintText: tunnel.process ?? '例如：Web 控制台',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: localPortCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: AppTheme.monoStyle(
                        fontSize: 13.5,
                        weight: AppWeight.bold,
                        color: p.brand,
                      ),
                      decoration: InputDecoration(
                        labelText: '映射到本地端口',
                        hintText: '留空表示与远端一致（${tunnel.remotePort}）',
                      ),
                      onChanged: (_) => setDialogState(() => error = null),
                    ),
                    const SizedBox(height: 8),
                    Builder(
                      builder: (_) {
                        final sessions = widget.controller?.sessions ??
                            <SshSession>[session];
                        final raw = localPortCtrl.text.trim();
                        final targetPort = raw.isEmpty
                            ? tunnel.remotePort
                            : int.tryParse(raw);
                        final used = collectUsedLocalPorts(
                          sessions,
                          excludeSessionId: session.profile.id,
                          excludeRemotePort: tunnel.remotePort,
                        );
                        final conflict = isValidPort(targetPort)
                            ? findLocalPortConflict(
                                sessions,
                                localPort: targetPort!,
                                excludeSessionId: session.profile.id,
                                excludeRemotePort: tunnel.remotePort,
                              )
                            : null;
                        final suggested = suggestAvailableLocalPort(
                          isValidPort(targetPort)
                              ? targetPort!
                              : tunnel.remotePort,
                          used,
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                TactileSurface(
                                  radius: 7,
                                  color: p.surfaceHigh,
                                  borderColor: p.outline,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3.5,
                                  ),
                                  onTap: () {
                                    localPortCtrl.clear();
                                    setDialogState(() => error = null);
                                  },
                                  child: Text(
                                    '同远端 :${tunnel.remotePort}',
                                    style: AppTheme.monoStyle(
                                      fontSize: 11,
                                      color: p.textDim,
                                    ),
                                  ),
                                ),
                                if (suggested != tunnel.remotePort)
                                  TactileSurface(
                                    radius: 7,
                                    color: p.surfaceHigh,
                                    borderColor: p.outline,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3.5,
                                    ),
                                    onTap: () {
                                      localPortCtrl.text = '$suggested';
                                      setDialogState(() => error = null);
                                    },
                                    child: Text(
                                      '推荐空闲 :$suggested',
                                      style: AppTheme.monoStyle(
                                        fontSize: 11,
                                        color: p.brand,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            if (conflict != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                '提示：${conflict.describe(currentSessionId: session.profile.id)}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.warning,
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                    if (tunnel.manual) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: remoteHostCtrl,
                        decoration: const InputDecoration(
                          labelText: '远端目标主机',
                          hintText: '127.0.0.1',
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '置顶该端口',
                        style: TextStyle(fontSize: 14, color: p.text),
                      ),
                      subtitle: Text(
                        '始终排在转发列表最前方',
                        style: TextStyle(fontSize: 12, color: p.textDim),
                      ),
                      value: pinned,
                      onChanged: (v) => setDialogState(() => pinned = v),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        error!,
                        style: TextStyle(fontSize: 12, color: p.danger),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                if (tunnel.manual)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.palette.danger,
                    ),
                    onPressed: () => Navigator.of(context).pop('delete'),
                    child: const Text('删除规则'),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final lpText = localPortCtrl.text.trim();
                    if (lpText.isNotEmpty) {
                      final parsed = int.tryParse(lpText);
                      if (parsed == null || parsed < 1 || parsed > 65535) {
                        setDialogState(() => error = '本地端口需在 1 - 65535 之间');
                        return;
                      }
                    }
                    Navigator.of(context).pop('save');
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        ),
      );

      if (action == 'delete') {
        await session.removeManualPort(tunnel.remotePort);
        return;
      }
      if (action != 'save') return;

      final lpText = localPortCtrl.text.trim();
      final lp = lpText.isEmpty ? null : int.tryParse(lpText);
      await session.updatePortRule(
        tunnel.remotePort,
        localPort: lp,
        updateLocalPort: true,
        remoteHost: tunnel.manual ? remoteHostCtrl.text.trim() : null,
        alias: aliasCtrl.text.trim(),
        updateAlias: true,
        pinned: pinned,
      );
    } finally {
      localPortCtrl.dispose();
      aliasCtrl.dispose();
      remoteHostCtrl.dispose();
    }
  }
}
