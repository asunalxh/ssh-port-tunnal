import 'dart:io' show Platform;

import 'package:flutter/material.dart';

/// 应用配色。明暗两套，通过 [ThemeExtension] 挂到 ThemeData 上，
/// 用 `context.palette` 取用，避免在 UI 里写死颜色。
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surfaceHigh,
    required this.outline,
    required this.outlineStrong,
    required this.text,
    required this.textDim,
    required this.brand,
    required this.accent,
    required this.success,
    required this.warning,
    required this.danger,
    required this.shadow,
  });

  final Brightness brightness;
  final Color bg;
  final Color surface;
  final Color surfaceHigh;
  final Color outline;
  final Color outlineStrong;
  final Color text;
  final Color textDim;
  final Color brand;
  final Color accent;
  final Color success;
  final Color warning;
  final Color danger;
  final Color shadow;

  bool get isDark => brightness == Brightness.dark;

  static const AppPalette dark = AppPalette(
    brightness: Brightness.dark,
    bg: Color(0xFF0A0D14),
    surface: Color(0xFF121622),
    surfaceHigh: Color(0xFF1A2030),
    outline: Color(0xFF242B3D),
    outlineStrong: Color(0xFF333D56),
    text: Color(0xFFF3F6FC),
    textDim: Color(0xFF8C97AE),
    brand: Color(0xFF7064F6),
    accent: Color(0xFF22D3EE),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    shadow: Color(0x55000000),
  );

  static const AppPalette light = AppPalette(
    brightness: Brightness.light,
    bg: Color(0xFFF4F6FB),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFECEFF7),
    outline: Color(0xFFDCE2EE),
    outlineStrong: Color(0xFFC3CCE0),
    text: Color(0xFF121620),
    textDim: Color(0xFF647087),
    brand: Color(0xFF5445E0),
    accent: Color(0xFF0891B2),
    success: Color(0xFF059669),
    warning: Color(0xFFD97706),
    danger: Color(0xFFDC2626),
    shadow: Color(0x14121620),
  );

  static AppPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppPalette>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  AppPalette copyWith({
    Brightness? brightness,
    Color? bg,
    Color? surface,
    Color? surfaceHigh,
    Color? outline,
    Color? outlineStrong,
    Color? text,
    Color? textDim,
    Color? brand,
    Color? accent,
    Color? success,
    Color? warning,
    Color? danger,
    Color? shadow,
  }) {
    return AppPalette(
      brightness: brightness ?? this.brightness,
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceHigh: surfaceHigh ?? this.surfaceHigh,
      outline: outline ?? this.outline,
      outlineStrong: outlineStrong ?? this.outlineStrong,
      text: text ?? this.text,
      textDim: textDim ?? this.textDim,
      brand: brand ?? this.brand,
      accent: accent ?? this.accent,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      shadow: shadow ?? this.shadow,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceHigh: Color.lerp(surfaceHigh, other.surfaceHigh, t)!,
      outline: Color.lerp(outline, other.outline, t)!,
      outlineStrong: Color.lerp(outlineStrong, other.outlineStrong, t)!,
      text: Color.lerp(text, other.text, t)!,
      textDim: Color.lerp(textDim, other.textDim, t)!,
      brand: Color.lerp(brand, other.brand, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
    );
  }
}

extension PaletteContext on BuildContext {
  AppPalette get palette => AppPalette.of(this);
}

/// 全局只用两档字重。
///
/// 中文系统字体（Windows 的微软雅黑、Linux 的常见中文字体）通常只有
/// Regular / Bold 两档，请求 w500 / w600 时拉丁字符会用真实中间字重，
/// 而中文回退到 Regular，于是同一行里出现「粗细不一致」。
/// 统一到 400 / 700 可彻底避免该问题，层级改用字号与颜色表达。
class AppWeight {
  static const FontWeight regular = FontWeight.w400;
  static const FontWeight bold = FontWeight.w700;
}

class AppTheme {
  /// 各平台的中文字形回退顺序，保证中文用带粗体的字体渲染。
  static List<String> get cjkFallback {
    if (Platform.isWindows) {
      return const ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI'];
    }
    if (Platform.isMacOS) {
      return const ['PingFang SC', 'Hiragino Sans GB', 'Helvetica Neue'];
    }
    if (Platform.isLinux) {
      return const [
        'Noto Sans CJK SC',
        'Source Han Sans SC',
        'WenQuanYi Micro Hei',
        'DejaVu Sans',
      ];
    }
    return const ['sans-serif'];
  }

  /// 各平台等宽字体回退，用于端口号、IP、指纹、速率与诊断日志。
  static List<String> get monoFallback {
    if (Platform.isWindows) {
      return const [
        'Cascadia Mono',
        'Consolas',
        'Microsoft YaHei UI',
        'monospace',
      ];
    }
    if (Platform.isMacOS) {
      return const ['SF Mono', 'Menlo', 'PingFang SC', 'monospace'];
    }
    if (Platform.isLinux) {
      return const [
        'JetBrains Mono',
        'Ubuntu Mono',
        'DejaVu Sans Mono',
        'Noto Sans CJK SC',
        'monospace',
      ];
    }
    return const ['monospace'];
  }

  /// 等宽数字样式（带表格数字特性，避免速率与计时跳动）。
  static TextStyle monoStyle({
    double? fontSize,
    FontWeight weight = AppWeight.regular,
    Color? color,
    double? height,
  }) {
    return TextStyle(
      fontSize: fontSize,
      fontWeight: weight,
      color: color,
      height: height,
      fontFamilyFallback: monoFallback,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static ThemeData light() => _build(AppPalette.light);

  static ThemeData dark() => _build(AppPalette.dark);

  static ThemeData _build(AppPalette p) {
    final scheme = ColorScheme.fromSeed(
      seedColor: p.brand,
      brightness: p.brightness,
    ).copyWith(
      surface: p.bg,
      primary: p.brand,
      secondary: p.accent,
      error: p.danger,
      outline: p.outline,
    );

    final base = ThemeData(useMaterial3: true, colorScheme: scheme);
    final textTheme = _normalize(base.textTheme).apply(
      fontFamilyFallback: cjkFallback,
      bodyColor: p.text,
      displayColor: p.text,
    );

    return base.copyWith(
      scaffoldBackgroundColor: p.bg,
      // InkRipple 相比 InkSparkle 无需片元噪声着色器，点击反馈更清脆且消除首帧/集成显卡卡顿。
      splashFactory: InkRipple.splashFactory,
      hoverColor: p.brand.withValues(alpha: p.isDark ? 0.12 : 0.08),
      highlightColor: p.brand.withValues(alpha: p.isDark ? 0.18 : 0.12),
      splashColor: p.brand.withValues(alpha: p.isDark ? 0.24 : 0.16),
      textTheme: textTheme,
      extensions: <ThemeExtension<dynamic>>[p],
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          mouseCursor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
          ),
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return p.brand.withValues(alpha: p.isDark ? 0.24 : 0.16);
            }
            if (states.contains(WidgetState.hovered)) {
              return p.text.withValues(alpha: p.isDark ? 0.10 : 0.07);
            }
            return null;
          }),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: _style(
          fontSize: 18,
          weight: AppWeight.bold,
          color: p.text,
        ),
        iconTheme: IconThemeData(color: p.text),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: p.outline),
        ),
        titleTextStyle: _style(
          fontSize: 17,
          weight: AppWeight.bold,
          color: p.text,
        ),
        contentTextStyle: _style(fontSize: 14, color: p.text),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.outline),
        ),
        textStyle: _style(fontSize: 13.5, color: p.text),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: p.isDark ? p.surfaceHigh : const Color(0xFF1F2430),
          borderRadius: BorderRadius.circular(8),
          border: p.isDark ? Border.all(color: p.outlineStrong) : null,
        ),
        textStyle: _style(fontSize: 12, color: Colors.white),
        waitDuration: const Duration(milliseconds: 450),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceHigh,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.brand, width: 1.5),
        ),
        hintStyle: _style(fontSize: 13.5, color: p.textDim),
        labelStyle: _style(fontSize: 13.5, color: p.textDim),
        floatingLabelStyle: _style(fontSize: 13, color: p.brand),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : (p.isDark ? const Color(0xFF7B8499) : const Color(0xFFFAFAFA)),
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? p.brand
              : (p.isDark ? p.surfaceHigh : const Color(0xFFCBD2E0)),
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : p.outline,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: p.outline,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.isDark ? p.surfaceHigh : const Color(0xFF1F2430),
        contentTextStyle: _style(fontSize: 13.5, color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.brand,
          foregroundColor: Colors.white,
          textStyle: _style(fontSize: 14, weight: AppWeight.bold),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
          ),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return Colors.white.withValues(alpha: 0.22);
            }
            if (states.contains(WidgetState.hovered)) {
              return Colors.white.withValues(alpha: 0.12);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.text,
          side: BorderSide(color: p.outlineStrong),
          textStyle: _style(fontSize: 13.5, weight: AppWeight.bold),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return p.brand.withValues(alpha: p.isDark ? 0.20 : 0.14);
            }
            if (states.contains(WidgetState.hovered)) {
              return p.brand.withValues(alpha: p.isDark ? 0.10 : 0.07);
            }
            return null;
          }),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.brand,
          textStyle: _style(fontSize: 13.5, weight: AppWeight.bold),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return p.brand.withValues(alpha: p.isDark ? 0.22 : 0.16);
            }
            if (states.contains(WidgetState.hovered)) {
              return p.brand.withValues(alpha: p.isDark ? 0.12 : 0.08);
            }
            return null;
          }),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? p.brand.withValues(alpha: p.isDark ? 0.24 : 0.14)
                : p.surfaceHigh,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: p.outline)),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? p.brand : p.text,
          ),
          textStyle: WidgetStatePropertyAll(
            _style(fontSize: 13, weight: AppWeight.bold),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        titleTextStyle: _style(fontSize: 14.5, color: p.text),
        subtitleTextStyle: _style(fontSize: 12, color: p.textDim),
        iconColor: p.textDim,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: const WidgetStatePropertyAll(false),
        thickness: const WidgetStatePropertyAll(5),
        radius: const Radius.circular(8),
        thumbColor: WidgetStatePropertyAll(
          p.textDim.withValues(alpha: 0.35),
        ),
      ),
    );
  }

  static TextStyle _style({
    double? fontSize,
    FontWeight weight = AppWeight.regular,
    Color? color,
    double? height,
  }) {
    return TextStyle(
      fontSize: fontSize,
      fontWeight: weight,
      color: color,
      height: height,
      fontFamilyFallback: cjkFallback,
    );
  }

  /// 把 Material 默认文字样式里的 w500 / w600 归一成 400 / 700。
  static TextTheme _normalize(TextTheme t) {
    TextStyle? n(TextStyle? s) =>
        s?.copyWith(fontWeight: _mapWeight(s.fontWeight));
    return TextTheme(
      displayLarge: n(t.displayLarge),
      displayMedium: n(t.displayMedium),
      displaySmall: n(t.displaySmall),
      headlineLarge: n(t.headlineLarge),
      headlineMedium: n(t.headlineMedium),
      headlineSmall: n(t.headlineSmall),
      titleLarge: n(t.titleLarge),
      titleMedium: n(t.titleMedium),
      titleSmall: n(t.titleSmall),
      bodyLarge: n(t.bodyLarge),
      bodyMedium: n(t.bodyMedium),
      bodySmall: n(t.bodySmall),
      labelLarge: n(t.labelLarge),
      labelMedium: n(t.labelMedium),
      labelSmall: n(t.labelSmall),
    );
  }

  static FontWeight _mapWeight(FontWeight? weight) {
    return (weight?.value ?? 400) >= 600 ? AppWeight.bold : AppWeight.regular;
  }
}
