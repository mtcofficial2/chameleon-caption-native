import 'package:chameleon_studio/src/ui/google_widgets.dart';
import 'package:chameleon_studio/theme/pro_studio_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Continue with Google button, loading state and email divider', (tester) async {
    var taps = 0, cancels = 0;
    Widget host(bool loading) => MaterialApp(
          theme: proStudioTheme(),
          home: Scaffold(
            body: Column(children: [
              GoogleSignInButton(loading: loading, onPressed: () => taps++, onCancel: () => cancels++),
              const OrDivider(),
              const ProviderBadge(),
              const AccountAvatar(label: 'godsglory'),
            ]),
          ),
        );
    await tester.pumpWidget(host(false));
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('or continue with email'), findsOneWidget);
    expect(find.text('Signed in with Google'), findsOneWidget);
    expect(find.text('G'), findsOneWidget);
    expect(find.byType(GoogleGMark), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('google-sign-in')));
    expect(taps, 1);
    await tester.pumpWidget(host(true));
    expect(find.text('Waiting for Google…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('google-sign-in')));
    expect(taps, 1);
    await tester.tap(find.byKey(const ValueKey('google-cancel')));
    expect(cancels, 1);
  });
}
