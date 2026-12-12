import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../engine/engine.dart';
import '../media.dart';
import 'default_backend.dart';
import 'google_auth.dart';
import 'sync_copy.dart';

export 'default_backend.dart' show builtInBackend, builtInSupabaseUrl;
export 'google_auth.dart' show authRedirect;

/// Native port of caption-maker's src/lib/account (account.svelte.ts, sync.ts, merge.ts, config.ts).
/// Talks to the user's own Supabase project over plain HTTPS (GoTrue + PostgREST + Storage). No WebView:
/// magic links and Google sign-in (OAuth + PKCE) open in the system browser and come back through chameleon://auth/callback.
const assetBucket = 'chameleon-assets';

class AccountConfig {
  const AccountConfig(this.url, this.anonKey);
  final String url;
  final String anonKey;
}

/// config.ts parseAccountConfig: rejects secret/service keys, accepts anon JWTs and sb_publishable_ keys.
({AccountConfig? config, String? error}) parseAccountConfig(String url, String anonKey) {
  final u = url.trim().replaceAll(RegExp(r'/+$'), '');
  final parsed = Uri.tryParse(u);
  if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) return (config: null, error: 'Paste the project URL, like https://your-project.supabase.co');
  final key = anonKey.trim();
  final role = _jwtRole(key);
  if (key.startsWith('sb_secret_') || role == 'service_role') return (config: null, error: 'That is a secret key. Paste the anon or publishable key instead.');
  final publishable = key.startsWith('sb_publishable_') && key.length >= 24;
  if (!publishable && role != 'anon') return (config: null, error: 'Paste the anon or publishable key from Project Settings, API.');
  return (config: AccountConfig(u, key), error: null);
}

String? _jwtRole(String key) {
  final parts = key.split('.');
  if (parts.length != 3) return null;
  try {
    final m = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map;
    return m['role'] as String?;
  } on Object {
    return null;
  }
}

bool isEmail(String v) => RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(v.trim());

/// merge.ts isNewer / planMerge / shouldApplyDeletion.
bool isNewer(String left, String right) {
  final a = DateTime.tryParse(left), b = DateTime.tryParse(right);
  if (a == null || b == null) return left.compareTo(right) > 0;
  return a.isAfter(b);
}

({List<String> download, List<String> upload}) planMerge(Map<String, String> local, Map<String, String> remote) {
  final up = <String>[], down = <String>[];
  local.forEach((id, at) {
    final o = remote[id];
    if (o == null || isNewer(at, o)) up.add(id);
  });
  remote.forEach((id, at) {
    final o = local[id];
    if (o == null || isNewer(at, o)) down.add(id);
  });
  return (download: down, upload: up);
}

bool shouldApplyDeletion(String localUpdatedAt, String deletedAt) => !isNewer(localUpdatedAt, deletedAt);

enum SyncState { local, syncing, synced, error }

class AccountService extends ChangeNotifier {
  AccountService(this.engine, {http.Client? client}) : _http = client ?? http.Client() {
    _load();
  }
  final ChameleonEngine engine;
  final http.Client _http;
  /// Optional self-hosted override (Advanced → Custom Supabase server). Null means the built-in backend.
  AccountConfig? _custom;

  /// The active backend: the custom server if one was saved, otherwise Chameleon's built-in Supabase project.
  AccountConfig get config => _custom ?? builtInBackend;

  /// True when the app is using its built-in backend (no setup needed).
  bool get usingBuiltIn => _custom == null;
  String? email, userId, _access, _refresh;
  /// Profile from the identity provider (Google: full name, avatar) and app_metadata.provider.
  String? displayName, avatarUrl, provider;
  /// True while the system browser is open for Continue with Google.
  bool googlePending = false;
  String? _pkceVerifier, _lastLink;
  DateTime? _expires;
  SyncState state = SyncState.local;
  String message = '';
  bool busy = false;
  /// Called after a sync pulled changes so the app can refresh lists.
  VoidCallback? onPulled;

  bool get signedIn => email != null && _access != null;

  void _load() {
    final c = engine.getPref('account:config');
    if (c is Map && c['url'] is String && c['anonKey'] is String && c['url'] != builtInSupabaseUrl) _custom = AccountConfig(c['url'] as String, c['anonKey'] as String);
    final s = engine.getPref('account:session');
    if (s is Map) {
      email = s['email'] as String?;
      userId = s['userId'] as String?;
      _access = s['access'] as String?;
      _refresh = s['refresh'] as String?;
      _expires = DateTime.tryParse('${s['expires']}');
      displayName = s['name'] as String?;
      avatarUrl = s['avatar'] as String?;
      provider = s['provider'] as String?;
    }
    if (signedIn) state = SyncState.synced;
  }

  void _saveSession() => engine.setPref('account:session', email == null ? null : {'email': email, 'userId': userId, 'access': _access, 'refresh': _refresh, 'expires': _expires?.toIso8601String(), 'name': displayName, 'avatar': avatarUrl, 'provider': provider});

  void _say(String m, [SyncState? s]) {
    message = m;
    if (s != null) state = s;
    notifyListeners();
  }

  Map<String, String> _h({bool auth = true, bool json = true}) => {
        'apikey': config.anonKey,
        'Authorization': 'Bearer ${auth && _access != null ? _access : config.anonKey}',
        if (json) 'Content-Type': 'application/json',
      };

  String _friendly(int code, String body) {
    final t = body.toLowerCase();
    if (t.contains('rate limit') || code == 429) return 'Too many sign-in emails. Wait a minute and try again.';
    if (t.contains('invalid api key') || t.contains('jwt')) return 'The project URL or public key was rejected.';
    if (t.contains('provider is not enabled')) return friendlyAuthError(body);
    return 'The account could not be reached ($code). Check the project URL and public key.';
  }

  /// Account.svelte "Save project".
  String? connect(String url, String anonKey) {
    final p = parseAccountConfig(url, anonKey);
    if (p.error != null) return p.error;
    final c = p.config!;
    _custom = c.url == builtInSupabaseUrl ? null : c;
    engine.setPref('account:config', _custom == null ? null : {'url': c.url, 'anonKey': c.anonKey});
    _say('Custom server saved. Sign in to sync.');
    return null;
  }

  Future<String?> sendMagicLink(String addr) async {
    if (!isEmail(addr)) return 'Enter a valid email address.';
    busy = true;
    notifyListeners();
    try {
      final r = await _http.post(Uri.parse('${config.url}/auth/v1/otp?redirect_to=${Uri.encodeComponent(authRedirect)}'),
          headers: _h(auth: false), body: jsonEncode({'email': addr.trim(), 'create_user': true, 'options': {'email_redirect_to': authRedirect}}));
      if (r.statusCode >= 300) return _friendly(r.statusCode, r.body);
      _say('Check $addr for the sign-in link. Open it on this phone.');
      return null;
    } on Object catch (e) {
      return 'The account could not be reached: $e';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  bool get signedInWithGoogle => signedIn && provider == 'google';

  /// Continue with Google: Supabase OAuth + PKCE in the system browser, back through chameleon://auth/callback.
  Future<String?> signInWithGoogle() async {
    final pkce = PkcePair.generate();
    // Persisted so the exchange still works if Android kills the app while the browser is open.
    engine.setPref('account:pkce', {'verifier': pkce.verifier, 'at': DateTime.now().toUtc().toIso8601String()});
    _pkceVerifier = pkce.verifier;
    googlePending = true;
    _say('Finish signing in with Google in the browser…');
    try {
      await MediaService.openUrl(googleAuthorizeUrl(config.url, pkce.challenge).toString());
      return null;
    } on Object catch (e) {
      googlePending = false;
      _say('Could not open the browser for Google sign-in.', SyncState.local);
      return 'Could not open the browser: $e';
    }
  }

  /// The user came back to the app without a callback (closed the browser / pressed back).
  void cancelGoogle({bool silent = false}) {
    if (!googlePending) return;
    googlePending = false;
    _say(silent ? '' : 'Google sign-in was cancelled.', signedIn ? state : SyncState.local);
  }

  String? _takeVerifier() {
    var v = _pkceVerifier;
    if (v == null) {
      final p = engine.getPref('account:pkce');
      if (p is Map && p['verifier'] is String) v = p['verifier'] as String;
    }
    _pkceVerifier = null;
    engine.setPref('account:pkce', null);
    return v;
  }

  /// chameleon://auth/callback?code=... (PKCE), #access_token=... (implicit / magic link) or ?error=...
  Future<bool> handleAuthUrl(String link) async {
    if (link == _lastLink) return false;
    _lastLink = link;
    final ret = readAuthReturn(link);
    final wasGoogle = googlePending;
    googlePending = false;
    if (ret is AuthEmpty) {
      notifyListeners();
      return false;
    }
    if (ret is AuthError) {
      _takeVerifier();
      _say(ret.message, ret.cancelled ? SyncState.local : SyncState.error);
      return false;
    }
    busy = true;
    _say(wasGoogle || ret is AuthCode ? 'Signing in with Google…' : 'Signing in…');
    try {
      final AuthSession s;
      if (ret is AuthCode) {
        final verifier = _takeVerifier();
        if (verifier == null) throw const AuthFailure('That sign-in expired. Tap Continue with Google again.');
        s = await exchangePkceCode(_http, projectUrl: config.url, anonKey: config.anonKey, code: ret.code, verifier: verifier);
      } else {
        final t = ret as AuthTokens;
        s = AuthSession(accessToken: t.accessToken, refreshToken: t.refreshToken, expiresAt: DateTime.now().add(Duration(seconds: t.expiresIn)));
      }
      await _applySession(s);
    } on Object catch (e) {
      _access = null;
      busy = false;
      _say(e is AuthFailure ? e.message : friendlyAuthError('$e'), SyncState.error);
      return false;
    }
    busy = false;
    _say(provider == 'google' ? 'Signed in with Google as ${displayName ?? email}' : 'Signed in as $email', SyncState.synced);
    await sync();
    return true;
  }

  /// Stores tokens, then loads the profile from /auth/v1/user when the token response did not carry it.
  Future<void> _applySession(AuthSession s) async {
    _access = s.accessToken;
    _refresh = s.refreshToken ?? _refresh;
    _expires = s.expiresAt;
    AuthUser? u = s.userId == null ? null : (id: s.userId, email: s.email, name: s.name, avatarUrl: s.avatarUrl, provider: s.provider);
    if (u == null) {
      final r = await _http.get(Uri.parse('${config.url}/auth/v1/user'), headers: _h(json: false));
      if (r.statusCode >= 300) throw AuthFailure(_friendly(r.statusCode, r.body));
      u = readUser(jsonDecode(r.body) as Map);
    }
    userId = u.id;
    email = u.email ?? u.name ?? 'Signed in';
    displayName = u.name;
    avatarUrl = u.avatarUrl;
    provider = u.provider;
    _saveSession();
  }

  /// Email + password sign-in: POST /auth/v1/token?grant_type=password.
  Future<String?> signInWithPassword(String addr, String password) => _passwordFlow(addr, password, create: false);

  /// Email + password sign-up: POST /auth/v1/signup (returns a session, or a user waiting for email confirmation).
  Future<String?> signUpWithPassword(String addr, String password) => _passwordFlow(addr, password, create: true);

  Future<String?> _passwordFlow(String addr, String password, {required bool create}) async {
    if (!isEmail(addr)) return 'Enter a valid email address.';
    if (password.length < (create ? 8 : 1)) return create ? 'Use at least 8 characters for the password.' : 'Enter your password.';
    busy = true;
    notifyListeners();
    try {
      final uri = create
          ? Uri.parse('${config.url}/auth/v1/signup?redirect_to=${Uri.encodeComponent(authRedirect)}')
          : Uri.parse('${config.url}/auth/v1/token?grant_type=password');
      final r = await _http.post(uri, headers: _h(auth: false), body: jsonEncode({'email': addr.trim(), 'password': password}));
      if (r.statusCode >= 300) return authErrorText(r.body);
      final m = jsonDecode(r.body) as Map;
      if (m['access_token'] is! String) {
        _say('Check ${addr.trim()} to confirm your account, then sign in.');
        return null;
      }
      await _applySession(sessionFromTokenResponse(m));
      busy = false;
      _say('Signed in as $email', SyncState.synced);
      await sync();
      return null;
    } on Object catch (e) {
      _access = null;
      return e is AuthFailure ? e.message : friendlyAuthError('$e');
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _ensureFresh() async {
    if (_refresh == null || _expires == null || DateTime.now().isBefore(_expires!.subtract(const Duration(minutes: 2)))) return;
    final r = await _http.post(Uri.parse('${config.url}/auth/v1/token?grant_type=refresh_token'), headers: _h(auth: false), body: jsonEncode({'refresh_token': _refresh}));
    if (r.statusCode >= 300) {
      if (r.statusCode == 400 || r.statusCode == 401) {
        await signOut();
        throw StateError('Your sign-in expired. Sign in again.');
      }
      throw StateError(_friendly(r.statusCode, r.body));
    }
    final m = jsonDecode(r.body) as Map;
    _access = m['access_token'] as String?;
    _refresh = m['refresh_token'] as String? ?? _refresh;
    _expires = DateTime.now().add(Duration(seconds: (m['expires_in'] as num?)?.toInt() ?? 3600));
    _saveSession();
  }

  Future<void> signOut() async {
    if (_access != null) {
      try {
        await _http.post(Uri.parse('${config.url}/auth/v1/logout?scope=local'), headers: _h());
      } on Object {
        // Local sign-out still happens.
      }
    }
    email = userId = _access = _refresh = null;
    displayName = avatarUrl = provider = null;
    googlePending = false;
    _lastLink = null;
    _expires = null;
    _saveSession();
    _say('Signed out. Designs stay on this phone.', SyncState.local);
  }

  /// Advanced → "Use built-in server": drop the custom server and go back to Chameleon's backend.
  Future<void> useBuiltInServer() async {
    await signOut();
    _custom = null;
    engine.setPref('account:config', null);
    _say('Using the built-in Chameleon server.');
  }

  /// Local deletions waiting to be pushed (web: deletions table in IndexedDB).
  void recordDeletion(String entity, String id) {
    final list = (engine.getPref('sync:deletions') as List?)?.cast<Map>().toList() ?? <Map>[];
    list.add({'entity': entity, 'id': id, 'at': DateTime.now().toUtc().toIso8601String()});
    engine.setPref('sync:deletions', list);
  }

  Future<List<dynamic>> _get(String path) async {
    final r = await _http.get(Uri.parse('${config.url}/rest/v1/$path'), headers: _h(json: false));
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
    return jsonDecode(r.body) as List;
  }

  Future<void> _upsert(String table, Object rows, String onConflict) async {
    final r = await _http.post(Uri.parse('${config.url}/rest/v1/$table?on_conflict=$onConflict'),
        headers: {..._h(), 'Prefer': 'resolution=merge-duplicates,return=minimal'}, body: jsonEncode(rows));
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
  }

  Future<void> _delete(String path) async {
    final r = await _http.delete(Uri.parse('${config.url}/rest/v1/$path'), headers: _h());
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
  }

  /// sync.ts syncAccount: push deletions, apply remote deletions, then merge projects, templates, preferences, photos.
  Future<String?> sync() async {
    if (!signedIn) return 'Sign in to sync.';
    if (state == SyncState.syncing) return null;
    _say('Syncing…', SyncState.syncing);
    var pulled = false;
    try {
      await _ensureFresh();
      final uid = userId!;
      final pending = (engine.getPref('sync:deletions') as List?)?.cast<Map>() ?? const <Map>[];
      for (final d in pending) {
        await _upsert('deletions', {'user_id': uid, 'entity': d['entity'], 'id': d['id'], 'deleted_at': d['at']}, 'user_id,entity,id');
        final table = d['entity'] == 'project' ? 'projects' : d['entity'] == 'template' ? 'templates' : 'assets';
        await _delete('$table?id=eq.${Uri.encodeComponent('${d['id']}')}');
      }
      engine.setPref('sync:deletions', <Map>[]);
      final dels = await _get('deletions?select=entity,id,deleted_at');
      for (final d in dels.cast<Map>()) {
        final id = '${d['id']}', at = '${d['deleted_at']}';
        if (d['entity'] == 'project') {
          final local = engine.loadDesign(id);
          if (local != null && shouldApplyDeletion('${(jsonDecode(local) as Map)['updatedAt']}', at)) {
            engine.deleteDesign(id);
            pulled = true;
          }
        } else if (d['entity'] == 'template') {
          final t = engine.listTemplates().where((t) => t['id'] == id).firstOrNull;
          if (t != null && shouldApplyDeletion('${t['updatedAt']}', at)) {
            engine.deleteTemplate(id);
            pulled = true;
          }
        }
      }
      final deletedProjects = {for (final d in dels.cast<Map>()) if (d['entity'] == 'project') '${d['id']}'};
      final deletedTemplates = {for (final d in dels.cast<Map>()) if (d['entity'] == 'template') '${d['id']}'};
      final localDocs = <String, Map<String, dynamic>>{};
      for (final s in engine.listDesigns()) {
        final j = engine.loadDesign('${s['id']}');
        if (j != null) localDocs['${s['id']}'] = jsonDecode(j) as Map<String, dynamic>;
      }
      final remoteP = (await _get('projects?select=id,document,updated_at')).cast<Map>();
      final pPlan = planMerge({for (final e in localDocs.entries) e.key: '${e.value['updatedAt']}'},
          {for (final r in remoteP) if (!deletedProjects.contains('${r['id']}')) '${r['id']}': '${r['updated_at']}'});
      for (final id in pPlan.upload) {
        final doc = localDocs[id]!;
        await _upsert('projects', {'user_id': uid, 'id': id, 'document': doc, 'updated_at': doc['updatedAt']}, 'user_id,id');
      }
      for (final id in pPlan.download) {
        final row = remoteP.firstWhere((r) => r['id'] == id);
        engine.saveDesign(jsonEncode(row['document']));
        pulled = true;
      }
      final localT = {for (final t in engine.listTemplates()) '${t['id']}': t};
      final remoteT = (await _get('templates?select=id,template,updated_at')).cast<Map>();
      final tPlan = planMerge({for (final e in localT.entries) e.key: '${e.value['updatedAt']}'},
          {for (final r in remoteT) if (!deletedTemplates.contains('${r['id']}')) '${r['id']}': '${r['updated_at']}'});
      for (final id in tPlan.upload) {
        final t = localT[id]!;
        await _upsert('templates', {'user_id': uid, 'id': id, 'template': t, 'updated_at': t['updatedAt']}, 'user_id,id');
      }
      for (final id in tPlan.download) {
        engine.saveTemplate(jsonEncode(remoteT.firstWhere((r) => r['id'] == id)['template']));
        pulled = true;
      }
      final localAt = '${engine.getPref('prefs:updatedAt') ?? ''}';
      final remotePrefs = await _get('preferences?select=settings,updated_at&user_id=eq.$uid');
      final remoteAt = remotePrefs.isEmpty ? null : '${(remotePrefs.first as Map)['updated_at']}';
      if (remoteAt == null || (localAt.isNotEmpty && isNewer(localAt, remoteAt))) {
        final now = localAt.isEmpty ? DateTime.now().toUtc().toIso8601String() : localAt;
        await _upsert('preferences', {'user_id': uid, 'settings': {'lastProjectId': engine.getPref('lastProjectId')}, 'updated_at': now}, 'user_id');
        engine.setPref('prefs:updatedAt', now);
      } else if (localAt.isEmpty || isNewer(remoteAt, localAt)) {
        final s = (remotePrefs.first as Map)['settings'];
        if (s is Map && s['lastProjectId'] is String) engine.setPref('lastProjectId', s['lastProjectId']);
        engine.setPref('prefs:updatedAt', remoteAt);
      }
      final ids = <String>{};
      for (final d in [...localDocs.values, for (final r in remoteP) r['document'] as Map]) {
        final bg = (d['canvas'] as Map?)?['background'] as Map?;
        if (bg?['assetId'] is String) ids.add(bg!['assetId'] as String);
        final logo = (d['video'] as Map?)?['logoAssetId'];
        if (logo is String) ids.add(logo);
        final quote = (d['video'] as Map?)?['quoteAssetId'];
        if (quote is String) ids.add(quote);
        final cardQuote = (d['card'] as Map?)?['quoteAssetId'];
        if (cardQuote is String) ids.add(cardQuote);
      }
      final remoteA = {for (final r in (await _get('assets?select=id,content_type,created_at')).cast<Map>()) '${r['id']}': r};
      for (final id in ids) {
        final path = engine.getPref('asset:$id');
        final local = path is String && File(path).existsSync();
        if (local && !remoteA.containsKey(id)) {
          final type = path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
          if (!SyncPolicy.mayUpload(type)) continue;
          final up = await _http.post(Uri.parse('${config.url}/storage/v1/object/$assetBucket/$uid/$id'),
              headers: {..._h(json: false), 'Content-Type': type, 'x-upsert': 'true'}, body: await File(path).readAsBytes());
          if (up.statusCode >= 300) throw StateError(_friendly(up.statusCode, up.body));
          await _upsert('assets', {'user_id': uid, 'id': id, 'content_type': type, 'created_at': DateTime.now().toUtc().toIso8601String()}, 'user_id,id');
        } else if (!local && remoteA.containsKey(id)) {
          final dl = await _http.get(Uri.parse('${config.url}/storage/v1/object/authenticated/$assetBucket/$uid/$id'), headers: _h(json: false));
          if (dl.statusCode >= 300) continue;
          final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/assets')..createSync(recursive: true);
          final ext = '${remoteA[id]!['content_type']}'.contains('png') ? 'png' : 'jpg';
          final f = File('${dir.path}/$id.$ext')..writeAsBytesSync(dl.bodyBytes);
          engine.registerAsset(id, '${remoteA[id]!['content_type']}', f.path);
          engine.setPref('asset:$id', f.path);
          pulled = true;
        }
      }
      _say('Synced ${DateTime.now().toLocal().toString().substring(11, 16)}', SyncState.synced);
      if (pulled) onPulled?.call();
      return null;
    } on Object catch (e) {
      _say(e is StateError ? e.message : 'Sync failed: $e', SyncState.error);
      return message;
    }
  }
}
