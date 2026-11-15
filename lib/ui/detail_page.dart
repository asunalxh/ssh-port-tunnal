import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../theme.dart';
import 'widgets.dart';

class DetailPage extends StatelessWidget {
  const DetailPage({
    super.key,
    required this.session,
    required this.onEdit,
    required this.onDelete,
  });

  final SshSession session;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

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
              PopupMenuButton<String>(
                color: context.palette.surface,
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (value) {
                  if (value == 'edit') onEdit();
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'edit', child: Text('编辑连接')),
                  PopupMenuItem(value: 'delete', child: Text('删除连接')),
                ],
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
            children: [
              _header(context, profile.name),
              const SizedBox(height: 14),
              _stats(context),
              const SizedBox(height: 14),
              _actions(context),
              const SizedBox(height: 22),
              _sectionTitle(context),
              const SizedBox(height: 12),
              ..._tunnelList(context),
            ],
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, String name) {
    final p = context.palette;
    final profile = session.profile;
    final color = linkStateColor(session.state, p);
    return GlassCard(
      highlight: session.isOnline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GradientAvatar(
                label: name,
                heroTag: 'avatar-${profile.id}',
                size: 48,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: AppWeight.bold,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${profile.username}@${profile.host}:${profile.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: p.textDim),
                    ),
                  ],
                ),
              ),
              StatusDot(
                color: color,
                pulsing: session.state != LinkState.idle &&
                    session.state != LinkState.error,
              ),
            ],
          ),
          const SizedBox(height: 12),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            child: Text(
              session.message ?? linkStateLabel(session.state),
              key: ValueKey('${session.state}-${session.message}'),
              style: TextStyle(fontSize: 13, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stats(BuildContext context) {
    final p = context.palette;
    return Row(
      children: [
        Expanded(
          child: StatPill(
            label: '转发中',
            value: '${session.activeTunnels}/${session.tunnels.length}',
            color: p.success,
          ),
        ),
        const SizedBox(width: 10),
        // 上传/下载随流量每秒变化，只让这两个胶囊重建，
        // 不要带动整页（含全部端口卡片）重绘。
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: session.traffic,
            builder: (context, _, __) => StatPill(
              label: '上传',
              value: formatBytes(session.bytesUp),
              color: p.brand,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: session.traffic,
            builder: (context, _, __) => StatPill(
              label: '下载',
              value: formatBytes(session.bytesDown),
              color: p.accent,
            ),
          ),
        ),
      ],
    );
  }

  Widget _actions(BuildContext context) {
    final connected = session.isOnline || session.isBusy;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  if (connected) {
                    session.disconnect();
                  } else {
                    session.connect();
                  }
                },
                icon: Icon(
                  connected ? Icons.link_off_rounded : Icons.bolt_rounded,
                  size: 20,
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
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          color: onTap == null ? p.surfaceHigh : p.brand,
          borderRadius: BorderRadius.circular(14),
        ),
        child: IconButton(
          onPressed: onTap,
          icon: AnimatedRotation(
            turns: spinning ? 1 : 0,
            duration: const Duration(milliseconds: 900),
            child: Icon(
              icon,
              color: onTap == null ? p.textDim : Colors.white,
              size: 22,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context) {
    final p = context.palette;
    final allEnabled =
        session.tunnels.isNotEmpty && session.tunnels.every((t) => t.enabled);
    return Row(
      children: [
        Text(
          '转发端口',
          style: TextStyle(
            fontSize: 15,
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

  List<Widget> _tunnelList(BuildContext context) {
    final p = context.palette;
    if (session.tunnels.isEmpty) {
      return [
        StaggeredItem(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 34),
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
              ],
            ),
          ),
        ),
      ];
    }

    return [
      LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          const minTileWidth = 300.0;
          final maxWidth = constraints.maxWidth;
          var columns =
              ((maxWidth + spacing) / (minTileWidth + spacing)).floor();
          if (columns < 1) columns = 1;
          if (columns > 3) columns = 3;
          // 减去极小值，避免浮点误差让最后一列被 Wrap 挤到下一行。
          final tileWidth =
              (maxWidth - spacing * (columns - 1)) / columns - 0.01;
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (var i = 0; i < session.tunnels.length; i++)
                SizedBox(
                  width: tileWidth,
                  child: StaggeredItem(
                    key: ValueKey(session.tunnels[i].remotePort),
                    index: i,
                    child: _TunnelTile(
                      tunnel: session.tunnels[i],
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
}

class _TunnelTile extends StatelessWidget {
  const _TunnelTile({required this.tunnel, required this.session});

  final TunnelRuntime tunnel;
  final SshSession session;

  /// 开启「允许局域网访问」后展示本机局域网地址，方便其他设备直接使用。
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

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active ? p.success.withValues(alpha: 0.34) : p.outline,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 58,
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
            decoration: BoxDecoration(
              color: p.surfaceHigh,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Column(
              children: [
                Text(
                  '${tunnel.remotePort}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: AppWeight.bold,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tunnel.process ?? 'tcp',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: p.textDim),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: active ? () => _copyLocal(context) : null,
                  onLongPress: () => _editLocalPort(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Icon(
                          Icons.arrow_forward_rounded,
                          size: 13,
                          color: p.textDim,
                        ),
                        const SizedBox(width: 6),
                        if (lanEnabled) ...[
                          Icon(Icons.lan_outlined, size: 13, color: p.accent),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: FutureBuilder<String?>(
                            future: lanEnabled ? localLanIpv4() : null,
                            builder: (context, snapshot) => Text(
                              _address(snapshot.data),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: AppWeight.bold,
                                color: p.text,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                ValueListenableBuilder<int>(
                  valueListenable: session.traffic,
                  builder: (context, _, __) => Text(
                    tunnel.error ??
                        (active
                            ? '${tunnel.connections} 次连接 · ↑${formatBytes(tunnel.bytesUp)} ↓${formatBytes(tunnel.bytesDown)}'
                            : (tunnel.enabled ? '等待启动' : '已关闭')),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: tunnel.error != null ? p.danger : p.textDim,
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '在浏览器打开 http://127.0.0.1:${tunnel.localPort}',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: Icon(
              Icons.open_in_new_rounded,
              size: 18,
              color: active ? p.accent : p.textDim.withValues(alpha: 0.4),
            ),
            onPressed: active ? () => _openInBrowser(context) : null,
          ),
          Switch(
            value: tunnel.enabled,
            onChanged: (value) => session.togglePort(tunnel.remotePort, value),
          ),
        ],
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
    final url = 'http://127.0.0.1:${tunnel.localPort}';
    var opened = false;
    try {
      if (Platform.isWindows) {
        // 空标题参数避免 start 把 URL 当成窗口标题。
        await Process.start('cmd', <String>['/c', 'start', '', url],
            mode: ProcessStartMode.detached);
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

  Future<void> _editLocalPort(BuildContext context) async {
    final controller = TextEditingController(text: '${tunnel.localPort}');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('本地监听端口'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(hintText: '留空表示与远端端口一致'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result == null) return;
    final trimmed = result.trim();
    if (trimmed.isEmpty) {
      await session.setLocalPort(tunnel.remotePort, null);
      return;
    }
    final port = int.tryParse(trimmed);
    if (port == null || port < 1 || port > 65535) return;
    await session.setLocalPort(tunnel.remotePort, port);
  }
}
