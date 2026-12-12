import 'dart:convert';

import 'package:http/http.dart' as http;

import 'sync_copy.dart';

/// Optional account sync against the existing Supabase schema (static/account-schema.sql):
/// projects, templates, assets (photos only), deletions, preferences.
/// Native HTTP only; no WebView. Video clips are never uploaded.
class SupabaseSync {
  SupabaseSync({required this.url, required this.anonKey, http.Client? client}) : _http = client ?? http.Client();
  final String url;
  final String anonKey;
  final http.Client _http;
  String? accessToken;
  String? userId;

  bool get signedIn => accessToken != null;

  Map<String, String> get _headers => {
        'apikey': anonKey,
        'Authorization': 'Bearer ${accessToken ?? anonKey}',
        'Content-Type': 'application/json',
        'Prefer': 'resolution=merge-duplicates',
      };

  /// Email magic link; the link returns to the app through the chameleon:// deep link.
  Future<void> sendMagicLink(String email) async {
    final r = await _http.post(Uri.parse('$url/auth/v1/otp'), headers: _headers, body: jsonEncode({'email': email, 'create_user': true}));
    if (r.statusCode >= 300) throw Exception('Sign-in link failed (${r.statusCode})');
  }

  Future<void> pushProject(String id, Map<String, dynamic> document) =>
      _upsert('projects', {'user_id': userId, 'id': id, 'document': document, 'updated_at': document['updatedAt']});
  Future<void> pushTemplate(String id, Map<String, dynamic> template) =>
      _upsert('templates', {'user_id': userId, 'id': id, 'template': template, 'updated_at': template['updatedAt']});

  Future<void> pushAsset(String id, String contentType, String createdAt) async {
    if (!SyncPolicy.mayUpload(contentType)) return; // video clips stay on the phone
    await _upsert('assets', {'user_id': userId, 'id': id, 'content_type': contentType, 'created_at': createdAt});
  }

  Future<void> _upsert(String table, Map<String, dynamic> row) async {
    if (!signedIn) return;
    final r = await _http.post(Uri.parse('$url/rest/v1/$table'), headers: _headers, body: jsonEncode(row));
    if (r.statusCode >= 300) throw Exception('Sync $table failed (${r.statusCode})');
  }
}
