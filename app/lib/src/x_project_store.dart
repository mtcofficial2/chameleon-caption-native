import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'x_blog.dart';
import 'x_quote.dart';

/// v2.1.10: the full, editable state of a tweet project (everything the X / Tweet editor shows), so **Edit Tweet** can reopen it with no
/// link re-paste, even after the app restarts. Stored beside the project in the app data folder (never inside the C++ document, so the
/// document schema is unchanged); see [XProjectStore].
class XTweetSnapshot {
  const XTweetSnapshot({
    this.url = '',
    this.postId = '',
    this.name = '',
    this.handle = '',
    this.verified = false,
    this.avatarUrl,
    this.text = '',
    this.createdAtMs,
    this.counts = const {},
    this.media = const [],
    this.mainIdx = 0,
    this.mainSource,
    this.imagePath,
    this.style = const TweetStyle(),
    this.dark = true,
    this.mode = XCardMode.tweetBox,
    this.keepBar = false,
    this.quoteAssetId,
    this.headlineIsTweet = false,
    this.updatedAtMs,
    this.videoUrl,
    this.videoThumbUrl,
    this.isGif = false,
    this.localVideoPath,
    this.quoted,
    this.showQuoted = true,
  });

  /// v2.2.0 tweet video / GIF: its MP4 URL, poster, and the downloaded copy used as the project's clip (Use Tweet Video).
  final String? videoUrl, videoThumbUrl, localVideoPath;
  final bool isGif;

  /// v2.2.0 quote-tweet: the (possibly edited) quoted post and whether the nested card is shown.
  final XQuotedPost? quoted;
  final bool showQuoted;

  final String url, postId, name, handle, text;
  final bool verified;
  final String? avatarUrl;
  final int? createdAtMs;

  /// views, replies, reposts (retweets), likes, bookmarks, quotes, shares; missing / null = not shown.
  final Map<String, int> counts;

  /// Tweet photo sources: X photo URLs and attached phone photo paths, in draw order (max 4).
  final List<String> media;
  final int mainIdx;

  /// Photo Card: the source (URL / phone path) of the photo that became the project's main photo, and the saved copy on disk.
  final String? mainSource, imagePath;
  final TweetStyle style;
  final bool dark;
  final XCardMode mode;
  final bool keepBar;

  /// The quote (tweet card / header bar) asset currently on the project's headline card, if this editor made one.
  final String? quoteAssetId;

  /// True when the project's headline text IS the tweet text (Photo Card without the tweet bar).
  final bool headlineIsTweet;
  final int? updatedAtMs;

  static const countKeys = ['views', 'replies', 'reposts', 'likes', 'bookmarks', 'quotes', 'shares'];

  static bool _isUrl(String s) => RegExp(r'^https?://', caseSensitive: false).hasMatch(s);

  /// Builds a snapshot from a (possibly user-edited) post.
  factory XTweetSnapshot.fromPost(
    XPost p, {
    String url = '',
    List<String>? media,
    int mainIdx = 0,
    String? mainSource,
    String? imagePath,
    TweetStyle style = const TweetStyle(),
    bool dark = true,
    XCardMode mode = XCardMode.tweetBox,
    bool keepBar = false,
    String? quoteAssetId,
    bool headlineIsTweet = false,
    String? localVideoPath,
    XQuotedPost? quoted,
    bool showQuoted = true,
  }) {
    final m = media ?? p.mediaSources;
    return XTweetSnapshot(
      url: url,
      postId: p.id,
      name: p.name,
      handle: p.handle,
      verified: p.verified,
      avatarUrl: p.avatarUrl,
      text: p.text,
      createdAtMs: p.createdAt?.millisecondsSinceEpoch,
      counts: {
        for (final e in {'views': p.views, 'replies': p.replies, 'reposts': p.retweets, 'likes': p.likes, 'bookmarks': p.bookmarks, 'quotes': p.quotes, 'shares': p.shares}.entries)
          if (e.value != null) e.key: e.value!,
      },
      media: List<String>.of(m),
      mainIdx: mainIdx,
      mainSource: mainSource,
      imagePath: imagePath,
      style: style,
      dark: dark,
      mode: mode,
      keepBar: keepBar,
      quoteAssetId: quoteAssetId,
      headlineIsTweet: headlineIsTweet,
      videoUrl: p.videoUrl,
      videoThumbUrl: p.videoThumbUrl,
      isGif: p.isGif,
      localVideoPath: localVideoPath,
      quoted: quoted ?? p.quoted,
      showQuoted: showQuoted,
    );
  }

  /// The editable post this snapshot describes.
  XPost toPost() => XPost(
        id: postId,
        name: name,
        handle: handle,
        text: text,
        avatarUrl: avatarUrl,
        verified: verified,
        createdAt: createdAtMs == null ? null : DateTime.fromMillisecondsSinceEpoch(createdAtMs!),
        views: counts['views'],
        replies: counts['replies'],
        retweets: counts['reposts'],
        likes: counts['likes'],
        bookmarks: counts['bookmarks'],
        quotes: counts['quotes'],
        shares: counts['shares'],
        mediaUrls: [for (final m in media) if (_isUrl(m)) m],
        localMediaPaths: [for (final m in media) if (!_isUrl(m)) m],
        videoUrl: videoUrl,
        videoThumbUrl: videoThumbUrl,
        isGif: isGif,
        quoted: showQuoted ? quoted : null,
      );

  XTweetSnapshot copyWith({
    String? url,
    List<String>? media,
    String? mainSource,
    String? imagePath,
    String? quoteAssetId,
    bool clearQuote = false,
    bool? headlineIsTweet,
    XCardMode? mode,
    bool? keepBar,
    String? localVideoPath,
  }) =>
      XTweetSnapshot(
        url: url ?? this.url,
        postId: postId,
        name: name,
        handle: handle,
        verified: verified,
        avatarUrl: avatarUrl,
        text: text,
        createdAtMs: createdAtMs,
        counts: counts,
        media: media ?? this.media,
        mainIdx: mainIdx,
        mainSource: mainSource ?? this.mainSource,
        imagePath: imagePath ?? this.imagePath,
        style: style,
        dark: dark,
        mode: mode ?? this.mode,
        keepBar: keepBar ?? this.keepBar,
        quoteAssetId: clearQuote ? null : (quoteAssetId ?? this.quoteAssetId),
        headlineIsTweet: headlineIsTweet ?? this.headlineIsTweet,
        updatedAtMs: updatedAtMs,
        videoUrl: videoUrl,
        videoThumbUrl: videoThumbUrl,
        isGif: isGif,
        localVideoPath: localVideoPath ?? this.localVideoPath,
        quoted: quoted,
        showQuoted: showQuoted,
      );

  Map<String, Object?> toJson() => {
        'version': 1,
        'url': url,
        'postId': postId,
        'name': name,
        'handle': handle,
        'verified': verified,
        'avatarUrl': avatarUrl,
        'text': text,
        'createdAtMs': createdAtMs,
        'counts': counts,
        'media': media,
        'mainIdx': mainIdx,
        'mainSource': mainSource,
        'imagePath': imagePath,
        'style': style.toJson(),
        'dark': dark,
        'mode': mode.name,
        'keepBar': keepBar,
        'quoteAssetId': quoteAssetId,
        'headlineIsTweet': headlineIsTweet,
        'updatedAtMs': updatedAtMs,
        'videoUrl': videoUrl,
        'videoThumbUrl': videoThumbUrl,
        'isGif': isGif,
        'localVideoPath': localVideoPath,
        'quoted': quoted?.toJson(),
        'showQuoted': showQuoted,
      };

  static String _s(Object? v) => v is String ? v : '';
  static String? _sn(Object? v) => v is String && v.isNotEmpty ? v : null;

  /// Lenient: null when [m] is not a map at all; missing / odd fields fall back to defaults.
  static XTweetSnapshot? fromJson(Object? m) {
    if (m is! Map) return null;
    final counts = <String, int>{};
    final c = m['counts'];
    if (c is Map) {
      for (final k in countKeys) {
        final v = c[k];
        if (v is num && v.isFinite && v >= 0) counts[k] = v.toInt();
      }
    }
    final media = m['media'] is List ? [for (final e in m['media'] as List) if (e is String && e.trim().isNotEmpty) e] : <String>[];
    return XTweetSnapshot(
      url: _s(m['url']),
      postId: _s(m['postId']),
      name: _s(m['name']),
      handle: _s(m['handle']),
      verified: m['verified'] == true,
      avatarUrl: _sn(m['avatarUrl']),
      text: _s(m['text']),
      createdAtMs: m['createdAtMs'] is int ? m['createdAtMs'] as int : null,
      counts: counts,
      media: media.take(maxMedia).toList(),
      mainIdx: m['mainIdx'] is int ? (m['mainIdx'] as int).clamp(0, maxMedia - 1) : 0,
      mainSource: _sn(m['mainSource']),
      imagePath: _sn(m['imagePath']),
      style: TweetStyle.fromJson(m['style']),
      dark: m['dark'] is bool ? m['dark'] as bool : true,
      mode: XCardMode.values.where((e) => e.name == m['mode']).firstOrNull ?? XCardMode.tweetBox,
      keepBar: m['keepBar'] == true,
      quoteAssetId: _sn(m['quoteAssetId']),
      headlineIsTweet: m['headlineIsTweet'] == true,
      updatedAtMs: m['updatedAtMs'] is int ? m['updatedAtMs'] as int : null,
      videoUrl: _sn(m['videoUrl']),
      videoThumbUrl: _sn(m['videoThumbUrl']),
      isGif: m['isGif'] == true,
      localVideoPath: _sn(m['localVideoPath']),
      quoted: XQuotedPost.fromJson(m['quoted']),
      showQuoted: m['showQuoted'] is bool ? m['showQuoted'] as bool : true,
    );
  }

  bool sameAs(XTweetSnapshot o) => jsonEncode(toJson()) == jsonEncode(o.toJson());
}

/// Per-project tweet sidecar store: one small JSON file per project id in `<app documents>/x_tweets/`, written atomically (temp file +
/// rename). Reads are cached; a fresh instance (e.g. after an app restart) reads the same files back. Never throws.
class XProjectStore {
  XProjectStore({Directory? directory}) : _dir = directory;

  Directory? _dir;
  bool _resolved = false;
  final Map<String, XTweetSnapshot?> _cache = {};

  /// Resolves the app documents folder (once). Synchronous afterwards. Safe to call repeatedly.
  Future<void> init() async {
    if (_resolved || _dir != null) {
      _resolved = true;
      return;
    }
    try {
      _dir = Directory('${(await getApplicationDocumentsDirectory()).path}/x_tweets');
    } on Object {
      _dir = null;
    }
    _resolved = true;
  }

  /// True once the storage folder is known (or none exists on this platform).
  bool get ready => _resolved || _dir != null;

  Directory? get directory => _dir;

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
  File? _file(String id) => _dir == null || id.isEmpty ? null : File('${_dir!.path}/${_safe(id)}.json');

  /// The saved tweet of project [id], or null. Synchronous (cached; reads the file once the folder is known).
  XTweetSnapshot? load(String id) {
    if (_cache.containsKey(id)) return _cache[id];
    final f = _file(id);
    if (f == null) return null; // folder not resolved yet: do not cache a miss
    XTweetSnapshot? s;
    try {
      if (f.existsSync()) s = XTweetSnapshot.fromJson(jsonDecode(f.readAsStringSync()));
    } on Object {
      s = null;
    }
    return _cache[id] = s;
  }

  bool has(String id) => load(id) != null;

  /// Copies attached phone photos into the store's own media folder so they survive the picker cache being cleared.
  List<String> _keepMedia(String id, List<String> media) {
    final d = _dir;
    if (d == null) return media;
    final out = <String>[];
    for (var i = 0; i < media.length; i++) {
      final m = media[i];
      if (RegExp(r'^https?://', caseSensitive: false).hasMatch(m) || m.startsWith(d.path)) {
        out.add(m);
        continue;
      }
      try {
        final src = File(m.startsWith('file://') ? Uri.parse(m).toFilePath() : m);
        if (!src.existsSync()) {
          out.add(m);
          continue;
        }
        final dir = Directory('${d.path}/media')..createSync(recursive: true);
        final dot = src.path.lastIndexOf('.');
        final ext = dot > src.path.lastIndexOf('/') && src.path.length - dot <= 6 ? src.path.substring(dot) : '.img';
        final dst = File('${dir.path}/${_safe(id)}_${DateTime.now().microsecondsSinceEpoch}_$i$ext');
        src.copySync(dst.path);
        out.add(dst.path);
      } on Object {
        out.add(m);
      }
    }
    return out;
  }

  /// Saves [s] for project [id] atomically and returns what was stored (phone photos copied into the store). Never throws.
  XTweetSnapshot save(String id, XTweetSnapshot s) {
    final f = _file(id);
    var stored = s;
    if (f != null) {
      try {
        final kept = _keepMedia(id, s.media);
        var main = s.mainSource;
        for (var i = 0; i < kept.length && i < s.media.length; i++) {
          if (main == s.media[i] && kept[i] != s.media[i]) main = kept[i];
        }
        stored = XTweetSnapshot(
          url: s.url, postId: s.postId, name: s.name, handle: s.handle, verified: s.verified, avatarUrl: s.avatarUrl, text: s.text, createdAtMs: s.createdAtMs,
          counts: s.counts, media: kept, mainIdx: s.mainIdx, mainSource: main, imagePath: s.imagePath, style: s.style, dark: s.dark, mode: s.mode,
          keepBar: s.keepBar, quoteAssetId: s.quoteAssetId, headlineIsTweet: s.headlineIsTweet, updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          videoUrl: s.videoUrl, videoThumbUrl: s.videoThumbUrl, isGif: s.isGif, localVideoPath: s.localVideoPath, quoted: s.quoted, showQuoted: s.showQuoted,
        );
        f.parent.createSync(recursive: true);
        final json = jsonEncode(stored.toJson());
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
        // storage unavailable: the in-memory copy still serves this session
      }
    }
    _cache[id] = stored;
    return stored;
  }

  /// Copies project [from]'s tweet to project [to] (Duplicate).
  void copy(String from, String to) {
    final s = load(from);
    if (s != null) save(to, s);
  }

  /// Forgets project [id]'s tweet (Delete).
  void delete(String id) {
    _cache.remove(id);
    final f = _file(id);
    try {
      if (f != null && f.existsSync()) f.deleteSync();
    } on Object {
      // ignore
    }
  }

  /// Forgets every saved tweet (Reset app data).
  void clear() {
    _cache.clear();
    try {
      final d = _dir;
      if (d != null && d.existsSync()) d.deleteSync(recursive: true);
    } on Object {
      // ignore
    }
  }
}
