import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/net_info.dart';
import '../core/ssh_config_parser.dart';
import '../core/ssh_engine.dart';
import '../data/credential_vault.dart';
import '../models.dart';
import '../state/controller.dart';
import '../theme.dart';
import 'widgets.dart';

class ProfileSheet extends StatefulWidget {
  const ProfileSheet({
    super.key,
    this.profile,
    this.secrets = const SshSecrets(),
    required this.onSave,
  });

  final SshProfile? profile;
  final SshSecrets secrets;
  final Future<void> Function(SshProfile profile, SshSecrets secrets) onSave;

  /// 自适应展示：宽屏用居中弹窗，窄屏用底部弹层。返回保存后的 profile.id。
  static Future<String?> show(
    BuildContext context, {
    SshProfile? profile,
    SshSecrets secrets = const SshSecrets(),
    required Future<void> Function(SshProfile profile, SshSecrets secrets)
        onSave,
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 680;
    if (wide) {
      return showDialog<String>(
        context: context,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 28,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
            child: ProfileSheet(
              profile: profile,
              secrets: secrets,
              onSave: onSave,
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.palette.surface,
      builder: (_) => ProfileSheet(
        profile: profile,
        secrets: secrets,
        onSave: onSave,
      ),
    );
  }

  @override
  State<ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<ProfileSheet> {
  late final TextEditingController _name;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _user;
  late final TextEditingController _password;
  late final TextEditingController _key;
  late final TextEditingController _passphrase;
  late final TextEditingController _bind;
  late final TextEditingController _scan;

  late AuthMode _auth;
  late bool _autoForward;
  late bool _autoConnect;
  late bool _autoReconnect;
  late bool _lanAccess;
  late int _autoScanInterval;

  bool _advanced = false;
  bool _revealPassword = false;
  bool _revealPassphrase = false;
  bool _saving = false;
  bool _testing = false;
  bool _switchingSecretMode = false;
  ConnectionTestResult? _testResult;
  String? _error;

  AppController? _maybeController(BuildContext context) {
    try {
      return context.watch<AppController>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _switchSecretMode(
    AppController controller,
    SecretStorageMode mode,
  ) async {
    if (_switchingSecretMode || controller.secretStorageMode == mode) return;
    setState(() {
      _switchingSecretMode = true;
      _error = null;
    });
    try {
      await controller.setSecretStorageMode(mode);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _switchingSecretMode = false);
    }
  }

  List<LocalPrivateKey> _localKeys = const [];

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _name = TextEditingController(text: p?.name ?? '');
    _host = TextEditingController(text: p?.host ?? '');
    _port = TextEditingController(text: (p?.port ?? 22).toString());
    _user = TextEditingController(text: p?.username ?? '');
    _password = TextEditingController(text: widget.secrets.password ?? '');
    _key = TextEditingController(text: widget.secrets.privateKey ?? '');
    _passphrase = TextEditingController(text: widget.secrets.passphrase ?? '');
    _bind = TextEditingController(text: p?.localBindAddress ?? '127.0.0.1');
    _lanAccess = !isLoopbackBind(_bind.text);
    _bind.addListener(_syncLanAccess);
    _scan = TextEditingController(text: p?.scanCommand ?? '');
    _auth = p?.authMode ?? AuthMode.password;
    _autoForward = p?.autoForward ?? true;
    _autoConnect = p?.autoConnect ?? false;
    _autoReconnect = p?.autoReconnect ?? true;
    _autoScanInterval = p?.autoScanIntervalSeconds ?? 0;

    _loadLocalKeys();
  }

  Future<void> _loadLocalKeys() async {
    final keys = await listLocalPrivateKeys();
    if (mounted) setState(() => _localKeys = keys);
  }

  @override
  void dispose() {
    _bind.removeListener(_syncLanAccess);
    for (final c in [
      _name,
      _host,
      _port,
      _user,
      _password,
      _key,
      _passphrase,
      _bind,
      _scan,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _syncLanAccess() {
    if (!mounted) return;
    final lan = !isLoopbackBind(_bind.text);
    if (lan != _lanAccess) setState(() => _lanAccess = lan);
  }

  void _setLanAccess(bool value) {
    setState(() => _lanAccess = value);
    final next = value ? '0.0.0.0' : '127.0.0.1';
    if (_bind.text != next) _bind.text = next;
  }

  SshSecrets _buildSecrets() => SshSecrets(
        password: _auth == AuthMode.password ? _password.text : null,
        privateKey: _auth == AuthMode.key ? _key.text : null,
        passphrase: _auth == AuthMode.key && _passphrase.text.isNotEmpty
            ? _passphrase.text
            : null,
      );

  Future<void> _runTest() async {
    final host = _host.text.trim();
    final user = _user.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;
    if (host.isEmpty || user.isEmpty) {
      setState(() => _error = '请先填写主机与用户名');
      return;
    }
    if (port < 1 || port > 65535) {
      setState(() => _error = '端口需在 1 - 65535 之间');
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _testResult = null;
    });
    final result = await testSshConnection(
      host: host,
      port: port,
      username: user,
      authMode: _auth,
      secrets: _buildSecrets(),
    );
    if (mounted) {
      setState(() {
        _testing = false;
        _testResult = result;
      });
    }
  }

  Future<void> _pickKeyFile(LocalPrivateKey item) async {
    final content = await readPrivateKeyFile(item.path);
    if (!mounted) return;
    if (content == null || content.isEmpty) {
      setState(() => _error = '无法读取私钥文件 ${item.name}');
      return;
    }
    setState(() {
      _key.text = content;
      _error = null;
    });
  }

  Future<void> _submit() async {
    final host = _host.text.trim();
    final user = _user.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;

    if (host.isEmpty || user.isEmpty) {
      setState(() => _error = '请填写主机与用户名');
      return;
    }
    if (port < 1 || port > 65535) {
      setState(() => _error = '端口需在 1 - 65535 之间');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final existing = widget.profile;
    final profile = existing == null
        ? SshProfile(
            id: DateTime.now().microsecondsSinceEpoch.toString(),
            name: _name.text.trim().isEmpty ? host : _name.text.trim(),
            host: host,
            port: port,
            username: user,
          )
        : existing.copy();

    profile
      ..name = _name.text.trim().isEmpty ? host : _name.text.trim()
      ..host = host
      ..port = port
      ..username = user
      ..authMode = _auth
      ..autoForward = _autoForward
      ..autoConnect = _autoConnect
      ..autoReconnect = _autoReconnect
      ..localBindAddress =
          _bind.text.trim().isEmpty ? '127.0.0.1' : _bind.text.trim()
      ..scanCommand = _scan.text.trim().isEmpty ? null : _scan.text.trim()
      ..autoScanIntervalSeconds = _autoScanInterval;

    try {
      await widget.onSave(profile, _buildSecrets());
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
      return;
    }

    if (mounted) Navigator.of(context).pop(profile.id);
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final p = context.palette;

    return Padding(
      padding: EdgeInsets.only(bottom: wide ? 0 : bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 标题栏
          Padding(
            padding: EdgeInsets.fromLTRB(20, wide ? 16 : 12, 12, 10),
            child: Column(
              children: [
                if (!wide) ...[
                  Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: p.outlineStrong,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
                Row(
                  children: [
                    Icon(
                      widget.profile == null
                          ? Icons.add_circle_outline_rounded
                          : Icons.edit_rounded,
                      size: 20,
                      color: p.brand,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      widget.profile == null ? '新建连接' : '编辑连接',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: AppWeight.bold,
                        color: p.text,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field(_name, '名称（可选）', '例如：家庭服务器'),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _field(_host, '主机', '192.168.1.10'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: _field(
                          _port,
                          '端口',
                          '22',
                          keyboard: TextInputType.number,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _field(_user, '用户名', 'root'),
                  const SizedBox(height: 16),
                  SegmentedButton<AuthMode>(
                    segments: const [
                      ButtonSegment(
                        value: AuthMode.password,
                        label: Text('密码'),
                        icon: Icon(Icons.password_rounded, size: 17),
                      ),
                      ButtonSegment(
                        value: AuthMode.key,
                        label: Text('私钥'),
                        icon: Icon(Icons.key_rounded, size: 17),
                      ),
                    ],
                    selected: {_auth},
                    onSelectionChanged: (value) =>
                        setState(() => _auth = value.first),
                  ),
                  const SizedBox(height: 12),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: _auth == AuthMode.password
                        ? _field(
                            _password,
                            '密码',
                            '用于 SSH 登录',
                            obscure: !_revealPassword,
                            suffix: IconButton(
                              icon: Icon(
                                _revealPassword
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                size: 20,
                              ),
                              onPressed: () => setState(
                                () => _revealPassword = !_revealPassword,
                              ),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_localKeys.isNotEmpty) ...[
                                Text(
                                  '从 ~/.ssh 快速加载私钥：',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textDim,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final item in _localKeys)
                                      ActionChip(
                                        avatar: Icon(
                                          Icons.vpn_key_outlined,
                                          size: 14,
                                          color: p.brand,
                                        ),
                                        label: Text(
                                          item.name,
                                          style: AppTheme.monoStyle(
                                            fontSize: 12,
                                            color: p.text,
                                          ),
                                        ),
                                        backgroundColor: p.surfaceHigh,
                                        side: BorderSide(color: p.outline),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => _pickKeyFile(item),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                              ],
                              _field(
                                _key,
                                '私钥内容（PEM / OpenSSH）',
                                '-----BEGIN OPENSSH PRIVATE KEY-----',
                                maxLines: 5,
                              ),
                              const SizedBox(height: 12),
                              _field(
                                _passphrase,
                                '私钥口令（可选）',
                                '无则留空',
                                obscure: !_revealPassphrase,
                                suffix: IconButton(
                                  icon: Icon(
                                    _revealPassphrase
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                    () =>
                                        _revealPassphrase = !_revealPassphrase,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(height: 12),
                  // 凭据存储方式快捷切换（系统密码管理 / 直接明文存储）
                  Builder(
                    builder: (context) {
                      final ctrl = _maybeController(context);
                      if (ctrl == null) return const SizedBox.shrink();
                      final mode = ctrl.secretStorageMode;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceHigh,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.outline),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              mode == SecretStorageMode.system
                                  ? Icons.lock_outline_rounded
                                  : Icons.description_outlined,
                              size: 16,
                              color: mode == SecretStorageMode.system
                                  ? p.success
                                  : p.textDim,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                mode == SecretStorageMode.system
                                    ? '凭据存储：系统密码管理'
                                    : '凭据存储：直接明文存储',
                                style: TextStyle(fontSize: 12.5, color: p.text),
                              ),
                            ),
                            TextButton(
                              onPressed: _switchingSecretMode
                                  ? null
                                  : () => _switchSecretMode(
                                        ctrl,
                                        mode == SecretStorageMode.system
                                            ? SecretStorageMode.plaintext
                                            : SecretStorageMode.system,
                                      ),
                              child: Text(
                                _switchingSecretMode
                                    ? '迁移中…'
                                    : (mode == SecretStorageMode.system
                                        ? '改为明文'
                                        : '改用系统管理'),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  // 测试结果条
                  if (_testResult != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: (_testResult!.ok ? p.success : p.danger)
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: (_testResult!.ok ? p.success : p.danger)
                              .withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _testResult!.ok
                                ? Icons.check_circle_rounded
                                : Icons.error_outline_rounded,
                            size: 18,
                            color: _testResult!.ok ? p.success : p.danger,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _testResult!.message,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: _testResult!.ok ? p.success : p.danger,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  _switchTile(
                    context,
                    title: '自动穿透全部监听端口',
                    subtitle: '扫描到的新端口默认开启转发',
                    value: _autoForward,
                    onChanged: (v) => setState(() => _autoForward = v),
                  ),
                  _switchTile(
                    context,
                    title: '允许局域网访问',
                    subtitle:
                        '同一网络下的设备可用「本机IP:端口」访问；开启后需在防火墙放行，请仅在可信网络使用',
                    value: _lanAccess,
                    onChanged: _setLanAccess,
                  ),
                  if (_lanAccess)
                    LanIpBuilder(
                      builder: (context, ip) {
                        if (ip == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '当前识别的局域网地址：$ip',
                            style: AppTheme.monoStyle(
                              fontSize: 11.5,
                              color: p.accent,
                            ),
                          ),
                        );
                      },
                    ),
                  _switchTile(
                    context,
                    title: '启动时自动连接',
                    subtitle: '应用启动后立即建立隧道',
                    value: _autoConnect,
                    onChanged: (v) => setState(() => _autoConnect = v),
                  ),
                  _switchTile(
                    context,
                    title: '断线自动重连',
                    subtitle: '指数退避重试，最长 21 秒',
                    value: _autoReconnect,
                    onChanged: (v) => setState(() => _autoReconnect = v),
                  ),
                  const SizedBox(height: 8),
                  _autoScanDropdown(context),
                  const Divider(height: 24),
                  _advancedToggle(context),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: _advanced
                        ? Column(
                            children: [
                              const SizedBox(height: 12),
                              _field(
                                _bind,
                                '本地监听地址（高级）',
                                '127.0.0.1 仅本机；0.0.0.0 允许局域网',
                              ),
                              const SizedBox(height: 12),
                              _field(
                                _scan,
                                '自定义扫描命令（可选）',
                                '留空使用内置 ss / netstat / lsof',
                                maxLines: 3,
                              ),
                            ],
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        style: TextStyle(fontSize: 13, color: p.danger),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Row(
              children: [
                OutlinedButton.icon(
                  onPressed: (_saving || _testing) ? null : _runTest,
                  icon: _testing
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.brand,
                          ),
                        )
                      : const Icon(Icons.network_check_rounded, size: 18),
                  label: Text(_testing ? '测试中…' : '测试连接'),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _saving ? null : _submit,
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('保存'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _autoScanDropdown(BuildContext context) {
    final p = context.palette;
    final options = <int>{0, 30, 60, 300, _autoScanInterval}.toList()..sort();
    String labelOf(int sec) {
      if (sec == 0) return '关闭（仅连接与手动时扫描）';
      if (sec < 60) return '每 $sec 秒';
      return '每 ${sec ~/ 60} 分钟';
    }

    return DropdownButtonFormField<int>(
      initialValue: _autoScanInterval,
      isDense: true,
      dropdownColor: p.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
      iconEnabledColor: p.textDim,
      style: TextStyle(fontSize: 13.5, color: p.text),
      decoration: const InputDecoration(
        labelText: '定时自动扫描新端口',
        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      ),
      items: [
        for (final sec in options)
          DropdownMenuItem<int>(
            value: sec,
            child: Text(labelOf(sec), style: TextStyle(color: p.text)),
          ),
      ],
      onChanged: (v) {
        if (v != null) setState(() => _autoScanInterval = v);
      },
    );
  }

  Widget _advancedToggle(BuildContext context) {
    final p = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _advanced = !_advanced),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(Icons.tune_rounded, size: 18, color: p.textDim),
            const SizedBox(width: 10),
            Text('高级设置', style: TextStyle(color: p.textDim)),
            const Spacer(),
            AnimatedRotation(
              turns: _advanced ? 0.5 : 0,
              duration: const Duration(milliseconds: 220),
              child: Icon(Icons.expand_more_rounded, color: p.textDim),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint, {
    bool obscure = false,
    int maxLines = 1,
    TextInputType? keyboard,
    Widget? suffix,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      maxLines: obscure ? 1 : maxLines,
      keyboardType: keyboard,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixIcon: suffix,
      ),
    );
  }

  Widget _switchTile(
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
