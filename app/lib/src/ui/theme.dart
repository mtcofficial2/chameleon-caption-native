import 'package:flutter/material.dart';

import '../../theme/pro_studio_theme.dart';

export '../../theme/pro_studio_theme.dart';

// Legacy token names, now mapped onto the Chameleon Pro Studio palette.
const studioInk = Pro.bg;
const studioPanel = Pro.surface;
const studioField = Pro.control;
const studioWell = Pro.controlHi;
const studioLine = Pro.line;
const studioLineStrong = Pro.lineStrong;
const studioText = Pro.text;
const studioLabel = Pro.text;
const studioMuted = Pro.text2;
const studioAccent = Pro.accent;
const studioAccentText = Pro.accent;
const editorBg = Pro.bg;
const toolCardBg = Pro.surface;

ThemeData studioTheme() => proStudioTheme();
