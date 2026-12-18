import 'package:flutter/material.dart';

/// Chameleon Pro Studio: the dark, minimal pro-editor design system from the approved Google Stitch screens.
/// One place for every colour, radius, hairline and type style the native UI uses.
abstract final class Pro {
  // Surfaces
  static const bg = Color(0xFF09090D);
  static const surface = Color(0xFF13131B);
  static const control = Color(0xFF1B1E24);
  static const controlHi = Color(0xFF22262E);
  static const line = Color(0x14FFFFFF);
  static const lineStrong = Color(0x29FFFFFF);
  // Text
  static const text = Color(0xFFF5F7FA);
  static const text2 = Color(0xFF8B93A1);
  static const text3 = Color(0xFF5E6573);
  // Accents
  static const accent = Color(0xFF4F8CFF);
  static const accentSoft = Color(0x264F8CFF);
  /// Editorial red. Reserved for the newsroom canvas (and destructive actions).
  static const red = Color(0xFFE5484D);
  static const ok = Color(0xFF3DD68C);

  // Shape
  static const radius = 12.0;
  static const radiusLg = 16.0;
  static final r12 = BorderRadius.circular(radius);
  static const hairline = BorderSide(color: line, width: 1);
  static final hairlineBox = Border.all(color: line);

  // Spacing scale
  static const s4 = 4.0, s8 = 8.0, s12 = 12.0, s16 = 16.0, s20 = 20.0, s24 = 24.0, s32 = 32.0;

  static const font = 'Figtree';
  static const tabular = [FontFeature.tabularFigures()];

  // Type scale
  static const title = TextStyle(fontFamily: font, fontSize: 22, fontWeight: FontWeight.w700, color: text, letterSpacing: -0.3);
  static const heading = TextStyle(fontFamily: font, fontSize: 17, fontWeight: FontWeight.w700, color: text, letterSpacing: -0.2);
  static const body = TextStyle(fontFamily: font, fontSize: 14, fontWeight: FontWeight.w400, color: text, height: 1.35);
  static const bodyStrong = TextStyle(fontFamily: font, fontSize: 14, fontWeight: FontWeight.w700, color: text);
  static const caption = TextStyle(fontFamily: font, fontSize: 12, fontWeight: FontWeight.w400, color: text2, height: 1.35);
  /// Section eyebrow: FRAME STYLE, DATE BADGE…
  static const eyebrow = TextStyle(fontFamily: font, fontSize: 11, fontWeight: FontWeight.w700, color: text2, letterSpacing: 1.4);
  static const mono = TextStyle(fontFamily: font, fontSize: 12.5, fontWeight: FontWeight.w700, color: text2, fontFeatures: tabular);
  static const timecode = TextStyle(fontFamily: font, fontSize: 13, fontWeight: FontWeight.w700, color: text, fontFeatures: tabular);
}

ThemeData proStudioTheme() {
  final scheme = const ColorScheme.dark(
    primary: Pro.accent,
    onPrimary: Colors.white,
    secondary: Pro.accent,
    onSecondary: Colors.white,
    surface: Pro.surface,
    onSurface: Pro.text,
    onSurfaceVariant: Pro.text2,
    surfaceContainerLowest: Pro.bg,
    surfaceContainerLow: Pro.surface,
    surfaceContainer: Pro.surface,
    surfaceContainerHigh: Pro.control,
    surfaceContainerHighest: Pro.controlHi,
    outline: Pro.line,
    outlineVariant: Pro.line,
    error: Pro.red,
    onError: Colors.white,
  );
  final shape12 = RoundedRectangleBorder(borderRadius: Pro.r12);
  const textTheme = TextTheme(
    headlineSmall: Pro.title,
    titleLarge: Pro.title,
    titleMedium: Pro.heading,
    titleSmall: Pro.bodyStrong,
    bodyLarge: Pro.body,
    bodyMedium: Pro.body,
    bodySmall: Pro.caption,
    labelLarge: TextStyle(fontFamily: Pro.font, fontSize: 14, fontWeight: FontWeight.w700),
    labelMedium: TextStyle(fontFamily: Pro.font, fontSize: 12, fontWeight: FontWeight.w700),
    labelSmall: TextStyle(fontFamily: Pro.font, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.4),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: Pro.font,
    textTheme: textTheme,
    scaffoldBackgroundColor: Pro.bg,
    canvasColor: Pro.bg,
    dividerColor: Pro.line,
    dividerTheme: const DividerThemeData(color: Pro.line, thickness: 1, space: 1),
    splashFactory: InkSparkle.splashFactory,
    iconTheme: const IconThemeData(color: Pro.text, size: 22),
    appBarTheme: const AppBarTheme(backgroundColor: Pro.bg, surfaceTintColor: Colors.transparent, elevation: 0, centerTitle: false, titleTextStyle: Pro.heading),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Pro.bg,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Pro.accentSoft,
      height: 64,
      elevation: 0,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(size: 22, color: s.contains(WidgetState.selected) ? Pro.accent : Pro.text2)),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(fontFamily: Pro.font, fontSize: 11.5, fontWeight: FontWeight.w700, color: s.contains(WidgetState.selected) ? Pro.accent : Pro.text2)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Pro.surface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Pro.surface,
      modalBarrierColor: Color(0x99000000),
      showDragHandle: true,
      dragHandleColor: Pro.lineStrong,
      dragHandleSize: Size(36, 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20)), side: Pro.hairline),
      clipBehavior: Clip.antiAlias,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Pro.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Pro.radiusLg), side: Pro.hairline),
      titleTextStyle: Pro.heading,
      contentTextStyle: Pro.body.copyWith(color: Pro.text2),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Pro.control,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
      textStyle: Pro.body,
    ),
    cardTheme: CardThemeData(color: Pro.surface, surfaceTintColor: Colors.transparent, elevation: 0, margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline)),
    listTileTheme: const ListTileThemeData(iconColor: Pro.text2, textColor: Pro.text, titleTextStyle: Pro.body, subtitleTextStyle: Pro.caption),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Pro.control,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      hintStyle: Pro.body.copyWith(color: Pro.text3),
      labelStyle: Pro.caption,
      floatingLabelStyle: Pro.caption.copyWith(color: Pro.accent),
      border: OutlineInputBorder(borderRadius: Pro.r12, borderSide: Pro.hairline),
      enabledBorder: OutlineInputBorder(borderRadius: Pro.r12, borderSide: Pro.hairline),
      focusedBorder: OutlineInputBorder(borderRadius: Pro.r12, borderSide: const BorderSide(color: Pro.accent)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Pro.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: Pro.control,
        disabledForegroundColor: Pro.text3,
        minimumSize: const Size(0, 44),
        shape: shape12,
        textStyle: const TextStyle(fontFamily: Pro.font, fontSize: 14, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Pro.text,
        backgroundColor: Pro.control,
        side: Pro.hairline,
        minimumSize: const Size(0, 44),
        shape: shape12,
        textStyle: const TextStyle(fontFamily: Pro.font, fontSize: 14, fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: Pro.accent, shape: shape12, textStyle: const TextStyle(fontFamily: Pro.font, fontWeight: FontWeight.w700))),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: Pro.text, disabledForegroundColor: Pro.text3)),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pro.controlHi : Pro.control),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pro.text : Pro.text2),
        side: const WidgetStatePropertyAll(Pro.hairline),
        shape: WidgetStatePropertyAll(shape12),
        textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: Pro.font, fontSize: 13, fontWeight: FontWeight.w700)),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Pro.control,
      selectedColor: Pro.accentSoft,
      side: Pro.hairline,
      shape: shape12,
      labelStyle: const TextStyle(fontFamily: Pro.font, fontSize: 13, fontWeight: FontWeight.w700, color: Pro.text),
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
    sliderTheme: const SliderThemeData(
      trackHeight: 3,
      activeTrackColor: Pro.accent,
      inactiveTrackColor: Pro.lineStrong,
      thumbColor: Pro.text,
      overlayColor: Color(0x1F4F8CFF),
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 10, elevation: 0, pressedElevation: 0),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 22),
      showValueIndicator: ShowValueIndicator.never,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : Pro.text2),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pro.accent : Pro.control),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pro.accent : Pro.line),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pro.accent : Colors.transparent),
      side: const BorderSide(color: Pro.lineStrong, width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: Pro.accent, linearTrackColor: Pro.line, circularTrackColor: Colors.transparent),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Pro.control,
      contentTextStyle: Pro.body,
      actionTextColor: Pro.accent,
      shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
    ),
    tooltipTheme: TooltipThemeData(decoration: BoxDecoration(color: Pro.control, borderRadius: BorderRadius.circular(8), border: Pro.hairlineBox), textStyle: Pro.caption.copyWith(color: Pro.text)),
    expansionTileTheme: const ExpansionTileThemeData(iconColor: Pro.text2, collapsedIconColor: Pro.text2, textColor: Pro.text, collapsedTextColor: Pro.text, shape: Border(), collapsedShape: Border()),
  );
}
