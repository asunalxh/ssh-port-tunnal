import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/ssh_session.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'detail_page.dart';
import 'profile_sheet.dart';
import 'settings_page.dart';
import 'widgets.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final sessions = controller.sessions;

    return Scaffold(
      appBar: AppBar(
        title: const Text('SSH Tunnal'),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SettingsPage(),
              ),
            ),
            icon: const Icon(Icons.settings_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: _addButton(context, controller),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            child: _summary(context, controller),
          ),
          Expanded(
            child: sessions.isEmpty
                ? _emptyState(context, controller)
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                    itemCount: sessions.length,
                    itemBuilder: (context, index) {
                      final session = sessions[index];
                      return StaggeredItem(
                        key: ValueKey(session.profile.id),
                        index: index,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ProfileCard(
                            session: session,
                            onOpen: () => _open(context, session, controller),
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
    return GlassCard(
      highlight: anyOnline,
      child: Row(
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
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: StatPill(
                    label: '活动隧道',
                    value: '${controller.activeTunnelCount}',
                    color: p.accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _summaryAction(context, controller, anyOnline),
        ],
      ),
    );
  }

  Widget _summaryAction(
    BuildContext context,
    AppController controller,
    bool anyOnline,
  ) {
    final p = context.palette;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      decoration: BoxDecoration(
        color: anyOnline ? p.danger.withValues(alpha: 0.16) : p.brand,
        borderRadius: BorderRadius.circular(16),
      ),
      child: IconButton(
        tooltip: anyOnline ? '全部断开' : '全部连接',
        onPressed: controller.sessions.isEmpty
            ? null
            : () {
                if (anyOnline) {
                  controller.disconnectAll();
                } else {
                  controller.connectAll();
                }
              },
        icon: Icon(
          anyOnline ? Icons.power_settings_new_rounded : Icons.bolt_rounded,
          color: anyOnline ? p.danger : Colors.white,
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppController controller) {
    final p = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                gradient: LinearGradient(
                  colors: [
                    p.brand.withValues(alpha: p.isDark ? 0.25 : 0.16),
                    p.accent.withValues(alpha: p.isDark ? 0.12 : 0.08),
                  ],
                ),
              ),
              child: Icon(Icons.hub_rounded, size: 38, color: p.accent),
            ),
            const SizedBox(height: 20),
            Text(
              '还没有连接',
              style: TextStyle(
                fontSize: 17,
                fontWeight: AppWeight.bold,
                color: p.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '添加一台被穿透主机，登录后会自动扫描其监听端口并建立隧道。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: p.textDim, height: 1.5),
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: () => _edit(context, controller, null),
              icon: const Icon(Icons.add_rounded, size: 20),
              label: const Text('新建连接'),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ 交互

  Future<void> _open(
    BuildContext context,
    SshSession session,
    AppController controller,
  ) async {
    await Navigator.of(context).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (_, animation, __) => FadeTransition(
          opacity: animation,
          child: DetailPage(
            session: session,
            onEdit: () => _edit(context, controller, session.profile),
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
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.palette.surface,
      builder: (_) => ProfileSheet(
        profile: profile,
        secrets: secrets,
        onSave: controller.saveProfile,
      ),
    );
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
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.session, required this.onOpen});

  final SshSession session;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final profile = session.profile;
    final color = linkStateColor(session.state, p);
    final connected = session.isOnline || session.isBusy;

    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      highlight: session.isOnline,
      onTap: onOpen,
      child: Column(
        children: [
          Row(
            children: [
              GradientAvatar(
                label: profile.name,
                heroTag: 'avatar-${profile.id}',
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: AppWeight.bold,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${profile.username}@${profile.host}:${profile.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.textDim),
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
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: session.state == LinkState.idle
                ? const SizedBox(width: double.infinity, height: 0)
                : Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            session.message ?? linkStateLabel(session.state),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: color),
                          ),
                        ),
                        const Spacer(),
                        if (session.tunnels.isNotEmpty)
                          Text(
                            '${session.activeTunnels}/${session.tunnels.length} 端口',
                            style: TextStyle(fontSize: 12, color: p.textDim),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
