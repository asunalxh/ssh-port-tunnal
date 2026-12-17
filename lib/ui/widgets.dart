import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../theme.dart';

/// 带呼吸光环的状态圆点。
class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.pulsing = true,
    this.size = 11,
  });

  final Color color;
  final bool pulsing;
  final double size;

  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void initState() {
    super.initState();
    if (widget.pulsing) _controller.repeat();
  }

  @override
  void didUpdateWidget(StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulsing && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.pulsing && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size * 2.4;
    return SizedBox(
      width: size,
      height: size,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _DotPainter(
              color: widget.color,
              progress: widget.pulsing ? _controller.value : 0,
              coreSize: widget.size,
            ),
          ),
        ),
      ),
    );
  }
}

class _DotPainter extends CustomPainter {
  _DotPainter({
    required this.color,
    required this.progress,
    required this.coreSize,
  });

  final Color color;
  final double progress;
  final double coreSize;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    if (progress > 0) {
      final ring = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..color = color.withValues(alpha: (1 - progress) * 0.55);
      canvas.drawCircle(
        center,
        coreSize * 0.58 + progress * size.width * 0.4,
        ring,
      );
    }
    // 用两层半透明圆模拟光晕，替代 MaskFilter.blur，避免核显掉帧。
    canvas.drawCircle(
      center,
      coreSize * 0.96,
      Paint()..color = color.withValues(alpha: 0.14),
    );
    canvas.drawCircle(
      center,
      coreSize * 0.72,
      Paint()..color = color.withValues(alpha: 0.24),
    );
    canvas.drawCircle(center, coreSize * 0.46, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DotPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.coreSize != coreSize;
}

/// 统一的层次卡片，支持悬停微高亮、选中描边与轻质感阴影。
class GlassCard extends StatefulWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.highlight = false,
    this.selected = false,
    this.radius = 18,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool highlight;
  final bool selected;
  final double radius;

  @override
  State<GlassCard> createState() => _GlassCardState();
}

class _GlassCardState extends State<GlassCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final interactive = widget.onTap != null;
    final borderColor = widget.selected
        ? p.brand
        : widget.highlight
            ? p.brand.withValues(alpha: p.isDark ? 0.5 : 0.4)
            : (_hovered && interactive ? p.outlineStrong : p.outline);

    return MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: interactive ? (_) => setState(() => _hovered = true) : null,
      onExit: interactive ? (_) => setState(() => _hovered = false) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: widget.selected
                ? [
                    p.brand.withValues(alpha: p.isDark ? 0.22 : 0.11),
                    p.accent.withValues(alpha: p.isDark ? 0.08 : 0.04),
                  ]
                : widget.highlight
                    ? [
                        p.brand.withValues(alpha: p.isDark ? 0.16 : 0.09),
                        p.accent.withValues(alpha: p.isDark ? 0.06 : 0.03),
                      ]
                    : [
                        p.surface,
                        p.isDark
                            ? p.surface.withValues(alpha: 0.92)
                            : p.surface,
                      ],
          ),
          border: Border.all(
            color: borderColor,
            width: widget.selected ? 1.4 : 1,
          ),
          boxShadow: [
            if (!p.isDark)
              BoxShadow(
                color: p.shadow,
                blurRadius: _hovered && interactive ? 14 : 8,
                offset: const Offset(0, 3),
              ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(widget.radius),
            child: Padding(padding: widget.padding, child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// 指标胶囊，支持图标、主值（等宽数字）与可选副标题。
class StatPill extends StatelessWidget {
  const StatPill({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    this.subtitle,
    this.icon,
    this.compact = false,
  });

  final String label;
  final String value;
  final Color color;
  final String? subtitle;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 11 : 13,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: p.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: color.withValues(alpha: 0.85)),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: p.textDim),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 2 : 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.monoStyle(
              fontSize: compact ? 14.5 : 16,
              weight: AppWeight.bold,
              color: color,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.monoStyle(fontSize: 10.5, color: p.textDim),
            ),
          ],
        ],
      ),
    );
  }
}

/// 紧凑徽标（如 RTT 延迟、局域网、认证方式、端口回退提示等）。
class InfoBadge extends StatelessWidget {
  const InfoBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.onTap,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: p.isDark ? 0.16 : 0.11),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: color.withValues(alpha: p.isDark ? 0.34 : 0.28),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: AppTheme.monoStyle(
              fontSize: 11,
              weight: AppWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: body,
    );
  }
}

/// 响应式本机局域网 IP 构建器：刷新时保留旧值不闪烁。
class LanIpBuilder extends StatelessWidget {
  const LanIpBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, String? lanIp) builder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: lanIpv4Notifier,
      builder: (context, ip, _) => builder(context, ip),
    );
  }
}

/// 实时双通道流量波形图（上传 + 下载）。
///
/// 使用 [CustomPainter] 与 [RepaintBoundary] 隔离重绘区域，不引入第三方图表库，
/// 在核显与笔记本上也能保持极低 CPU 占用。
class TrafficSparkline extends StatelessWidget {
  const TrafficSparkline({
    super.key,
    required this.samples,
    this.height = 46,
    this.showPeak = false,
  });

  final List<TrafficSample> samples;
  final double height;
  final bool showPeak;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    var peak = 0;
    if (showPeak) {
      for (final s in samples) {
        if (s.upPerSec > peak) peak = s.upPerSec;
        if (s.downPerSec > peak) peak = s.downPerSec;
      }
    }
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _SparklinePainter(
                  samples: samples,
                  upColor: p.brand,
                  downColor: p.accent,
                  gridColor: p.outline,
                ),
              ),
            ),
          ),
          if (showPeak && peak > 0)
            Positioned(
              right: 2,
              top: 0,
              child: Text(
                '峰值 ${formatSpeed(peak)}',
                style: AppTheme.monoStyle(
                  fontSize: 9.5,
                  color: p.textDim.withValues(alpha: 0.8),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter({
    required this.samples,
    required this.upColor,
    required this.downColor,
    required this.gridColor,
  });

  final List<TrafficSample> samples;
  final Color upColor;
  final Color downColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.6)
      ..strokeWidth = 1;
    // 两条轻量参考线
    canvas.drawLine(
      Offset(0, size.height * 0.5),
      Offset(size.width, size.height * 0.5),
      gridPaint,
    );
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      gridPaint,
    );

    if (samples.length < 2) return;

    var maxRate = 1024; // 至少 1 KB/s 刻度，避免极小噪声拉满高度
    for (final s in samples) {
      if (s.upPerSec > maxRate) maxRate = s.upPerSec;
      if (s.downPerSec > maxRate) maxRate = s.downPerSec;
    }

    void drawSeries(List<int> values, Color color, double fillAlpha) {
      final path = Path();
      final fill = Path();
      final count = values.length;
      final stepX = size.width / (count - 1);
      final usableH = size.height - 6;

      double yFor(int v) => size.height - 2 - (v / maxRate) * usableH;

      for (var i = 0; i < count; i++) {
        final x = i * stepX;
        final y = yFor(values[i]);
        if (i == 0) {
          path.moveTo(x, y);
          fill.moveTo(x, size.height - 1);
          fill.lineTo(x, y);
        } else {
          final prevX = (i - 1) * stepX;
          final prevY = yFor(values[i - 1]);
          final midX = (prevX + x) / 2;
          path.cubicTo(midX, prevY, midX, y, x, y);
          fill.cubicTo(midX, prevY, midX, y, x, y);
        }
      }
      fill.lineTo(size.width, size.height - 1);
      fill.close();

      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: fillAlpha),
              color.withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round,
      );
    }

    drawSeries(samples.map((s) => s.downPerSec).toList(), downColor, 0.22);
    drawSeries(samples.map((s) => s.upPerSec).toList(), upColor, 0.16);
  }

  @override
  bool shouldRepaint(_SparklinePainter oldDelegate) => true;
}

/// 首次出现时的淡入 + 上滑动画。
class StaggeredItem extends StatefulWidget {
  const StaggeredItem({
    super.key,
    required this.child,
    this.index = 0,
  });

  final Widget child;
  final int index;

  @override
  State<StaggeredItem> createState() => _StaggeredItemState();
}

class _StaggeredItemState extends State<StaggeredItem> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    final delay = Duration(milliseconds: 30 * math.min(widget.index, 10));
    Future<void>.delayed(delay, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
        child: AnimatedSlide(
          offset: _visible ? Offset.zero : const Offset(0, 0.08),
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 渐变首字母头像。按主机名稳定生成不同色系，便于在多节点列表中一眼区分。
class GradientAvatar extends StatelessWidget {
  const GradientAvatar({
    super.key,
    required this.label,
    this.heroTag,
    this.size = 44,
    this.seed,
  });

  final String label;
  final String? heroTag;
  final double size;
  final String? seed;

  static const List<(Color, Color)> _gradients = <(Color, Color)>[
    (Color(0xFF635BFF), Color(0xFF22D3EE)),
    (Color(0xFF0EA5E9), Color(0xFF34D399)),
    (Color(0xFF8B5CF6), Color(0xFFEC4899)),
    (Color(0xFF3B82F6), Color(0xFF6366F1)),
    (Color(0xFF10B981), Color(0xFF06B6D4)),
    (Color(0xFFF59E0B), Color(0xFFEF4444)),
  ];

  (Color, Color) _pickColors() {
    final key = (seed ?? label).trim();
    if (key.isEmpty) return _gradients.first;
    var hash = 0;
    for (var i = 0; i < key.length; i++) {
      hash = (hash * 31 + key.codeUnitAt(i)) & 0x7fffffff;
    }
    return _gradients[hash % _gradients.length];
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = label.trim();
    final initial =
        trimmed.isEmpty ? '?' : trimmed.substring(0, 1).toUpperCase();
    final (start, end) = _pickColors();

    final badge = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.30),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [start, end],
        ),
        boxShadow: [
          BoxShadow(
            color: start.withValues(alpha: 0.28),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: AppWeight.bold,
          color: Colors.white,
        ),
      ),
    );

    if (heroTag == null) return badge;
    return Hero(tag: heroTag!, child: badge);
  }
}

/// 根据端口号和进程名智能推测服务图标，提升端口列表辨识度。
IconData inferServiceIcon(int port, String? process) {
  final proc = (process ?? '').toLowerCase();
  if (port == 22 || proc.contains('ssh')) return Icons.terminal_rounded;
  if (port == 3306 ||
      port == 5432 ||
      port == 6379 ||
      port == 27017 ||
      port == 1433 ||
      port == 1521 ||
      proc.contains('mysql') ||
      proc.contains('postgres') ||
      proc.contains('redis') ||
      proc.contains('mongo') ||
      proc.contains('mariad')) {
    return Icons.storage_rounded;
  }
  if (proc.contains('docker') || proc.contains('containerd')) {
    return Icons.widgets_rounded;
  }
  if (port == 443 ||
      port == 8443 ||
      port == 80 ||
      port == 8080 ||
      port == 8000 ||
      port == 3000 ||
      port == 5173 ||
      port == 4173 ||
      port == 9000 ||
      proc.contains('nginx') ||
      proc.contains('caddy') ||
      proc.contains('apache') ||
      proc.contains('httpd') ||
      proc.contains('node') ||
      proc.contains('vite') ||
      proc.contains('next')) {
    return Icons.language_rounded;
  }
  if (port == 53 || proc.contains('dns') || proc.contains('resolved')) {
    return Icons.dns_rounded;
  }
  if (port == 3389 || port == 5900 || proc.contains('vnc') || proc.contains('rdp')) {
    return Icons.desktop_windows_rounded;
  }
  if (proc.contains('python') ||
      proc.contains('uvicorn') ||
      proc.contains('gunicorn') ||
      proc.contains('jupyter')) {
    return Icons.code_rounded;
  }
  return Icons.lan_rounded;
}

/// 根据端口号判断浏览器打开时默认使用 http 还是 https。
String browserSchemeForPort(int remotePort) {
  if (remotePort == 443 || remotePort == 8443 || remotePort == 9443) {
    return 'https';
  }
  return 'http';
}

Color linkStateColor(LinkState state, AppPalette p) {
  switch (state) {
    case LinkState.online:
      return p.success;
    case LinkState.connecting:
    case LinkState.scanning:
    case LinkState.retrying:
      return p.warning;
    case LinkState.error:
      return p.danger;
    case LinkState.idle:
      return p.textDim;
  }
}

Color rttColor(int rttMs, AppPalette p) {
  if (rttMs < 80) return p.success;
  if (rttMs < 200) return p.warning;
  return p.danger;
}

String linkStateLabel(LinkState state) {
  switch (state) {
    case LinkState.online:
      return '已连接';
    case LinkState.connecting:
      return '连接中';
    case LinkState.scanning:
      return '扫描端口';
    case LinkState.retrying:
      return '等待重连';
    case LinkState.error:
      return '连接失败';
    case LinkState.idle:
      return '未连接';
  }
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

String formatSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '0 B/s';
  return '${formatBytes(bytesPerSec)}/s';
}

String formatUptime(DateTime connectedAt) {
  final diff = DateTime.now().difference(connectedAt);
  if (diff.isNegative) return '00:00';
  final h = diff.inHours;
  final m = diff.inMinutes % 60;
  final s = diff.inSeconds % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  if (h > 0) return '${h.toString().padLeft(2, '0')}:$mm:$ss';
  return '$mm:$ss';
}

String formatRelativeTime(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inSeconds < 5) return '刚刚';
  if (diff.inSeconds < 60) return '${diff.inSeconds} 秒前';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
}
