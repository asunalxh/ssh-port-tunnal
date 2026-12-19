import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/autostart.dart';
import '../core/net_info.dart';
import '../core/ssh_config_parser.dart';
import '../core/ssh_session.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'context_menu.dart';
import 'detail_page.dart';
import 'logs_sheet.dart';
import 'port_mapping_dialog.dart';
import 'profile_sheet.dart';
import 'settings_page.dart';
import 'widgets.dart';

enum _WorkspaceSection { nodes, allTunnels, allLogs }

enum _NodeFilter { all, online, error }

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _search = TextEditingController();
  final TextEditingController _globalTunnelSearch = TextEditingController();
  String _query = '';
  String _globalTunnelQuery = '';
  String? _selectedId;
  _WorkspaceSection _section = _WorkspaceSection.nodes;
  _NodeFilter _nodeFilter = _NodeFilter.all;
  String _logLevelFilter = 'all';
  String? _logSessionFilter;

  @override
  void dispose() {
    _search.dispose();
    _globalTunnelSearch.dispose();
    super.dispose();
  }

  List<SshSession> _filteredSessions(List<SshSession> all) {
    final q = _query.trim().toLowerCase();
    return all.where((s) {
      switch (_nodeFilter) {
        case _NodeFilter.online:
          if (!s.isOnline) return false;
        case _NodeFilter.error:
          if (s.state != LinkState.error && s.state != LinkState.retrying) {
            return false;
          }
        case _NodeFilter.all:
          break;
      }
      if (q.isEmpty) return true;
      final p = s.profile;
      return p.name.toLowerCase().contains(q) ||
          p.host.toLowerCase().contains(q) ||
          p.username.toLowerCase().contains(q);
    }).toList();
  }

  SshSession? _resolveSelected(List<SshSession> sessions) {
    if (sessions.isEmpty) return null;
    if (_selectedId != null) {
      for (final s in sessions) {
        if (s.profile.id == _selectedId) return s;
      }
    }
    return sessions.first;
  }

  void _cycleTheme(AppController controller) {
    switch (controller.themeMode) {
      case ThemeMode.system:
        controller.setThemeMode(ThemeMode.light);
      case ThemeMode.light:
        controller.setThemeMode(ThemeMode.dark);
      case ThemeMode.dark:
        controller.setThemeMode(ThemeMode.system);
    }
  }

  IconData _themeIcon(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return Icons.brightness_auto_rounded;
      case ThemeMode.light:
        return Icons.light_mode_rounded;
      case ThemeMode.dark:
        return Icons.dark_mode_rounded;
    }
  }

  String _themeTooltip(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return '主题：跟随系统（点击切换浅色）';
      case ThemeMode.light:
        return '主题：浅色（点击切换深色）';
      case ThemeMode.dark:
        return '主题：深色（点击切换跟随系统）';
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final width = MediaQuery.sizeOf(context).width;
    final useMeta = Platform.isMacOS;
    final selected = _resolveSelected(controller.sessions);

    final content = width >= 820
        ? _buildDesktopWorkspace(context, controller, selected)
        : _buildCompactLayout(context, controller);

    // 桌面端全局快捷键：新建、刷新扫描、悬浮窗、设置。
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        SingleActivator(
          LogicalKeyboardKey.keyN,
          control: !useMeta,
          meta: useMeta,
        ): () => _edit(context, controller, null),
        SingleActivator(
          LogicalKeyboardKey.keyR,
          control: !useMeta,
          meta: useMeta,
        ): () {
          if (selected != null && selected.state == LinkState.online) {
            selected.rescan();
          }
        },
        SingleActivator(
          LogicalKeyboardKey.keyM,
          control: !useMeta,
          meta: useMeta,
          shift: true,
        ): () {
          if (isDesktop) controller.setFloatingMode(!controller.floatingMode);
        },
        SingleActivator(
          LogicalKeyboardKey.keyA,
          control: !useMeta,
          meta: useMeta,
          shift: true,
        ): () {
          if (controller.sessions.isNotEmpty) {
            showQuickAddMappingDialog(
              context,
              initialSession:
                  _section == _WorkspaceSection.allTunnels ? null : selected,
              allSessions: controller.sessions,
            );
          }
        },
        SingleActivator(
          LogicalKeyboardKey.comma,
          control: !useMeta,
          meta: useMeta,
        ): () => _openSettings(context),
      },
      child: Focus(autofocus: true, child: content),
    );
  }

  // ----------------------------------------------------------- 桌面三栏工作台

  Widget _buildDesktopWorkspace(
    BuildContext context,
    AppController controller,
    SshSession? selected,
  ) {
    final p = context.palette;
    return Scaffold(
      body: Row(
        children: [
          _buildNavRail(context, controller),
          Expanded(
            child: switch (_section) {
              _WorkspaceSection.nodes =>
                _buildNodesSplitView(context, controller, selected),
              _WorkspaceSection.allTunnels =>
                _buildGlobalTunnelsView(context, controller),
              _WorkspaceSection.allLogs =>
                _buildGlobalLogsView(context, controller),
            },
          ),
        ],
      ),
      backgroundColor: p.bg,
    );
  }

  Widget _buildNavRail(BuildContext context, AppController controller) {
    final p = context.palette;
    return Container(
      width: 58,
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(right: BorderSide(color: p.outline)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 14),
          // 品牌图标
          Tooltip(
            message: 'SSH Tunnal',
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [p.brand, p.accent],
                ),
              ),
              child: const Icon(
                Icons.hub_rounded,
                size: 20,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 18),
          _railItem(
            context,
            icon: Icons.dns_rounded,
            tooltip: '节点工作台',
            selected: _section == _WorkspaceSection.nodes,
            badge: controller.onlineCount > 0 ? '${controller.onlineCount}' : null,
            badgeColor: p.success,
            onTap: () => setState(() => _section = _WorkspaceSection.nodes),
          ),
          const SizedBox(height: 8),
          _railItem(
            context,
            icon: Icons.swap_horiz_rounded,
            tooltip: '全局隧道总览',
            selected: _section == _WorkspaceSection.allTunnels,
            badge: controller.activeTunnelCount > 0
                ? '${controller.activeTunnelCount}'
                : null,
            badgeColor: p.accent,
            onTap: () =>
                setState(() => _section = _WorkspaceSection.allTunnels),
          ),
          const SizedBox(height: 8),
          _railItem(
            context,
            icon: Icons.terminal_rounded,
            tooltip: '全局诊断日志',
            selected: _section == _WorkspaceSection.allLogs,
            onTap: () => setState(() => _section = _WorkspaceSection.allLogs),
          ),
          const Spacer(),
          if (isDesktop) ...[
            _railUtility(
              context,
              icon: Icons.picture_in_picture_alt_rounded,
              tooltip: '悬浮窗模式 (Ctrl+Shift+M)',
              onTap: () => controller.setFloatingMode(true),
            ),
            const SizedBox(height: 6),
          ],
          _railUtility(
            context,
            icon: _themeIcon(controller.themeMode),
            tooltip: _themeTooltip(controller.themeMode),
            onTap: () => _cycleTheme(controller),
          ),
          const SizedBox(height: 6),
          _railUtility(
            context,
            icon: Icons.settings_rounded,
            tooltip: '设置 (Ctrl+,)',
            onTap: () => _openSettings(context),
          ),
          const SizedBox(height: 14),
        ],
      ),
    );
  }

  Widget _railItem(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required bool selected,
    required VoidCallback onTap,
    String? badge,
    Color? badgeColor,
  }) {
    final p = context.palette;
    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          TactileSurface(
            onTap: onTap,
            radius: 12,
            color: selected
                ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
                : Colors.transparent,
            borderColor: selected
                ? p.brand.withValues(alpha: 0.45)
                : Colors.transparent,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(
                icon,
                size: 20,
                color: selected ? p.brand : p.textDim,
              ),
            ),
          ),
          if (badge != null)
            Positioned(
              right: -3,
              top: -3,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor ?? p.brand,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    badge,
                    style: AppTheme.monoStyle(
                      fontSize: 9.5,
                      weight: AppWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _railUtility(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final p = context.palette;
    return TactileIconButton(
      icon: icon,
      tooltip: tooltip,
      onTap: onTap,
      size: 38,
      iconSize: 19,
      radius: 10,
      color: p.textDim,
    );
  }

  Widget _buildNodesSplitView(
    BuildContext context,
    AppController controller,
    SshSession? selected,
  ) {
    final p = context.palette;
    final sessions = controller.sessions;
    final visible = _filteredSessions(sessions);

    return Row(
      children: [
        // 节点列表栏
        Container(
          width: 274,
          decoration: BoxDecoration(
            color: p.surface.withValues(alpha: p.isDark ? 0.7 : 0.85),
            border: Border(right: BorderSide(color: p.outline)),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 10, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'SSH Tunnal',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            '在线 ${controller.onlineCount}/${sessions.length} · ${controller.activeTunnelCount} 隧道',
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: controller.onlineCount > 0
                                  ? p.success
                                  : p.textDim,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _powerActionButton(context, controller, controller.anyActive),
                  ],
                ),
              ),
              // 全局速率条
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: ValueListenableBuilder<int>(
                  valueListenable: controller.globalTraffic,
                  builder: (context, _, __) => Container(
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
                          Icons.arrow_upward_rounded,
                          size: 12,
                          color: p.brand,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          formatSpeed(controller.totalBytesUpPerSec),
                          style: AppTheme.monoStyle(
                            fontSize: 11,
                            color: p.text,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Icon(
                          Icons.arrow_downward_rounded,
                          size: 12,
                          color: p.accent,
                        ),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(
                            formatSpeed(controller.totalBytesDownPerSec),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: p.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (sessions.length >= 3 ||
                  _query.isNotEmpty ||
                  _nodeFilter != _NodeFilter.all) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: _searchField(context),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: Row(
                    children: [
                      _nodeFilterChip(context, '全部', _NodeFilter.all),
                      const SizedBox(width: 6),
                      _nodeFilterChip(context, '在线', _NodeFilter.online),
                      const SizedBox(width: 6),
                      _nodeFilterChip(context, '异常', _NodeFilter.error),
                    ],
                  ),
                ),
              ],
              Expanded(
                child: sessions.isEmpty
                    ? _sidebarEmpty(context)
                    : visible.isEmpty
                        ? Center(
                            child: Text(
                              '没有匹配的节点',
                              style: TextStyle(fontSize: 12.5, color: p.textDim),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
                            itemCount: visible.length,
                            itemBuilder: (context, index) {
                              final session = visible[index];
                              final isSelected =
                                  selected?.profile.id == session.profile.id;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 7),
                                child: _SidebarNodeCard(
                                  session: session,
                                  selected: isSelected,
                                  onSelect: () => setState(
                                    () => _selectedId = session.profile.id,
                                  ),
                                  onContextMenu: (pos) => _showNodeContextMenu(
                                    context,
                                    pos,
                                    session,
                                    controller,
                                  ),
                                ),
                              );
                            },
                          ),
              ),
              _sidebarFooter(context, controller),
            ],
          ),
        ),
        // 右侧主详情控制台
        Expanded(
          child: selected == null
              ? _emptyState(context, controller)
              : DetailPane(
                  key: ValueKey(selected.profile.id),
                  session: selected,
                  embedded: true,
                  onEdit: () => _edit(context, controller, selected.profile),
                  onDuplicate: () =>
                      _duplicate(context, controller, selected.profile.id),
                  onDelete: () =>
                      _confirmDelete(context, controller, selected.profile),
                ),
        ),
      ],
    );
  }

  Widget _nodeFilterChip(
    BuildContext context,
    String label,
    _NodeFilter filter,
  ) {
    final p = context.palette;
    final selected = _nodeFilter == filter;
    return TactileSurface(
      radius: 7,
      color: selected
          ? p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14)
          : p.surfaceHigh,
      borderColor: selected ? p.brand : p.outline,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      onTap: () => setState(() => _nodeFilter = filter),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: selected ? AppWeight.bold : AppWeight.regular,
          color: selected ? p.brand : p.textDim,
        ),
      ),
    );
  }

  // ----------------------------------------------------------- 全局隧道总览

  Widget _buildGlobalTunnelsView(
    BuildContext context,
    AppController controller,
  ) {
    final p = context.palette;
    final q = _globalTunnelQuery.trim().toLowerCase();
    final items = <({SshSession session, TunnelRuntime tunnel})>[];
    for (final s in controller.sessions) {
      for (final t in s.tunnels) {
        if (!t.active && !t.enabled) continue;
        if (q.isNotEmpty) {
          final match = '${t.remotePort}'.contains(q) ||
              '${t.localPort}'.contains(q) ||
              (t.alias?.toLowerCase().contains(q) ?? false) ||
              (t.process?.toLowerCase().contains(q) ?? false) ||
              s.profile.name.toLowerCase().contains(q);
          if (!match) continue;
        }
        items.add((session: s, tunnel: t));
      }
    }
    items.sort((a, b) {
      if (a.tunnel.active != b.tunnel.active) {
        return a.tunnel.active ? -1 : 1;
      }
      if (a.tunnel.pinned != b.tunnel.pinned) {
        return a.tunnel.pinned ? -1 : 1;
      }
      return a.tunnel.localPort.compareTo(b.tunnel.localPort);
    });

    final activeCount = items.where((e) => e.tunnel.active).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '全局隧道总览',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: AppWeight.bold,
                      color: p.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '跨节点汇聚全部运行中与已启用端口（运行中 $activeCount / 共 ${items.length} 条）',
                    style: TextStyle(fontSize: 12, color: p.textDim),
                  ),
                ],
              ),
              const Spacer(),
              if (controller.sessions.isNotEmpty) ...[
                FilledButton.icon(
                  onPressed: () => showQuickAddMappingDialog(
                    context,
                    allSessions: controller.sessions,
                  ),
                  icon: const Icon(Icons.add_link_rounded, size: 17),
                  label: const Text('添加自定义映射'),
                ),
                if (activeCount > 0) const SizedBox(width: 8),
              ],
              if (activeCount > 0)
                OutlinedButton.icon(
                  onPressed: () {
                    final lines = items.where((e) => e.tunnel.active).map((e) {
                      final lan = !isLoopbackBind(
                        e.session.profile.localBindAddress,
                      );
                      final host = lan
                          ? (lanIpv4Notifier.value ?? '0.0.0.0')
                          : '127.0.0.1';
                      final label = e.tunnel.alias ??
                          e.tunnel.process ??
                          'port-${e.tunnel.remotePort}';
                      return '[${e.session.profile.name}] $label: $host:${e.tunnel.localPort}';
                    }).join('\n');
                    copyTextWithFeedback(
                      context,
                      lines,
                      message: '已复制全部 $activeCount 个活动转发地址',
                    );
                  },
                  icon: const Icon(Icons.copy_all_rounded, size: 17),
                  label: const Text('复制全部活动地址'),
                ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _globalTunnelSearch,
            onChanged: (v) => setState(() => _globalTunnelQuery = v),
            style: TextStyle(fontSize: 13, color: p.text),
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索端口号、服务名、备注或所属服务器…',
              prefixIcon: Icon(Icons.search_rounded, size: 18, color: p.textDim),
              suffixIcon: _globalTunnelQuery.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 16),
                      onPressed: () {
                        _globalTunnelSearch.clear();
                        setState(() => _globalTunnelQuery = '');
                      },
                    ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.swap_horiz_rounded,
                          size: 38,
                          color: p.textDim.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '暂无活动或已启用的隧道',
                          style: TextStyle(fontSize: 13.5, color: p.textDim),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    children: [
                      Material(
                        color: p.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: p.outline),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (var i = 0; i < items.length; i++) ...[
                              if (i > 0) const Divider(),
                              TunnelTile(
                                key: ValueKey(
                                  'global-${items[i].session.profile.id}-${items[i].tunnel.remotePort}',
                                ),
                                tunnel: items[i].tunnel,
                                session: items[i].session,
                                controller: controller,
                                compactRow: true,
                                showServerBadge: true,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  // ----------------------------------------------------------- 全局日志中心

  Widget _buildGlobalLogsView(
    BuildContext context,
    AppController controller,
  ) {
    final p = context.palette;
    final sessions = controller.sessions;
    return ListenableBuilder(
      listenable: Listenable.merge(sessions.map((s) => s.logsVersion)),
      builder: (context, _) {
        final allLogs = <({String node, SessionLogEntry entry})>[];
        for (final s in sessions) {
          if (_logSessionFilter != null && s.profile.id != _logSessionFilter) {
            continue;
          }
          for (final e in s.logs) {
            if (_logLevelFilter == 'warn' &&
                e.level != 'warn' &&
                e.level != 'error') {
              continue;
            }
            if (_logLevelFilter == 'error' && e.level != 'error') continue;
            allLogs.add((node: s.profile.name, entry: e));
          }
        }
        allLogs.sort((a, b) => b.entry.timestamp.compareTo(a.entry.timestamp));

        String fmtTime(DateTime dt) =>
            '${dt.hour.toString().padLeft(2, '0')}:'
            '${dt.minute.toString().padLeft(2, '0')}:'
            '${dt.second.toString().padLeft(2, '0')}';

        return Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '全局诊断日志',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: AppWeight.bold,
                          color: p.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '汇总全部 SSH 后台引擎的实时运行事件（共 ${allLogs.length} 条）',
                        style: TextStyle(fontSize: 12, color: p.textDim),
                      ),
                    ],
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: allLogs.isEmpty
                        ? null
                        : () {
                            final text = allLogs
                                .map((e) =>
                                    '${e.entry.timestamp.toIso8601String()} [${e.node}] [${e.entry.level.toUpperCase()}] ${e.entry.message}')
                                .join('\n');
                            copyTextWithFeedback(
                              context,
                              text,
                              message: '已复制 ${allLogs.length} 条日志',
                            );
                          },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: allLogs.isEmpty
                        ? null
                        : () {
                            for (final s in sessions) {
                              s.clearLogs();
                            }
                          },
                    icon: const Icon(Icons.delete_sweep_rounded, size: 17),
                    label: const Text('清空'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _logChip('全部级别', _logLevelFilter == 'all',
                      () => setState(() => _logLevelFilter = 'all')),
                  _logChip('警告与错误', _logLevelFilter == 'warn',
                      () => setState(() => _logLevelFilter = 'warn')),
                  _logChip('仅错误', _logLevelFilter == 'error',
                      () => setState(() => _logLevelFilter = 'error')),
                  if (sessions.length > 1) ...[
                    const SizedBox(width: 8),
                    _logChip('全部节点', _logSessionFilter == null,
                        () => setState(() => _logSessionFilter = null)),
                    for (final s in sessions)
                      _logChip(
                        s.profile.name,
                        _logSessionFilter == s.profile.id,
                        () => setState(() => _logSessionFilter = s.profile.id),
                      ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.outline),
                  ),
                  child: allLogs.isEmpty
                      ? Center(
                          child: Text(
                            '暂无诊断日志记录',
                            style: TextStyle(fontSize: 13, color: p.textDim),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: allLogs.length,
                          separatorBuilder: (_, __) => Divider(
                            height: 12,
                            color: p.outline.withValues(alpha: 0.5),
                          ),
                          itemBuilder: (context, index) {
                            final item = allLogs[index];
                            final level = item.entry.level;
                            final levelColor = level == 'error'
                                ? p.danger
                                : level == 'warn'
                                    ? p.warning
                                    : p.accent;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  fmtTime(item.entry.timestamp),
                                  style: AppTheme.monoStyle(
                                    fontSize: 11.5,
                                    color: p.textDim,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: levelColor.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    level.toUpperCase(),
                                    style: AppTheme.monoStyle(
                                      fontSize: 10,
                                      weight: AppWeight.bold,
                                      color: levelColor,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.surfaceHigh,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    item.node,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: p.textDim,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    item.entry.message,
                                    style: AppTheme.monoStyle(
                                      fontSize: 12,
                                      color: p.text,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _logChip(String label, bool selected, VoidCallback onTap) {
    final p = context.palette;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: selected ? AppWeight.bold : AppWeight.regular,
        color: selected ? p.brand : p.textDim,
      ),
      selectedColor: p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14),
      backgroundColor: p.surfaceHigh,
      side: BorderSide(color: selected ? p.brand : p.outline),
      onSelected: (_) => onTap(),
    );
  }

  Widget _sidebarEmpty(BuildContext context) {
    final p = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Text(
          '点击下方「新建连接」或从本机 SSH 配置导入主机。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: p.textDim, height: 1.5),
        ),
      ),
    );
  }

  Widget _sidebarFooter(BuildContext context, AppController controller) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.outline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: () => _edit(context, controller, null),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('新建连接'),
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: '从 ~/.ssh/config 导入',
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 12,
                ),
                minimumSize: Size.zero,
              ),
              onPressed: () => _importSshConfig(context, controller),
              child: const Icon(Icons.file_download_outlined, size: 19),
            ),
          ),
        ],
      ),
    );
  }

  // ----------------------------------------------------------- 窄屏单栏布局

  Widget _buildCompactLayout(BuildContext context, AppController controller) {
    final sessions = controller.sessions;
    final visible = _filteredSessions(sessions);

    return Scaffold(
      appBar: AppBar(
        title: const Text('SSH Tunnal'),
        actions: [
          if (isDesktop)
            IconButton(
              tooltip: '悬浮窗模式',
              onPressed: () => controller.setFloatingMode(true),
              icon: const Icon(Icons.picture_in_picture_alt_rounded, size: 20),
            ),
          IconButton(
            tooltip: '从 ~/.ssh/config 导入',
            onPressed: () => _importSshConfig(context, controller),
            icon: const Icon(Icons.file_download_outlined, size: 21),
          ),
          IconButton(
            tooltip: '设置',
            onPressed: () => _openSettings(context),
            icon: const Icon(Icons.settings_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: _addButton(context, controller),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: _summary(context, controller),
          ),
          if (sessions.length >= 4 || _query.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: _searchField(context),
            ),
          Expanded(
            child: sessions.isEmpty
                ? _emptyState(context, controller)
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final session = visible[index];
                      return Padding(
                        key: ValueKey(session.profile.id),
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _ProfileCard(
                          session: session,
                          onOpen: () => _open(context, session, controller),
                          onContextMenu: (pos) => _showNodeContextMenu(
                            context,
                            pos,
                            session,
                            controller,
                          ),
                          onEdit: () =>
                              _edit(context, controller, session.profile),
                          onDuplicate: () => _duplicate(
                            context,
                            controller,
                            session.profile.id,
                          ),
                          onLogs: () => LogsSheet.show(context, session),
                          onDelete: () => _confirmDelete(
                            context,
                            controller,
                            session.profile,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final p = context.palette;
    return TextField(
      controller: _search,
      onChanged: (v) => setState(() => _query = v),
      style: TextStyle(fontSize: 13, color: p.text),
      decoration: InputDecoration(
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 11,
          vertical: 9,
        ),
        hintText: '搜索主机名称或地址…',
        prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.textDim),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close_rounded, size: 15),
                onPressed: () {
                  _search.clear();
                  setState(() => _query = '');
                },
              ),
      ),
    );
  }

  Widget _addButton(BuildContext context, AppController controller) {
    return FloatingActionButton.extended(
      onPressed: () => _edit(context, controller, null),
      backgroundColor: context.palette.brand,
      foregroundColor: Colors.white,
      icon: const Icon(Icons.add_rounded),
      label: const Text('新建连接'),
    );
  }

  Widget _summary(BuildContext context, AppController controller) {
    final p = context.palette;
    final anyOnline = controller.onlineCount > 0;
    final anyActive = controller.anyActive;
    return GlassCard(
      highlight: anyOnline,
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: StatPill(
                        label: '在线连接',
                        value:
                            '${controller.onlineCount}/${controller.sessions.length}',
                        color: anyOnline ? p.success : p.textDim,
                        icon: Icons.dns_rounded,
                        compact: true,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: StatPill(
                        label: '活动隧道',
                        value: '${controller.activeTunnelCount}',
                        color: p.accent,
                        icon: Icons.hub_rounded,
                        compact: true,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              _powerActionButton(context, controller, anyActive),
            ],
          ),
          ValueListenableBuilder<int>(
            valueListenable: controller.globalTraffic,
            builder: (context, _, __) {
              final up = controller.totalBytesUpPerSec;
              final down = controller.totalBytesDownPerSec;
              if (!anyOnline && up == 0 && down == 0) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    InfoBadge(label: '↑ ${formatSpeed(up)}', color: p.brand),
                    const SizedBox(width: 8),
                    InfoBadge(label: '↓ ${formatSpeed(down)}', color: p.accent),
                    const Spacer(),
                    Text(
                      '${controller.totalActiveConnections} 活动连接',
                      style: AppTheme.monoStyle(fontSize: 11, color: p.textDim),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _powerActionButton(
    BuildContext context,
    AppController controller,
    bool anyActive,
  ) {
    final p = context.palette;
    return TactileIconButton(
      icon: anyActive ? Icons.power_settings_new_rounded : Icons.bolt_rounded,
      tooltip: anyActive ? '全部断开' : '全部连接',
      size: 36,
      iconSize: 20,
      radius: 13,
      color: anyActive ? p.danger : Colors.white,
      backgroundColor: anyActive ? p.danger.withValues(alpha: 0.16) : p.brand,
      onTap: controller.sessions.isEmpty
          ? null
          : () {
              if (anyActive) {
                controller.disconnectAll();
              } else {
                controller.connectAll();
              }
            },
    );
  }

  Widget _emptyState(BuildContext context, AppController controller) {
    final p = context.palette;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 82,
                height: 82,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      p.brand.withValues(alpha: p.isDark ? 0.28 : 0.16),
                      p.accent.withValues(alpha: p.isDark ? 0.14 : 0.08),
                    ],
                  ),
                  border: Border.all(color: p.brand.withValues(alpha: 0.28)),
                ),
                child: Icon(Icons.hub_rounded, size: 38, color: p.accent),
              ),
              const SizedBox(height: 20),
              Text(
                '还没有连接',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: AppWeight.bold,
                  color: p.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '添加一台被穿透主机，登录后会自动扫描其监听端口并建立隧道。支持桌面悬浮窗监控、右键快捷菜单与全局端口总览。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.textDim, height: 1.55),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _edit(context, controller, null),
                    icon: const Icon(Icons.add_rounded, size: 19),
                    label: const Text('新建连接'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _importSshConfig(context, controller),
                    icon: const Icon(Icons.file_download_outlined, size: 18),
                    label: const Text('导入 SSH Config'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ----------------------------------------------------------- 节点右键菜单

  void _showNodeContextMenu(
    BuildContext context,
    Offset pos,
    SshSession session,
    AppController controller,
  ) {
    final profile = session.profile;
    final active = session.isOnline || session.isBusy;
    final activeTunnels = session.tunnels.where((t) => t.active).toList();
    final sshCmd = buildSshCommand(profile);

    showAppContextMenu(context, pos, [
      ContextMenuAction(
        label: active ? '断开连接' : '立即连接',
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
        label: '快速添加自定义端口映射…',
        icon: Icons.add_link_rounded,
        onTap: () => showQuickAddMappingDialog(
          context,
          initialSession: session,
          allSessions: controller.sessions,
        ),
      ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '复制 SSH 登录命令',
        icon: Icons.terminal_rounded,
        onTap: () => copyTextWithFeedback(
          context,
          sshCmd,
          message: '已复制 $sshCmd',
        ),
      ),
      ContextMenuAction(
        label: '复制主机地址',
        trailing: '${profile.host}:${profile.port}',
        icon: Icons.copy_rounded,
        onTap: () =>
            copyTextWithFeedback(context, '${profile.host}:${profile.port}'),
      ),
      if (activeTunnels.isNotEmpty)
        ContextMenuAction(
          label: '复制全部活动转发 (${activeTunnels.length})',
          icon: Icons.copy_all_rounded,
          onTap: () {
            final lan = !isLoopbackBind(profile.localBindAddress);
            final host =
                lan ? (lanIpv4Notifier.value ?? '0.0.0.0') : '127.0.0.1';
            final text = activeTunnels
                .map((t) =>
                    '${t.alias ?? t.process ?? 'port-${t.remotePort}'}: $host:${t.localPort}')
                .join('\n');
            copyTextWithFeedback(
              context,
              text,
              message: '已复制 ${activeTunnels.length} 条转发地址',
            );
          },
        ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '查看诊断日志',
        icon: Icons.receipt_long_rounded,
        onTap: () => LogsSheet.show(context, session),
      ),
      ContextMenuAction(
        label: '编辑连接',
        icon: Icons.edit_outlined,
        onTap: () => _edit(context, controller, profile),
      ),
      ContextMenuAction(
        label: '复制节点配置',
        icon: Icons.content_copy_rounded,
        onTap: () => _duplicate(context, controller, profile.id),
      ),
      const ContextMenuDivider(),
      ContextMenuAction(
        label: '删除连接',
        icon: Icons.delete_outline_rounded,
        danger: true,
        onTap: () => _confirmDelete(context, controller, profile),
      ),
    ]);
  }

  // ------------------------------------------------------------------ 交互

  void _openSettings(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  Future<void> _open(
    BuildContext context,
    SshSession session,
    AppController controller,
  ) async {
    await Navigator.of(context).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (_, animation, __) => FadeTransition(
          opacity: animation,
          child: DetailPage(
            session: session,
            onEdit: () => _edit(context, controller, session.profile),
            onDuplicate: () =>
                _duplicate(context, controller, session.profile.id),
            onDelete: () {
              Navigator.of(context).pop();
              _confirmDelete(context, controller, session.profile);
            },
          ),
        ),
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    AppController controller,
    SshProfile? profile,
  ) async {
    final secrets = profile == null
        ? const SshSecrets()
        : await controller.secretsFor(profile.id);
    if (!context.mounted) return;
    final createdOrUpdatedId = await ProfileSheet.show(
      context,
      profile: profile,
      secrets: secrets,
      onSave: controller.saveProfile,
    );
    if (createdOrUpdatedId != null && mounted) {
      setState(() {
        _selectedId = createdOrUpdatedId;
        _section = _WorkspaceSection.nodes;
      });
    }
  }

  Future<void> _duplicate(
    BuildContext context,
    AppController controller,
    String id,
  ) async {
    final copy = await controller.duplicateProfile(id);
    if (copy != null && mounted) {
      setState(() => _selectedId = copy.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已复制连接「${copy.name}」'),
            duration: const Duration(milliseconds: 1400),
          ),
        );
      }
    }
  }

  Future<void> _importSshConfig(
    BuildContext context,
    AppController controller,
  ) async {
    final entries = await loadLocalSshConfig();
    if (!context.mounted) return;
    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未在 ~/.ssh/config 中发现可导入的主机配置')),
      );
      return;
    }

    final selected = <int>{for (var i = 0; i < entries.length; i++) i};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final p = context.palette;
          return AlertDialog(
            title: Text('从 ~/.ssh/config 导入 (${entries.length})'),
            content: SizedBox(
              width: 440,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final e = entries[i];
                    return CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: selected.contains(i),
                      title: Text(
                        e.alias,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: AppWeight.bold,
                          color: p.text,
                        ),
                      ),
                      subtitle: Text(
                        '${e.user}@${e.hostName}:${e.port}'
                        '${e.identityFile != null ? ' · 私钥' : ''}',
                        style: AppTheme.monoStyle(
                          fontSize: 11.5,
                          color: p.textDim,
                        ),
                      ),
                      onChanged: (checked) {
                        setDialogState(() {
                          if (checked == true) {
                            selected.add(i);
                          } else {
                            selected.remove(i);
                          }
                        });
                      },
                    );
                  },
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.of(context).pop(true),
                child: Text('导入 (${selected.length})'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true) return;

    var imported = 0;
    String? firstId;
    for (final i in selected) {
      final e = entries[i];
      final keyContent = e.identityFile != null
          ? await readPrivateKeyFile(e.identityFile!)
          : null;
      final id = '${DateTime.now().microsecondsSinceEpoch}-$i';
      firstId ??= id;
      final profile = SshProfile(
        id: id,
        name: e.alias,
        host: e.hostName,
        port: e.port,
        username: e.user,
        authMode: keyContent != null ? AuthMode.key : AuthMode.password,
      );
      await controller.saveProfile(
        profile,
        SshSecrets(privateKey: keyContent),
      );
      imported++;
    }
    if (mounted) {
      if (firstId != null) {
        setState(() {
          _selectedId = firstId;
          _section = _WorkspaceSection.nodes;
        });
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已导入 $imported 个主机配置')),
        );
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    AppController controller,
    SshProfile profile,
  ) async {
    final p = context.palette;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除连接'),
        content: Text('确定删除「${profile.name}」吗？本地保存的凭据也会一并清除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: p.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await controller.removeProfile(profile.id);
    if (mounted && _selectedId == profile.id) {
      setState(() => _selectedId = null);
    }
  }
}

/// 桌面侧边栏紧凑节点卡片（带左侧状态色条与右键快捷菜单）。
class _SidebarNodeCard extends StatefulWidget {
  const _SidebarNodeCard({
    required this.session,
    required this.selected,
    required this.onSelect,
    required this.onContextMenu,
  });

  final SshSession session;
  final bool selected;
  final VoidCallback onSelect;
  final ValueChanged<Offset> onContextMenu;

  @override
  State<_SidebarNodeCard> createState() => _SidebarNodeCardState();
}

class _SidebarNodeCardState extends State<_SidebarNodeCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final session = widget.session;
    final profile = session.profile;
    final color = linkStateColor(session.state, p);
    final connected = session.isOnline || session.isBusy;

    return RepaintBoundary(
      child: GestureDetector(
        onSecondaryTapDown: (d) => widget.onContextMenu(d.globalPosition),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Material(
            color: widget.selected
                ? p.brand.withValues(alpha: p.isDark ? 0.18 : 0.10)
                : (_hovered ? p.surfaceHigh : p.surface),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
              side: BorderSide(
                color: widget.selected
                    ? p.brand.withValues(alpha: 0.72)
                    : (_hovered ? p.outlineStrong : p.outline),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onSelect,
              hoverColor: p.brand.withValues(alpha: p.isDark ? 0.08 : 0.05),
              highlightColor: p.brand.withValues(alpha: p.isDark ? 0.16 : 0.10),
              splashColor: p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 左侧状态指示竖条
                    Container(
                      width: 3.5,
                      color: session.state == LinkState.idle
                          ? Colors.transparent
                          : color,
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(9, 9, 6, 9),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                GradientAvatar(
                                  label: profile.name,
                                  seed: profile.id,
                                  size: 32,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        profile.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: AppWeight.bold,
                                          color: p.text,
                                        ),
                                      ),
                                      const SizedBox(height: 1.5),
                                      Text(
                                        '${profile.username}@${profile.host}:${profile.port}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTheme.monoStyle(
                                          fontSize: 10.5,
                                          color: p.textDim,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Transform.scale(
                                  scale: 0.74,
                                  child: Switch(
                                    value: connected,
                                    onChanged: (value) {
                                      if (value) {
                                        session.connect();
                                      } else {
                                        session.disconnect();
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                            if (session.state != LinkState.idle ||
                                session.tunnels.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Row(
                                children: [
                                  Expanded(
                                    child: ValueListenableBuilder<int>(
                                      valueListenable: session.traffic,
                                      builder: (context, _, __) {
                                        final hasRate = session.isOnline &&
                                            (session.bytesUpPerSec > 0 ||
                                                session.bytesDownPerSec > 0);
                                        final text = hasRate
                                            ? '↑${formatSpeed(session.bytesUpPerSec)} ↓${formatSpeed(session.bytesDownPerSec)}'
                                            : (session.message ??
                                                linkStateLabel(session.state));
                                        return Text(
                                          text,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.monoStyle(
                                            fontSize: 10.5,
                                            color: hasRate ? p.accent : color,
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  if (session.tunnels.isNotEmpty)
                                    Text(
                                      '${session.activeTunnels}/${session.tunnels.length} 端口',
                                      style: AppTheme.monoStyle(
                                        fontSize: 10.5,
                                        color: p.textDim,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏单栏连接卡片（支持右键快捷菜单）。
class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.session,
    required this.onOpen,
    required this.onContextMenu,
    required this.onEdit,
    required this.onDuplicate,
    required this.onLogs,
    required this.onDelete,
  });

  final SshSession session;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onContextMenu;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onLogs;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final profile = session.profile;
    final color = linkStateColor(session.state, p);
    final connected = session.isOnline || session.isBusy;
    final lanEnabled = !isLoopbackBind(profile.localBindAddress);

    return GestureDetector(
      onSecondaryTapDown: (d) => onContextMenu(d.globalPosition),
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(14, 13, 12, 12),
        highlight: session.isOnline,
        onTap: onOpen,
        child: Column(
          children: [
            Row(
              children: [
                GradientAvatar(
                  label: profile.name,
                  seed: profile.id,
                  heroTag: 'avatar-${profile.id}',
                ),
                const SizedBox(width: 13),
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
                                fontSize: 15.5,
                                fontWeight: AppWeight.bold,
                                color: p.text,
                              ),
                            ),
                          ),
                          if (lanEnabled) ...[
                            const SizedBox(width: 6),
                            Icon(
                              Icons.lan_outlined,
                              size: 13.5,
                              color: p.accent,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${profile.username}@${profile.host}:${profile.port}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.monoStyle(
                          fontSize: 12,
                          color: p.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                StatusDot(
                  color: color,
                  pulsing:
                      session.isBusy || session.state == LinkState.retrying,
                ),
                const SizedBox(width: 2),
                Switch(
                  value: connected,
                  onChanged: (value) {
                    if (value) {
                      session.connect();
                    } else {
                      session.disconnect();
                    }
                  },
                ),
                PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: 18,
                    color: p.textDim,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'edit':
                        onEdit();
                      case 'duplicate':
                        onDuplicate();
                      case 'logs':
                        onLogs();
                      case 'delete':
                        onDelete();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('编辑连接')),
                    PopupMenuItem(value: 'duplicate', child: Text('复制连接')),
                    PopupMenuItem(value: 'logs', child: Text('诊断日志')),
                    PopupMenuItem(value: 'delete', child: Text('删除连接')),
                  ],
                ),
              ],
            ),
            if (session.state != LinkState.idle)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: ValueListenableBuilder<int>(
                  valueListenable: session.traffic,
                  builder: (context, _, __) {
                    final hasRate = session.isOnline &&
                        (session.bytesUpPerSec > 0 ||
                            session.bytesDownPerSec > 0);
                    return Row(
                      children: [
                        Flexible(
                          child: Text(
                            hasRate
                                ? '↑${formatSpeed(session.bytesUpPerSec)} ↓${formatSpeed(session.bytesDownPerSec)}'
                                : (session.message ??
                                    linkStateLabel(session.state)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 12,
                              color: hasRate ? p.accent : color,
                            ),
                          ),
                        ),
                        const Spacer(),
                        if (session.isOnline && session.rttMs != null) ...[
                          Text(
                            '${session.rttMs}ms',
                            style: AppTheme.monoStyle(
                              fontSize: 11.5,
                              color: rttColor(session.rttMs!, p),
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        if (session.tunnels.isNotEmpty)
                          Text(
                            '${session.activeTunnels}/${session.tunnels.length} 端口',
                            style: AppTheme.monoStyle(
                              fontSize: 12,
                              color: p.textDim,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
