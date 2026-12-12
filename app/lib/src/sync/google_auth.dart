import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Native Supabase (GoTrue) Google OAuth with PKCE, no SDK and no WebView.
///
/// 1. [PkcePair.generate] makes a code_verifier and its S256 code_challenge.
/// 2. [googleAuthorizeUrl] opens GET {project}/auth/v1/authorize?provider=google&redirect_to=chameleon://auth/callback
///    &code_challenge=...&code_challenge_method=s256 in the system browser.
/// 3. Supabase redirects to chameleon://auth/callback?code=... (PKCE) or, for projects still on the implicit
///    flow, chameleon://auth/callback#access_token=...; [readAuthReturn] parses both, plus ?error=... returns.
/// 4. [exchangePkceCode] posts {auth_code, code_verifier} to /auth/v1/token?grant_type=pkce for a session.
const authRedirect = 'chameleon://auth/callback';

class PkcePair {
  const PkcePair(this.verifier, this.challenge);
  final String verifier;
  final String challenge;

  static const _unreserved = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

  /// RFC 7636: 43-128 unreserved characters; 64 from a secure RNG.
  factory PkcePair.generate([Random? rng]) {
    final r = rng ?? Random.secure();
    final v = String.fromCharCodes(List.generate(64, (_) => _unreserved.codeUnitAt(r.nextInt(_unreserved.length))));
    return PkcePair(v, pkceChallenge(v));
  }
}

/// S256: BASE64URL(SHA256(ASCII(verifier))) without padding.
String pkceChallenge(String verifier) => base64Url.encode(sha256(ascii.encode(verifier))).replaceAll('=', '');

Uri googleAuthorizeUrl(String projectUrl, String codeChallenge, {String redirect = authRedirect}) {
  final base = Uri.parse(projectUrl.replaceAll(RegExp(r'/+$'), ''));
  return base.replace(path: '${base.path}/auth/v1/authorize', queryParameters: {
    'provider': 'google',
    'redirect_to': redirect,
    'code_challenge': codeChallenge,
    'code_challenge_method': 's256',
  });
}

sealed class AuthReturn {
  const AuthReturn();
}

class AuthCode extends AuthReturn {
  const AuthCode(this.code);
  final String code;
}

class AuthTokens extends AuthReturn {
  const AuthTokens(this.accessToken, this.refreshToken, this.expiresIn);
  final String accessToken;
  final String? refreshToken;
  final int expiresIn;
}

class AuthError extends AuthReturn {
  const AuthError(this.message, {this.cancelled = false});
  final String message;
  final bool cancelled;
}

class AuthEmpty extends AuthReturn {
  const AuthEmpty();
}

/// Reads a PKCE ?code=, an implicit #access_token= hash, or an ?error= / #error= from a callback URL.
AuthReturn readAuthReturn(String href) {
  final Uri u;
  try {
    u = Uri.parse(href.trim());
  } on FormatException {
    return const AuthEmpty();
  }
  final q = <String, String>{...u.queryParameters};
  if (u.fragment.isNotEmpty) {
    try {
      q.addAll(Uri.splitQueryString(u.fragment));
    } on Object {
      // Ignore a malformed fragment.
    }
  }
  final err = q['error_description'] ?? q['error'];
  if (err != null && err.isNotEmpty) {
    final raw = err.replaceAll('+', ' ');
    final codes = '${q['error']} ${q['error_code']}'.toLowerCase();
    final cancelled = codes.contains('access_denied') || raw.toLowerCase().contains('cancel');
    return AuthError(cancelled ? 'Google sign-in was cancelled.' : friendlyAuthError(raw), cancelled: cancelled);
  }
  final code = q['code'];
  if (code != null && code.isNotEmpty) return AuthCode(code);
  final access = q['access_token'];
  if (access != null && access.isNotEmpty) return AuthTokens(access, q['refresh_token'], int.tryParse(q['expires_in'] ?? '') ?? 3600);
  return const AuthEmpty();
}

/// caption-maker config.ts friendlyAuth + google.ts friendlyGoogleError.
String friendlyAuthError(String message) {
  final t = message.toLowerCase();
  if (t.contains('provider is not enabled') || t.contains('unsupported provider') || (t.contains('provider') && t.contains('not enabled'))) {
    return 'Google sign-in is not turned on yet. In Supabase open Authentication → Providers, enable Google, and add chameleon://auth/callback to the Redirect URLs.';
  }
  if (t.contains('access_denied') || t.contains('access denied') || t.contains('cancel')) return 'Google sign-in was cancelled.';
  if (t.contains('code verifier') || t.contains('flow state') || t.contains('code challenge')) return 'That sign-in expired. Tap Continue with Google again.';
  if (t.contains('redirect') && (t.contains('not allowed') || t.contains('invalid'))) return 'Add chameleon://auth/callback to Authentication → URL Configuration → Redirect URLs in Supabase.';
  if (t.contains('otp') || t.contains('expired') || t.contains('email link')) return 'That sign-in link has expired. Request a new one.';
  if (t.contains('rate') || t.contains('too many') || t.contains('once every')) return 'Too many attempts. Wait a minute and try again.';
  if (t.contains('signups not allowed') || t.contains('signup is disabled')) return 'New accounts are turned off in this Supabase project.';
  if (t.contains('invalid login') || t.contains('invalid credentials') || t.contains('invalid_grant')) return 'That email or password does not match.';
  if (t.contains('already registered') || t.contains('already been registered') || t.contains('user_already_exists')) return 'An account with that email already exists. Sign in instead.';
  if (t.contains('email not confirmed')) return 'Confirm your email, then sign in.';
  if (t.contains('password')) return 'Use at least 8 characters for the password.';
  if (t.contains('invalid api key') || t.contains('jwt')) return 'The project URL or public key was rejected.';
  if (t.contains('failed host lookup') || t.contains('socket') || t.contains('network')) return 'The account service could not be reached. Check your connection.';
  return message;
}

/// A GoTrue session plus the profile fields the Account screen shows.
class AuthSession {
  const AuthSession({required this.accessToken, this.refreshToken, required this.expiresAt, this.userId, this.email, this.name, this.avatarUrl, this.provider});
  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;
  final String? userId, email, name, avatarUrl, provider;
}

typedef AuthUser = ({String? id, String? email, String? name, String? avatarUrl, String? provider});

/// Profile from a GoTrue user object (user_metadata from Google: full_name / name, avatar_url / picture).
AuthUser readUser(Map user) {
  final meta = (user['user_metadata'] as Map?) ?? const {};
  final app = (user['app_metadata'] as Map?) ?? const {};
  String? s(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
  return (
    id: s(user['id']),
    email: s(user['email']) ?? s(meta['email']),
    name: s(meta['full_name']) ?? s(meta['name']),
    avatarUrl: s(meta['avatar_url']) ?? s(meta['picture']),
    provider: s(app['provider']),
  );
}

/// /auth/v1/token response: access_token, refresh_token, expires_in, expires_at, user.
AuthSession sessionFromTokenResponse(Map m, {DateTime? now}) {
  final access = m['access_token'];
  if (access is! String || access.isEmpty) throw const AuthFailure('No session was returned.');
  final t = now ?? DateTime.now();
  final at = m['expires_at'];
  final expires = at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt() * 1000) : t.add(Duration(seconds: (m['expires_in'] as num?)?.toInt() ?? 3600));
  final u = m['user'] is Map ? readUser(m['user'] as Map) : null;
  return AuthSession(
      accessToken: access, refreshToken: m['refresh_token'] as String?, expiresAt: expires,
      userId: u?.id, email: u?.email, name: u?.name, avatarUrl: u?.avatarUrl, provider: u?.provider);
}

class AuthFailure implements Exception {
  const AuthFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

String _errorText(String body) {
  try {
    final m = jsonDecode(body);
    if (m is Map) return '${m['error_description'] ?? m['msg'] ?? m['message'] ?? m['error_code'] ?? m['error'] ?? body}';
  } on Object {
    // Not JSON.
  }
  return body;
}

/// Friendly message from a GoTrue error body ({error_description} / {msg} / {message}).
String authErrorText(String body) => friendlyAuthError(_errorText(body));

/// POST {project}/auth/v1/token?grant_type=pkce with {auth_code, code_verifier}.
Future<AuthSession> exchangePkceCode(http.Client client, {required String projectUrl, required String anonKey, required String code, required String verifier}) async {
  final r = await client.post(Uri.parse('$projectUrl/auth/v1/token?grant_type=pkce'),
      headers: {'apikey': anonKey, 'Authorization': 'Bearer $anonKey', 'Content-Type': 'application/json'},
      body: jsonEncode({'auth_code': code, 'code_verifier': verifier}));
  if (r.statusCode >= 300) throw AuthFailure(authErrorText(r.body));
  return sessionFromTokenResponse(jsonDecode(r.body) as Map);
}

// ---- SHA-256 (FIPS 180-4), so PKCE needs no extra package. ----
const _k = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

Uint8List sha256(List<int> data) {
  const mask = 0xffffffff;
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & mask;
  final bitLen = data.length * 8;
  final padLen = ((data.length + 9 + 63) ~/ 64) * 64;
  final msg = Uint8List(padLen)..setAll(0, data);
  msg[data.length] = 0x80;
  for (var i = 0; i < 8; i++) {
    msg[padLen - 1 - i] = (bitLen >> (8 * i)) & 0xff;
  }
  final h = <int>[0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  final w = List<int>.filled(64, 0);
  for (var off = 0; off < padLen; off += 64) {
    for (var i = 0; i < 16; i++) {
      final j = off + i * 4;
      w[i] = (msg[j] << 24) | (msg[j + 1] << 16) | (msg[j + 2] << 8) | msg[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & mask;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & mask) & g);
      final t1 = (hh + s1 + ch + _k[i] + w[i]) & mask;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & mask;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & mask;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & mask;
    }
    h[0] = (h[0] + a) & mask;
    h[1] = (h[1] + b) & mask;
    h[2] = (h[2] + c) & mask;
    h[3] = (h[3] + d) & mask;
    h[4] = (h[4] + e) & mask;
    h[5] = (h[5] + f) & mask;
    h[6] = (h[6] + g) & mask;
    h[7] = (h[7] + hh) & mask;
  }
  final out = Uint8List(32);
  for (var i = 0; i < 8; i++) {
    out[i * 4] = (h[i] >> 24) & 0xff;
    out[i * 4 + 1] = (h[i] >> 16) & 0xff;
    out[i * 4 + 2] = (h[i] >> 8) & 0xff;
    out[i * 4 + 3] = h[i] & 0xff;
  }
  return out;
}
