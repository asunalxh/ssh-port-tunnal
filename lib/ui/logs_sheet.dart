import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ssh_engine.dart';
import '../core/ssh_session.dart';
import '../theme.dart';

/// 实时诊断日志弹窗：展示后台 SSH 引擎的连接、扫描、健康检查与错误日志。
class LogsSheet extends StatefulWidget {
  const LogsSheet({super.key, required this.session});

  final SshSession session;

  static Future<void> show(BuildContext context, SshSession session) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    if (wide) {
      return showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680, maxHeight: 540),
            child: LogsSheet(session: session),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.78,
        child: LogsSheet(session: session),
      ),
    );
  }

  @override
  State<LogsSheet> createState() => _LogsSheetState();
}

class _LogsSheetState extends State<LogsSheet> {
  String _filter = 'all'; // all | warn | error

  List<SessionLogEntry> _filtered(List<SessionLogEntry> all) {
    switch (_filter) {
      case 'warn':
        return all
            .where((e) => e.level == 'warn' || e.level == 'error')
            .toList();
      case 'error':
        return all.where((e) => e.level == 'error').toList();
      default:
        return all;
    }
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Future<void> _copyAll() async {
    final entries = _filtered(widget.session.logs);
    final text = entries
        .map((e) =>
            '${e.timestamp.toIso8601String()} [${e.level.toUpperCase()}] ${e.message}')
        .join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已复制 ${entries.length} 条日志'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final logPath = resolveEngineLogPath();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 10),
          child: Row(
            children: [
              Icon(Icons.terminal_rounded, size: 20, color: p.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '诊断日志 · ${widget.session.profile.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: AppWeight.bold,
                        color: p.text,
                      ),
                    ),
                    if (logPath != null)
                      Text(
                        logPath,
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
              IconButton(
                tooltip: '复制全部日志',
                onPressed: _copyAll,
                icon: const Icon(Icons.copy_rounded, size: 19),
              ),
              IconButton(
                tooltip: '清空日志',
                onPressed: widget.session.clearLogs,
                icon: const Icon(Icons.delete_sweep_rounded, size: 20),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: Row(
            children: [
              _filterChip('全部', 'all'),
              const SizedBox(width: 8),
              _filterChip('警告与错误', 'warn'),
              const SizedBox(width: 8),
              _filterChip('仅错误', 'error'),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: widget.session.logsVersion,
            builder: (context, _, __) {
              final items = _filtered(widget.session.logs).reversed.toList();
              if (items.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.receipt_long_rounded,
                        size: 32,
                        color: p.textDim.withValues(alpha: 0.6),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '暂无匹配的日志记录',
                        style: TextStyle(fontSize: 13, color: p.textDim),
                      ),
                    ],
                  ),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                itemCount: items.length,
                separatorBuilder: (_, __) => Divider(
                  height: 12,
                  color: p.outline.withValues(alpha: 0.5),
                ),
                itemBuilder: (context, index) {
                  final entry = items[index];
                  final levelColor = entry.level == 'error'
                      ? p.danger
                      : entry.level == 'warn'
                          ? p.warning
                          : p.accent;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _formatTime(entry.timestamp),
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
                          entry.level.toUpperCase(),
                          style: AppTheme.monoStyle(
                            fontSize: 10,
                            weight: AppWeight.bold,
                            color: levelColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SelectableText(
                          entry.message,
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
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _filterChip(String label, String value) {
    final p = context.palette;
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _filter = value),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: selected ? AppWeight.bold : AppWeight.regular,
        color: selected ? p.brand : p.textDim,
      ),
      selectedColor: p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14),
      backgroundColor: p.surfaceHigh,
      side: BorderSide(color: selected ? p.brand : p.outline),
      visualDensity: VisualDensity.compact,
      showCheckmark: false,
    );
  }
}
