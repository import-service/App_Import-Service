import 'package:flutter/material.dart';

typedef AppThemeV2Colors = ({
  Color pageBackground,
  Color cardBackground,
  Color inputFill,
  Color textPrimary,
  Color textSecondary,
  Color outline,
});

enum AppThemeV2StatusTone { info, danger, success }

abstract final class AppThemeV2 {
  static const fontFamily = 'Onest';
  static const primaryBlue = Color(0xFF165DA0);
  static const accentRed = Color(0xFFC74C4F);
  static const cardRadius = 19.0;
  static const buttonRadius = 13.0;
  static const inputRadius = 13.0;
  static const screenPadding = 18.0;
  static const loginPadding = 24.0;

  static const AppThemeV2Colors _lightColors = (
    pageBackground: Color(0xFFF1F5F9),
    cardBackground: Color(0xFFFFFFFF),
    inputFill: Color(0xFFF1F5F9),
    textPrimary: Color(0xFF0E2338),
    textSecondary: Color(0xFF5B6B7C),
    outline: Color(0xFFE2E8F0),
  );

  static const AppThemeV2Colors _darkColors = (
    pageBackground: Color(0xFF0C1E30),
    cardBackground: Color(0xFF19324A),
    inputFill: Color(0xFF19324A),
    textPrimary: Color(0xFFF1F5F9),
    textSecondary: Color(0xFF94A3B8),
    outline: Color(0xFF274461),
  );

  static AppThemeV2Colors colors(Brightness brightness) =>
      brightness == Brightness.dark ? _darkColors : _lightColors;

  static ({Color background, Color foreground}) statusChipColors(
    AppThemeV2StatusTone tone,
    Brightness brightness,
  ) {
    final dark = brightness == Brightness.dark;
    return switch (tone) {
      AppThemeV2StatusTone.info => (
        background: const Color(0xFFE8F1FA),
        foreground: dark ? _lightColors.textPrimary : primaryBlue,
      ),
      AppThemeV2StatusTone.danger => (
        background: const Color(0xFFFDECEC),
        foreground: dark ? const Color(0xFFA82E31) : const Color(0xFFB83B3E),
      ),
      AppThemeV2StatusTone.success => (
        background: const Color(0xFFE1F5EA),
        foreground: dark ? const Color(0xFF145635) : const Color(0xFF1B6B44),
      ),
    };
  }

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final palette = colors(brightness);
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryBlue,
      brightness: brightness,
      primary: primaryBlue,
      onPrimary: Colors.white,
      error: accentRed,
      onError: Colors.white,
      surface: palette.cardBackground,
      surfaceContainer: palette.cardBackground,
      surfaceContainerHighest: palette.inputFill,
      onSurface: palette.textPrimary,
      onSurfaceVariant: palette.textSecondary,
      outline: palette.outline,
      outlineVariant: palette.outline,
    );
    const cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(cardRadius)),
    );
    const buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(buttonRadius)),
    );
    const buttonSize = Size(0, 52);
    final inputBorder = OutlineInputBorder(
      borderRadius: const BorderRadius.all(Radius.circular(inputRadius)),
      borderSide: BorderSide(color: palette.outline),
    );
    final infoChip = statusChipColors(AppThemeV2StatusTone.info, brightness);
    final theme = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: fontFamily,
      scaffoldBackgroundColor: palette.pageBackground,
      canvasColor: palette.pageBackground,
      cardColor: palette.cardBackground,
      cardTheme: CardThemeData(
        color: palette.cardBackground,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: cardShape,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          minimumSize: buttonSize,
          shape: buttonShape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.textPrimary,
          minimumSize: buttonSize,
          side: BorderSide(color: palette.outline),
          shape: buttonShape,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.inputFill,
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: const BorderSide(color: primaryBlue, width: 2),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: palette.pageBackground,
        foregroundColor: palette.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: palette.cardBackground,
        indicatorColor: infoChip.background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? infoChip.foreground
                : palette.textSecondary,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontFamily: fontFamily,
            color: states.contains(WidgetState.selected)
                ? palette.textPrimary
                : palette.textSecondary,
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w500,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.cardBackground,
        modalBackgroundColor: palette.cardBackground,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(cardRadius)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.cardBackground,
        surfaceTintColor: Colors.transparent,
        shape: cardShape,
      ),
      dividerTheme: DividerThemeData(color: palette.outline, thickness: 1),
    );

    final text = theme.textTheme.apply(
      bodyColor: palette.textPrimary,
      displayColor: palette.textPrimary,
    );
    return theme.copyWith(
      textTheme: text.copyWith(
        headlineLarge: text.headlineLarge?.copyWith(
          fontSize: 30,
          fontWeight: FontWeight.w700,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: text.titleMedium?.copyWith(
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: text.bodyLarge?.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w400,
        ),
        bodyMedium: text.bodyMedium?.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w400,
        ),
        bodySmall: text.bodySmall?.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w400,
          color: palette.textSecondary,
        ),
        labelMedium: text.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
