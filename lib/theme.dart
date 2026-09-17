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
    required this.text,
    required this.textDim,
    required this.brand,
    required this.accent,
    required this.success,
    required this.warning,
    required this.danger,
  });

  final Brightness brightness;
  final Color bg;
  final Color surface;
  final Color surfaceHigh;
  final Color outline;
  final Color text;
  final Color textDim;
  final Color brand;
  final Color accent;
  final Color success;
  final Color warning;
  final Color danger;

  bool get isDark => brightness == Brightness.dark;

  static const AppPalette dark = AppPalette(
    brightness: Brightness.dark,
    bg: Color(0xFF0B0D12),
    surface: Color(0xFF14171F),
    surfaceHigh: Color(0xFF1C2029),
    outline: Color(0xFF272C38),
    text: Color(0xFFF3F5F9),
    textDim: Color(0xFF8A93A6),
    brand: Color(0xFF6C5CE7),
    accent: Color(0xFF22D3EE),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
  );

  static const AppPalette light = AppPalette(
    brightness: Brightness.light,
    bg: Color(0xFFF3F4F9),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFEDEFF5),
    outline: Color(0xFFDCE0EA),
    text: Color(0xFF14161C),
    textDim: Color(0xFF6B7280),
    brand: Color(0xFF5B4BDB),
    accent: Color(0xFF0E8FA8),
    success: Color(0xFF059669),
    warning: Color(0xFFB45309),
    danger: Color(0xFFDC2626),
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
    Color? text,
    Color? textDim,
    Color? brand,
    Color? accent,
    Color? success,
    Color? warning,
    Color? danger,
  }) {
    return AppPalette(
      brightness: brightness ?? this.brightness,
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceHigh: surfaceHigh ?? this.surfaceHigh,
      outline: outline ?? this.outline,
      text: text ?? this.text,
      textDim: textDim ?? this.textDim,
      brand: brand ?? this.brand,
      accent: accent ?? this.accent,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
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
      text: Color.lerp(text, other.text, t)!,
      textDim: Color.lerp(textDim, other.textDim, t)!,
      brand: Color.lerp(brand, other.brand, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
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
    );

    final base = ThemeData(useMaterial3: true, colorScheme: scheme);
    final textTheme = _normalize(base.textTheme).apply(
      fontFamilyFallback: cjkFallback,
      bodyColor: p.text,
      displayColor: p.text,
    );

    return base.copyWith(
      scaffoldBackgroundColor: p.bg,
      splashFactory: InkSparkle.splashFactory,
      textTheme: textTheme,
      extensions: <ThemeExtension<dynamic>>[p],
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: _style(
          fontSize: 19,
          weight: AppWeight.bold,
          color: p.text,
        ),
        iconTheme: IconThemeData(color: p.text),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: _style(
          fontSize: 17,
          weight: AppWeight.bold,
          color: p.text,
        ),
        contentTextStyle: _style(fontSize: 14, color: p.text),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceHigh,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.brand, width: 1.4),
        ),
        hintStyle: _style(color: p.textDim),
        labelStyle: _style(color: p.textDim),
        floatingLabelStyle: _style(color: p.brand),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : (p.isDark ? const Color(0xFF6B7280) : const Color(0xFFFAFAFA)),
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? p.brand
              : (p.isDark ? p.surfaceHigh : const Color(0xFFCBD2E0)),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: p.outline,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.isDark ? p.surfaceHigh : const Color(0xFF2B303B),
        contentTextStyle: _style(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.brand,
          foregroundColor: Colors.white,
          textStyle: _style(weight: AppWeight.bold),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.brand,
          textStyle: _style(weight: AppWeight.bold),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? p.brand.withValues(alpha: p.isDark ? 0.22 : 0.14)
                : p.surfaceHigh,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: p.outline)),
          foregroundColor: WidgetStatePropertyAll(p.text),
          textStyle: WidgetStatePropertyAll(_style(weight: AppWeight.bold)),
        ),
      ),
      listTileTheme: ListTileThemeData(
        titleTextStyle: _style(fontSize: 15, color: p.text),
        subtitleTextStyle: _style(fontSize: 12, color: p.textDim),
        iconColor: p.textDim,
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
