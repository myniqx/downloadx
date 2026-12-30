import 'package:material_ui/material_ui.dart';

import '../models/download_info.dart';
import '../models/settings.dart';

/// The app's colors beyond Material's scheme. See design.md.
class DlxColors extends ThemeExtension<DlxColors> {
  const DlxColors({
    required this.background,
    required this.panel,
    required this.raised,
    required this.line,
    required this.text,
    required this.muted,
    required this.faint,
    required this.accent,
    required this.onAccent,
    required this.good,
    required this.warn,
    required this.bad,
  });

  final Color background;
  final Color panel;
  final Color raised;
  final Color line;
  final Color text;
  final Color muted;
  final Color faint;
  final Color accent;
  final Color onAccent;
  final Color good;
  final Color warn;
  final Color bad;

  static const dark = DlxColors(
    background: Color(0xFF0F1115),
    panel: Color(0xFF16191F),
    raised: Color(0xFF20242C),
    line: Color(0xFF2A2F39),
    text: Color(0xFFECEEF2),
    muted: Color(0xFFA0A7B4),
    faint: Color(0xFF7D8593),
    accent: Color(0xFF6C9BFF),
    onAccent: Color(0xFF0A1530),
    good: Color(0xFF45C98F),
    warn: Color(0xFFF0B455),
    bad: Color(0xFFFF7D78),
  );

  static const light = DlxColors(
    background: Color(0xFFF5F6F8),
    panel: Color(0xFFFFFFFF),
    raised: Color(0xFFEDEFF3),
    line: Color(0xFFDFE2E8),
    text: Color(0xFF171A20),
    muted: Color(0xFF535B69),
    faint: Color(0xFF6B7382),
    accent: Color(0xFF2B62E3),
    onAccent: Color(0xFFFFFFFF),
    good: Color(0xFF117A4E),
    warn: Color(0xFF945A00),
    bad: Color(0xFFC62F33),
  );

  Color phase(Phase p) => switch (p) {
    Phase.completed => good,
    Phase.connecting || Phase.downloading => accent,
    Phase.paused => warn,
    Phase.failed => bad,
    Phase.idle || Phase.queued || Phase.cancelled => faint,
  };

  /// Told apart by hue and lightness; charts stack at most a few at a time.
  Color series(int i) =>
      [accent, good, warn, const Color(0xFFB48CF2), bad][i % 5];

  @override
  DlxColors copyWith() => this;

  @override
  DlxColors lerp(DlxColors? other, double t) =>
      t < 0.5 || other == null ? this : other;
}

extension DlxTheme on BuildContext {
  DlxColors get colors => Theme.of(this).extension<DlxColors>()!;
}

abstract final class Gap {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 24;
}

const double cornerRadius = 10;

abstract final class TextSizes {
  static const title = TextStyle(
    letterSpacing: 0,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    height: 1.3,
  );
  static const heading = TextStyle(
    letterSpacing: 0,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.35,
  );
  static const body = TextStyle(letterSpacing: 0, fontSize: 13.5, height: 1.4);
  static const small = TextStyle(letterSpacing: 0, fontSize: 12, height: 1.35);

  /// Digits of equal width, so changing numbers don't jitter.
  static const number = TextStyle(
    letterSpacing: 0,
    fontSize: 13,
    height: 1.35,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

ThemeMode themeModeOf(Settings s) => switch (s.themeMode) {
  AppThemeMode.system => ThemeMode.system,
  AppThemeMode.light => ThemeMode.light,
  AppThemeMode.dark => ThemeMode.dark,
};

final lightTheme = _theme(Brightness.light, DlxColors.light);
final darkTheme = _theme(Brightness.dark, DlxColors.dark);

ThemeData _theme(Brightness brightness, DlxColors c) {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: color, width: width),
      );
  final buttonStyle = ButtonStyle(
    shape: WidgetStatePropertyAll(shape),
    minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    textStyle: const WidgetStatePropertyAll(
      TextStyle(
        fontFamily: 'Inter',
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
  return ThemeData(
    brightness: brightness,
    fontFamily: 'Inter',
    visualDensity: VisualDensity.compact,
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.accent,
      brightness: brightness,
      primary: c.accent,
      onPrimary: c.onAccent,
      surface: c.panel,
      onSurface: c.text,
      onSurfaceVariant: c.muted,
      outline: c.line,
      outlineVariant: c.line,
      error: c.bad,
    ),
    scaffoldBackgroundColor: c.background,
    dividerTheme: DividerThemeData(color: c.line, space: 1, thickness: 1),
    textTheme: Typography.material2021().englishLike
        .apply(fontFamily: 'Inter', bodyColor: c.text, displayColor: c.text)
        .copyWith(
          bodyMedium: TextSizes.body.copyWith(
            color: c.text,
            fontFamily: 'Inter',
          ),
        ),
    filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: buttonStyle.copyWith(
        foregroundColor: WidgetStatePropertyAll(c.text),
        side: WidgetStatePropertyAll(BorderSide(color: c.line)),
      ),
    ),
    // Without a border the usual padding looks like a wrong indent.
    textButtonTheme: TextButtonThemeData(
      style: buttonStyle.copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 4),
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? c.onAccent : c.muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? c.accent : c.background,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? c.accent : c.line,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        iconSize: const WidgetStatePropertyAll(19),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled) ? c.line : c.muted,
        ),
        shape: WidgetStatePropertyAll(shape),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: true,
      filled: true,
      fillColor: c.background,
      hoverColor: Colors.transparent,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      hintStyle: TextStyle(color: c.faint),
      errorMaxLines: 2,
      border: border(c.line),
      enabledBorder: border(c.line),
      focusedBorder: border(c.accent, 1.5),
      errorBorder: border(c.bad),
      focusedErrorBorder: border(c.bad, 1.5),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.line),
      ),
      titleTextStyle: TextSizes.title.copyWith(
        color: c.text,
        fontFamily: 'Inter',
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.raised,
      shape: shape,
      textStyle: TextSizes.body.copyWith(color: c.text, fontFamily: 'Inter'),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(
        color: c.text,
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: TextSizes.small.copyWith(
        color: c.background,
        fontFamily: 'Inter',
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      width: 420,
      backgroundColor: c.raised,
      contentTextStyle: TextSizes.body.copyWith(
        color: c.text,
        fontFamily: 'Inter',
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.line),
      ),
    ),
    extensions: [c],
  );
}
