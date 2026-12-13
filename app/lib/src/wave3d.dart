// v2.2.3 Wave 3D: Trash (30-day recovery), version history, pin / sort, storage manager, intro / outro stingers.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

import 'engine/engine.dart';

/// Writes [json] to [f] atomically (temp file + rename). Never throws.
void _atomicWrite(File f, String json) {
  try {
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    tmp.writeAsStringSync(json, flush: true);
    tmp.renameSync(f.path);
  } on Object {
    try {
      f.writeAsStringSync(json, flush: true);
    } on Object {
      // storage unavailable
    }
  }
}

Object? _readJson(File f) {
  try {
    return f.existsSync() ? jsonDecode(f.readAsStringSync()) : null;
  } on Object {
    return null;
  }
}

String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');

void _rm(FileSystemEntity? e) {
  try {
    if (e != null && e.existsSync()) e.deleteSync(recursive: true);
  } on Object {
    // ignore
  }
}

/// Folder the Wave 3D stores live in (app documents by default; tests set [debugRoot]).
class Wave3dDirs {
  Wave3dDirs._();
  static Directory? debugRoot;
  static Directory? _docs;
  static Future<Directory?> docs() async {
    if (debugRoot != null) return debugRoot;
    if (_docs != null) return _docs;
    try {
      return _docs = await getApplicationDocumentsDirectory();
    } on Object {
      return null;
    }
  }
}

// ------------------------------------------------------------------------------------------------ Trash
const trashRetention = Duration(days: 30);

class TrashItem {
  TrashItem({required this.kind, required this.id, required this.name, required this.deletedAtMs, required this.data, this.prefs = const {}, this.tweet, this.subtitle = ''});

  /// 'project' or 'template'.
  final String kind;
  final String id;
  final String name;
  final String subtitle;
  final int deletedAtMs;

  /// The full project document / template JSON.
  final Map<String, dynamic> data;

  /// Per-project prefs (clip, poster, ...) put back on restore.
  final Map<String, Object?> prefs;

  /// Saved tweet sidecar JSON (Edit Tweet), if any.
  final Object? tweet;

  String get key => '${kind}_${_safe(id)}';

  int daysLeft(int nowMs) {
    final left = deletedAtMs + trashRetention.inMilliseconds - nowMs;
    return left <= 0 ? 0 : (left / Duration.millisecondsPerDay).ceil();
  }

  Map<String, Object?> toJson() => {'version': 1, 'kind': kind, 'id': id, 'name': name, 'subtitle': subtitle, 'deletedAtMs': deletedAtMs, 'data': data, 'prefs': prefs, 'tweet': tweet};

  static TrashItem? fromJson(Object? m) {
    if (m is! Map || m['id'] is! String || m['data'] is! Map) return null;
    return TrashItem(
      kind: m['kind'] == 'template' ? 'template' : 'project',
      id: m['id'] as String,
      name: '${m['name'] ?? ''}',
      subtitle: '${m['subtitle'] ?? ''}',
      deletedAtMs: m['deletedAtMs'] is int ? m['deletedAtMs'] as int : 0,
      data: Map<String, dynamic>.from(m['data'] as Map),
      prefs: m['prefs'] is Map ? Map<String, Object?>.from(m['prefs'] as Map) : const {},
      tweet: m['tweet'],
    );
  }
}

/// On-device Trash: one JSON file per deleted project / template in 'docs/trash/'. Items older than 30 days are purged by [list].
class TrashStore {
  TrashStore({Directory? directory}) : _dir = directory;
  Directory? _dir;
  Directory? get directory => _dir;

  Future<void> init() async {
    if (_dir != null) return;
    final d = await Wave3dDirs.docs();
    if (d != null) _dir = Directory('${d.path}/trash');
  }

  File? _file(String key) => _dir == null ? null : File('${_dir!.path}/$key.json');

  void put(TrashItem item) {
    final f = _file(item.key);
    if (f != null) _atomicWrite(f, jsonEncode(item.toJson()));
  }

  /// Newest first. Purges items past [trashRetention] (relative to [nowMs]).
  List<TrashItem> list({int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final d = _dir;
    if (d == null || !d.existsSync()) return [];
    final out = <TrashItem>[];
    for (final e in d.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
      final it = TrashItem.fromJson(_readJson(e));
      if (it == null) continue;
      if (now - it.deletedAtMs >= trashRetention.inMilliseconds) {
        _rm(e);
        continue;
      }
      out.add(it);
    }
    out.sort((a, b) => b.deletedAtMs.compareTo(a.deletedAtMs));
    return out;
  }

  /// Removes and returns the item [key] (Restore).
  TrashItem? take(String key) {
    final f = _file(key);
    if (f == null) return null;
    final it = TrashItem.fromJson(_readJson(f));
    _rm(f);
    return it;
  }

  void remove(String key) => _rm(_file(key));
  void empty() => _rm(_dir);
}

// ------------------------------------------------------------------------------------------------ Version history
class VersionSnapshot {
  VersionSnapshot({required this.id, required this.label, required this.createdAtMs, required this.document, this.tweet});
  final String id;
  final String label;
  final int createdAtMs;
  final Map<String, dynamic> document;
  final Object? tweet;
  Map<String, Object?> toJson() => {'id': id, 'label': label, 'createdAtMs': createdAtMs, 'document': document, 'tweet': tweet};
  static VersionSnapshot? fromJson(Object? m) {
    if (m is! Map || m['id'] is! String || m['document'] is! Map) return null;
    return VersionSnapshot(
        id: m['id'] as String,
        label: '${m['label'] ?? ''}',
        createdAtMs: m['createdAtMs'] is int ? m['createdAtMs'] as int : 0,
        document: Map<String, dynamic>.from(m['document'] as Map),
        tweet: m['tweet']);
  }
}

/// Per-project named restore points: 'docs/versions/PROJECT_ID.json' (atomic), newest first, at most [maxSnapshots].
class VersionHistoryStore {
  VersionHistoryStore({Directory? directory}) : _dir = directory;
  static const maxSnapshots = 30;
  Directory? _dir;
  Directory? get directory => _dir;

  Future<void> init() async {
    if (_dir != null) return;
    final d = await Wave3dDirs.docs();
    if (d != null) _dir = Directory('${d.path}/versions');
  }

  File? _file(String projectId) => _dir == null || projectId.isEmpty ? null : File('${_dir!.path}/${_safe(projectId)}.json');

  List<VersionSnapshot> list(String projectId) {
    final f = _file(projectId);
    final j = f == null ? null : _readJson(f);
    final raw = j is Map && j['snapshots'] is List ? j['snapshots'] as List : const [];
    final out = <VersionSnapshot>[];
    for (final e in raw) {
      final s = VersionSnapshot.fromJson(e);
      if (s != null) out.add(s);
    }
    out.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return out;
  }

  void _write(String projectId, List<VersionSnapshot> all) {
    final f = _file(projectId);
    if (f == null) return;
    if (all.isEmpty) return _rm(f);
    _atomicWrite(f, jsonEncode({'version': 1, 'projectId': projectId, 'snapshots': [for (final s in all) s.toJson()]}));
  }

  /// Default label: "Draft N".
  String nextLabel(String projectId) => 'Draft ${list(projectId).length + 1}';

  VersionSnapshot save(String projectId, Map<String, dynamic> document, {String? label, Object? tweet, int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final l0 = (label ?? '').trim();
    final l = l0.isEmpty ? nextLabel(projectId) : l0;
    final s = VersionSnapshot(
        id: 'v_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
        label: l.length > 60 ? l.substring(0, 60) : l,
        createdAtMs: now,
        document: Map<String, dynamic>.from(jsonDecode(jsonEncode(document)) as Map),
        tweet: tweet);
    _write(projectId, [s, ...list(projectId)].take(maxSnapshots).toList());
    return s;
  }

  void delete(String projectId, String snapshotId) => _write(projectId, list(projectId).where((s) => s.id != snapshotId).toList());
  void deleteAll(String projectId) => _write(projectId, const []);
  void clear() => _rm(_dir);
}

/// Restores [snap] into the open [ss] as ONE undo step (every top-level field except the project id / timestamps).
bool restoreSnapshotInto(EditorSession ss, VersionSnapshot snap) {
  final doc = snap.document;
  final cur = ss.document;
  var ok = true;
  ss.beginGroup();
  try {
    for (final k in doc.keys) {
      if (k == 'id' || k == 'createdAt' || k == 'updatedAt' || k == 'schemaVersion') continue;
      if (jsonEncode(cur[k]) == jsonEncode(doc[k])) continue;
      if (!ss.set('/$k', doc[k])) ok = false;
    }
  } finally {
    ss.endGroup();
  }
  return ok;
}

// ------------------------------------------------------------------------------------------------ Pin & sort
enum ItemSort {
  newest('Newest'),
  name('Name (A–Z)'),
  type('Type');

  const ItemSort(this.label);
  final String label;
  static ItemSort fromName(Object? n) => values.where((v) => v.name == n).firstOrNull ?? newest;
}

/// Pins and sort choices, kept in the core store's prefs ('pins:project', 'pins:template', 'sort:project', 'sort:template').
class PinPrefs {
  PinPrefs(this.engine);
  final ChameleonEngine engine;
  Set<String> pinned(String kind) {
    final v = engine.getPref('pins:$kind');
    return v is List ? v.whereType<String>().toSet() : <String>{};
  }

  bool isPinned(String kind, String id) => pinned(kind).contains(id);

  /// Returns the new state (true = pinned).
  bool toggle(String kind, String id) {
    final p = pinned(kind);
    final on = !p.remove(id);
    if (on) p.add(id);
    engine.setPref('pins:$kind', p.toList()..sort());
    return on;
  }

  void unpin(String kind, String id) {
    final p = pinned(kind);
    if (p.remove(id)) engine.setPref('pins:$kind', p.toList()..sort());
  }

  ItemSort sort(String kind) => ItemSort.fromName(engine.getPref('sort:$kind'));
  void setSort(String kind, ItemSort s) => engine.setPref('sort:$kind', s.name);
}

int _typeRank(Map<String, dynamic> m) {
  final doc = m['document'];
  final k = '${m['kind'] ?? (doc is Map ? doc['kind'] : '')}';
  return k == 'photo-graphic' ? 0 : k == 'video' ? 1 : 2;
}

String _stamp(Map<String, dynamic> m) => '${m['updatedAt'] ?? m['createdAt'] ?? ''}';

/// Pinned first, then [sort]: Newest (updatedAt desc), Name (A–Z), Type (Photo, Video, Card; newest inside each).
List<Map<String, dynamic>> sortItems(Iterable<Map<String, dynamic>> items, ItemSort sort, Set<String> pinned) {
  final list = items.toList();
  int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
    final pa = pinned.contains('${a['id']}') ? 0 : 1, pb = pinned.contains('${b['id']}') ? 0 : 1;
    if (pa != pb) return pa - pb;
    if (sort == ItemSort.name) {
      final c = '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
      if (c != 0) return c;
    } else if (sort == ItemSort.type) {
      final c = _typeRank(a) - _typeRank(b);
      if (c != 0) return c;
    }
    return _stamp(b).compareTo(_stamp(a));
  }

  list.sort(cmp);
  return list;
}

// ------------------------------------------------------------------------------------------------ Storage manager
enum StorageCategory {
  projects('Projects & Templates'),
  media('Imported Media'),
  caches('Caches & Temp Files'),
  whisper('Whisper Speech Models');

  const StorageCategory(this.label);
  final String label;
}

/// The app's on-device folders: [docs] = app documents (app_flutter), [support] = Android filesDir, [temp] = cacheDir.
class StorageRoots {
  const StorageRoots({this.docs, this.support, this.temp});
  final Directory? docs, support, temp;
  static Future<StorageRoots> resolve() async {
    Future<Directory?> t(Future<Directory> Function() f) async {
      try {
        return await f();
      } on Object {
        return null;
      }
    }

    final dbg = Wave3dDirs.debugRoot;
    if (dbg != null) return StorageRoots(docs: dbg, support: Directory('${dbg.path}/_files'), temp: Directory('${dbg.path}/_cache'));
    return StorageRoots(docs: await t(getApplicationDocumentsDirectory), support: await t(getApplicationSupportDirectory), temp: await t(getTemporaryDirectory));
  }
}

class StorageReport {
  StorageReport(this.bytes, this.files);
  final Map<StorageCategory, int> bytes;
  final Map<StorageCategory, int> files;
  int get total => bytes.values.fold(0, (a, b) => a + b);
}

String formatBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Dart-owned media folders under docs (the only ones [StorageManager.cleanOrphans] touches) and native media folders under filesDir.
const mediaDocFolders = ['assets', 'x_videos', 'x_tweets/media'];
const mediaSupportFolders = ['clips', 'audio', 'voiceovers', 'custom-fonts'];

class StorageManager {
  StorageManager(this.roots);
  final StorageRoots roots;

  static List<File> _files(Directory? d) {
    if (d == null || !d.existsSync()) return const [];
    try {
      return d.listSync(recursive: true, followLinks: false).whereType<File>().toList();
    } on Object {
      return const [];
    }
  }

  static int _len(File f) {
    try {
      return f.lengthSync();
    } on Object {
      return 0;
    }
  }

  StorageCategory? categoryOf(String path) {
    final docs = roots.docs?.path, sup = roots.support?.path, tmp = roots.temp?.path;
    bool under(String? root, String sub) => root != null && path.startsWith('$root/$sub/');
    if (tmp != null && path.startsWith('$tmp/')) return StorageCategory.caches;
    if (under(sup, 'whisper-models')) return StorageCategory.whisper;
    for (final m in mediaDocFolders) {
      if (under(docs, m)) return StorageCategory.media;
    }
    for (final m in mediaSupportFolders) {
      if (under(sup, m)) return StorageCategory.media;
    }
    if (sup != null && path.startsWith('$sup/')) return StorageCategory.caches;
    if (docs != null && path.startsWith('$docs/')) return StorageCategory.projects;
    return null;
  }

  StorageReport scan() {
    final bytes = {for (final c in StorageCategory.values) c: 0}, files = {for (final c in StorageCategory.values) c: 0};
    final seen = <String>{};
    for (final root in [roots.docs, roots.support, roots.temp]) {
      for (final f in _files(root)) {
        if (!seen.add(f.path)) continue;
        final c = categoryOf(f.path);
        if (c == null) continue;
        bytes[c] = bytes[c]! + _len(f);
        files[c] = files[c]! + 1;
      }
    }
    return StorageReport(bytes, files);
  }

  /// Deletes temp / cache files older than [minAge] (an export in progress is newer). Returns the bytes reclaimed.
  int clearCaches({Duration minAge = const Duration(minutes: 2), DateTime? now}) {
    final t = now ?? DateTime.now();
    var freed = 0;
    for (final f in _files(roots.temp)) {
      try {
        if (t.difference(f.lastModifiedSync()) < minAge) continue;
        final n = _len(f);
        f.deleteSync();
        freed += n;
      } on Object {
        // in use
      }
    }
    return freed;
  }

  /// Deletes files in the Dart-owned media folders that no live / trashed project, template, snapshot or saved tweet references.
  /// A file counts as referenced when its full path or file name appears in [references]. Files newer than [minAge] are kept.
  int cleanOrphans(String references, {Duration minAge = const Duration(minutes: 10), DateTime? now}) {
    final t = now ?? DateTime.now();
    final docs = roots.docs;
    if (docs == null) return 0;
    var freed = 0;
    for (final m in mediaDocFolders) {
      for (final f in _files(Directory('${docs.path}/$m'))) {
        final name = f.uri.pathSegments.isEmpty ? f.path : f.uri.pathSegments.last;
        if (references.contains(f.path) || references.contains(name)) continue;
        try {
          if (t.difference(f.lastModifiedSync()) < minAge) continue;
          final n = _len(f);
          f.deleteSync();
          freed += n;
        } on Object {
          // ignore
        }
      }
    }
    return freed;
  }
}

/// Every string a live or trashed project / template / snapshot / saved tweet holds, with asset ids resolved to their file paths
/// through the core prefs ('asset:ID') and per-project prefs ([projectPrefKeys], e.g. clip / poster).
String referenceCorpus(ChameleonEngine engine, {TrashStore? trash, VersionHistoryStore? versions, Directory? tweetsDir, Iterable<String> projectPrefKeys = const []}) {
  final strings = <String>{};
  void walk(Object? v) {
    if (v is String) {
      strings.add(v);
    } else if (v is Map) {
      v.values.forEach(walk);
    } else if (v is List) {
      v.forEach(walk);
    }
  }

  final ids = <String>[];
  for (final d in engine.listDesigns()) {
    final id = '${d['id']}';
    ids.add(id);
    final j = engine.loadDesign(id);
    if (j == null) continue;
    try {
      walk(jsonDecode(j));
    } on Object {
      strings.add(j);
    }
  }
  engine.listTemplates().forEach(walk);
  for (final it in trash?.list() ?? const <TrashItem>[]) {
    walk(it.toJson());
    ids.add(it.id);
  }
  for (final d in [versions?.directory, tweetsDir]) {
    if (d == null || !d.existsSync()) continue;
    for (final f in d.listSync().whereType<File>()) {
      walk(_readJson(f));
    }
  }
  for (final id in ids) {
    for (final k in projectPrefKeys) {
      walk(engine.getPref('$k:$id'));
    }
  }
  for (final s in strings.toList()) {
    if (s.isNotEmpty && s.length < 120 && !s.contains('/')) walk(engine.getPref('asset:$s'));
  }
  return strings.join('\n');
}

// ------------------------------------------------------------------------------------------------ Stingers
/// Intro / outro stinger settings of a project (pref 'stinger:PROJECT_ID'). Default OFF: exports stay identical.
class StingerConfig {
  const StingerConfig({this.intro = false, this.outro = false, this.seconds = 1.5, this.title = '', this.tagline = ''});
  static const durations = [1.5, 2.0];
  final bool intro, outro;
  final double seconds;

  /// Brand name override (empty = the project's brand / masthead).
  final String title;

  /// Line under the brand (empty = "Follow @handle" from the project's socials / credit, else none).
  final String tagline;
  bool get enabled => intro || outro;

  StingerConfig copyWith({bool? intro, bool? outro, double? seconds, String? title, String? tagline}) =>
      StingerConfig(intro: intro ?? this.intro, outro: outro ?? this.outro, seconds: seconds ?? this.seconds, title: title ?? this.title, tagline: tagline ?? this.tagline);

  Map<String, Object?> toJson() => {'intro': intro, 'outro': outro, 'seconds': seconds, 'title': title, 'tagline': tagline};
  static StingerConfig fromJson(Object? m) {
    if (m is! Map) return const StingerConfig();
    final s = m['seconds'] is num ? (m['seconds'] as num).toDouble() : 1.5;
    return StingerConfig(
      intro: m['intro'] == true,
      outro: m['outro'] == true,
      seconds: s.clamp(1.0, 3.0).toDouble(),
      title: m['title'] is String ? m['title'] as String : '',
      tagline: m['tagline'] is String ? m['tagline'] as String : '',
    );
  }

  static StingerConfig of(ChameleonEngine e, String projectId) => fromJson(e.getPref('stinger:$projectId'));
  void save(ChameleonEngine e, String projectId) => e.setPref('stinger:$projectId', toJson());
}

/// Brand title / line / accent / logo asset of [doc] for its stinger.
({String title, String subtitle, String accent, String? logoAssetId}) stingerBrand(Map<String, dynamic> doc, StingerConfig c) {
  var title = c.title.trim();
  var accent = '#0750ad';
  for (final b in (doc['blocks'] as List? ?? const [])) {
    if (b is Map && b['role'] == 'masthead') {
      if (title.isEmpty) title = '${b['text'] ?? ''}'.trim();
      final f = '${b['fill'] ?? ''}';
      if (f.startsWith('#')) accent = f;
    }
  }
  final v = doc['video'];
  if (title.isEmpty && v is Map && v['brandName'] is String) title = (v['brandName'] as String).trim();
  if (title.isEmpty) title = 'Chameleon';
  var sub = c.tagline.trim();
  if (sub.isEmpty) {
    String? handle;
    final socials = (v is Map ? v['socials'] : null) ?? doc['socials'];
    if (socials is List) {
      for (final s in socials) {
        if (s is Map && s['handle'] is String && (s['handle'] as String).trim().isNotEmpty) {
          handle = (s['handle'] as String).trim();
          break;
        }
      }
    }
    final cr = doc['credit'];
    if (handle == null && cr is Map && cr['handle'] is String && (cr['handle'] as String).trim().isNotEmpty) handle = (cr['handle'] as String).trim();
    if (handle != null) sub = 'Follow ${handle.startsWith('@') ? handle : '@$handle'}';
  }
  final logo = v is Map && v['logoAssetId'] is String ? v['logoAssetId'] as String : null;
  return (title: title, subtitle: sub, accent: accent, logoAssetId: logo);
}

/// Native C++ stinger PNG (opts: width, height, kind, title, subtitle, accent, logoPath). Returns null on success, else a reason.
Future<String?> renderStingerPng(Map<String, Object?> opts, String path) async {
  final j = jsonEncode(opts);
  final rc = await Isolate.run(() => _stingerInIsolate(j, path));
  return rc == 0 ? null : 'Stinger render failed (code $rc)';
}

int _stingerInIsolate(String opts, String path) {
  final f = openCoreLibrary().lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Utf8>, Pointer<Utf8>)>('cc_render_stinger_png');
  final a = opts.toNativeUtf8(), p = path.toNativeUtf8();
  try {
    return f(a, p);
  } finally {
    malloc.free(a);
    malloc.free(p);
  }
}

/// Renders the enabled stinger cards for a [width] x [height] export into [dir] and returns the channel payload
/// ({introPath, introMs, outroPath, outroMs}); empty when both are off.
Future<Map<String, Object?>> stingerExportArgs(StingerConfig c, Map<String, dynamic> doc, {required int width, required int height, required String dir, String? logoPath}) async {
  if (!c.enabled) return const {};
  final brand = stingerBrand(doc, c);
  final ms = (c.seconds * 1000).round();
  final out = <String, Object?>{};
  for (final kind in [if (c.intro) 'intro', if (c.outro) 'outro']) {
    final p = '$dir/stinger_${kind}_${DateTime.now().microsecondsSinceEpoch}.png';
    final err = await renderStingerPng({'width': width, 'height': height, 'kind': kind, 'title': brand.title, 'subtitle': brand.subtitle, 'accent': brand.accent, if (logoPath != null) 'logoPath': logoPath}, p);
    if (err != null) throw StateError(err);
    out['${kind}Path'] = p;
    out['${kind}Ms'] = ms;
  }
  return out;
}
