import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/net_info.dart';
import '../core/port_mapping.dart';
import '../core/ssh_session.dart';
import '../theme.dart';
import 'widgets.dart';

/// 极速自定义单个端口的本地映射端口弹窗。
///
/// 支持回车直接生效（在线时无断连热重绑）、跨节点本地端口冲突检测，
/// 以及「同远端」「推荐空闲」「+1000」「+10000」一键填充。
Future<bool> showQuickLocalPortDialog(
  BuildContext context, {
  required SshSession session,
  required TunnelRuntime tunnel,
  Iterable<SshSession> allSessions = const [],
}) async {
  final sessions = allSessions.isEmpty
      ? <SshSession>[session]
      : allSessions.toList();

  final result = await showDialog<({bool applied, int? localPort})>(
    context: context,
    builder: (_) => _QuickLocalPortDialog(
      session: session,
      tunnel: tunnel,
      sessions: sessions,
    ),
  );

  if (result == null || !result.applied) return false;
  await session.setLocalPort(tunnel.remotePort, result.localPort);
  if (context.mounted) {
    final target = result.localPort ?? tunnel.remotePort;
    final msg = result.localPort == null
        ? '已恢复 :${tunnel.remotePort} 为默认本地端口'
        : '已将远端 :${tunnel.remotePort} 映射到本地 :$target';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(milliseconds: 1400),
        ),
      );
  }
  return true;
}

class _QuickLocalPortDialog extends StatefulWidget {
  const _QuickLocalPortDialog({
    required this.session,
    required this.tunnel,
    required this.sessions,
  });

  final SshSession session;
  final TunnelRuntime tunnel;
  final List<SshSession> sessions;

  @override
  State<_QuickLocalPortDialog> createState() => _QuickLocalPortDialogState();
}

class _QuickLocalPortDialogState extends State<_QuickLocalPortDialog> {
  late final TextEditingController _ctrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = '${widget.tunnel.desiredLocalPort}';
    _ctrl = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      Navigator.of(context).pop((applied: true, localPort: null));
      return;
    }
    final port = int.tryParse(text);
    if (!isValidPort(port)) {
      setState(() => _error = '请输入 1 - 65535 之间的本地端口号');
      return;
    }
    Navigator.of(context).pop((
      applied: true,
      localPort: port == widget.tunnel.remotePort ? null : port,
    ));
  }

  void _pickPort(int port) {
    _ctrl.text = '$port';
    _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
    setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final tunnel = widget.tunnel;
    final session = widget.session;
    final raw = _ctrl.text.trim();
    final parsed = raw.isEmpty ? tunnel.remotePort : int.tryParse(raw);
    final valid = isValidPort(parsed);
    final effectiveLocal = valid ? parsed! : tunnel.desiredLocalPort;

    final used = collectUsedLocalPorts(
      widget.sessions,
      excludeSessionId: session.profile.id,
      excludeRemotePort: tunnel.remotePort,
    );
    final conflict = valid
        ? findLocalPortConflict(
            widget.sessions,
            localPort: effectiveLocal,
            excludeSessionId: session.profile.id,
            excludeRemotePort: tunnel.remotePort,
          )
        : null;
    final suggested = suggestAvailableLocalPort(
      valid ? effectiveLocal : tunnel.remotePort,
      used,
    );

    final bindLabel = isLoopbackBind(session.profile.localBindAddress)
        ? '127.0.0.1'
        : (lanIpv4Notifier.value ?? '0.0.0.0');

    final quickOptions = <({String label, int port})>[
      (label: '同远端 :${tunnel.remotePort}', port: tunnel.remotePort),
      if (suggested != tunnel.remotePort && suggested != effectiveLocal)
        (label: '推荐空闲 :$suggested', port: suggested),
      if (tunnel.remotePort + 10000 <= 65535)
        (
          label: '+10000 (:${tunnel.remotePort + 10000})',
          port: tunnel.remotePort + 10000,
        ),
      if (tunnel.remotePort + 1000 <= 65535 &&
          tunnel.remotePort + 1000 != suggested)
        (
          label: '+1000 (:${tunnel.remotePort + 1000})',
          port: tunnel.remotePort + 1000,
        ),
    ];

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.swap_horiz_rounded, size: 20, color: p.brand),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '自定义本地端口 · :${tunnel.remotePort}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _MappingPreviewStrip(
                remoteLabel: '${tunnel.remoteHost}:${tunnel.remotePort}',
                localLabel: '$bindLabel:$effectiveLocal',
                isCustom: effectiveLocal != tunnel.remotePort,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTheme.monoStyle(
                  fontSize: 15,
                  weight: AppWeight.bold,
                  color: p.text,
                ),
                decoration: InputDecoration(
                  labelText: '映射到本地端口',
                  hintText: '留空恢复同远端（${tunnel.remotePort}）',
                  prefixIcon: Icon(
                    Icons.computer_rounded,
                    size: 18,
                    color: p.brand,
                  ),
                  suffixIcon: _ctrl.text.isEmpty
                      ? null
                      : TactileIconButton(
                          icon: Icons.close_rounded,
                          tooltip: '清空（同远端）',
                          size: 28,
                          iconSize: 16,
                          onTap: () {
                            _ctrl.clear();
                            setState(() => _error = null);
                          },
                        ),
                ),
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final opt in quickOptions)
                    _QuickPortChip(
                      label: opt.label,
                      selected: effectiveLocal == opt.port,
                      onTap: () => _pickPort(opt.port),
                    ),
                ],
              ),
              if (conflict != null) ...[
                const SizedBox(height: 10),
                _ConflictBanner(
                  message: conflict.describe(
                    currentSessionId: session.profile.id,
                  ),
                  suggestedPort: suggested,
                  onUseSuggested: () => _pickPort(suggested),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 12, color: p.danger),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                tunnel.active
                    ? '保存后将自动切换本地监听端口，无需断开 SSH 连接。'
                    : '设置后会持久保存，下次开启转发或连接时自动绑定到本地指定端口。',
                style: TextStyle(
                  fontSize: 11.5,
                  color: p.textDim,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.check_rounded, size: 17),
          label: const Text('应用映射'),
        ),
      ],
    );
  }
}

/// 通用「快速添加自定义端口映射」弹窗（支持单节点或跨节点选择目标服务器）。
Future<bool> showQuickAddMappingDialog(
  BuildContext context, {
  SshSession? initialSession,
  required List<SshSession> allSessions,
}) async {
  if (allSessions.isEmpty && initialSession == null) return false;
  final sessions =
      allSessions.isEmpty ? <SshSession>[initialSession!] : allSessions;

  final result = await showDialog<
      ({
        SshSession session,
        String remoteHost,
        int remotePort,
        int? localPort,
        String? alias,
      })>(
    context: context,
    builder: (_) => _QuickAddMappingDialog(
      initialSession: initialSession,
      sessions: sessions,
    ),
  );

  if (result == null) return false;
  await result.session.addManualPort(
    remotePort: result.remotePort,
    remoteHost: result.remoteHost,
    localPort: result.localPort,
    alias: result.alias,
  );
  if (context.mounted) {
    final shownLocal = result.localPort ?? result.remotePort;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '已添加映射 [${result.session.profile.name}] :${result.remotePort} → 本地 :$shownLocal',
          ),
          duration: const Duration(milliseconds: 1600),
        ),
      );
  }
  return true;
}

class _QuickAddMappingDialog extends StatefulWidget {
  const _QuickAddMappingDialog({
    required this.initialSession,
    required this.sessions,
  });

  final SshSession? initialSession;
  final List<SshSession> sessions;

  @override
  State<_QuickAddMappingDialog> createState() => _QuickAddMappingDialogState();
}

class _QuickAddMappingDialogState extends State<_QuickAddMappingDialog> {
  late SshSession _targetSession;
  final TextEditingController _quickExprCtrl = TextEditingController();
  final TextEditingController _remoteHostCtrl =
      TextEditingController(text: '127.0.0.1');
  final TextEditingController _remotePortCtrl = TextEditingController();
  final TextEditingController _localPortCtrl = TextEditingController();
  final TextEditingController _aliasCtrl = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _targetSession = widget.initialSession ?? widget.sessions.first;
  }

  @override
  void dispose() {
    _quickExprCtrl.dispose();
    _remoteHostCtrl.dispose();
    _remotePortCtrl.dispose();
    _localPortCtrl.dispose();
    _aliasCtrl.dispose();
    super.dispose();
  }

  void _applyQuickExpr(String raw) {
    final parsed = parseQuickPortMapping(raw);
    if (parsed == null) return;
    _remoteHostCtrl.text = parsed.remoteHost;
    _remotePortCtrl.text = '${parsed.remotePort}';
    _localPortCtrl.text = parsed.localPort?.toString() ?? '';
    if (parsed.alias != null) {
      _aliasCtrl.text = parsed.alias!;
    }
  }

  void _submit() {
    if (_remotePortCtrl.text.trim().isEmpty &&
        _quickExprCtrl.text.trim().isNotEmpty) {
      _applyQuickExpr(_quickExprCtrl.text);
    }
    final parsedRemote = int.tryParse(_remotePortCtrl.text.trim());
    if (!isValidPort(parsedRemote)) {
      setState(() => _error = '请填写有效的远端端口（1 - 65535）');
      return;
    }
    final localText = _localPortCtrl.text.trim();
    int? parsedLocal;
    if (localText.isNotEmpty) {
      parsedLocal = int.tryParse(localText);
      if (!isValidPort(parsedLocal)) {
        setState(() => _error = '本地端口需在 1 - 65535 之间');
        return;
      }
    }
    Navigator.of(context).pop((
      session: _targetSession,
      remoteHost: _remoteHostCtrl.text.trim(),
      remotePort: parsedRemote!,
      localPort: parsedLocal,
      alias: _aliasCtrl.text.trim(),
    ));
  }

  void _applyPreset(QuickPortPreset preset, Set<int> used) {
    final safeLocal = used.contains(preset.localPort)
        ? suggestAvailableLocalPort(preset.localPort, used)
        : preset.localPort;
    _remoteHostCtrl.text = '127.0.0.1';
    _remotePortCtrl.text = '${preset.remotePort}';
    _localPortCtrl.text = safeLocal == preset.remotePort ? '' : '$safeLocal';
    _aliasCtrl.text = preset.alias;
    _quickExprCtrl.text = safeLocal == preset.remotePort
        ? '${preset.remotePort} ${preset.alias}'
        : '${preset.remotePort}->$safeLocal ${preset.alias}';
    setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final rp = int.tryParse(_remotePortCtrl.text.trim());
    final lpRaw = _localPortCtrl.text.trim();
    final lp = lpRaw.isEmpty ? rp : int.tryParse(lpRaw);
    final host = _remoteHostCtrl.text.trim().isEmpty
        ? '127.0.0.1'
        : _remoteHostCtrl.text.trim();

    final used = collectUsedLocalPorts(
      widget.sessions,
      excludeSessionId: _targetSession.profile.id,
      excludeRemotePort: rp,
    );
    final conflict = isValidPort(lp)
        ? findLocalPortConflict(
            widget.sessions,
            localPort: lp!,
            excludeSessionId: _targetSession.profile.id,
            excludeRemotePort: rp,
          )
        : null;
    final suggested = isValidPort(lp)
        ? suggestAvailableLocalPort(lp!, used)
        : (isValidPort(rp) ? suggestAvailableLocalPort(rp!, used) : 18080);

    final bindLabel = isLoopbackBind(_targetSession.profile.localBindAddress)
        ? '127.0.0.1'
        : (lanIpv4Notifier.value ?? '0.0.0.0');

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.add_link_rounded, size: 21, color: p.brand),
          const SizedBox(width: 8),
          const Expanded(child: Text('快速添加自定义端口映射')),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.sessions.length > 1 && widget.initialSession == null) ...[
                DropdownButtonFormField<String>(
                  initialValue: _targetSession.profile.id,
                  isDense: true,
                  dropdownColor: p.surfaceHigh,
                  borderRadius: BorderRadius.circular(12),
                  decoration: const InputDecoration(
                    labelText: '目标服务器节点',
                    prefixIcon: Icon(Icons.dns_rounded, size: 18),
                  ),
                  items: [
                    for (final s in widget.sessions)
                      DropdownMenuItem(
                        value: s.profile.id,
                        child: Text(
                          '${s.profile.name} (${s.profile.host})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (id) {
                    if (id == null) return;
                    final found = widget.sessions.firstWhere(
                      (s) => s.profile.id == id,
                      orElse: () => _targetSession,
                    );
                    setState(() => _targetSession = found);
                  },
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _quickExprCtrl,
                autofocus: true,
                style: AppTheme.monoStyle(fontSize: 13.5, color: p.text),
                decoration: InputDecoration(
                  labelText: '快捷输入（一行解析，回车立即添加）',
                  hintText: '例如：3306->13306 MySQL 或 10.0.0.5:80->8080',
                  prefixIcon: Icon(
                    Icons.bolt_rounded,
                    size: 18,
                    color: p.accent,
                  ),
                  suffixIcon: _quickExprCtrl.text.isEmpty
                      ? null
                      : TactileIconButton(
                          icon: Icons.close_rounded,
                          tooltip: '清空',
                          size: 28,
                          iconSize: 15,
                          onTap: () {
                            _quickExprCtrl.clear();
                            setState(() => _error = null);
                          },
                        ),
                ),
                onChanged: (v) {
                  setState(() {
                    _error = null;
                    _applyQuickExpr(v);
                  });
                },
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in kQuickPortPresets)
                    _QuickPortChip(
                      label: preset.label,
                      selected: rp == preset.remotePort &&
                          (lp == preset.localPort || lp == preset.remotePort),
                      onTap: () => _applyPreset(preset, used),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (isValidPort(rp) && isValidPort(lp)) ...[
                _MappingPreviewStrip(
                  remoteLabel: '$host:$rp',
                  localLabel: '$bindLabel:$lp',
                  isCustom: lp != rp,
                ),
                const SizedBox(height: 12),
              ],
              Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: TextField(
                      controller: _remoteHostCtrl,
                      style: AppTheme.monoStyle(fontSize: 13, color: p.text),
                      decoration: const InputDecoration(
                        labelText: '远端目标主机',
                        hintText: '127.0.0.1',
                      ),
                      onChanged: (_) => setState(() => _error = null),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _remotePortCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: AppTheme.monoStyle(
                        fontSize: 13.5,
                        weight: AppWeight.bold,
                        color: p.text,
                      ),
                      decoration: const InputDecoration(
                        labelText: '远端端口',
                        hintText: '3306',
                      ),
                      onChanged: (_) => setState(() => _error = null),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _localPortCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: AppTheme.monoStyle(
                        fontSize: 13.5,
                        weight: AppWeight.bold,
                        color: p.brand,
                      ),
                      decoration: InputDecoration(
                        labelText: '本地端口',
                        hintText: isValidPort(rp) ? '$rp' : '同远端',
                      ),
                      onChanged: (_) => setState(() => _error = null),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _aliasCtrl,
                decoration: const InputDecoration(
                  labelText: '备注名称（可选）',
                  hintText: '例如：生产数据库 / 管理后台',
                ),
                onSubmitted: (_) => _submit(),
              ),
              if (conflict != null) ...[
                const SizedBox(height: 10),
                _ConflictBanner(
                  message: conflict.describe(
                    currentSessionId: _targetSession.profile.id,
                  ),
                  suggestedPort: suggested,
                  onUseSuggested: () {
                    _localPortCtrl.text = '$suggested';
                    setState(() => _error = null);
                  },
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 12, color: p.danger),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('添加并启用'),
        ),
      ],
    );
  }
}

/// 详情页端口列表顶部的「内联快速添加映射条」。
///
/// 无需弹窗即可直接输入 `远端端口` → `本地端口` + `备注`（或直接输入 `3306->13306 MySQL`），
/// 回车立刻生效并支持连续添加多条规则。
class QuickAddMappingBar extends StatefulWidget {
  const QuickAddMappingBar({
    super.key,
    required this.session,
    required this.allSessions,
    required this.onOpenFullDialog,
    required this.onClose,
  });

  final SshSession session;
  final List<SshSession> allSessions;
  final VoidCallback onOpenFullDialog;
  final VoidCallback onClose;

  @override
  State<QuickAddMappingBar> createState() => _QuickAddMappingBarState();
}

class _QuickAddMappingBarState extends State<QuickAddMappingBar> {
  final TextEditingController _remoteCtrl = TextEditingController();
  final TextEditingController _localCtrl = TextEditingController();
  final TextEditingController _aliasCtrl = TextEditingController();
  final FocusNode _remoteFocus = FocusNode();
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _remoteFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _remoteCtrl.dispose();
    _localCtrl.dispose();
    _aliasCtrl.dispose();
    _remoteFocus.dispose();
    super.dispose();
  }

  List<SshSession> get _sessions => widget.allSessions.isEmpty
      ? <SshSession>[widget.session]
      : widget.allSessions;

  ({String host, int remotePort, int? localPort, String? alias})? _resolve() {
    final remoteRaw = _remoteCtrl.text.trim();
    if (remoteRaw.isEmpty) return null;

    // 优先尝试快捷表达式（支持 3306->13306 MySQL、10.0.0.5:3306:13306 等）
    final parsed = parseQuickPortMapping(remoteRaw);
    if (parsed == null) return null;

    final localRaw = _localCtrl.text.trim();
    int? localPort = parsed.localPort;
    if (localRaw.isNotEmpty) {
      final explicit = int.tryParse(localRaw);
      if (!isValidPort(explicit)) return null;
      localPort = explicit == parsed.remotePort ? null : explicit;
    }

    final aliasRaw = _aliasCtrl.text.trim();
    final alias = aliasRaw.isNotEmpty ? aliasRaw : parsed.alias;

    return (
      host: parsed.remoteHost,
      remotePort: parsed.remotePort,
      localPort: localPort,
      alias: alias,
    );
  }

  Future<void> _submit() async {
    final localRaw = _localCtrl.text.trim();
    if (localRaw.isNotEmpty && !isValidPort(int.tryParse(localRaw))) {
      setState(() => _error = '本地端口需在 1 - 65535 之间');
      return;
    }
    final resolved = _resolve();
    if (resolved == null) {
      setState(
        () => _error = '请输入远端端口或表达式（如 3306 或 3306->13306）',
      );
      return;
    }
    await widget.session.addManualPort(
      remotePort: resolved.remotePort,
      remoteHost: resolved.host,
      localPort: resolved.localPort,
      alias: resolved.alias,
    );
    if (!mounted) return;
    final shownLocal = resolved.localPort ?? resolved.remotePort;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已添加映射 :${resolved.remotePort} → 本地 :$shownLocal'),
          duration: const Duration(milliseconds: 1400),
        ),
      );
    _remoteCtrl.clear();
    _localCtrl.clear();
    _aliasCtrl.clear();
    setState(() => _error = null);
    _remoteFocus.requestFocus();
  }

  void _applyPreset(QuickPortPreset preset) {
    final used = collectUsedLocalPorts(
      _sessions,
      excludeSessionId: widget.session.profile.id,
      excludeRemotePort: preset.remotePort,
    );
    final safeLocal = used.contains(preset.localPort)
        ? suggestAvailableLocalPort(preset.localPort, used)
        : preset.localPort;
    _remoteCtrl.text = '${preset.remotePort}';
    _localCtrl.text = safeLocal == preset.remotePort ? '' : '$safeLocal';
    _aliasCtrl.text = preset.alias;
    setState(() => _error = null);
    _remoteFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final resolved = _resolve();
    final targetLocal = resolved != null
        ? (resolved.localPort ?? resolved.remotePort)
        : int.tryParse(_localCtrl.text.trim());
    final used = collectUsedLocalPorts(
      _sessions,
      excludeSessionId: widget.session.profile.id,
      excludeRemotePort: resolved?.remotePort,
    );
    final conflict = isValidPort(targetLocal)
        ? findLocalPortConflict(
            _sessions,
            localPort: targetLocal!,
            excludeSessionId: widget.session.profile.id,
            excludeRemotePort: resolved?.remotePort,
          )
        : null;
    final suggested = isValidPort(targetLocal)
        ? suggestAvailableLocalPort(targetLocal!, used)
        : 18080;

    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: p.brand.withValues(alpha: 0.42)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.bolt_rounded, size: 16, color: p.brand),
                const SizedBox(width: 6),
                Text(
                  '快速添加自定义映射',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: AppWeight.bold,
                    color: p.text,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '支持直接输入 3306->13306 或填写远端与本地端口，回车生效',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.textDim),
                  ),
                ),
                TactileIconButton(
                  icon: Icons.open_in_new_rounded,
                  tooltip: '高级选项（自定义远端主机）',
                  size: 28,
                  iconSize: 15,
                  color: p.textDim,
                  onTap: widget.onOpenFullDialog,
                ),
                const SizedBox(width: 2),
                TactileIconButton(
                  icon: Icons.close_rounded,
                  tooltip: '收起快速添加',
                  size: 28,
                  iconSize: 16,
                  color: p.textDim,
                  onTap: widget.onClose,
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 520;
                final remoteField = TextField(
                  controller: _remoteCtrl,
                  focusNode: _remoteFocus,
                  style: AppTheme.monoStyle(fontSize: 13, color: p.text),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                    labelText: '远端端口 / 表达式',
                    hintText: '3306 或 3306->13306',
                  ),
                  onChanged: (_) => setState(() => _error = null),
                  onSubmitted: (_) => _submit(),
                );
                final localField = TextField(
                  controller: _localCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: AppTheme.monoStyle(
                    fontSize: 13,
                    weight: AppWeight.bold,
                    color: p.brand,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                    labelText: '映射到本地端口',
                    hintText: resolved != null
                        ? '${resolved.localPort ?? resolved.remotePort}'
                        : '留空同远端',
                  ),
                  onChanged: (_) => setState(() => _error = null),
                  onSubmitted: (_) => _submit(),
                );
                final aliasField = TextField(
                  controller: _aliasCtrl,
                  style: TextStyle(fontSize: 13, color: p.text),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                    labelText: '备注（选填）',
                    hintText: 'MySQL / Web',
                  ),
                  onSubmitted: (_) => _submit(),
                );
                final submitBtn = FilledButton.icon(
                  onPressed: _submit,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('添加'),
                );

                if (narrow) {
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(flex: 5, child: remoteField),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: 15,
                              color: p.textDim,
                            ),
                          ),
                          Expanded(flex: 4, child: localField),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: aliasField),
                          const SizedBox(width: 8),
                          submitBtn,
                        ],
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(flex: 4, child: remoteField),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Icon(
                        Icons.arrow_forward_rounded,
                        size: 16,
                        color: p.textDim,
                      ),
                    ),
                    Expanded(flex: 3, child: localField),
                    const SizedBox(width: 8),
                    Expanded(flex: 3, child: aliasField),
                    const SizedBox(width: 8),
                    submitBtn,
                  ],
                );
              },
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in kQuickPortPresets)
                  _QuickPortChip(
                    label: preset.label,
                    selected: resolved?.remotePort == preset.remotePort,
                    onTap: () => _applyPreset(preset),
                  ),
              ],
            ),
            if (conflict != null) ...[
              const SizedBox(height: 9),
              _ConflictBanner(
                message: conflict.describe(
                  currentSessionId: widget.session.profile.id,
                ),
                suggestedPort: suggested,
                onUseSuggested: () {
                  _localCtrl.text = '$suggested';
                  setState(() => _error = null);
                },
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 7),
              Text(
                _error!,
                style: TextStyle(fontSize: 11.5, color: p.danger),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MappingPreviewStrip extends StatelessWidget {
  const _MappingPreviewStrip({
    required this.remoteLabel,
    required this.localLabel,
    required this.isCustom,
  });

  final String remoteLabel;
  final String localLabel;
  final bool isCustom;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: p.surfaceHigh,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: isCustom ? p.brand.withValues(alpha: 0.45) : p.outline,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.dns_rounded, size: 13.5, color: p.textDim),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              remoteLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.monoStyle(fontSize: 12, color: p.textDim),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Icon(
              Icons.arrow_forward_rounded,
              size: 14,
              color: isCustom ? p.brand : p.textDim,
            ),
          ),
          Icon(
            Icons.computer_rounded,
            size: 13.5,
            color: isCustom ? p.brand : p.accent,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              localLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.monoStyle(
                fontSize: 12.5,
                weight: AppWeight.bold,
                color: isCustom ? p.brand : p.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickPortChip extends StatelessWidget {
  const _QuickPortChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return TactileSurface(
      onTap: onTap,
      radius: 8,
      color: selected
          ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
          : p.surfaceHigh,
      borderColor: selected ? p.brand : p.outline,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        label,
        style: AppTheme.monoStyle(
          fontSize: 11,
          weight: selected ? AppWeight.bold : AppWeight.regular,
          color: selected ? p.brand : p.textDim,
        ),
      ),
    );
  }
}

class _ConflictBanner extends StatelessWidget {
  const _ConflictBanner({
    required this.message,
    required this.suggestedPort,
    required this.onUseSuggested,
  });

  final String message;
  final int suggestedPort;
  final VoidCallback onUseSuggested;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: p.warning.withValues(alpha: p.isDark ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 16, color: p.warning),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 11.5, color: p.warning, height: 1.3),
            ),
          ),
          const SizedBox(width: 6),
          TactileSurface(
            onTap: onUseSuggested,
            radius: 7,
            color: p.warning.withValues(alpha: 0.18),
            borderColor: p.warning.withValues(alpha: 0.55),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            child: Text(
              '改用 :$suggestedPort',
              style: AppTheme.monoStyle(
                fontSize: 11,
                weight: AppWeight.bold,
                color: p.warning,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
