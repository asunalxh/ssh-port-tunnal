import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/ssh_session.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'detail_page.dart';
import 'profile_sheet.dart';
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
            onPressed: () => showSettingsSheet(context, controller),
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
      backgroundColor: AppColors.seed,
      foregroundColor: Colors.white,
      icon: const Icon(Icons.add_rounded),
      label: const Text('新建连接'),
    );
  }

  Widget _summary(BuildContext context, AppController controller) {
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
                    color: anyOnline ? AppColors.green : AppColors.textDim,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: StatPill(
                    label: '活动隧道',
                    value: '${controller.activeTunnelCount}',
                    color: AppColors.cyan,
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
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      decoration: BoxDecoration(
        color: anyOnline
            ? AppColors.red.withValues(alpha: 0.16)
            : AppColors.seed,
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
          color: anyOnline ? AppColors.red : Colors.white,
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppController controller) {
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
                    AppColors.seed.withValues(alpha: 0.25),
                    AppColors.cyan.withValues(alpha: 0.12),
                  ],
                ),
              ),
              child: const Icon(
                Icons.hub_rounded,
                size: 38,
                color: AppColors.cyan,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              '还没有连接',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              '添加一台被穿透主机，登录后会自动扫描其监听端口并建立反向隧道。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.textDim, height: 1.5),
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
      backgroundColor: AppColors.surface,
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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surfaceHigh,
        title: const Text('删除连接'),
        content: Text('确定删除「${profile.name}」吗？本地保存的凭据也会一并清除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red),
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
  const _ProfileCard({
    required this.session,
    required this.onOpen,
  });

  final SshSession session;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final profile = session.profile;
    final color = linkStateColor(session.state);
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
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${profile.username}@${profile.host}:${profile.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textDim,
                      ),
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
                        Text(
                          session.message ?? linkStateLabel(session.state),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: color),
                        ),
                        const Spacer(),
                        if (session.tunnels.isNotEmpty)
                          Text(
                            '${session.activeTunnels}/${session.tunnels.length} 端口',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textDim,
                            ),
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

// --------------------------------------------------------------------- 设置

Future<void> showSettingsSheet(
  BuildContext context,
  AppController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    backgroundColor: AppColors.surface,
    builder: (context) => ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: const _SettingsSheet(),
    ),
  );
}

class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet();

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.outline,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            '设置',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('开机自启动'),
            subtitle: const Text(
              '桌面端写入系统登录项',
              style: TextStyle(fontSize: 12, color: AppColors.textDim),
            ),
            value: controller.autostart,
            onChanged: controller.setAutostart,
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('自启动时无界面运行'),
            subtitle: const Text(
              '后台自动建立隧道，可从托盘唤醒',
              style: TextStyle(fontSize: 12, color: AppColors.textDim),
            ),
            value: controller.startHeadless,
            onChanged: controller.setStartHeadless,
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('关闭窗口时最小化到托盘'),
            subtitle: const Text(
              '仅在桌面端生效',
              style: TextStyle(fontSize: 12, color: AppColors.textDim),
            ),
            value: controller.minimizeToTray,
            onChanged: controller.setMinimizeToTray,
          ),
          const Divider(height: 30),
          const Text(
            '关于',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            'SSH Tunnal · 自动端口转发\n'
            '登录被穿透端后执行内置命令扫描其本地监听端口，'
            '再按需建立隧道映射到本机 127.0.0.1。',
            style: TextStyle(
              fontSize: 12.5,
              color: AppColors.textDim,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }
}
