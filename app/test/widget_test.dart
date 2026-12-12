import 'package:chameleon_studio/main.dart';
import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/sync/sync_copy.dart';
import 'package:chameleon_studio/src/ui/fonts.dart';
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
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, AppTab.account.index);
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
}
