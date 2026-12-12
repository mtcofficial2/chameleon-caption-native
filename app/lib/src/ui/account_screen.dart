import 'package:flutter/material.dart';

import '../app_state.dart';
import '../sync/sync_copy.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('Account', key: const ValueKey('account-title'), style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 12),
      const Text('Sign in to sync designs, templates and photos between your devices.'),
      const SizedBox(height: 8),
      const Text(SyncCopy.video),
      const SizedBox(height: 16),
      FilledButton(onPressed: () {}, child: const Text('Email me a sign-in link')),
      const SizedBox(height: 8),
      OutlinedButton(onPressed: () {}, child: const Text('Continue with Google')),
    ]);
  }
}
