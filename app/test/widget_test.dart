import 'package:chameleon_studio/main.dart';
import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/sync/sync_copy.dart';
import 'package:chameleon_studio/src/ui/app_shell.dart';
import 'package:chameleon_studio/src/ui/fonts.dart';
import 'package:chameleon_studio/theme/pro_studio_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Home shows the three native quick starts', (tester) async {
    await tester.pumpWidget(ChameleonApp(state: AppState(UnavailableEngine())));
    expect(find.text('Photo graphic'), findsOneWidget);
    expect(find.text('Video post'), findsOneWidget);
    expect(find.text('Text card'), findsOneWidget);
  });

  testWidgets('Account tab becomes the active destination', (tester) async {
    final state = AppState(UnavailableEngine());
    await tester.pumpWidget(ChameleonApp(state: state));
    await tester.tap(find.text('Account'));
    await tester.pumpAndSettle();
    expect(state.tab, AppTab.account);
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, AppShell.navTabs.indexOf(AppTab.account));
    expect(find.byKey(const ValueKey('account-title')), findsOneWidget);
  });

  test('Font labels are accurate: the Figtree pill sets Figtree, sans is not Figtree', () {
    expect(quickFonts.first.token, 'figtree');
    expect(quickFonts.map((f) => f.label), ['Figtree', 'Newsreader', 'Oxygen']);
    expect(allFonts.firstWhere((f) => f.token == 'sans').label, isNot('Figtree'));
    expect(heightForAspect('4/5'), 1350);
  });

  test('Sync copy and policy keep video local, photos sync when signed in', () {
    expect(SyncPolicy.mayUpload('video/mp4'), isFalse);
    expect(SyncPolicy.mayUpload('image/jpeg'), isTrue);
    expect(SyncCopy.photo(signedIn: true), contains('syncs'));
    expect(SyncCopy.video, contains('stays on this phone'));
  });

  testWidgets('Templates library keeps the original Newsroom (Classic) card first', (tester) async {
    final state = AppState(UnavailableEngine());
    await tester.pumpWidget(ChameleonApp(state: state));
    await tester.tap(find.text('Templates').last);
    await tester.pumpAndSettle();
    expect(state.tab, AppTab.designs);
    expect(find.text('Newsroom (Classic)'), findsOneWidget);
    expect(find.text('ORIGINAL'), findsOneWidget);
    for (final f in ['All', 'Built-in', 'Mine', 'Newsroom', 'Minimal']) {
      expect(find.byKey(ValueKey('filter-$f')), findsOneWidget);
    }
  });

  test('Frame styles keep the classic newsroom card as the default', () {
    expect(frameStyles.first.$1, 'newsroom');
    expect(frameStyles.map((f) => f.$1), containsAll(['newsroom', 'minimal']));
    expect(allFonts.length, 23);
    expect(socials.length, 6);
  });

  test('Pro Studio tokens match the approved design system', () {
    expect(Pro.bg, const Color(0xFF0A0B0D));
    expect(Pro.surface, const Color(0xFF131519));
    expect(Pro.control, const Color(0xFF1B1E24));
    expect(Pro.line, const Color(0xFF262A33));
    expect(Pro.text, const Color(0xFFF5F7FA));
    expect(Pro.text2, const Color(0xFF8B93A1));
    expect(Pro.accent, const Color(0xFF4F8CFF));
    expect(Pro.red, const Color(0xFFE5484D));
    expect(Pro.radius, 12);
  });
}
