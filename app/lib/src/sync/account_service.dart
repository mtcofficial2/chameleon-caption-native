import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../engine/engine.dart';
import '../media.dart';
import 'sync_copy.dart';

/// Native port of caption-maker's src/lib/account (account.svelte.ts, sync.ts, merge.ts, config.ts).
/// Talks to the user's own Supabase project over plain HTTPS (GoTrue + PostgREST + Storage). No WebView:
/// magic links and Google sign-in open in the system browser and come back through chameleon://auth/callback.
const authRedirect = 'chameleon://auth/callback';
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
  AccountConfig? config;
  String? email, userId, _access, _refresh;
  DateTime? _expires;
  SyncState state = SyncState.local;
  String message = '';
  bool busy = false;
  /// Called after a sync pulled changes so the app can refresh lists.
  VoidCallback? onPulled;

  bool get signedIn => email != null && _access != null;

  void _load() {
    final c = engine.getPref('account:config');
    if (c is Map && c['url'] is String && c['anonKey'] is String) config = AccountConfig(c['url'] as String, c['anonKey'] as String);
    final s = engine.getPref('account:session');
    if (s is Map) {
      email = s['email'] as String?;
      userId = s['userId'] as String?;
      _access = s['access'] as String?;
      _refresh = s['refresh'] as String?;
      _expires = DateTime.tryParse('${s['expires']}');
    }
    if (signedIn) state = SyncState.synced;
  }

  void _saveSession() => engine.setPref('account:session', email == null ? null : {'email': email, 'userId': userId, 'access': _access, 'refresh': _refresh, 'expires': _expires?.toIso8601String()});

  void _say(String m, [SyncState? s]) {
    message = m;
    if (s != null) state = s;
    notifyListeners();
  }

  Map<String, String> _h({bool auth = true, bool json = true}) => {
        'apikey': config!.anonKey,
        'Authorization': 'Bearer ${auth && _access != null ? _access : config!.anonKey}',
        if (json) 'Content-Type': 'application/json',
      };

  String _friendly(int code, String body) {
    final t = body.toLowerCase();
    if (t.contains('rate limit') || code == 429) return 'Too many sign-in emails. Wait a minute and try again.';
    if (t.contains('invalid api key') || t.contains('jwt')) return 'The project URL or public key was rejected.';
    if (t.contains('provider is not enabled')) return 'Google sign-in is not enabled in this Supabase project.';
    return 'The account could not be reached ($code). Check the project URL and public key.';
  }

  /// Account.svelte "Save project".
  String? connect(String url, String anonKey) {
    final p = parseAccountConfig(url, anonKey);
    if (p.error != null) return p.error;
    config = p.config;
    engine.setPref('account:config', {'url': config!.url, 'anonKey': config!.anonKey});
    _say('Project saved. Sign in to sync.');
    return null;
  }

  Future<String?> sendMagicLink(String addr) async {
    if (config == null) return 'Add your Supabase project first.';
    if (!isEmail(addr)) return 'Enter a valid email address.';
    busy = true;
    notifyListeners();
    try {
      final r = await _http.post(Uri.parse('${config!.url}/auth/v1/otp?redirect_to=${Uri.encodeComponent(authRedirect)}'),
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

  Future<String?> signInWithGoogle() async {
    if (config == null) return 'Add your Supabase project first.';
    final url = '${config!.url}/auth/v1/authorize?provider=google&redirect_to=${Uri.encodeComponent(authRedirect)}';
    await MediaService.openUrl(url);
    _say('Finish signing in with Google in the browser.');
    return null;
  }

  /// auth.ts completeAuthLink: chameleon://auth/callback#access_token=...&refresh_token=...&expires_in=...
  Future<bool> handleAuthUrl(String link) async {
    if (config == null) return false;
    final u = Uri.parse(link);
    final q = <String, String>{...u.queryParameters};
    if (u.fragment.isNotEmpty) q.addAll(Uri.splitQueryString(u.fragment));
    if (q['error_description'] != null) {
      _say(q['error_description']!.replaceAll('+', ' '), SyncState.error);
      return false;
    }
    final access = q['access_token'];
    if (access == null) return false;
    _access = access;
    _refresh = q['refresh_token'];
    _expires = DateTime.now().add(Duration(seconds: int.tryParse(q['expires_in'] ?? '') ?? 3600));
    final r = await _http.get(Uri.parse('${config!.url}/auth/v1/user'), headers: _h(json: false));
    if (r.statusCode >= 300) {
      _access = null;
      _say(_friendly(r.statusCode, r.body), SyncState.error);
      return false;
    }
    final user = jsonDecode(r.body) as Map;
    email = user['email'] as String?;
    userId = user['id'] as String?;
    _saveSession();
    _say('Signed in as $email', SyncState.synced);
    await sync();
    return true;
  }

  Future<void> _ensureFresh() async {
    if (_refresh == null || _expires == null || DateTime.now().isBefore(_expires!.subtract(const Duration(minutes: 2)))) return;
    final r = await _http.post(Uri.parse('${config!.url}/auth/v1/token?grant_type=refresh_token'), headers: _h(auth: false), body: jsonEncode({'refresh_token': _refresh}));
    if (r.statusCode >= 300) throw StateError('Your sign-in expired. Sign in again.');
    final m = jsonDecode(r.body) as Map;
    _access = m['access_token'] as String?;
    _refresh = m['refresh_token'] as String? ?? _refresh;
    _expires = DateTime.now().add(Duration(seconds: (m['expires_in'] as num?)?.toInt() ?? 3600));
    _saveSession();
  }

  Future<void> signOut() async {
    if (config != null && _access != null) {
      try {
        await _http.post(Uri.parse('${config!.url}/auth/v1/logout?scope=local'), headers: _h());
      } on Object {
        // Local sign-out still happens.
      }
    }
    email = userId = _access = _refresh = null;
    _expires = null;
    _saveSession();
    _say('Signed out. Designs stay on this phone.', SyncState.local);
  }

  Future<void> changeProject() async {
    await signOut();
    config = null;
    engine.setPref('account:config', null);
    _say('Add a different Supabase project.');
  }

  /// Local deletions waiting to be pushed (web: deletions table in IndexedDB).
  void recordDeletion(String entity, String id) {
    final list = (engine.getPref('sync:deletions') as List?)?.cast<Map>().toList() ?? <Map>[];
    list.add({'entity': entity, 'id': id, 'at': DateTime.now().toUtc().toIso8601String()});
    engine.setPref('sync:deletions', list);
  }

  Future<List<dynamic>> _get(String path) async {
    final r = await _http.get(Uri.parse('${config!.url}/rest/v1/$path'), headers: _h(json: false));
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
    return jsonDecode(r.body) as List;
  }

  Future<void> _upsert(String table, Object rows, String onConflict) async {
    final r = await _http.post(Uri.parse('${config!.url}/rest/v1/$table?on_conflict=$onConflict'),
        headers: {..._h(), 'Prefer': 'resolution=merge-duplicates,return=minimal'}, body: jsonEncode(rows));
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
  }

  Future<void> _delete(String path) async {
    final r = await _http.delete(Uri.parse('${config!.url}/rest/v1/$path'), headers: _h());
    if (r.statusCode >= 300) throw StateError(_friendly(r.statusCode, r.body));
  }

  /// sync.ts syncAccount: push deletions, apply remote deletions, then merge projects, templates, preferences, photos.
  Future<String?> sync() async {
    if (config == null || !signedIn) return 'Sign in to sync.';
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
      }
      final remoteA = {for (final r in (await _get('assets?select=id,content_type,created_at')).cast<Map>()) '${r['id']}': r};
      for (final id in ids) {
        final path = engine.getPref('asset:$id');
        final local = path is String && File(path).existsSync();
        if (local && !remoteA.containsKey(id)) {
          final type = path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
          if (!SyncPolicy.mayUpload(type)) continue;
          final up = await _http.post(Uri.parse('${config!.url}/storage/v1/object/$assetBucket/$uid/$id'),
              headers: {..._h(json: false), 'Content-Type': type, 'x-upsert': 'true'}, body: await File(path).readAsBytes());
          if (up.statusCode >= 300) throw StateError(_friendly(up.statusCode, up.body));
          await _upsert('assets', {'user_id': uid, 'id': id, 'content_type': type, 'created_at': DateTime.now().toUtc().toIso8601String()}, 'user_id,id');
        } else if (!local && remoteA.containsKey(id)) {
          final dl = await _http.get(Uri.parse('${config!.url}/storage/v1/object/authenticated/$assetBucket/$uid/$id'), headers: _h(json: false));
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
