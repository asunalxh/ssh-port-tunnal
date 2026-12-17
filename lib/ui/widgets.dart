import 'package:flutter/material.dart';

import '../core/net_info.dart';
import '../core/ssh_session.dart';
import '../theme.dart';

/// 通用高反馈交互容器：底层用 [Material] 绘制背景与圆角描边，
/// 上层用 [InkWell] 提供即时的 hover 高亮与点击波纹，绝不会被不透明 Container 遮挡。
class TactileSurface extends StatelessWidget {
  const TactileSurface({
    super.key,
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    this.color,
    this.borderColor,
    this.borderWidth = 1,
    this.radius = 12,
    this.padding,
    this.hoverColor,
    this.splashColor,
    this.shape,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  final Color? color;
  final Color? borderColor;
  final double borderWidth;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color? hoverColor;
  final Color? splashColor;
  final ShapeBorder? shape;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final interactive =
        onTap != null || onDoubleTap != null || onLongPress != null;
    final resolvedShape = shape ??
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: borderColor != null
              ? BorderSide(color: borderColor!, width: borderWidth)
              : BorderSide.none,
        );

    final inner = padding != null ? Padding(padding: padding!, child: child) : child;

    return Material(
      color: color ?? Colors.transparent,
      shape: resolvedShape,
      clipBehavior: Clip.antiAlias,
      child: interactive
          ? InkWell(
              onTap: onTap,
              onDoubleTap: onDoubleTap,
              onLongPress: onLongPress,
              mouseCursor: SystemMouseCursors.click,
              hoverColor:
                  hoverColor ?? p.brand.withValues(alpha: p.isDark ? 0.14 : 0.08),
              highlightColor:
                  p.brand.withValues(alpha: p.isDark ? 0.20 : 0.12),
              splashColor:
                  splashColor ?? p.brand.withValues(alpha: p.isDark ? 0.26 : 0.18),
              child: inner,
            )
          : inner,
    );
  }
}

/// 带清晰 hover 底色与点击波纹的轻量图标按钮（适用于工具栏、悬浮窗与卡片快捷操作）。
class TactileIconButton extends StatelessWidget {
  const TactileIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 28,
    this.iconSize = 16,
    this.radius = 8,
    this.color,
    this.backgroundColor,
    this.borderColor,
    this.spinning = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final double radius;
  final Color? color;
  final Color? backgroundColor;
  final Color? borderColor;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final enabled = onTap != null;
    final fg = !enabled
        ? p.textDim.withValues(alpha: 0.35)
        : (color ?? p.textDim);

    final iconWidget = spinning
        ? _SpinningIcon(icon: icon, size: iconSize, color: fg)
        : Icon(icon, size: iconSize, color: fg);

    return Tooltip(
      message: tooltip,
      child: Material(
        color: backgroundColor ?? Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: borderColor != null
              ? BorderSide(color: borderColor!)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          mouseCursor:
              enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          hoverColor: (color ?? p.text).withValues(alpha: p.isDark ? 0.14 : 0.09),
          highlightColor:
              (color ?? p.brand).withValues(alpha: p.isDark ? 0.22 : 0.14),
          splashColor:
              (color ?? p.brand).withValues(alpha: p.isDark ? 0.28 : 0.18),
          child: SizedBox(
            width: size,
            height: size,
            child: Center(child: iconWidget),
          ),
        ),
      ),
    );
  }
}

class _SpinningIcon extends StatefulWidget {
  const _SpinningIcon({
    required this.icon,
    required this.size,
    required this.color,
  });

  final IconData icon;
  final double size;
  final Color color;

  @override
  State<_SpinningIcon> createState() => _SpinningIconState();
}

class _SpinningIconState extends State<_SpinningIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: RotationTransition(
        turns: _ctrl,
        child: Icon(widget.icon, size: widget.size, color: widget.color),
      ),
    );
  }
}

/// 状态圆点。
///
/// 性能优化：仅在过渡态（连接中 / 扫描中 / 重试中）启用脉冲呼吸动画；
/// 稳定在线时采用静态双层光晕圆点，零后台 Ticker、零空闲 GPU 重绘。
class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.pulsing = false,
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
  AnimationController? _controller;

  void _syncAnimation() {
    if (widget.pulsing) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1600),
      );
      if (!_controller!.isAnimating) _controller!.repeat();
    } else if (_controller != null) {
      _controller!.stop();
      _controller!.value = 0;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulsing != widget.pulsing) {
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size * 2.2;
    final ctrl = _controller;
    if (!widget.pulsing || ctrl == null) {
      return SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _DotPainter(
            color: widget.color,
            progress: 0,
            coreSize: widget.size,
          ),
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: ctrl,
          builder: (context, _) => CustomPaint(
            painter: _DotPainter(
              color: widget.color,
              progress: ctrl.value,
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
        ..strokeWidth = 1.6
        ..color = color.withValues(alpha: (1 - progress) * 0.55);
      canvas.drawCircle(
        center,
        coreSize * 0.55 + progress * size.width * 0.38,
        ring,
      );
    }
    canvas.drawCircle(
      center,
      coreSize * 0.92,
      Paint()..color = color.withValues(alpha: 0.14),
    );
    canvas.drawCircle(
      center,
      coreSize * 0.68,
      Paint()..color = color.withValues(alpha: 0.24),
    );
    canvas.drawCircle(center, coreSize * 0.44, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DotPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.coreSize != coreSize;
}

/// 高性能层次卡片：去掉重度高斯模糊阴影，用清晰的 1px 描边 + Material InkWell
/// 提供即时的悬停高亮与点击反馈，大幅降低列表滚动与悬停时的 GPU 开销。
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.highlight = false,
    this.selected = false,
    this.radius = 16,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool highlight;
  final bool selected;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final borderColor = selected
        ? p.brand
        : highlight
            ? p.brand.withValues(alpha: p.isDark ? 0.48 : 0.38)
            : p.outline;
    final bgColor = selected
        ? Color.alphaBlend(
            p.brand.withValues(alpha: p.isDark ? 0.16 : 0.08),
            p.surface,
          )
        : highlight
            ? Color.alphaBlend(
                p.brand.withValues(alpha: p.isDark ? 0.10 : 0.05),
                p.surface,
              )
            : p.surface;

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: borderColor, width: selected ? 1.4 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap != null
          ? InkWell(
              onTap: onTap,
              mouseCursor: SystemMouseCursors.click,
              hoverColor: p.brand.withValues(alpha: p.isDark ? 0.09 : 0.05),
              highlightColor:
                  p.brand.withValues(alpha: p.isDark ? 0.15 : 0.09),
              splashColor: p.brand.withValues(alpha: p.isDark ? 0.20 : 0.12),
              child: Padding(padding: padding, child: child),
            )
          : Padding(padding: padding, child: child),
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
        borderRadius: BorderRadius.circular(13),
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

/// 紧凑徽标（如 RTT 延迟、局域网、认证方式等），可点击时自带 hover 与点击波纹反馈。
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
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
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

    return Material(
      color: color.withValues(alpha: p.isDark ? 0.16 : 0.11),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: color.withValues(alpha: p.isDark ? 0.34 : 0.28),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap != null
          ? InkWell(
              onTap: onTap,
              mouseCursor: SystemMouseCursors.click,
              hoverColor: color.withValues(alpha: 0.18),
              splashColor: color.withValues(alpha: 0.28),
              child: content,
            )
          : content,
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
/// 通过 [revision] 精确控制重绘时机，配合 [RepaintBoundary] 彻底避免无关交互触发重画。
class TrafficSparkline extends StatelessWidget {
  const TrafficSparkline({
    super.key,
    required this.samples,
    this.revision = 0,
    this.height = 42,
    this.showPeak = false,
  });

  final List<TrafficSample> samples;
  final int revision;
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
                  revision: revision,
                  sampleCount: samples.length,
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
    required this.revision,
    required this.sampleCount,
    required this.upColor,
    required this.downColor,
    required this.gridColor,
  });

  final List<TrafficSample> samples;
  final int revision;
  final int sampleCount;
  final Color upColor;
  final Color downColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.55)
      ..strokeWidth = 1;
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

    var maxRate = 1024;
    for (final s in samples) {
      if (s.upPerSec > maxRate) maxRate = s.upPerSec;
      if (s.downPerSec > maxRate) maxRate = s.downPerSec;
    }

    void drawSeries(bool isUp, Color color, double fillAlpha) {
      final path = Path();
      final fill = Path();
      final count = samples.length;
      final stepX = size.width / (count - 1);
      final usableH = size.height - 6;

      double yFor(int idx) {
        final v = isUp ? samples[idx].upPerSec : samples[idx].downPerSec;
        return size.height - 2 - (v / maxRate) * usableH;
      }

      for (var i = 0; i < count; i++) {
        final x = i * stepX;
        final y = yFor(i);
        if (i == 0) {
          path.moveTo(x, y);
          fill.moveTo(x, size.height - 1);
          fill.lineTo(x, y);
        } else {
          final prevX = (i - 1) * stepX;
          final prevY = yFor(i - 1);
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

    drawSeries(false, downColor, 0.20);
    drawSeries(true, upColor, 0.14);
  }

  @override
  bool shouldRepaint(_SparklinePainter oldDelegate) =>
      oldDelegate.revision != revision ||
      oldDelegate.sampleCount != sampleCount ||
      oldDelegate.upColor != upColor ||
      oldDelegate.downColor != downColor ||
      oldDelegate.gridColor != gridColor;
}

/// 轻量列表项容器（去除逐项延时定时器与额外离屏透明层，切换页面零卡顿）。
class StaggeredItem extends StatelessWidget {
  const StaggeredItem({
    super.key,
    required this.child,
    this.index = 0,
  });

  final Widget child;
  final int index;

  @override
  Widget build(BuildContext context) => child;
}

/// 渐变首字母头像（去掉模糊阴影以提升大量列表项渲染帧率）。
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
  if (port == 3389 ||
      port == 5900 ||
      proc.contains('vnc') ||
      proc.contains('rdp')) {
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
