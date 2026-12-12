import 'dart:convert';
import 'dart:math';

import 'package:chameleon_studio/src/sync/google_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('PKCE', () {
    test('S256 challenge matches the RFC 7636 appendix B example', () {
      expect(pkceChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });
    test('SHA-256 matches known vectors (empty, abc, multi-block)', () {
      String hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
      expect(hex(sha256(const [])), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      expect(hex(sha256(ascii.encode('abc'))), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(hex(sha256(ascii.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))), '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
    });
    test('generated verifier is 64 unreserved chars and the challenge is unpadded base64url', () {
      final p = PkcePair.generate(Random(7));
      expect(p.verifier.length, 64);
      expect(RegExp(r'^[A-Za-z0-9\-._~]+$').hasMatch(p.verifier), isTrue);
      expect(p.challenge.length, 43);
      expect(p.challenge.contains('='), isFalse);
      expect(p.challenge, pkceChallenge(p.verifier));
      expect(PkcePair.generate().verifier, isNot(PkcePair.generate().verifier));
    });
  });

  test('Google authorize URL carries provider, redirect_to and the S256 challenge', () {
    final u = googleAuthorizeUrl('https://abc.supabase.co/', 'CHALLENGE_123');
    expect(u.scheme, 'https');
    expect(u.host, 'abc.supabase.co');
    expect(u.path, '/auth/v1/authorize');
    expect(u.queryParameters['provider'], 'google');
    expect(u.queryParameters['redirect_to'], 'chameleon://auth/callback');
    expect(u.queryParameters['code_challenge'], 'CHALLENGE_123');
    expect(u.queryParameters['code_challenge_method'], 's256');
    expect(u.toString(), contains('redirect_to=chameleon%3A%2F%2Fauth%2Fcallback'));
  });

  group('callback parsing', () {
    test('PKCE ?code=', () {
      final r = readAuthReturn('chameleon://auth/callback?code=7c2e-uuid');
      expect(r, isA<AuthCode>());
      expect((r as AuthCode).code, '7c2e-uuid');
    });
    test('implicit #access_token= fallback', () {
      final r = readAuthReturn('chameleon://auth/callback#access_token=AT&expires_in=1800&refresh_token=RT&token_type=bearer&type=signup');
      expect(r, isA<AuthTokens>());
      r as AuthTokens;
      expect(r.accessToken, 'AT');
      expect(r.refreshToken, 'RT');
      expect(r.expiresIn, 1800);
    });
    test('?error= with access_denied is a cancel', () {
      final r = readAuthReturn('chameleon://auth/callback?error=access_denied&error_code=access_denied&error_description=The+user+denied+access');
      expect(r, isA<AuthError>());
      expect((r as AuthError).cancelled, isTrue);
      expect(r.message, contains('cancelled'));
    });
    test('#error= provider not enabled gives the setup hint', () {
      final r = readAuthReturn('chameleon://auth/callback#error=validation_failed&error_description=Unsupported+provider%3A+provider+is+not+enabled');
      expect(r, isA<AuthError>());
      expect((r as AuthError).cancelled, isFalse);
      expect(r.message, contains('Authentication'));
      expect(r.message, contains('chameleon://auth/callback'));
    });
    test('empty and garbage links are ignored', () {
      expect(readAuthReturn('chameleon://auth/callback'), isA<AuthEmpty>());
      expect(readAuthReturn('::not a url'), isA<AuthEmpty>());
    });
  });

  group('token exchange', () {
    test('POSTs auth_code + code_verifier to grant_type=pkce and reads the Google profile', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(jsonEncode({
          'access_token': 'AT', 'token_type': 'bearer', 'expires_in': 3600, 'expires_at': 1900000000, 'refresh_token': 'RT',
          'user': {
            'id': 'u1', 'email': 'erick@example.com',
            'app_metadata': {'provider': 'google', 'providers': ['google']},
            'user_metadata': {'full_name': 'Godsglory Erick', 'avatar_url': 'https://lh3.googleusercontent.com/a/x'},
          },
        }), 200);
      });
      final s = await exchangePkceCode(client, projectUrl: 'https://abc.supabase.co', anonKey: 'anon', code: 'C0DE', verifier: 'V3R');
      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'https://abc.supabase.co/auth/v1/token?grant_type=pkce');
      expect(seen.headers['apikey'], 'anon');
      expect(jsonDecode(seen.body), {'auth_code': 'C0DE', 'code_verifier': 'V3R'});
      expect(s.accessToken, 'AT');
      expect(s.refreshToken, 'RT');
      expect(s.expiresAt, DateTime.fromMillisecondsSinceEpoch(1900000000 * 1000));
      expect(s.userId, 'u1');
      expect(s.email, 'erick@example.com');
      expect(s.name, 'Godsglory Erick');
      expect(s.avatarUrl, startsWith('https://'));
      expect(s.provider, 'google');
    });
    test('a rejected code surfaces a friendly error', () async {
      final client = MockClient((_) async => http.Response(jsonEncode({'code': 404, 'error_code': 'flow_state_not_found', 'msg': 'invalid flow state, no valid flow state found'}), 404));
      expect(() => exchangePkceCode(client, projectUrl: 'https://abc.supabase.co', anonKey: 'anon', code: 'x', verifier: 'y'),
          throwsA(isA<AuthFailure>().having((e) => e.message, 'message', contains('Continue with Google'))));
    });
    test('readUser falls back to name / picture', () {
      final u = readUser({'id': 'u', 'email': 'a@b.co', 'user_metadata': {'name': 'A B', 'picture': 'https://p'}, 'app_metadata': {'provider': 'email'}});
      expect(u.name, 'A B');
      expect(u.avatarUrl, 'https://p');
      expect(u.provider, 'email');
    });
  });
}
