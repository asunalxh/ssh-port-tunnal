import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

/// 悬浮窗展开/缩放时的智能屏幕边界定位算法（纯函数，支持多显示器）。
///
/// - 当圆形悬浮球贴近屏幕右侧时，自动向左展开（右边缘对齐圆球），避免内容超出右边界；
/// - 当圆形悬浮球贴近屏幕底部或任务栏时，自动向上展开（底边缘对齐圆球），避免被任务栏遮挡；
/// - 最终结果严格钳制在当前显示器可用工作区（[workArea]）内并保留 [margin] 安全边距。
ui.Rect clampFloatingRect({
  required ui.Rect anchorRect,
  required ui.Size targetSize,
  required ui.Rect workArea,
  double margin = 8,
}) {
  final minX = workArea.left + margin;
  final minY = workArea.top + margin;
  final maxX = workArea.right - targetSize.width - margin;
  final maxY = workArea.bottom - targetSize.height - margin;

  // 水平定位：优先从锚点左侧向右展开；若超出右边界则改为右边缘对齐向左展开。
  double left = anchorRect.left;
  if (left + targetSize.width > workArea.right - margin) {
    left = anchorRect.right - targetSize.width;
  }
  if (maxX >= minX) {
    left = left.clamp(minX, maxX).toDouble();
  } else {
    left = minX;
  }

  // 垂直定位：优先从锚点顶部向下展开；若超出底边界则改为底边缘对齐向上展开。
  double top = anchorRect.top;
  if (top + targetSize.height > workArea.bottom - margin) {
    top = anchorRect.bottom - targetSize.height;
  }
  if (maxY >= minY) {
    top = top.clamp(minY, maxY).toDouble();
  } else {
    top = minY;
  }

  return ui.Rect.fromLTWH(left, top, targetSize.width, targetSize.height);
}

/// 从所有显示器的可用工作区中挑选包含 [point]（或距离最近）的那一块。
ui.Rect pickWorkAreaForPoint(ui.Offset point, List<ui.Rect> workAreas) {
  if (workAreas.isEmpty) {
    return const ui.Rect.fromLTWH(0, 0, 1920, 1040);
  }
  for (final area in workAreas) {
    if (area.contains(point)) return area;
  }
  // 都不包含时选中心距离最近的屏幕（例如拔掉副屏后的兜底）。
  ui.Rect best = workAreas.first;
  var bestDist = double.infinity;
  for (final area in workAreas) {
    final dx = point.dx - area.center.dx;
    final dy = point.dy - area.center.dy;
    final d = dx * dx + dy * dy;
    if (d < bestDist) {
      bestDist = d;
      best = area;
    }
  }
  return best;
}

/// Windows 原生 DWM 状态清理辅助（纯 `dart:ffi`，零额外依赖）。
///
/// 说明：圆形与圆角悬浮窗直接使用 DWM 透明通道 + Flutter 自身抗锯齿绘制，
/// 不再使用 GDI `SetWindowRgn` 粗暴裁剪（避免缩小/高 DPI 缩放时出现缺角与锯齿）；
/// 仅在从透明悬浮窗切回普通主窗口时调用 [clear] 关闭 `ACCENT_ENABLE_TRANSPARENTGRADIENT`，
/// 确保主窗口的最小化 / 最大化 / 关闭按钮完好显示。
class NativeWindowShape {
  NativeWindowShape._();

  static DynamicLibrary? _user32;
  static DynamicLibrary? _kernel32;

  static void _ensureLoaded() {
    if (!Platform.isWindows) return;
    _user32 ??= DynamicLibrary.open('user32.dll');
    _kernel32 ??= DynamicLibrary.open('kernel32.dll');
  }

  /// 清除残留窗口区域与 DWM Accent，恢复标准 Windows 标题栏。
  static void clear(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return;
    try {
      _ensureLoaded();
      final setWindowRgn = _user32!.lookupFunction<
          Int32 Function(IntPtr, IntPtr, Int32),
          int Function(int, int, int)>('SetWindowRgn');
      setWindowRgn(hwnd, 0, 1);
    } catch (_) {}
    _disableAccent(hwnd);
  }

  static void _disableAccent(int hwnd) {
    try {
      _ensureLoaded();
      final setCompAttr = _user32!.lookupFunction<
          Int32 Function(IntPtr, Pointer<_WinCompAttrData>),
          int Function(
            int,
            Pointer<_WinCompAttrData>,
          )>('SetWindowCompositionAttribute');
      final policy = _alloc(sizeOf<_AccentPolicy>()).cast<_AccentPolicy>();
      final data = _alloc(sizeOf<_WinCompAttrData>()).cast<_WinCompAttrData>();
      try {
        policy.ref
          ..accentState = 0 // ACCENT_DISABLED
          ..accentFlags = 0
          ..gradientColor = 0
          ..animationId = 0;
        data.ref
          ..attribute = 19 // WCA_ACCENT_POLICY
          ..data = policy.cast<Void>()
          ..sizeOfData = sizeOf<_AccentPolicy>();
        setCompAttr(hwnd, data);
      } finally {
        _free(policy.cast<Void>());
        _free(data.cast<Void>());
      }
    } catch (_) {}
  }

  static Pointer<Void> _alloc(int bytes) {
    final localAlloc = _kernel32!.lookupFunction<
        Pointer<Void> Function(Uint32, Size),
        Pointer<Void> Function(int, int)>('LocalAlloc');
    return localAlloc(0x0040 /* LPTR */, bytes);
  }

  static void _free(Pointer<Void> ptr) {
    if (ptr == nullptr) return;
    final localFree = _kernel32!.lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)>('LocalFree');
    localFree(ptr);
  }
}

final class _AccentPolicy extends Struct {
  @Int32()
  external int accentState;
  @Int32()
  external int accentFlags;
  @Int32()
  external int gradientColor;
  @Int32()
  external int animationId;
}

final class _WinCompAttrData extends Struct {
  @Int32()
  external int attribute;
  external Pointer<Void> data;
  @Size()
  external int sizeOfData;
}
