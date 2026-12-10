import 'package:flutter/material.dart';

class BookBuddyTheme {
  const BookBuddyTheme._();

  static const Color _terracotta = Color(0xFFB85D3B);
  static const Color _parchment = Color(0xFFFAF6F0);
  static const Color _warmCard = Color(0xFFF3ECE1);
  static const Color _espresso = Color(0xFF2B2118);
  static const Color _walnutDark = Color(0xFF181411);
  static const Color _walnutSurface = Color(0xFF241E1A);

  static ThemeData light() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _terracotta,
      brightness: Brightness.light,
      surface: _parchment,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: _parchment,
      appBarTheme: const AppBarTheme(
        backgroundColor: _parchment,
        foregroundColor: _espresso,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: _warmCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: _espresso.withValues(alpha: 0.08)),
        ),
      ),
    );
  }

  static ThemeData dark() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _terracotta,
      brightness: Brightness.dark,
      surface: _walnutDark,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: _walnutDark,
      appBarTheme: const AppBarTheme(
        backgroundColor: _walnutDark,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: _walnutSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
    );
  }
}
