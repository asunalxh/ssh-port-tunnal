import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../theme.dart';

/// 右键菜单条目基类。
sealed class ContextMenuEntry {
  const ContextMenuEntry();
}

/// 分隔线。
class ContextMenuDivider extends ContextMenuEntry {
  const ContextMenuDivider();
}

/// 可点击的右键菜单项。
class ContextMenuAction extends ContextMenuEntry {
  const ContextMenuAction({
    required this.label,
    required this.onTap,
    this.icon,
    this.trailing,
    this.danger = false,
    this.highlight = false,
    this.enabled = true,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final String? trailing;
  final bool danger;
  final bool highlight;
  final bool enabled;
}

/// 在指定全局坐标弹出桌面风格右键快捷菜单。
Future<void> showAppContextMenu(
  BuildContext context,
  Offset globalPosition,
  List<ContextMenuEntry> entries,
) async {
  if (entries.isEmpty) return;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final p = context.palette;

  final items = <PopupMenuEntry<int>>[];
  final callbacks = <int, VoidCallback>{};
  var nextId = 0;

  for (final entry in entries) {
    if (entry is ContextMenuDivider) {
      if (items.isNotEmpty && items.last is! PopupMenuDivider) {
        items.add(const PopupMenuDivider(height: 8));
      }
      continue;
    }
    final action = entry as ContextMenuAction;
    final id = nextId++;
    if (action.enabled) {
      callbacks[id] = action.onTap;
    }
    final fg = !action.enabled
        ? p.textDim.withValues(alpha: 0.45)
        : action.danger
            ? p.danger
            : action.highlight
                ? p.brand
                : p.text;
    final iconColor = !action.enabled
        ? p.textDim.withValues(alpha: 0.4)
        : action.danger
            ? p.danger
            : action.highlight
                ? p.brand
                : p.textDim;

    items.add(
      PopupMenuItem<int>(
        value: id,
        enabled: action.enabled,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            if (action.icon != null) ...[
              Icon(action.icon, size: 16, color: iconColor),
              const SizedBox(width: 9),
            ],
            Expanded(
              child: Text(
                action.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight:
                      action.highlight ? AppWeight.bold : AppWeight.regular,
                  color: fg,
                ),
              ),
            ),
            if (action.trailing != null) ...[
              const SizedBox(width: 14),
              Text(
                action.trailing!,
                style: AppTheme.monoStyle(fontSize: 11, color: p.textDim),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // 去掉尾部多余分隔线
  while (items.isNotEmpty && items.last is PopupMenuDivider) {
    items.removeLast();
  }
  if (items.isEmpty) return;

  final selected = await showMenu<int>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
      Offset.zero & overlay.size,
    ),
    elevation: p.isDark ? 10 : 6,
    color: p.surface,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: p.outlineStrong),
    ),
    items: items,
  );

  if (selected != null) {
    callbacks[selected]?.call();
  }
}

/// 生成标准 OpenSSH 登录命令（便于右键一键复制进终端）。
String buildSshCommand(SshProfile profile) {
  final portPart = profile.port == 22 ? '' : ' -p ${profile.port}';
  return 'ssh$portPart ${profile.username}@${profile.host}';
}

/// 复制文本并弹出轻量反馈。
Future<void> copyTextWithFeedback(
  BuildContext context,
  String text, {
  String? message,
}) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message ?? '已复制 $text'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }
}

/// 使用系统默认浏览器打开链接。
Future<void> openUrlInBrowser(BuildContext context, String url) async {
  var opened = false;
  try {
    if (Platform.isWindows) {
      await Process.start(
        'cmd',
        <String>['/c', 'start', '', url],
        mode: ProcessStartMode.detached,
      );
      opened = true;
    } else if (Platform.isMacOS) {
      await Process.start('open', <String>[url]);
      opened = true;
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', <String>[url]);
      opened = true;
    }
  } catch (_) {
    opened = false;
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('无法打开 $url')));
  }
}
