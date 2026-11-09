import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/autostart.dart';
import '../core/updater.dart';
import '../state/controller.dart';
import '../theme.dart';
import '../version.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 36),
        children: [
          _Section(title: '外观', child: _appearance(context, controller)),
          _Section(title: '启动', child: _startup(context, controller)),
          _Section(title: '端口', child: _ports(context, controller)),
          _Section(title: '连接', child: _connections(context, controller)),
          _Section(title: '空闲断开', child: _idle(context, controller)),
          _Section(title: '更新', child: _UpdateTile(controller: controller)),
          _Section(title: '关于', child: _about(context)),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 外观

  Widget _appearance(BuildContext context, AppController controller) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('主题', style: TextStyle(fontSize: 15, color: p.text)),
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
      ],
    );
  }

  // ------------------------------------------------------------------ 启动

  Widget _startup(BuildContext context, AppController controller) {
    final p = context.palette;
    return Column(
      children: [
        if (isDesktop)
          _switchRow(
            context,
            title: '开机自启动',
            subtitle: '写入系统登录项，自动带上 --headless',
            value: controller.autostart,
            onChanged: controller.setAutostart,
          ),
        _switchRow(
          context,
          title: '自启动时无界面运行',
          subtitle: '后台建立隧道，可从托盘唤醒',
          value: controller.startHeadless,
          onChanged: controller.setStartHeadless,
        ),
        if (isDesktop)
          _switchRow(
            context,
            title: '关闭窗口时最小化到托盘',
            subtitle: '否则关闭窗口即退出程序',
            value: controller.minimizeToTray,
            onChanged: controller.setMinimizeToTray,
          ),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('默认关闭的端口', style: TextStyle(fontSize: 15, color: p.text)),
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
                labelStyle: TextStyle(fontSize: 13, color: p.text),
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
    final port = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加端口'),
        content: TextField(
          controller: textController,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(hintText: '1 - 65535'),
          onSubmitted: (value) =>
              Navigator.of(context).pop(int.tryParse(value.trim())),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(
              context,
            ).pop(int.tryParse(textController.text.trim())),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (port == null || port < 1 || port > 65535) return;
    await controller.setDefaultOffPorts({...controller.defaultOffPorts, port});
  }

  // ------------------------------------------------------------------ 连接

  Widget _connections(BuildContext context, AppController controller) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: controller.sessions.isEmpty
                ? null
                : controller.connectAll,
            icon: const Icon(Icons.bolt_rounded, size: 19),
            label: const Text('全部连接'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: controller.sessions.isEmpty
                ? null
                : controller.disconnectAll,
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
          // 菜单弹层背景/文字/箭头都显式取 AppPalette，否则深色主题下
          // 会退回 Material 默认的浅色菜单。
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

  // ------------------------------------------------------------------ 关于

  Widget _about(BuildContext context) {
    final p = context.palette;
    return Text(
      'SSH Tunnal · 自动端口转发\n'
      '登录被穿透端后执行内置命令扫描其本地监听端口，'
      '再按需建立隧道映射到本机 127.0.0.1。',
      style: TextStyle(fontSize: 12.5, color: p.textDim, height: 1.6),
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
      title: Text(title, style: TextStyle(fontSize: 15, color: p.text)),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: p.textDim),
      ),
      value: value,
      onChanged: onChanged,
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
            _progress = total > 0
                ? (received / total).clamp(0, 1).toDouble()
                : null;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _progress = null;
        _status = '下载完成，正在启动安装程序…';
      });
      await _updater.launchInstaller(file);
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
              decoration: const InputDecoration(hintText: 'ghp_... 或 github_pat_...'),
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
          style: TextStyle(fontSize: 14, color: p.text),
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
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      // 用 Material 而不是带背景色的 Container：SwitchListTile 的水波纹
      // 需要画在最近的 Material 上，否则会被背景色盖住。
      child: Material(
        color: p.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: p.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  color: p.textDim,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}
