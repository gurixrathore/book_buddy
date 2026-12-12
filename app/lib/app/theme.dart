import 'package:flutter/material.dart';

class BookBuddyTheme {
  const BookBuddyTheme._();

  static const Color _terracotta = Color(0xFFB85D3B);
  static const Color _parchment = Color(0xFFFAF6F0);
  static const Color _warmCard = Color(0xFFF3ECE1);
  static const Color _espresso = Color(0xFF2B2118);
  static const Color _walnutDark = Color(0xFF181411);
  static const Color _walnutSurface = Color(0xFF241E1A);

  static ThemeData light({
    Color seed = _terracotta,
    Color background = _parchment,
    Color card = _warmCard,
  }) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.light,
      surface: background,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: background,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: _espresso,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: _espresso.withValues(alpha: 0.08)),
        ),
      ),
    );
  }

  static ThemeData dark({
    Color seed = _terracotta,
    Color background = _walnutDark,
    Color card = _walnutSurface,
  }) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
      surface: background,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: background,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
    );
  }
}
