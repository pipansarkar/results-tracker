import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

const _seed = Color(0xFF1F5EFF);
const gainColor = Color(0xFF16A34A);
const lossColor = Color(0xFFDC2626);

/// App look: Inter type, soft tinted background, rounded cards with a gentle
/// shadow (no hard outlines), pill-shaped chips and a calm navigation bar.
ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: _seed,
    brightness: brightness,
    surface: dark ? const Color(0xFF0F1420) : const Color(0xFFF6F8FC),
  );
  final cardColor = dark ? const Color(0xFF171E2D) : Colors.white;
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    brightness: brightness,
  );
  final text = GoogleFonts.interTextTheme(base.textTheme).copyWith(
    headlineSmall: GoogleFonts.inter(
      textStyle: base.textTheme.headlineSmall,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
    ),
    titleLarge: GoogleFonts.inter(
      textStyle: base.textTheme.titleLarge,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.3,
    ),
    titleMedium: GoogleFonts.inter(
      textStyle: base.textTheme.titleMedium,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.1,
    ),
    titleSmall: GoogleFonts.inter(
      textStyle: base.textTheme.titleSmall,
      fontWeight: FontWeight.w600,
    ),
    labelLarge: GoogleFonts.inter(
      textStyle: base.textTheme.labelLarge,
      fontWeight: FontWeight.w600,
    ),
  );
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    cardTheme: CardThemeData(
      color: cardColor,
      surfaceTintColor: Colors.transparent,
      elevation: dark ? 0 : 1.5,
      shadowColor: Colors.black.withValues(alpha: 0.06),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: dark
            ? BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))
            : BorderSide.none,
      ),
    ),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0.5,
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: cardColor,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.08),
      indicatorColor: scheme.primaryContainer,
      labelTextStyle: WidgetStatePropertyAll(
        text.labelSmall?.copyWith(fontWeight: FontWeight.w500, fontSize: 11.5),
      ),
      height: 68,
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      labelStyle: text.labelMedium,
    ),
    tabBarTheme: TabBarThemeData(
      labelStyle: text.labelLarge,
      unselectedLabelStyle: text.labelLarge?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      dividerColor: Colors.transparent,
      indicatorSize: TabBarIndicatorSize.label,
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.5),
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF1C2435) : const Color(0xFFF0F3FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
  );
}
