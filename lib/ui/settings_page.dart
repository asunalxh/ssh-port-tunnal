import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../core/autostart.dart';
import '../core/ssh_engine.dart';
import '../core/updater.dart';
import '../data/credential_vault.dart';
import '../data/store.dart';
import '../state/controller.dart';
import '../theme.dart';
import '../version.dart';
import 'floating_widget.dart';
import 'widgets.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Section(
                  title: '外观',
                  icon: Icons.palette_outlined,
                  child: _appearance(context, controller),
                ),
                _Section(
                  title: '启动',
                  icon: Icons.rocket_launch_outlined,
                  child: _startup(context, controller),
                ),
                _Section(
                  title: '端口',
                  icon: Icons.tune_rounded,
                  child: _ports(context, controller),
                ),
                _Section(
                  title: '连接',
                  icon: Icons.hub_outlined,
                  child: _connections(context, controller),
                ),
                _Section(
                  title: '空闲断开',
                  icon: Icons.timer_outlined,
                  child: _idle(context, controller),
                ),
                _Section(
                  title: '安全与密钥存储',
                  icon: Icons.verified_user_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _SecretStorageSelector(controller: controller),
                      const Divider(height: 28),
                      _knownHosts(context, controller),
                    ],
                  ),
                ),
                _Section(
                  title: '配置备份',
                  icon: Icons.import_export_rounded,
                  child: _backup(context, controller),
                ),
                _Section(
                  title: '更新',
                  icon: Icons.system_update_alt_rounded,
                  child: _UpdateTile(controller: controller),
                ),
                _Section(
                  title: '关于',
                  icon: Icons.info_outline_rounded,
                  child: _about(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ 外观

  Widget _appearance(BuildContext context, AppController controller) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('主题', style: TextStyle(fontSize: 14.5, color: p.text)),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: ThemeMode.system,
                label: Text('跟随系统'),
                icon: Icon(Icons.brightness_auto_rounded, size: 17),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                label: Text('浅色'),
                icon: Icon(Icons.light_mode_rounded, size: 17),
              ),
              ButtonSegment(
                value: ThemeMode.dark,
                label: Text('深色'),
                icon: Icon(Icons.dark_mode_rounded, size: 17),
              ),
            ],
            selected: {controller.themeMode},
            onSelectionChanged: (value) =>
                controller.setThemeMode(value.first),
          ),
        ),
        const SizedBox(height: 10),
        _switchRow(
          context,
          title: '端口默认使用紧凑列表视图',
          subtitle: '端口数量较多时单行展示更高效，也可在详情页随时切换',
          value: controller.compactPortView,
          onChanged: controller.setCompactPortView,
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ 启动

  Widget _startup(BuildContext context, AppController controller) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isDesktop)
          _switchRow(
            context,
            title: '开机自启动',
            subtitle: controller.startHeadless
                ? '写入系统登录项，以无界面方式在后台运行（--headless）'
                : '写入系统登录项，登录时直接打开主界面',
            value: controller.autostart,
            onChanged: controller.setAutostart,
          ),
        _switchRow(
          context,
          title: '自启动时无界面运行',
          subtitle: '后台建立隧道，可从托盘唤醒（开启自启动时自动同步）',
          value: controller.startHeadless,
          onChanged: controller.setStartHeadless,
        ),
        if (isDesktop) ...[
          const SizedBox(height: 12),
          Text('关闭主窗口时', style: TextStyle(fontSize: 14.5, color: p.text)),
          const SizedBox(height: 4),
          Text(
            '可选择收到系统托盘、转为桌面置顶悬浮窗，或直接退出程序。',
            style: TextStyle(fontSize: 12, color: p.textDim),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<CloseWindowBehavior>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: CloseWindowBehavior.tray,
                  label: Text('收到托盘'),
                  icon: Icon(Icons.visibility_off_outlined, size: 16),
                ),
                ButtonSegment(
                  value: CloseWindowBehavior.floating,
                  label: Text('悬浮窗'),
                  icon: Icon(Icons.picture_in_picture_alt_rounded, size: 16),
                ),
                ButtonSegment(
                  value: CloseWindowBehavior.exit,
                  label: Text('直接退出'),
                  icon: Icon(Icons.exit_to_app_rounded, size: 16),
                ),
              ],
              selected: {controller.closeBehavior},
              onSelectionChanged: (value) =>
                  controller.setCloseBehavior(value.first),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('悬浮窗缩放', style: TextStyle(fontSize: 13.5, color: p.text)),
              const Spacer(),
              Wrap(
                spacing: 6,
                children: [
                  for (final preset in kFloatingScalePresets)
                    ChoiceChip(
                      label: Text(preset.label),
                      selected:
                          (controller.floatingScale - preset.scale).abs() <
                              0.03,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      labelStyle: AppTheme.monoStyle(
                        fontSize: 11.5,
                        color: (controller.floatingScale - preset.scale).abs() <
                                0.03
                            ? p.brand
                            : p.textDim,
                      ),
                      selectedColor: p.brand.withValues(
                        alpha: p.isDark ? 0.24 : 0.14,
                      ),
                      backgroundColor: p.surfaceHigh,
                      side: BorderSide(
                        color: (controller.floatingScale - preset.scale).abs() <
                                0.03
                            ? p.brand
                            : p.outline,
                      ),
                      onSelected: (_) =>
                          controller.setFloatingScale(preset.scale),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                controller.setFloatingMode(true);
              },
              icon: const Icon(Icons.picture_in_picture_alt_rounded, size: 18),
              label: const Text('立即切换为桌面悬浮窗'),
            ),
          ),
        ],
        if (!isDesktop)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Android 上后台常驻需要在原生层补充前台服务，详见 README。',
              style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------ 端口

  Widget _ports(BuildContext context, AppController controller) {
    final p = context.palette;
    final ports = controller.defaultOffPorts.toList()..sort();
    final isDefault = ports.length == 1 && ports.first == 22;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _switchRow(
          context,
          title: '默认关闭临时端口（≥ $kEphemeralPortStart）',
          subtitle: '自动跳过系统动态/临时监听端口，避免误映射大量临时口；仍可在详情页手动开启',
          value: controller.skipEphemeralPorts,
          onChanged: controller.setSkipEphemeralPorts,
        ),
        const Divider(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                '默认关闭的端口',
                style: TextStyle(fontSize: 14.5, color: p.text),
              ),
            ),
            if (!isDefault)
              TextButton(
                onPressed: () => controller.setDefaultOffPorts(const {22}),
                child: const Text('恢复默认（22）'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '这些端口在扫描到后不会自动转发，可用于跳过 22 之类的管理端口。'
          '只影响之后新发现的端口，已有开关不受影响。',
          style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final port in ports)
              InputChip(
                label: Text('$port'),
                labelStyle: AppTheme.monoStyle(fontSize: 13, color: p.text),
                backgroundColor: p.surfaceHigh,
                side: BorderSide(color: p.outline),
                deleteIconColor: p.textDim,
                onDeleted: () {
                  controller.setDefaultOffPorts(
                    controller.defaultOffPorts.where((x) => x != port).toSet(),
                  );
                },
              ),
            ActionChip(
              avatar: Icon(Icons.add_rounded, size: 16, color: p.brand),
              label: Text('添加端口', style: TextStyle(color: p.brand)),
              backgroundColor: p.surfaceHigh,
              side: BorderSide(color: p.outline),
              onPressed: () => _addPort(context, controller),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _addPort(
    BuildContext context,
    AppController controller,
  ) async {
    final textController = TextEditingController();
    String? error;
    try {
      final port = await showDialog<int>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('添加端口'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: textController,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  decoration: const InputDecoration(hintText: '1 - 65535'),
                  onSubmitted: (value) {
                    final parsed = int.tryParse(value.trim());
                    if (parsed == null || parsed < 1 || parsed > 65535) {
                      setDialogState(() => error = '请输入 1 - 65535 之间的端口号');
                      return;
                    }
                    Navigator.of(context).pop(parsed);
                  },
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    error!,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.palette.danger,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  final parsed = int.tryParse(textController.text.trim());
                  if (parsed == null || parsed < 1 || parsed > 65535) {
                    setDialogState(() => error = '请输入 1 - 65535 之间的端口号');
                    return;
                  }
                  Navigator.of(context).pop(parsed);
                },
                child: const Text('添加'),
              ),
            ],
          ),
        ),
      );
      if (port == null || port < 1 || port > 65535) return;
      await controller
          .setDefaultOffPorts({...controller.defaultOffPorts, port});
    } finally {
      textController.dispose();
    }
  }

  // ------------------------------------------------------------------ 连接

  Widget _connections(BuildContext context, AppController controller) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed:
                controller.sessions.isEmpty ? null : controller.connectAll,
            icon: const Icon(Icons.bolt_rounded, size: 19),
            label: const Text('全部连接'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: OutlinedButton.icon(
            onPressed:
                controller.sessions.isEmpty ? null : controller.disconnectAll,
            icon: const Icon(Icons.link_off_rounded, size: 19),
            label: const Text('全部断开'),
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ 空闲断开

  Widget _idle(BuildContext context, AppController controller) {
    final p = context.palette;
    final current = controller.idleTimeoutMinutes;
    final options = <int>{0, 5, 10, 30, 60, 120, current}.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '所有转发端口连续没有任何数据达到该时长后，自动断开 SSH 连接，'
          '且不会自动重连，需要手动再连接。0 表示关闭。',
          style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          initialValue: current,
          isDense: true,
          dropdownColor: p.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          iconEnabledColor: p.textDim,
          style: TextStyle(fontSize: 14, color: p.text),
          decoration: InputDecoration(
            labelText: '空闲自动断开',
            labelStyle: TextStyle(color: p.textDim),
            floatingLabelStyle: TextStyle(color: p.brand),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: p.outline),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: p.brand, width: 1.4),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: p.outline),
            ),
          ),
          items: [
            for (final minutes in options)
              DropdownMenuItem<int>(
                value: minutes,
                child: Text(
                  minutes == 0 ? '关闭' : '$minutes 分钟',
                  style: TextStyle(color: p.text),
                ),
              ),
          ],
          onChanged: (value) {
            if (value != null) controller.setIdleTimeoutMinutes(value);
          },
        ),
      ],
    );
  }

  // ------------------------------------------------------------- Known Hosts

  Widget _knownHosts(BuildContext context, AppController controller) {
    final p = context.palette;
    final hosts = controller.listKnownHosts();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                hosts.isEmpty
                    ? '暂无已记录的主机指纹（首次连接时会自动记录 TOFU 指纹）。'
                    : '已记录 ${hosts.length} 台主机的 SSH 指纹。重装系统后可在此移除旧指纹。',
                style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
              ),
            ),
            if (hosts.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: p.danger),
                onPressed: controller.clearKnownHosts,
                child: const Text('全部清除'),
              ),
          ],
        ),
        if (hosts.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (final h in hosts)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: p.surfaceHigh,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: p.outline),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          h.hostPort,
                          style: AppTheme.monoStyle(
                            fontSize: 12.5,
                            weight: AppWeight.bold,
                            color: p.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          h.fingerprint,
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
                  TactileIconButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: '移除指纹',
                    size: 30,
                    iconSize: 18,
                    radius: 8,
                    color: p.textDim,
                    onTap: () => controller.forgetKnownHost(h.hostPort),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  // --------------------------------------------------------------- 配置备份

  Widget _backup(BuildContext context, AppController controller) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '导出或导入主机配置与端口规则（JSON 格式，不包含密码与私钥以保障安全）。',
          style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: controller.sessions.isEmpty
                    ? null
                    : () async {
                        final json = controller.exportProfilesJson();
                        await Clipboard.setData(ClipboardData(text: json));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '已将 ${controller.sessions.length} 个配置复制到剪贴板',
                              ),
                            ),
                          );
                        }
                      },
                icon: const Icon(Icons.copy_all_rounded, size: 18),
                label: const Text('导出 JSON'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _importJsonDialog(context, controller),
                icon: const Icon(Icons.paste_rounded, size: 18),
                label: const Text('导入 JSON'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _importJsonDialog(
    BuildContext context,
    AppController controller,
  ) async {
    final textCtrl = TextEditingController();
    String? error;
    try {
      final raw = await showDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('导入配置 JSON'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: textCtrl,
                    maxLines: 8,
                    style: AppTheme.monoStyle(
                      fontSize: 12,
                      color: context.palette.text,
                    ),
                    decoration: const InputDecoration(
                      hintText: '粘贴之前导出的 JSON 文本…',
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.palette.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  try {
                    final parsed =
                        Store.parseImportedProfilesJson(textCtrl.text.trim());
                    if (parsed.isEmpty) {
                      setDialogState(() => error = '未解析到有效的连接配置');
                      return;
                    }
                    Navigator.of(context).pop(textCtrl.text.trim());
                  } catch (e) {
                    setDialogState(() => error = '解析失败：$e');
                  }
                },
                child: const Text('导入'),
              ),
            ],
          ),
        ),
      );
      if (raw == null) return;
      final profiles = Store.parseImportedProfilesJson(raw);
      final count = await controller.importProfiles(profiles);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已导入 $count 个连接配置（请补充各自凭据）')),
        );
      }
    } finally {
      textCtrl.dispose();
    }
  }

  // ------------------------------------------------------------------ 关于

  Widget _about(BuildContext context) {
    final p = context.palette;
    final logPath = resolveEngineLogPath();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SSH Tunnal v$kAppVersion · ${Platform.operatingSystem}',
          style: AppTheme.monoStyle(
            fontSize: 13.5,
            weight: AppWeight.bold,
            color: p.text,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '登录被穿透端后执行内置命令扫描其本地监听端口，再按需建立隧道映射到本机。'
          '优先协商 ChaCha20-Poly1305 / AES-CTR 高速加密通道，支持控制面 + 数据面双层存活探测。',
          style: TextStyle(fontSize: 12.5, color: p.textDim, height: 1.6),
        ),
        if (logPath != null) ...[
          const SizedBox(height: 10),
          TactileSurface(
            radius: 8,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            onTap: () {
              Clipboard.setData(ClipboardData(text: logPath));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('已复制诊断日志路径'),
                  duration: Duration(milliseconds: 1200),
                ),
              );
            },
            child: Row(
              children: [
                Icon(Icons.description_outlined, size: 15, color: p.textDim),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '日志：$logPath',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.monoStyle(fontSize: 11.5, color: p.accent),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ------------------------------------------------------------------ 部件

  Widget _switchRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final p = context.palette;
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: TextStyle(fontSize: 14.5, color: p.text)),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: p.textDim),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _SecretStorageSelector extends StatefulWidget {
  const _SecretStorageSelector({required this.controller});

  final AppController controller;

  @override
  State<_SecretStorageSelector> createState() => _SecretStorageSelectorState();
}

class _SecretStorageSelectorState extends State<_SecretStorageSelector> {
  bool _migrating = false;
  String? _status;
  bool _error = false;

  Future<void> _switchMode(SecretStorageMode target) async {
    if (_migrating || target == widget.controller.secretStorageMode) return;
    setState(() {
      _migrating = true;
      _error = false;
      _status = '正在迁移现有 SSH 密码与私钥…';
    });
    try {
      await widget.controller.setSecretStorageMode(target);
      if (!mounted) return;
      setState(() {
        _migrating = false;
        _status = target == SecretStorageMode.system
            ? '已切换至 ${SystemCredentialVault.platformBackendName}，本地明文已清除'
            : '已切换至本地明文文件存储，系统密码库旧记录已清理';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _migrating = false;
        _error = true;
        _status = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final mode = widget.controller.secretStorageMode;
    final secretsPath = widget.controller.store.secretsFilePath;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'SSH 密码与私钥存储方式',
              style: TextStyle(fontSize: 14.5, color: p.text),
            ),
            if (_migrating) ...[
              const SizedBox(width: 8),
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: p.brand,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Text(
          mode == SecretStorageMode.system
              ? '使用 ${SystemCredentialVault.platformBackendName} 安全托管密码与私钥。切换时会自动迁移已有凭据。'
              : '直接以明文 JSON 存储在本地应用数据目录（不弹系统钥匙串权限框，依赖系统目录权限保护）。',
          style: TextStyle(fontSize: 12, color: p.textDim, height: 1.5),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<SecretStorageMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: SecretStorageMode.system,
                label: Text('系统密码管理'),
                icon: Icon(Icons.lock_outline_rounded, size: 16),
              ),
              ButtonSegment(
                value: SecretStorageMode.plaintext,
                label: Text('直接明文存储'),
                icon: Icon(Icons.description_outlined, size: 16),
              ),
            ],
            selected: {mode},
            onSelectionChanged:
                _migrating ? null : (v) => _switchMode(v.first),
          ),
        ),
        if (mode == SecretStorageMode.plaintext && secretsPath != null) ...[
          const SizedBox(height: 8),
          TactileSurface(
            radius: 7,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            onTap: () {
              Clipboard.setData(ClipboardData(text: secretsPath));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('已复制凭据文件路径'),
                  duration: Duration(milliseconds: 1200),
                ),
              );
            },
            child: Text(
              '路径：$secretsPath',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.monoStyle(fontSize: 11, color: p.accent),
            ),
          ),
        ],
        if (_status != null) ...[
          const SizedBox(height: 8),
          Text(
            _status!,
            style: TextStyle(
              fontSize: 12,
              color: _error ? p.danger : p.success,
              height: 1.45,
            ),
          ),
        ],
      ],
    );
  }
}

class _UpdateTile extends StatefulWidget {
  const _UpdateTile({required this.controller});

  final AppController controller;

  @override
  State<_UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<_UpdateTile> {
  bool _busy = false;
  double? _progress;
  String? _status;
  bool _error = false;
  UpdateInfo? _info;
  ReleaseAsset? _asset;

  Updater get _updater => Updater(token: widget.controller.updateToken);

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _error = false;
      _status = null;
      _info = null;
      _asset = null;
    });
    try {
      final info = await _updater.check();
      if (!mounted) return;
      if (info == null) {
        setState(() {
          _busy = false;
          _status = '没有找到可用的版本信息';
        });
        return;
      }
      if (_updater.isNewer(info.version)) {
        final asset = _updater.pickAsset(info);
        setState(() {
          _busy = false;
          _info = info;
          _asset = asset;
          _status = asset == null
              ? '发现新版本 v${info.version}，但没有适用于当前平台的安装包'
              : '发现新版本 v${info.version}';
        });
      } else {
        setState(() {
          _busy = false;
          _status = '已是最新版本（v$kAppVersion）';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = true;
        _status = e.toString();
      });
    }
  }

  Future<void> _downloadAndInstall() async {
    final asset = _asset;
    if (asset == null) return;
    setState(() {
      _busy = true;
      _error = false;
      _progress = 0;
      _status = '正在下载 ${asset.name}…';
    });
    try {
      final file = await _updater.download(
        asset,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _progress =
                total > 0 ? (received / total).clamp(0, 1).toDouble() : null;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _progress = null;
        _status = '下载完成，正在启动安装程序…';
      });
      await _updater.launchInstaller(file);
      if (Platform.isWindows) {
        // Windows 安装包将覆盖当前可执行文件：启动安装程序后主动优雅退出，
        // 及时释放文件锁并清理托盘图标，避免安装程序被旧进程占用阻塞。
        if (mounted) {
          setState(() {
            _status = '已启动安装程序，正在退出旧版本…';
          });
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
        unawaited(widget.controller.disconnectAll());
        try {
          await trayManager.destroy().timeout(
            const Duration(milliseconds: 300),
          );
        } catch (_) {}
        try {
          await windowManager.destroy().timeout(
            const Duration(milliseconds: 300),
          );
        } catch (_) {}
        exit(0);
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '已启动安装程序，请按提示完成安装。';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = null;
        _error = true;
        _status = e.toString();
      });
    }
  }

  Future<void> _editToken() async {
    final controller = TextEditingController(
      text: widget.controller.updateToken,
    );
    try {
      final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('GitHub Token'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '公开仓库可留空。私有仓库需要填一个具备 repo 读取权限的 token。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                decoration:
                    const InputDecoration(hintText: 'ghp_... 或 github_pat_...'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (value == null) return;
      await widget.controller.setUpdateToken(value);
    } finally {
      controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hasToken = widget.controller.updateToken.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '当前版本 v$kAppVersion',
          style: AppTheme.monoStyle(fontSize: 14, color: p.text),
        ),
        const SizedBox(height: 4),
        Text(
          hasToken ? '已配置 GitHub Token。' : '公开仓库可直接检查；私有仓库需先设置 Token。',
          style: TextStyle(fontSize: 12, color: p.textDim),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _check,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('检查更新'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _editToken,
                icon: const Icon(Icons.key_rounded, size: 18),
                label: Text(hasToken ? '修改 Token' : '设置 Token'),
              ),
            ),
          ],
        ),
        if (_info != null && _info!.notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.outline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'v${_info!.version} 更新说明',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: AppWeight.bold,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _info!.notes,
                  style: TextStyle(
                    fontSize: 12,
                    color: p.textDim,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_info != null && _asset != null) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _downloadAndInstall,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text('下载并安装 v${_info!.version}'),
            ),
          ),
        ],
        if (_progress != null) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: _progress,
              minHeight: 6,
              backgroundColor: p.surfaceHigh,
            ),
          ),
        ],
        if (_status != null) ...[
          const SizedBox(height: 10),
          Text(
            _status!,
            style: TextStyle(
              fontSize: 12,
              color: _error ? p.danger : p.textDim,
              height: 1.5,
            ),
          ),
        ],
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.icon,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: p.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 15, color: p.brand),
                  const SizedBox(width: 7),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: AppWeight.bold,
                      color: p.textDim,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              child,
            ],
          ),
        ),
      ),
    );
  }
}
