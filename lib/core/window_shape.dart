import 'dart:ffi';
import 'dart:io';

/// Windows 原生窗口裁剪与 DWM 清理辅助（纯 `dart:ffi`，零额外依赖）。
///
/// 解决两个 Windows 特有问题：
/// 1. 圆形悬浮窗 / 圆角展开菜单用 `SetWindowRgn` 做像素级物理裁剪，避免透明窗口在
///    旧显卡/远程桌面下露出方角，同时让圆外区域鼠标穿透到桌面；
/// 2. 从透明悬浮窗切回主窗口时，用 `ACCENT_DISABLED` 彻底清除 `window_manager`
///    设置的 `SetWindowCompositionAttribute`，保证最小化 / 最大化 / 关闭按钮完好。
class NativeWindowShape {
  NativeWindowShape._();

  static DynamicLibrary? _user32;
  static DynamicLibrary? _gdi32;
  static DynamicLibrary? _kernel32;

  static void _ensureLoaded() {
    if (!Platform.isWindows) return;
    _user32 ??= DynamicLibrary.open('user32.dll');
    _gdi32 ??= DynamicLibrary.open('gdi32.dll');
    _kernel32 ??= DynamicLibrary.open('kernel32.dll');
  }

  /// 将 Windows 窗口裁剪为正圆形（直接读取物理像素尺寸，自动适配任意 DPI 缩放）。
  static void applyCircle(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return;
    try {
      _ensureLoaded();
      final rect = _alloc(sizeOf<_WinRect>()).cast<_WinRect>();
      try {
        final getWindowRect = _user32!.lookupFunction<
            Int32 Function(IntPtr, Pointer<_WinRect>),
            int Function(int, Pointer<_WinRect>)>('GetWindowRect');
        if (getWindowRect(hwnd, rect) == 0) return;
        final w = rect.ref.right - rect.ref.left;
        final h = rect.ref.bottom - rect.ref.top;
        if (w <= 0 || h <= 0) return;

        final createEllipticRgn = _gdi32!.lookupFunction<
            IntPtr Function(Int32, Int32, Int32, Int32),
            int Function(int, int, int, int)>('CreateEllipticRgn');
        final setWindowRgn = _user32!.lookupFunction<
            Int32 Function(IntPtr, IntPtr, Int32),
            int Function(int, int, int)>('SetWindowRgn');

        final rgn = createEllipticRgn(0, 0, w + 1, h + 1);
        if (rgn != 0) {
          // SetWindowRgn 成功后由系统接管 rgn 生命周期，不可手动 DeleteObject。
          setWindowRgn(hwnd, rgn, 1);
        }
      } finally {
        _free(rect.cast<Void>());
      }
    } catch (_) {}
  }

  /// 将 Windows 窗口裁剪为圆角矩形（用于悬浮窗展开菜单与快捷面板）。
  static void applyRoundedRect(int hwnd, {int radiusPx = 20}) {
    if (!Platform.isWindows || hwnd == 0) return;
    try {
      _ensureLoaded();
      final rect = _alloc(sizeOf<_WinRect>()).cast<_WinRect>();
      try {
        final getWindowRect = _user32!.lookupFunction<
            Int32 Function(IntPtr, Pointer<_WinRect>),
            int Function(int, Pointer<_WinRect>)>('GetWindowRect');
        if (getWindowRect(hwnd, rect) == 0) return;
        final w = rect.ref.right - rect.ref.left;
        final h = rect.ref.bottom - rect.ref.top;
        if (w <= 0 || h <= 0) return;

        final createRoundRectRgn = _gdi32!.lookupFunction<
            IntPtr Function(Int32, Int32, Int32, Int32, Int32, Int32),
            int Function(int, int, int, int, int, int)>('CreateRoundRectRgn');
        final setWindowRgn = _user32!.lookupFunction<
            Int32 Function(IntPtr, IntPtr, Int32),
            int Function(int, int, int)>('SetWindowRgn');

        final rgn = createRoundRectRgn(0, 0, w + 1, h + 1, radiusPx, radiusPx);
        if (rgn != 0) {
          setWindowRgn(hwnd, rgn, 1);
        }
      } finally {
        _free(rect.cast<Void>());
      }
    } catch (_) {}
  }

  /// 恢复标准矩形窗口并关闭 DWM Accent，确保恢复主界面后标题栏按钮完整显示。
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

final class _WinRect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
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
