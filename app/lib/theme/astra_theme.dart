import 'package:material_ui/material_ui.dart';

/// AstraCast（星穹映界）Deep-Space Celestial Design System tokens.
class AstraColors {
  AstraColors._();

  static const Color abyssVoid = Color(0xFF050714);
  static const Color deepCosmos = Color(0xFF0B1026);
  static const Color nebulaSurface = Color(0xFF111834);
  static const Color nebulaSurfaceElevated = Color(0xFF182246);
  static const Color nebulaGlass = Color(0x9E121A3A);
  static const Color nebulaGlassStrong = Color(0xCC101733);

  static const Color starlightCyan = Color(0xFF5CE1E6);
  static const Color pulsarViolet = Color(0xFF9D6BFF);
  static const Color auroraBlue = Color(0xFF4F8BFF);
  static const Color supernovaGold = Color(0xFFFFD166);
  static const Color redshiftAlert = Color(0xFFFF5C7A);
  static const Color emeraldSignal = Color(0xFF39E5A5);

  static const Color stardustPrimary = Color(0xFFF2F6FF);
  static const Color stardustSecondary = Color(0xFFA7B5D9);
  static const Color stardustMuted = Color(0xFF6B7AA6);

  static const Color borderGlow = Color(0x3894C3FF);
  static const Color borderSubtle = Color(0x1F94C3FF);

  static const LinearGradient starlightGradient = LinearGradient(
    colors: [starlightCyan, auroraBlue, pulsarViolet],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient violetHorizonGradient = LinearGradient(
    colors: [Color(0xFF7B4DFF), Color(0xFF39C5E6)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient glassBorderGradient = LinearGradient(
    colors: [Color(0x4D8FBFFF), Color(0x1AB67DFF), Color(0x2E5CE1E6)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

class AstraTheme {
  AstraTheme._();

  static const TextStyle telemetryStyle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
    color: AstraColors.stardustPrimary,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static const TextStyle codeDisplayStyle = TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w700,
    letterSpacing: 4.5,
    color: AstraColors.starlightCyan,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static ThemeData darkTheme() {
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: AstraColors.abyssVoid,
      colorScheme: const ColorScheme.dark(
        primary: AstraColors.starlightCyan,
        secondary: AstraColors.pulsarViolet,
        tertiary: AstraColors.supernovaGold,
        surface: AstraColors.nebulaSurface,
        error: AstraColors.redshiftAlert,
        onPrimary: AstraColors.abyssVoid,
        onSecondary: AstraColors.stardustPrimary,
        onSurface: AstraColors.stardustPrimary,
      ),
      textTheme: base.textTheme.apply(
        bodyColor: AstraColors.stardustPrimary,
        displayColor: AstraColors.stardustPrimary,
      ),
      cardTheme: CardThemeData(
        color: AstraColors.nebulaGlass,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AstraColors.borderSubtle),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0x880B1026),
        hintStyle: const TextStyle(color: AstraColors.stardustMuted),
        labelStyle: const TextStyle(color: AstraColors.stardustSecondary),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AstraColors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AstraColors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AstraColors.starlightCyan, width: 1.4),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AstraColors.borderSubtle,
        thickness: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AstraColors.nebulaSurfaceElevated,
        contentTextStyle: const TextStyle(color: AstraColors.stardustPrimary),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AstraColors.borderGlow),
        ),
      ),
    );
  }
}
