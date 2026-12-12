import 'package:flutter/material.dart';

import '../app_state.dart';
import 'account_screen.dart';
import 'editor_screen.dart';
import 'home_screen.dart';
import 'templates_screen.dart';

/// Projects · Templates · Account, with the full-screen editor on top.
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.state});
  final AppState state;

  static const navTabs = [AppTab.home, AppTab.designs, AppTab.account];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final studio = state.tab == AppTab.studio;
        final body = switch (state.tab) {
          AppTab.home => HomeScreen(state: state),
          AppTab.studio => EditorScreen(state: state),
          AppTab.designs => TemplatesScreen(state: state),
          AppTab.account => AccountScreen(state: state),
        };
        return PopScope(
          canPop: state.tab == AppTab.home,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) state.selectTab(AppTab.home);
          },
          child: Scaffold(
            body: SafeArea(child: body),
            bottomNavigationBar: studio
                ? null
                : DecoratedBox(
                    decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFF262A33)))),
                    child: NavigationBar(
                      selectedIndex: navTabs.indexOf(state.tab).clamp(0, navTabs.length - 1),
                      onDestinationSelected: (i) => state.selectTab(navTabs[i]),
                      destinations: const [
                        NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder_rounded), label: 'Projects'),
                        NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard_rounded), label: 'Templates'),
                        NavigationDestination(icon: Icon(Icons.person_outline_rounded), selectedIcon: Icon(Icons.person_rounded), label: 'Account'),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }
}
