import 'package:flutter/material.dart';

import '../app_state.dart';
import 'account_screen.dart';
import 'editor_screen.dart';
import 'home_screen.dart';

class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final studio = state.tab == AppTab.studio;
        final body = switch (state.tab) {
          AppTab.home => HomeScreen(state: state, designsTab: false),
          AppTab.studio => EditorScreen(state: state),
          AppTab.designs => HomeScreen(state: state, designsTab: true),
          AppTab.account => AccountScreen(state: state),
        };
        return PopScope(
          canPop: state.tab == AppTab.home,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) state.selectTab(AppTab.home);
          },
          child: Scaffold(
            body: SafeArea(child: body),
            // The editor is full-screen; Studio in the bar reopens the last design.
            bottomNavigationBar: studio
                ? null
                : NavigationBar(
                    selectedIndex: state.tab.index,
                    onDestinationSelected: (i) => state.selectTab(AppTab.values[i]),
                    destinations: const [
                      NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
                      NavigationDestination(icon: Icon(Icons.edit_outlined), selectedIcon: Icon(Icons.edit), label: 'Studio'),
                      NavigationDestination(icon: Icon(Icons.grid_view_outlined), selectedIcon: Icon(Icons.grid_view), label: 'Designs'),
                      NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'Account'),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
