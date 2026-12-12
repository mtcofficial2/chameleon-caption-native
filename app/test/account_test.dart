import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/sync/account_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('planMerge uploads newer local rows and downloads newer remote rows', () {
    final p = planMerge({'a': '2026-12-12T10:00:00Z', 'b': '2026-12-10T10:00:00Z', 'c': '2026-12-01T00:00:00Z'},
        {'b': '2026-12-11T10:00:00Z', 'c': '2026-12-01T00:00:00Z', 'd': '2026-12-05T00:00:00Z'});
    expect(p.upload, ['a']);
    expect(p.download..sort(), ['b', 'd']);
  });
  test('a newer local edit beats a deletion; a tie keeps the deletion', () {
    expect(shouldApplyDeletion('2026-12-12T10:00:00Z', '2026-12-11T10:00:00Z'), isFalse);
    expect(shouldApplyDeletion('2026-12-11T10:00:00Z', '2026-12-11T10:00:00Z'), isTrue);
  });
  test('parseAccountConfig rejects secret keys and bad URLs', () {
    expect(parseAccountConfig('http://x.supabase.co', 'sb_publishable_abcdefghijklmnopqrstuvwxyz').error, isNotNull);
    expect(parseAccountConfig('https://x.supabase.co', 'sb_secret_abcdefghijklmnopqrstu').error, contains('secret'));
    final ok = parseAccountConfig('https://x.supabase.co/', 'sb_publishable_abcdefghijklmnopqrstuvwxyz');
    expect(ok.error, isNull);
    expect(ok.config!.url, 'https://x.supabase.co');
  });
  test('the built-in Supabase backend is active out of the box with only a public key', () async {
    final a = AccountService(UnavailableEngine());
    expect(a.usingBuiltIn, isTrue);
    expect(a.config.url, builtInSupabaseUrl);
    expect(a.config.url, startsWith('https://'));
    expect(a.config.anonKey, startsWith('sb_publishable_'));
    expect(parseAccountConfig(builtInBackend.url, builtInBackend.anonKey).error, isNull);
    expect(a.signedIn, isFalse);
    // Sign-in is available immediately: no "add your Supabase project first" gate.
    expect(await a.signInWithPassword('bad', 'x'), isNot(contains('Supabase project')));
    expect(await a.sendMagicLink('bad'), 'Enter a valid email address.');
    // A custom server can still be set under Advanced, and dropped again.
    expect(a.connect('https://custom.supabase.co', 'sb_publishable_abcdefghijklmnopqrstuvwxyz'), isNull);
    expect(a.usingBuiltIn, isFalse);
    expect(a.config.url, 'https://custom.supabase.co');
    await a.useBuiltInServer();
    expect(a.usingBuiltIn, isTrue);
    expect(a.config.url, builtInSupabaseUrl);
  });
}
