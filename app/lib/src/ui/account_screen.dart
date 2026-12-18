import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'wave3d_widgets.dart';
import '../media.dart';
import '../sync/account_service.dart';
import '../sync/sync_copy.dart';
import 'google_widgets.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Screen 8: Account & Cloud Sync. Built-in Supabase backend (optional custom server under Advanced), Continue with Google (OAuth + PKCE), email sign-in, Sync now,
/// custom server disclosure, setup SQL, and local Backup / Restore / Reset.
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
              ? ('On this phone', Pro.text2)
              : switch (account.state) {
                  SyncState.syncing => ('Syncing…', Pro.accent),
                  SyncState.error => ('Sync error', Pro.red),
                  _ => ('Synced', Pro.ok),
                };
          return Container(
            key: const ValueKey('sync-pill'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: Pro.control, borderRadius: BorderRadius.circular(999), border: Pro.hairlineBox),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(fontFamily: Pro.font, fontSize: 11.5, color: color, fontWeight: FontWeight.w700)),
            ]),
          );
        },
      );
}

class _AccountScreenState extends State<AccountScreen> with WidgetsBindingObserver {
  final _url = TextEditingController();
  final _key = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _hidePw = true;
  bool _googleTapped = false;
  bool _wasSignedIn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wasSignedIn = a.signedIn;
    a.addListener(_onAccount);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    a.removeListener(_onAccount);
    for (final c in [_url, _key, _email, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _onAccount() {
    if (!_wasSignedIn && a.signedIn && mounted) {
      HapticFeedback.mediumImpact();
      _password.clear();
      _snack(a.signedInWithGoogle ? 'Signed in with Google. Syncing your designs…' : 'Signed in. Syncing your designs…');
      st.refresh();
    }
    _wasSignedIn = a.signedIn;
  }

  /// Back from the browser without a chameleon://auth/callback: treat as cancelled after a short grace period
  /// (the deep link usually lands before or right after resume).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !a.googlePending) return;
    Future<void>.delayed(const Duration(milliseconds: 1800), () {
      if (mounted && a.googlePending) a.cancelGoogle();
    });
  }

  Future<void> _google() async {
    HapticFeedback.mediumImpact();
    _googleTapped = true;
    final err = await a.signInWithGoogle();
    if (err != null) _googleTapped = false;
    _snack(err);
  }

  Future<void> _copyRedirect() async {
    await Clipboard.setData(const ClipboardData(text: authRedirect));
    HapticFeedback.selectionClick();
    _snack('Redirect URL copied: chameleon://auth/callback');
  }
  AccountService get a => widget.state.account;
  AppState get st => widget.state;

  void _snack(String? m) {
    if (m != null && mounted) proToast(context, m);
  }

  Future<void> _copySql() async {
    final sql = await DefaultAssetBundle.of(context).loadString('assets/account-schema.sql');
    await Clipboard.setData(ClipboardData(text: sql));
    HapticFeedback.selectionClick();
    _snack('Setup SQL copied. Paste it in the Supabase SQL editor and run it.');
  }

  Widget _row(IconData icon, String label, {Widget? trailing, VoidCallback? onTap, Color? color, Key? key}) => InkWell(
        key: key,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(children: [
            Icon(icon, size: 20, color: color ?? Pro.text2),
            const SizedBox(width: 14),
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.body.copyWith(color: color ?? Pro.text))),
            if (trailing != null) Flexible(child: trailing) else if (onTap != null) const Icon(Icons.chevron_right_rounded, size: 20, color: Pro.text3),
          ]),
        ),
      );

  Widget _group(List<Widget> rows) => Container(
        decoration: BoxDecoration(color: Pro.surface, borderRadius: Pro.r12, border: Pro.hairlineBox),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 50),
            rows[i],
          ],
        ]),
      );

  Widget _eyebrow(String t) => Padding(padding: const EdgeInsets.fromLTRB(4, 24, 4, 10), child: Text(t, style: Pro.eyebrow));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) {
        final designs = st.engine.listDesigns().length, templates = st.engine.listTemplates().length;
        final enabled = st.syncEnabled;
        return ListView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 32), children: [
          Row(children: [
            Expanded(child: Text(a.signedIn ? 'Account' : 'Sign in', key: const ValueKey('account-title'), style: Pro.title)),
            SyncPill(account: a),
          ]),
          const SizedBox(height: 18),
          ProCard(
            child: Row(children: [
              AccountAvatar(url: a.signedIn ? a.avatarUrl : null, label: a.signedIn ? (a.displayName ?? a.email ?? 'C') : 'C'),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.signedIn ? (a.displayName ?? a.email ?? '') : 'Not signed in', key: const ValueKey('profile-name'), style: Pro.bodyStrong, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(a.signedIn ? (a.displayName != null ? (a.email ?? '') : (a.email ?? '')) : 'Sign in to back up and sync your designs',
                      style: Pro.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (a.signedInWithGoogle) const Padding(padding: EdgeInsets.only(top: 6), child: ProviderBadge()),
                ]),
              ),
              if (a.signedIn) TextButton(onPressed: () async { HapticFeedback.mediumImpact(); await a.signOut(); st.refresh(); }, child: const Text('Sign out')),
            ]),
          ),
          _eyebrow('CLOUD SYNC'),
          _group([
            _row(Icons.cloud_outlined, 'Cloud Sync', key: const ValueKey('sync-toggle'), trailing: Switch(value: enabled, onChanged: (v) => setState(() => st.syncEnabled = v))),
            _row(
              Icons.sync_rounded,
              a.signedIn ? (a.message.isEmpty ? 'Sync status' : a.message) : 'Sign in to sync',
              trailing: IconButton(
                key: const ValueKey('sync-now'),
                tooltip: 'Sync Now',
                onPressed: !a.signedIn || !enabled || a.state == SyncState.syncing ? null : () async { HapticFeedback.selectionClick(); _snack(await a.sync()); st.refresh(); },
                icon: a.state == SyncState.syncing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ),
            _row(Icons.folder_outlined, 'Designs', trailing: Text('$designs', style: Pro.mono)),
            _row(Icons.dashboard_outlined, 'Templates', trailing: Text('$templates', style: Pro.mono)),
            _row(Icons.photo_outlined, 'Media', trailing: const Text('Photos stay local', style: Pro.caption, overflow: TextOverflow.ellipsis)),
          ]),
          Padding(padding: const EdgeInsets.fromLTRB(4, 10, 4, 0), child: Text('${SyncCopy.photo(signedIn: a.signedIn)} ${SyncCopy.video}', style: Pro.caption)),
          if (!a.signedIn) ...[
            _eyebrow('SIGN IN'),
            GoogleSignInButton(
              loading: a.googlePending || (a.busy && _googleTapped),
              onPressed: a.busy ? null : _google,
              onCancel: a.googlePending ? () => a.cancelGoogle() : null,
            ),
            const OrDivider(),
            TextField(key: const ValueKey('email-field'), controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email], decoration: const InputDecoration(labelText: 'Email')),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('password-field'),
              controller: _password,
              obscureText: _hidePw,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(icon: Icon(_hidePw ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18), onPressed: () => setState(() => _hidePw = !_hidePw)),
              ),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, box) {
              final stacked = box.maxWidth < 340;
              final signIn = FilledButton(
                key: const ValueKey('email-sign-in'),
                onPressed: a.busy ? null : () async { _googleTapped = false; _snack(await a.signInWithPassword(_email.text, _password.text)); },
                child: Text(a.busy && !_googleTapped ? 'Please wait…' : 'Sign in'),
              );
              final signUp = OutlinedButton(
                key: const ValueKey('email-sign-up'),
                onPressed: a.busy ? null : () async { _googleTapped = false; _snack(await a.signUpWithPassword(_email.text, _password.text)); },
                child: const Text('Create account'),
              );
              if (stacked) {
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [signIn, const SizedBox(height: 8), signUp]);
              }
              return Row(children: [Expanded(child: signIn), const SizedBox(width: 10), Expanded(child: signUp)]);
            }),
            Align(
              child: TextButton(
                onPressed: a.busy ? null : () async { _googleTapped = false; _snack(await a.sendMagicLink(_email.text)); },
                child: const Text('Email me a sign-in link instead'),
              ),
            ),
            if (a.message.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(a.message, key: const ValueKey('auth-message'), textAlign: TextAlign.center, style: Pro.caption.copyWith(color: a.state == SyncState.error ? Pro.red : Pro.text2)),
              ),
          ],
          _eyebrow('ADVANCED'),
          Container(
            decoration: BoxDecoration(color: Pro.surface, borderRadius: Pro.r12, border: Pro.hairlineBox),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: const ValueKey('custom-server'),
              initiallyExpanded: false,
              leading: const Icon(Icons.dns_outlined, size: 20, color: Pro.text2),
              title: const Text('Custom Supabase server', style: Pro.body),
              trailing: Text(a.usingBuiltIn ? 'Built-in' : 'Custom', key: const ValueKey('server-mode'), style: Pro.mono),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (a.usingBuiltIn) ...[
                  const Text('Chameleon signs you in and syncs through its built-in server, so nothing needs setting up. Only fill this in to self-host sync on your own Supabase project: run the setup SQL there, enable Google, add the redirect URL below, then paste its project URL and anon or publishable key.', style: Pro.caption),
                  const SizedBox(height: 12),
                  TextField(controller: _url, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Project URL', hintText: 'https://your-project.supabase.co')),
                  const SizedBox(height: 10),
                  TextField(controller: _key, obscureText: true, decoration: const InputDecoration(labelText: 'Public key', hintText: 'anon or publishable key')),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: () => _snack(a.connect(_url.text, _key.text)), child: const Text('Use custom server')),
                ] else ...[
                  Text(a.config.url, style: Pro.mono),
                  const SizedBox(height: 10),
                  OutlinedButton(key: const ValueKey('use-built-in'), onPressed: () => a.useBuiltInServer(), child: const Text('Use built-in server')),
                ],
                const SizedBox(height: 14),
                const Text('GOOGLE SIGN-IN REDIRECT URL', style: Pro.eyebrow),
                const SizedBox(height: 8),
                Material(
                  color: Pro.control,
                  shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
                  child: InkWell(
                    key: const ValueKey('copy-redirect'),
                    customBorder: RoundedRectangleBorder(borderRadius: Pro.r12),
                    onTap: _copyRedirect,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(children: [
                        Expanded(child: Text(authRedirect, style: Pro.timecode)),
                        Icon(Icons.copy_rounded, size: 16, color: Pro.text2),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Text('Only for a custom server: in its Supabase Dashboard → Authentication, enable Google under Sign In / Providers and add this URL to Redirect URLs.', style: Pro.caption),
                const SizedBox(height: 10),
                OutlinedButton.icon(onPressed: _copySql, icon: const Icon(Icons.copy_rounded, size: 16), label: const Text('Copy setup SQL')),
              ],
            ),
          ),
          _eyebrow('DATA'),
          _group([
            _row(Icons.save_alt_rounded, 'Backup to file', key: const ValueKey('backup'), onTap: _backup),
            _row(Icons.restore_rounded, 'Restore from backup', key: const ValueKey('restore'), onTap: _restore),
            _row(Icons.restore_from_trash_outlined, 'Recently Deleted', key: const ValueKey('open-trash'), onTap: () => openTrash(context, widget.state)),
            _row(Icons.storage_rounded, 'Storage manager', key: const ValueKey('open-storage'), onTap: () => openStorageManager(context, widget.state)),
            _row(Icons.delete_forever_outlined, 'Reset app data', key: const ValueKey('reset-data'), color: Pro.red, onTap: _reset),
          ]),
          const SizedBox(height: 24),
          const Center(child: Text('Chameleon 1.0.0 · native C++20 core', style: Pro.caption)),
        ]);
      },
    );
  }

  Future<void> _backup() async {
    try {
      final e = st.engine;
      final designs = [for (final d in e.listDesigns()) if (e.loadDesign('${d['id']}') case final j?) jsonDecode(j)];
      final bundle = jsonEncode({'chameleonBackup': 1, 'createdAt': DateTime.now().toUtc().toIso8601String(), 'designs': designs, 'templates': e.listTemplates()});
      final where = await MediaService.saveJson(bundle, 'chameleon-backup-${DateTime.now().millisecondsSinceEpoch}.chameleon.json');
      _snack('Backup saved to $where');
    } on Object catch (e) {
      _snack('Backup failed: $e');
    }
  }

  Future<void> _restore() async {
    try {
      final json = await MediaService.pickJson();
      if (json == null) return;
      final m = jsonDecode(json);
      if (m is Map && m['chameleonBackup'] != null) {
        var n = 0;
        for (final d in (m['designs'] as List? ?? const [])) {
          final s = st.engine.openDocument(jsonEncode(d)); // validated by the C++ core
          st.engine.saveDesign(s.toJson());
          s.dispose();
          n++;
        }
        for (final t in (m['templates'] as List? ?? const [])) {
          st.engine.saveTemplate(jsonEncode(t));
        }
        st.refresh();
        _snack('Restored $n designs and ${(m['templates'] as List? ?? const []).length} templates');
      } else {
        _snack(st.importDesign(json) ?? 'Design imported');
      }
    } on Object catch (e) {
      _snack('Restore failed: $e');
    }
  }

  Future<void> _reset() async {
    final ok = await proConfirm(context, title: 'Reset app data?', body: 'Every design and template on this phone will be deleted. Make a backup first if you need them.', ok: 'Reset', destructive: true);
    if (!ok) return;
    HapticFeedback.heavyImpact();
    st.resetLocalData();
    _snack('App data reset');
  }
}
