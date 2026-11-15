import 'package:flutter/material.dart';

import '../core/net_info.dart';
import '../models.dart';
import '../theme.dart';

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
  bool _advanced = false;
  bool _revealPassword = false;
  bool _saving = false;
  String? _error;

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
    // 高级设置里手动改监听地址时，同步「允许局域网访问」开关。
    _bind.addListener(_syncLanAccess);
    _scan = TextEditingController(text: p?.scanCommand ?? '');
    _auth = p?.authMode ?? AuthMode.password;
    _autoForward = p?.autoForward ?? true;
    _autoConnect = p?.autoConnect ?? false;
    _autoReconnect = p?.autoReconnect ?? true;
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
      ..localBindAddress = _bind.text.trim().isEmpty
          ? '127.0.0.1'
          : _bind.text.trim()
      ..scanCommand = _scan.text.trim().isEmpty ? null : _scan.text.trim();

    try {
      await widget.onSave(
        profile,
        SshSecrets(
          password: _auth == AuthMode.password ? _password.text : null,
          privateKey: _auth == AuthMode.key ? _key.text : null,
          passphrase:
              _auth == AuthMode.key && _passphrase.text.isNotEmpty
                  ? _passphrase.text
                  : null,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
      return;
    }

    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final p = context.palette;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: p.outline,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              widget.profile == null ? '新建连接' : '编辑连接',
              style: TextStyle(
                fontSize: 20,
                fontWeight: AppWeight.bold,
                color: p.text,
              ),
            ),
            const SizedBox(height: 20),
            _field(_name, '名称（可选）', '例如：家庭服务器'),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(flex: 3, child: _field(_host, '主机', '192.168.1.10')),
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
                  icon: Icon(Icons.password_rounded, size: 18),
                ),
                ButtonSegment(
                  value: AuthMode.key,
                  label: Text('私钥'),
                  icon: Icon(Icons.key_rounded, size: 18),
                ),
              ],
              selected: {_auth},
              onSelectionChanged: (value) =>
                  setState(() => _auth = value.first),
            ),
            const SizedBox(height: 12),
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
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
                      children: [
                        _field(
                          _key,
                          '私钥内容（PEM / OpenSSH）',
                          '-----BEGIN OPENSSH PRIVATE KEY-----',
                          maxLines: 5,
                        ),
                        const SizedBox(height: 12),
                        _field(_passphrase, '私钥口令（可选）', '无则留空'),
                      ],
                    ),
            ),
            const SizedBox(height: 18),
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
              subtitle: '同一网络下的设备可用「本机IP:端口」访问；开启后需在防火墙放行，请仅在可信网络使用',
              value: _lanAccess,
              onChanged: _setLanAccess,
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
            const Divider(height: 28),
            _advancedToggle(context),
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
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
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              child: _error == null
                  ? const SizedBox(height: 20)
                  : Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        _error!,
                        style: TextStyle(color: p.danger),
                      ),
                    ),
            ),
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
