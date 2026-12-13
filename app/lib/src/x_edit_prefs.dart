import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'x_blog.dart';
import 'x_quote.dart';

/// v2.1.8: the user's X / Tweet edit settings, remembered across posts and app restarts.
///
/// Holds ONLY styling / layout / toggle settings: the full [TweetStyle], the Dark / Light switch, the preferred card mode for tweets
/// with photos and the "Keep Tweet header & traffic bar" toggle. Never per-tweet content (link, text, author, photos or counts).
class XEditPrefs {
  const XEditPrefs({this.style = const TweetStyle(), this.dark = true, this.preferredMode, this.keepBar = false});

  /// Factory defaults (what the X editor looked like before anything was changed).
  static const defaults = XEditPrefs();

  final TweetStyle style;

  /// Dark / Light switch (used when the theme is Auto).
  final bool dark;

  /// Mode preferred for a tweet with photos. null = never chosen (Photo Card when the project allows it).
  final XCardMode? preferredMode;

  /// "Keep Tweet header & traffic bar" in Photo Card mode.
  final bool keepBar;

  XEditPrefs copyWith({TweetStyle? style, bool? dark, XCardMode? preferredMode, bool clearMode = false, bool? keepBar}) => XEditPrefs(
        style: style ?? this.style,
        dark: dark ?? this.dark,
        preferredMode: clearMode ? null : (preferredMode ?? this.preferredMode),
        keepBar: keepBar ?? this.keepBar,
      );

  Map<String, Object?> toJson() => {'version': 1, 'style': style.toJson(), 'dark': dark, 'preferredMode': preferredMode?.name, 'keepBar': keepBar};

  /// Lenient: missing / unknown fields fall back to the factory defaults.
  static XEditPrefs fromJson(Object? m) {
    if (m is! Map) return defaults;
    return XEditPrefs(
      style: TweetStyle.fromJson(m['style']),
      dark: m['dark'] is bool ? m['dark'] as bool : true,
      preferredMode: XCardMode.values.where((e) => e.name == m['preferredMode']).firstOrNull,
      keepBar: m['keepBar'] == true,
    );
  }

  bool sameAs(XEditPrefs o) => jsonEncode(toJson()) == jsonEncode(o.toJson());
}

/// Disk storage for [XEditPrefs]: one small JSON file in the app's documents folder, written atomically (temp file + rename).
class XEditPrefsStore {
  XEditPrefsStore._();

  static const fileName = 'x_edit_prefs.json';

  /// Test seam: folder used instead of the app documents folder.
  static Directory? debugDirectory;

  /// Last known prefs (so a screen can apply them synchronously after the first load).
  static XEditPrefs? cached;

  /// Resolved documents folder (path_provider is async once; every read / write after that is synchronous).
  static Directory? _docsDir;

  static Future<Directory?> _dir() async {
    if (debugDirectory != null) return debugDirectory;
    if (_docsDir != null) return _docsDir;
    try {
      return _docsDir = await getApplicationDocumentsDirectory();
    } on Object {
      return null;
    }
  }

  static File? _fileIn(Directory? d) => d == null ? null : File('${d.path}/$fileName');

  static XEditPrefs _readSync(Directory? d) {
    try {
      final f = _fileIn(d);
      if (f == null || !f.existsSync()) return cached = XEditPrefs.defaults;
      return cached = XEditPrefs.fromJson(jsonDecode(f.readAsStringSync()));
    } on Object {
      return cached = XEditPrefs.defaults;
    }
  }

  /// Loads the saved prefs; a missing, unreadable or corrupt file gives the factory defaults. Never throws.
  /// Once the folder is known the read is synchronous, so it completes even inside widget-test fake async.
  static Future<XEditPrefs> load() {
    final known = debugDirectory ?? _docsDir;
    if (known != null) return Future<XEditPrefs>.value(_readSync(known));
    return _dir().then(_readSync);
  }

  static void _writeSync(Directory? d, XEditPrefs p) {
    try {
      final f = _fileIn(d);
      if (f == null) return;
      f.parent.createSync(recursive: true);
      final json = jsonEncode(p.toJson());
      final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
      tmp.writeAsStringSync(json, flush: true);
      try {
        tmp.renameSync(f.path);
      } on Object {
        f.writeAsStringSync(json, flush: true);
        try {
          tmp.deleteSync();
        } on Object {
          // ignore
        }
      }
    } on Object {
      // storage unavailable
    }
  }

  /// Saves [p] atomically (temp file + rename). Synchronous once the folder is known, so writes stay ordered and never hang in tests.
  static Future<void> save(XEditPrefs p) {
    cached = p;
    final known = debugDirectory ?? _docsDir;
    if (known != null) {
      _writeSync(known, p);
      return Future<void>.value();
    }
    return _dir().then((d) => _writeSync(d, cached ?? p));
  }

  /// Back to factory defaults (and saves that).
  static Future<void> reset() => save(XEditPrefs.defaults);
}
