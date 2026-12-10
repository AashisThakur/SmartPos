import 'package:flutter/material.dart';

/// Warm Rajasthani palette: maroon, saffron, sand.
class Brand {
  static const maroon = Color(0xFF7A1F2B);
  static const maroonDark = Color(0xFF561520);
  static const saffron = Color(0xFFE8952F);
  static const saffronSoft = Color(0xFFFCE9CF);
  static const sand = Color(0xFFF6EFE4);
  static const sandDeep = Color(0xFFEADFCB);
  static const ink = Color(0xFF2B2118);
  static const muted = Color(0xFF7D6E5F);
  static const line = Color(0xFFE6DACA);
  static const veg = Color(0xFF2E7D32);
  static const nonVeg = Color(0xFFB3261E);
  static const success = Color(0xFF2E7D4F);
  static const danger = Color(0xFFB3261E);
  static const card = Colors.white;

  /// Categorical chart palette, validated (lightness band, chroma floor,
  /// CVD and normal-vision separation). Assign in this fixed order.
  static const chart = [
    Color(0xFFB03A48),
    Color(0xFFD9821A),
    Color(0xFF2477BD),
    Color(0xFF3E9A4A),
    Color(0xFF8455C7),
    Color(0xFFC9508F),
  ];

  static Color hex(String h) {
    final v = int.tryParse(h.replaceFirst('#', ''), radix: 16) ?? 0x7A1F2B;
    return Color(0xFF000000 | v);
  }
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Brand.maroon,
    primary: Brand.maroon,
    secondary: Brand.saffron,
    surface: Brand.sand,
    brightness: Brightness.light,
  ).copyWith(onSurface: Brand.ink, surfaceContainerHighest: Brand.sandDeep);
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  final text = base.textTheme.apply(bodyColor: Brand.ink, displayColor: Brand.ink);
  return base.copyWith(
    scaffoldBackgroundColor: Brand.sand,
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    ),
    cardTheme: CardThemeData(
      color: Brand.card,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Brand.line),
      ),
    ),
    dividerTheme: const DividerThemeData(color: Brand.line, thickness: 1, space: 1),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Brand.maroon,
        foregroundColor: Colors.white,
        minimumSize: const Size(64, 52),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Brand.maroon,
        minimumSize: const Size(64, 52),
        side: const BorderSide(color: Brand.maroon, width: 1.4),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Brand.line)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Brand.line)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Brand.maroon, width: 1.6)),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: Colors.white,
      selectedColor: Brand.maroon,
      side: const BorderSide(color: Brand.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: const TextStyle(fontWeight: FontWeight.w600, color: Brand.ink),
      secondaryLabelStyle: const TextStyle(fontWeight: FontWeight.w600, color: Colors.white),
      checkmarkColor: Colors.white,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Brand.ink,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
