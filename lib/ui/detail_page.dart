import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../models.dart';
import '../theme.dart';
import 'logs_sheet.dart';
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
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'edit', child: Text('编辑连接')),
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

enum _PortFilter { all, active, enabled, pinned, error }

/// 可复用的节点详情面板（桌面宽屏右侧直接嵌入，窄屏由 [DetailPage] 包裹）。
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

  @override
  void didUpdateWidget(DetailPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.profile.id != widget.session.profile.id) {
      _search.clear();
      _query = '';
      _filter = _PortFilter.all;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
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

    // 置顶优先，其次按远端端口升序。
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return a.remotePort.compareTo(b.remotePort);
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final filtered = _visibleTunnels(session);
        return ListView(
          padding: EdgeInsets.fromLTRB(
            widget.embedded ? 22 : 16,
            widget.embedded ? 16 : 4,
            widget.embedded ? 22 : 16,
            36,
          ),
          children: [
            _header(context, session),
            const SizedBox(height: 14),
            _telemetry(context, session),
            const SizedBox(height: 14),
            _actions(context, session),
            const SizedBox(height: 22),
            _sectionTitle(context, session),
            if (session.tunnels.length >= 3 ||
                _query.isNotEmpty ||
                _filter != _PortFilter.all) ...[
              const SizedBox(height: 10),
              _filterBar(context, session),
            ],
            const SizedBox(height: 12),
            ..._tunnelList(context, session, filtered),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context, SshSession session) {
    final p = context.palette;
    final profile = session.profile;
    final color = linkStateColor(session.state, p);
    final lanEnabled = !isLoopbackBind(profile.localBindAddress);

    return GlassCard(
      highlight: session.isOnline,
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
                size: 48,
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
                              fontSize: 17.5,
                              fontWeight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        StatusDot(
                          color: color,
                          size: 10,
                          pulsing: session.state != LinkState.idle &&
                              session.state != LinkState.error,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${profile.username}@${profile.host}:${profile.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.monoStyle(fontSize: 12, color: p.textDim),
                    ),
                  ],
                ),
              ),
              if (widget.embedded) ...[
                IconButton(
                  tooltip: '诊断日志',
                  onPressed: () => LogsSheet.show(context, session),
                  icon: Icon(Icons.terminal_rounded, size: 19, color: p.textDim),
                ),
                IconButton(
                  tooltip: '编辑连接',
                  onPressed: widget.onEdit,
                  icon: Icon(Icons.edit_outlined, size: 19, color: p.textDim),
                ),
                PopupMenuButton<String>(
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: p.textDim,
                  ),
                  onSelected: (value) {
                    if (value == 'duplicate') widget.onDuplicate?.call();
                    if (value == 'delete') widget.onDelete();
                  },
                  itemBuilder: (context) => [
                    if (widget.onDuplicate != null)
                      const PopupMenuItem(
                        value: 'duplicate',
                        child: Text('复制连接'),
                      ),
                    const PopupMenuItem(value: 'delete', child: Text('删除连接')),
                  ],
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          // 元信息徽标行（认证方式、局域网、定时扫描、实时延迟、在线时长）
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              InfoBadge(
                label: profile.authMode == AuthMode.key ? '私钥认证' : '密码认证',
                icon: profile.authMode == AuthMode.key
                    ? Icons.key_rounded
                    : Icons.password_rounded,
                color: p.textDim,
              ),
              if (lanEnabled)
                FutureBuilder<String?>(
                  future: localLanIpv4(),
                  builder: (context, snapshot) {
                    final ip = snapshot.data;
                    return InfoBadge(
                      label: ip == null ? '局域网已开' : 'LAN $ip',
                      icon: Icons.lan_outlined,
                      color: p.accent,
                      onTap: ip == null
                          ? null
                          : () {
                              Clipboard.setData(ClipboardData(text: ip));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('已复制本机局域网 IP：$ip'),
                                  duration: const Duration(milliseconds: 1200),
                                ),
                              );
                            },
                    );
                  },
                ),
              if (profile.autoScanIntervalSeconds > 0)
                InfoBadge(
                  label: '每 ${profile.autoScanIntervalSeconds}s 扫描',
                  icon: Icons.autorenew_rounded,
                  color: p.brand,
                ),
              ValueListenableBuilder<int>(
                valueListenable: session.traffic,
                builder: (context, _, __) {
                  final rtt = session.rttMs;
                  final since = session.connectedAt;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (session.isOnline && rtt != null)
                        InfoBadge(
                          label: '${rtt}ms',
                          icon: Icons.speed_rounded,
                          color: rttColor(rtt, p),
                        ),
                      if (session.isOnline && since != null)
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
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Align(
                    key: ValueKey('${session.state}-${session.message}'),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      session.message ?? linkStateLabel(session.state),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: color,
                        fontWeight: session.state == LinkState.error
                            ? AppWeight.bold
                            : AppWeight.regular,
                      ),
                    ),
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
      ),
    );
  }

  Widget _telemetry(BuildContext context, SshSession session) {
    final p = context.palette;
    return ValueListenableBuilder<int>(
      valueListenable: session.traffic,
      builder: (context, _, __) {
        return GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 460;
                  final pills = [
                    StatPill(
                      label: '转发中',
                      value: '${session.activeTunnels}/${session.tunnels.length}',
                      subtitle: '${session.activeConnections} 活动连接',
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
              if (session.isOnline || session.trafficHistory.isNotEmpty) ...[
                const SizedBox(height: 10),
                TrafficSparkline(samples: session.trafficHistory, height: 38),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _actions(BuildContext context, SshSession session) {
    final p = context.palette;
    final connected = session.isOnline || session.isBusy;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: connected
                    ? FilledButton.styleFrom(
                        backgroundColor: p.danger.withValues(alpha: 0.16),
                        foregroundColor: p.danger,
                      )
                    : null,
                onPressed: () {
                  if (connected) {
                    session.disconnect();
                  } else {
                    session.connect();
                  }
                },
                icon: Icon(
                  connected ? Icons.link_off_rounded : Icons.bolt_rounded,
                  size: 19,
                ),
                label: Text(connected ? '断开' : '连接'),
              ),
            ),
            const SizedBox(width: 10),
            _squareAction(
              context,
              icon: Icons.refresh_rounded,
              tooltip: '重新扫描端口',
              spinning: session.isBusy,
              onTap: session.isOnline ? session.rescan : null,
            ),
            const SizedBox(width: 8),
            _squareAction(
              context,
              icon: Icons.add_link_rounded,
              tooltip: '手动添加转发端口',
              onTap: () => _addManualPort(context, session),
            ),
          ],
        ),
        if (session.hostKeyRejected)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: session.retrustHostKey,
                icon: const Icon(Icons.shield_outlined, size: 18),
                label: const Text('重新信任主机并连接'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _squareAction(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool spinning = false,
  }) {
    final p = context.palette;
    return Tooltip(
      message: tooltip,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: onTap == null ? p.surfaceHigh : p.surface,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: onTap == null ? p.outline : p.outlineStrong,
          ),
        ),
        child: IconButton(
          onPressed: onTap,
          icon: AnimatedRotation(
            turns: spinning ? 1 : 0,
            duration: const Duration(milliseconds: 900),
            child: Icon(
              icon,
              color: onTap == null ? p.textDim.withValues(alpha: 0.5) : p.text,
              size: 20,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, SshSession session) {
    final p = context.palette;
    final allEnabled =
        session.tunnels.isNotEmpty && session.tunnels.every((t) => t.enabled);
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
    List<TunnelRuntime> filtered,
  ) {
    final p = context.palette;
    if (session.tunnels.isEmpty) {
      return [
        StaggeredItem(
          child: Container(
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
                  onPressed: () => _addManualPort(context, session),
                  icon: const Icon(Icons.add_link_rounded, size: 17),
                  label: const Text('手动添加转发规则'),
                ),
              ],
            ),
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

    return [
      LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          const minTileWidth = 310.0;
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
              for (var i = 0; i < filtered.length; i++)
                SizedBox(
                  width: tileWidth,
                  child: StaggeredItem(
                    key: ValueKey(filtered[i].remotePort),
                    index: i,
                    child: _TunnelTile(
                      tunnel: filtered[i],
                      session: session,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ];
  }

  Future<void> _addManualPort(BuildContext context, SshSession session) async {
    final remotePortCtrl = TextEditingController();
    final localPortCtrl = TextEditingController();
    final remoteHostCtrl = TextEditingController(text: '127.0.0.1');
    final aliasCtrl = TextEditingController();
    String? error;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) {
            final p = context.palette;
            return AlertDialog(
              title: const Text('手动添加转发端口'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '手动规则在服务端扫描未列出时也会保留，可用于转发远端内网其他主机或稍后启动的服务。',
                      style: TextStyle(
                        fontSize: 12,
                        color: p.textDim,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: remoteHostCtrl,
                            decoration: const InputDecoration(
                              labelText: '远端目标主机',
                              hintText: '127.0.0.1',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: remotePortCtrl,
                            keyboardType: TextInputType.number,
                            autofocus: true,
                            decoration: const InputDecoration(
                              labelText: '远端端口',
                              hintText: '3306',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: localPortCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '本地监听端口（可选）',
                        hintText: '留空表示与远端端口一致',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: aliasCtrl,
                      decoration: const InputDecoration(
                        labelText: '备注名称（可选）',
                        hintText: '例如：生产数据库 / 管理后台',
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        error!,
                        style: TextStyle(fontSize: 12, color: p.danger),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final rp = int.tryParse(remotePortCtrl.text.trim());
                    if (rp == null || rp < 1 || rp > 65535) {
                      setDialogState(() => error = '远端端口需在 1 - 65535 之间');
                      return;
                    }
                    final lpText = localPortCtrl.text.trim();
                    if (lpText.isNotEmpty) {
                      final lp = int.tryParse(lpText);
                      if (lp == null || lp < 1 || lp > 65535) {
                        setDialogState(() => error = '本地端口需在 1 - 65535 之间');
                        return;
                      }
                    }
                    Navigator.of(context).pop(true);
                  },
                  child: const Text('添加'),
                ),
              ],
            );
          },
        ),
      );
      if (confirmed != true) return;
      final rp = int.parse(remotePortCtrl.text.trim());
      final lpText = localPortCtrl.text.trim();
      final lp = lpText.isEmpty ? null : int.tryParse(lpText);
      await session.addManualPort(
        remotePort: rp,
        remoteHost: remoteHostCtrl.text.trim(),
        localPort: lp,
        alias: aliasCtrl.text.trim(),
      );
    } finally {
      remotePortCtrl.dispose();
      localPortCtrl.dispose();
      remoteHostCtrl.dispose();
      aliasCtrl.dispose();
    }
  }
}

class _TunnelTile extends StatefulWidget {
  const _TunnelTile({required this.tunnel, required this.session});

  final TunnelRuntime tunnel;
  final SshSession session;

  @override
  State<_TunnelTile> createState() => _TunnelTileState();
}

class _TunnelTileState extends State<_TunnelTile> {
  bool _hovered = false;

  TunnelRuntime get tunnel => widget.tunnel;
  SshSession get session => widget.session;

  bool get _lanEnabled => !isLoopbackBind(session.profile.localBindAddress);

  String _address([String? lanIp]) =>
      '${_lanEnabled ? (lanIp ?? '0.0.0.0') : '127.0.0.1'}:${tunnel.localPort}';

  @override
  Widget build(BuildContext context) {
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

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: tunnel.error != null
                ? p.danger.withValues(alpha: 0.45)
                : active
                    ? p.success.withValues(alpha: _hovered ? 0.55 : 0.34)
                    : (_hovered ? p.outlineStrong : p.outline),
          ),
          boxShadow: [
            if (!p.isDark)
              BoxShadow(
                color: p.shadow,
                blurRadius: _hovered ? 10 : 5,
                offset: const Offset(0, 2),
              ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // 左侧端口徽章
                Container(
                  width: 62,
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
                      // 标题行（备注/进程 + 置顶/手动/回退徽标）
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
                      // 本地映射地址（点击复制，长按编辑）
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: active ? () => _copyLocal(context) : null,
                        onLongPress: () => _editRule(context),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1.5),
                          child: Row(
                            children: [
                              Icon(
                                lanEnabled
                                    ? Icons.lan_outlined
                                    : Icons.arrow_forward_rounded,
                                size: 12.5,
                                color: lanEnabled ? p.accent : p.textDim,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: FutureBuilder<String?>(
                                  future: lanEnabled ? localLanIpv4() : null,
                                  builder: (context, snapshot) => Text(
                                    _address(snapshot.data),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.monoStyle(
                                      fontSize: 12.5,
                                      weight: AppWeight.bold,
                                      color: active ? p.text : p.textDim,
                                    ),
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
                // 快捷操作：浏览器打开 / 编辑 / 启停
                IconButton(
                  tooltip:
                      '在浏览器打开 ${browserSchemeForPort(tunnel.remotePort)}://127.0.0.1:${tunnel.localPort}',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  icon: Icon(
                    Icons.open_in_new_rounded,
                    size: 16.5,
                    color: active ? p.accent : p.textDim.withValues(alpha: 0.35),
                  ),
                  onPressed: active ? () => _openInBrowser(context) : null,
                ),
                IconButton(
                  tooltip: '编辑本地端口与备注',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  icon: Icon(
                    Icons.tune_rounded,
                    size: 16.5,
                    color: p.textDim,
                  ),
                  onPressed: () => _editRule(context),
                ),
                Transform.scale(
                  scale: 0.86,
                  child: Switch(
                    value: tunnel.enabled,
                    onChanged: (value) =>
                        session.togglePort(tunnel.remotePort, value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // 底部实时状态与流量行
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
                    if (tunnel.portFallback) ...[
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
                    ],
                    if (hasCustomRemoteHost) ...[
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
                    ],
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
    );
  }

  Future<void> _copyLocal(BuildContext context) async {
    final lanIp = _lanEnabled ? await localLanIpv4() : null;
    final address = _address(lanIp);
    await Clipboard.setData(ClipboardData(text: address));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已复制 $address'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
    }
  }

  /// 用系统默认浏览器打开该端口的本机地址。
  Future<void> _openInBrowser(BuildContext context) async {
    final scheme = browserSchemeForPort(tunnel.remotePort);
    final url = '$scheme://127.0.0.1:${tunnel.localPort}';
    var opened = false;
    try {
      if (Platform.isWindows) {
        await Process.start(
          'cmd',
          <String>['/c', 'start', '', url],
          mode: ProcessStartMode.detached,
        );
        opened = true;
      } else if (Platform.isMacOS) {
        await Process.start('open', <String>[url]);
        opened = true;
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[url]);
        opened = true;
      }
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法打开 $url')),
      );
    }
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
                      decoration: InputDecoration(
                        labelText: '本地监听端口',
                        hintText: '留空表示与远端一致（${tunnel.remotePort}）',
                      ),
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
