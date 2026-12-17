import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/net_info.dart';
import '../core/ssh_config_parser.dart';
import '../core/ssh_session.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'detail_page.dart';
import 'logs_sheet.dart';
import 'profile_sheet.dart';
import 'settings_page.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  String? _selectedId;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<SshSession> _filteredSessions(List<SshSession> all) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all.where((s) {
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

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final width = MediaQuery.sizeOf(context).width;
    // 820px 及以上启用桌面分栏工作台；默认桌面窗口为 880x640，开箱即享主从分栏体验。
    if (width >= 820) {
      return _buildDesktopWorkspace(context, controller);
    }
    return _buildCompactLayout(context, controller);
  }

  // ----------------------------------------------------------- 桌面主从分栏

  Widget _buildDesktopWorkspace(
    BuildContext context,
    AppController controller,
  ) {
    final p = context.palette;
    final sessions = controller.sessions;
    final visible = _filteredSessions(sessions);
    final selected = _resolveSelected(sessions);

    return Scaffold(
      body: Row(
        children: [
          // 左侧导航与节点栏
          Container(
            width: 300,
            decoration: BoxDecoration(
              color: p.surface,
              border: Border(right: BorderSide(color: p.outline)),
            ),
            child: Column(
              children: [
                _sidebarHeader(context, controller),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  child: _sidebarSummary(context, controller),
                ),
                if (sessions.length >= 3 || _query.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    child: _searchField(context),
                  ),
                Expanded(
                  child: sessions.isEmpty
                      ? _sidebarEmpty(context)
                      : visible.isEmpty
                          ? Center(
                              child: Text(
                                '没有匹配的节点',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: p.textDim,
                                ),
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                              itemCount: visible.length,
                              itemBuilder: (context, index) {
                                final session = visible[index];
                                final isSelected =
                                    selected?.profile.id == session.profile.id;
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: _SidebarNodeCard(
                                    session: session,
                                    selected: isSelected,
                                    onSelect: () => setState(
                                      () => _selectedId = session.profile.id,
                                    ),
                                    onEdit: () => _edit(
                                      context,
                                      controller,
                                      session.profile,
                                    ),
                                    onDuplicate: () => _duplicate(
                                      context,
                                      controller,
                                      session.profile.id,
                                    ),
                                    onLogs: () =>
                                        LogsSheet.show(context, session),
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
                _sidebarFooter(context, controller),
              ],
            ),
          ),
          // 右侧详情主工作区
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
      ),
    );
  }

  Widget _sidebarHeader(BuildContext context, AppController controller) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [p.brand, p.accent],
              ),
            ),
            child: const Icon(
              Icons.hub_rounded,
              size: 18,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'SSH Tunnal',
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: AppWeight.bold,
                color: p.text,
              ),
            ),
          ),
          IconButton(
            tooltip: '设置',
            onPressed: () => _openSettings(context),
            icon: Icon(Icons.settings_rounded, size: 20, color: p.textDim),
          ),
        ],
      ),
    );
  }

  Widget _sidebarSummary(BuildContext context, AppController controller) {
    final p = context.palette;
    final anyActive = controller.anyActive;
    final anyOnline = controller.onlineCount > 0;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: anyOnline ? p.brand.withValues(alpha: 0.35) : p.outline,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '在线节点',
                      style: TextStyle(fontSize: 10.5, color: p.textDim),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${controller.onlineCount}/${controller.sessions.length}',
                      style: AppTheme.monoStyle(
                        fontSize: 15,
                        weight: AppWeight.bold,
                        color: anyOnline ? p.success : p.textDim,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '活动隧道',
                      style: TextStyle(fontSize: 10.5, color: p.textDim),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${controller.activeTunnelCount}',
                      style: AppTheme.monoStyle(
                        fontSize: 15,
                        weight: AppWeight.bold,
                        color: p.accent,
                      ),
                    ),
                  ],
                ),
              ),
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
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Icon(Icons.arrow_upward_rounded, size: 11, color: p.brand),
                    const SizedBox(width: 2),
                    Text(
                      formatSpeed(up),
                      style: AppTheme.monoStyle(fontSize: 11, color: p.textDim),
                    ),
                    const SizedBox(width: 12),
                    Icon(
                      Icons.arrow_downward_rounded,
                      size: 11,
                      color: p.accent,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      formatSpeed(down),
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

  Widget _sidebarEmpty(BuildContext context) {
    final p = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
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
                      return StaggeredItem(
                        key: ValueKey(session.profile.id),
                        index: index,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ProfileCard(
                            session: session,
                            onOpen: () => _open(context, session, controller),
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
          horizontal: 12,
          vertical: 10,
        ),
        hintText: '搜索主机名称或地址…',
        prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.textDim),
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
                    InfoBadge(
                      label: '↑ ${formatSpeed(up)}',
                      color: p.brand,
                    ),
                    const SizedBox(width: 8),
                    InfoBadge(
                      label: '↓ ${formatSpeed(down)}',
                      color: p.accent,
                    ),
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
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      decoration: BoxDecoration(
        color: anyActive ? p.danger.withValues(alpha: 0.16) : p.brand,
        borderRadius: BorderRadius.circular(14),
      ),
      child: IconButton(
        tooltip: anyActive ? '全部断开' : '全部连接',
        onPressed: controller.sessions.isEmpty
            ? null
            : () {
                if (anyActive) {
                  controller.disconnectAll();
                } else {
                  controller.connectAll();
                }
              },
        icon: Icon(
          anyActive ? Icons.power_settings_new_rounded : Icons.bolt_rounded,
          color: anyActive ? p.danger : Colors.white,
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppController controller) {
    final p = context.palette;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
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
                '添加一台被穿透主机，登录后会自动扫描其监听端口并建立隧道。支持密码/私钥认证、局域网共享与实时速率监控。',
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
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 220),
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
      setState(() => _selectedId = createdOrUpdatedId);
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
      if (firstId != null) setState(() => _selectedId = firstId);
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

/// 桌面左侧栏紧凑节点卡片。
class _SidebarNodeCard extends StatelessWidget {
  const _SidebarNodeCard({
    required this.session,
    required this.selected,
    required this.onSelect,
    required this.onEdit,
    required this.onDuplicate,
    required this.onLogs,
    required this.onDelete,
  });

  final SshSession session;
  final bool selected;
  final VoidCallback onSelect;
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

    return GlassCard(
      padding: const EdgeInsets.fromLTRB(11, 10, 8, 10),
      radius: 14,
      highlight: session.isOnline,
      selected: selected,
      onTap: onSelect,
      child: Column(
        children: [
          Row(
            children: [
              GradientAvatar(
                label: profile.name,
                seed: profile.id,
                size: 36,
              ),
              const SizedBox(width: 10),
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
                              fontSize: 13.5,
                              fontWeight: AppWeight.bold,
                              color: p.text,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        StatusDot(color: color, size: 8, pulsing: connected),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${profile.username}@${profile.host}:${profile.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.monoStyle(fontSize: 11, color: p.textDim),
                    ),
                  ],
                ),
              ),
              Transform.scale(
                scale: 0.78,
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
            const SizedBox(height: 6),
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
                          : (session.message ?? linkStateLabel(session.state));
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
                    style: AppTheme.monoStyle(fontSize: 10.5, color: p.textDim),
                  ),
                const SizedBox(width: 2),
                PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  constraints: const BoxConstraints(
                    minWidth: 24,
                    minHeight: 24,
                  ),
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: 15,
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
          ],
        ],
      ),
    );
  }
}

/// 窄屏单栏连接卡片。
class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.session,
    required this.onOpen,
    required this.onEdit,
    required this.onDuplicate,
    required this.onLogs,
    required this.onDelete,
  });

  final SshSession session;
  final VoidCallback onOpen;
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

    return GlassCard(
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
                      style: AppTheme.monoStyle(fontSize: 12, color: p.textDim),
                    ),
                  ],
                ),
              ),
              StatusDot(color: color, pulsing: connected),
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
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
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
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: session.state == LinkState.idle
                ? const SizedBox(width: double.infinity, height: 0)
                : Padding(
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
          ),
        ],
      ),
    );
  }
}
