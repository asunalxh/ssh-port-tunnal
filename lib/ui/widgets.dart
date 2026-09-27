import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/ssh_session.dart';
import '../theme.dart';

/// 带呼吸光环的状态圆点。
class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.pulsing = true,
    this.size = 12,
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
    final size = widget.size * 2.6;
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
        ..strokeWidth = 2
        ..color = color.withValues(alpha: (1 - progress) * 0.55);
      canvas.drawCircle(
        center,
        coreSize * 0.6 + progress * size.width * 0.42,
        ring,
      );
    }
    // 用两层半透明圆模拟光晕，替代 MaskFilter.blur：
    // 视觉接近，但无需每帧做模糊运算。核显笔记本上多个状态点同时
    // 呼吸时，blur 是主要的掉帧来源。
    canvas.drawCircle(
      center,
      coreSize * 0.98,
      Paint()..color = color.withValues(alpha: 0.14),
    );
    canvas.drawCircle(
      center,
      coreSize * 0.74,
      Paint()..color = color.withValues(alpha: 0.22),
    );
    canvas.drawCircle(center, coreSize * 0.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DotPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.coreSize != coreSize;
}

/// 统一的玻璃质感卡片。
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.highlight = false,
    this.radius = 20,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool highlight;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: highlight
              ? [
                  p.brand.withValues(alpha: p.isDark ? 0.20 : 0.13),
                  p.accent.withValues(alpha: p.isDark ? 0.08 : 0.05),
                ]
              : [
                  p.surface,
                  p.isDark ? p.surface.withValues(alpha: 0.86) : p.surface,
                ],
        ),
        border: Border.all(
          color: highlight ? p.brand.withValues(alpha: 0.45) : p.outline,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// 小号数据胶囊。
class StatPill extends StatelessWidget {
  const StatPill({
    super.key,
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11, color: p.textDim),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: AppWeight.bold,
              color: color,
              fontFeatures: const [FontFeature('tnum')],
            ),
          ),
        ],
      ),
    );
  }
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
    final delay = Duration(milliseconds: 40 * math.min(widget.index, 12));
    Future<void>.delayed(delay, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOut,
        child: AnimatedSlide(
          offset: _visible ? Offset.zero : const Offset(0, 0.12),
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 渐变首字母头像，用于列表与详情之间的 Hero 过渡。
class GradientAvatar extends StatelessWidget {
  const GradientAvatar({
    super.key,
    required this.label,
    required this.heroTag,
    this.size = 46,
  });

  final String label;
  final String heroTag;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final trimmed = label.trim();
    final initial =
        trimmed.isEmpty ? '?' : trimmed.substring(0, 1).toUpperCase();
    return Hero(
      tag: heroTag,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.32),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [p.brand, p.accent],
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
      ),
    );
  }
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
