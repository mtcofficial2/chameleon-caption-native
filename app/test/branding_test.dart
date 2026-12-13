import 'dart:io';

import 'package:chameleon_studio/main.dart';
import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Home header shows the Chameleon Studio mark', (tester) async {
    await tester.pumpWidget(ChameleonApp(state: AppState(UnavailableEngine())));
    expect(find.byKey(const ValueKey('brand-mark')), findsOneWidget);
    final img = tester.widget<Image>(find.descendant(of: find.byType(ChameleonMark), matching: find.byType(Image)));
    expect((img.image as ResizeImage).imageProvider, isA<AssetImage>());
    expect(((img.image as ResizeImage).imageProvider as AssetImage).assetName, ChameleonMark.asset);
  });

  test('Branding assets are bundled and are real PNGs', () async {
    for (final a in ['assets/branding/chameleon_mark.png', 'assets/branding/chameleon_logo.png']) {
      final data = await rootBundle.load(a);
      final b = data.buffer.asUint8List();
      expect(b.length, greaterThan(1000), reason: a);
      expect(b.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], reason: a);
    }
  });

  test('Android launcher declares the adaptive icon on a black background', () {
    const res = 'android/app/src/main/res';
    final xml = File('$res/mipmap-anydpi-v26/ic_launcher.xml').readAsStringSync();
    expect(xml, contains('@color/ic_launcher_background'));
    expect(xml, contains('@mipmap/ic_launcher_foreground'));
    expect(File('$res/values/colors.xml').readAsStringSync(), contains('#000000'));
    for (final d in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
      expect(File('$res/mipmap-$d/ic_launcher.png').existsSync(), isTrue, reason: d);
      expect(File('$res/mipmap-$d/ic_launcher_foreground.png').existsSync(), isTrue, reason: d);
    }
  });
}
