import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../sync/account_service.dart';
import '../sync/sync_copy.dart';
import 'theme.dart';

/// Native port of Account.svelte: your own Supabase project, magic link or Google sign-in, Sync now, Sign out.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, required this.state});
  final AppState state;
  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class SyncPill extends StatelessWidget {
  const SyncPill({super.key, required this.account});
  final AccountService account;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: account,
        builder: (context, _) {
          final (label, color) = !account.signedIn
              ? ('On this phone', studioMuted)
              : switch (account.state) {
                  SyncState.syncing => ('Syncing…', studioAccent),
                  SyncState.error => ('Sync error', Colors.redAccent),
                  _ => ('Synced', Colors.greenAccent),
                };
          return Container(
            key: const ValueKey('sync-pill'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withValues(alpha: 0.6))),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(account.signedIn ? Icons.cloud_done_outlined : Icons.phone_android, size: 14, color: color),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
            ]),
          );
        },
      );
}

class _AccountScreenState extends State<AccountScreen> {
  final _url = TextEditingController();
  final _key = TextEditingController();
  final _email = TextEditingController();
  AccountService get a => widget.state.account;

  void _snack(String? m) {
    if (m != null && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _copySql() async {
    final sql = await DefaultAssetBundle.of(context).loadString('assets/account-schema.sql');
    await Clipboard.setData(ClipboardData(text: sql));
    HapticFeedback.selectionClick();
    _snack('Setup SQL copied. Paste it in the Supabase SQL editor and run it.');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) => ListView(padding: const EdgeInsets.all(20), children: [
        Row(children: [
          Expanded(child: Text(a.signedIn ? 'Account' : 'Sign in', key: const ValueKey('account-title'), style: t.headlineSmall)),
          SyncPill(account: a),
        ]),
        const SizedBox(height: 12),
        if (a.signedIn) ...[
          ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline), title: Text(a.email ?? ''), subtitle: Text(a.config?.url ?? '')),
          if (a.message.isNotEmpty) Text(a.message, style: const TextStyle(color: studioMuted)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: a.state == SyncState.syncing ? null : () async { HapticFeedback.selectionClick(); _snack(await a.sync()); widget.state.refresh(); },
              icon: const Icon(Icons.sync),
              label: const Text('Sync now'),
            ),
            OutlinedButton(onPressed: () async { HapticFeedback.mediumImpact(); await a.signOut(); widget.state.refresh(); }, child: const Text('Sign out')),
          ]),
          const SizedBox(height: 16),
          Text(SyncCopy.photo(signedIn: true), style: const TextStyle(color: studioMuted)),
          const SizedBox(height: 6),
          const Text(SyncCopy.video, style: TextStyle(color: studioMuted)),
        ] else if (a.config == null) ...[
          const Text('Sync uses your own free Supabase project. Designs, templates and photos sync; video clips never leave this phone.'),
          const SizedBox(height: 8),
          const Text('1. Create a project at supabase.com.\n2. Open the SQL editor, paste the setup, and run it.\n3. Add chameleon://auth/callback to Auth → URL Configuration → Redirect URLs.\n4. Paste the project URL and the anon or publishable key below.', style: TextStyle(color: studioMuted)),
          const SizedBox(height: 12),
          TextField(controller: _url, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Project URL', hintText: 'https://your-project.supabase.co')),
          const SizedBox(height: 8),
          TextField(controller: _key, obscureText: true, decoration: const InputDecoration(labelText: 'Public key', hintText: 'anon or publishable key')),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(onPressed: _copySql, icon: const Icon(Icons.copy), label: const Text('Copy setup SQL')),
            FilledButton(onPressed: () => _snack(a.connect(_url.text, _key.text)), child: const Text('Save project')),
          ]),
        ] else ...[
          const Text('Sign in to sync designs, templates and photos between your devices.'),
          const SizedBox(height: 4),
          const Text(SyncCopy.video, style: TextStyle(color: studioMuted)),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: a.busy ? null : () async { HapticFeedback.mediumImpact(); _snack(await a.signInWithGoogle()); },
            icon: const Icon(Icons.g_mobiledata, size: 28),
            label: const Text('Continue with Google'),
          ),
          const SizedBox(height: 12),
          TextField(controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email], decoration: const InputDecoration(labelText: 'Email')),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: a.busy ? null : () async { _snack(await a.sendMagicLink(_email.text)); },
            child: Text(a.busy ? 'Sending…' : 'Email me a sign-in link'),
          ),
          if (a.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(a.message, style: const TextStyle(color: studioMuted))),
          const SizedBox(height: 12),
          TextButton(onPressed: () => a.changeProject(), child: const Text('Use a different project')),
        ],
      ]),
    );
  }
}
