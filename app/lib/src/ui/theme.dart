import 'package:flutter/material.dart';

// Native Material 3 dark theme (system font, platform ergonomics).
const studioInk = Color(0xFF0E1013);
const studioPanel = Color(0xFF171A1F);
const studioField = Color(0xFF1B1F25);
const studioWell = Color(0xFF20252C);
const studioLine = Color(0xFF262A31);
const studioLineStrong = Color(0xFF353A43);
const studioText = Color(0xFFF2F4F7);
const studioLabel = Color(0xFFDDE1E7);
const studioMuted = Color(0xFFA3AAB5);
const studioAccent = Color(0xFF3D8BFF);
const studioAccentText = Color(0xFF9CC3FF);
const editorBg = studioInk;
const toolCardBg = studioPanel;

ThemeData studioTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: studioAccent, brightness: Brightness.dark, surface: studioPanel);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: studioInk,
    dividerColor: studioLine,
    appBarTheme: const AppBarTheme(backgroundColor: studioInk, elevation: 0, centerTitle: false),
    navigationBarTheme: const NavigationBarThemeData(backgroundColor: studioPanel),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: studioField,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
