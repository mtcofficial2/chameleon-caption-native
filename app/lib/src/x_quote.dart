import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

/// A public X / Twitter post, fetched from its status link.
class XPost {
  XPost({
    required this.id,
    required this.name,
    required this.handle,
    required this.text,
    this.avatarUrl,
    this.verified = false,
    this.createdAt,
    this.views,
    this.retweets,
    this.likes,
    this.replies,
    this.bookmarks,
    this.quotes,
    this.shares,
    this.mediaUrls = const [],
    this.localMediaPaths = const [],
    this.videoUrl,
    this.videoThumbUrl,
    this.isGif = false,
    this.videoDurationMs,
    this.quoted,
  });
  final String id;
  String name, handle, text;
  final String? avatarUrl;
  bool verified;
  DateTime? createdAt;

  /// Engagement counts (null = unknown / not available). [shares] is never provided by X publicly, so it is manual only.
  int? views, retweets, likes, replies, bookmarks, quotes, shares;

  /// Photo media of the post (https URLs from X) and user-attached local photo files (device paths). At most [maxMedia] are drawn.
  final List<String> mediaUrls, localMediaPaths;

  /// Unified media sources in draw order: X photos first, then attached local photos; unique, max [maxMedia].
  List<String> get mediaSources => _uniqueMedia([...mediaUrls, ...localMediaPaths]);

  bool get hasMedia => mediaSources.isNotEmpty;

  bool get hasAnyCounts => [views, retweets, likes, replies, bookmarks, quotes, shares].any((e) => e != null);

  /// v2.2.0: the post's attached video / GIF (highest-bitrate MP4 variant), its poster thumbnail, and whether X calls it a GIF.
  final String? videoUrl, videoThumbUrl;
  final bool isGif;
  final int? videoDurationMs;
  bool get hasVideo => videoUrl != null && videoUrl!.isNotEmpty;

  /// v2.2.0: the post this one quotes (quote-tweet), drawn as a nested card. Editable; null = none or hidden.
  XQuotedPost? quoted;
}

/// v2.2.0: a quoted post (the inner card of a quote-tweet).
class XQuotedPost {
  const XQuotedPost({this.id = '', required this.name, required this.handle, this.verified = false, this.avatarUrl, this.text = '', this.mediaUrl, this.createdAt});
  final String id, name, handle, text;
  final bool verified;
  final String? avatarUrl;

  /// First photo of the quoted post (or its video thumbnail); null = text only.
  final String? mediaUrl;
  final DateTime? createdAt;

  XQuotedPost copyWith({String? text}) => XQuotedPost(id: id, name: name, handle: handle, verified: verified, avatarUrl: avatarUrl, text: text ?? this.text, mediaUrl: mediaUrl, createdAt: createdAt);

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'handle': handle,
        'verified': verified,
        'avatarUrl': avatarUrl,
        'text': text,
        'mediaUrl': mediaUrl,
        'createdAtMs': createdAt?.millisecondsSinceEpoch,
      };

  /// Lenient: null when [m] is not a map or has neither a handle nor text.
  static XQuotedPost? fromJson(Object? m) {
    if (m is! Map) return null;
    String s(Object? v) => v is String ? v : '';
    String? sn(Object? v) => v is String && v.trim().isNotEmpty ? v : null;
    final handle = s(m['handle']), text = s(m['text']);
    if (handle.isEmpty && text.isEmpty) return null;
    return XQuotedPost(
      id: s(m['id']),
      name: s(m['name']).isEmpty ? handle : s(m['name']),
      handle: handle,
      verified: m['verified'] == true,
      avatarUrl: sn(m['avatarUrl']),
      text: text,
      mediaUrl: sn(m['mediaUrl']),
      createdAt: m['createdAtMs'] is int ? DateTime.fromMillisecondsSinceEpoch(m['createdAtMs'] as int) : null,
    );
  }
}

/// v2.2.0: a video / GIF attached to an X post.
class XVideoInfo {
  const XVideoInfo({required this.url, this.thumbUrl, this.isGif = false, this.width, this.height, this.durationMs, this.bitrate});
  final String url;
  final String? thumbUrl;
  final bool isGif;
  final int? width, height, durationMs, bitrate;
}

bool _isMp4(String u, [Object? contentType]) {
  if (contentType is String && contentType.isNotEmpty) return contentType.toLowerCase().contains('mp4');
  return RegExp(r'\.mp4(\?|$)', caseSensitive: false).hasMatch(u);
}

/// The highest-bitrate MP4 among X / fxtwitter video variants ([{content_type, bitrate, url}]). HLS (m3u8) is skipped. A variant without a
/// bitrate ranks below any with one, except that a WxH size in its path still orders it against other unlabeled variants.
({String url, int bitrate})? bestMp4Variant(Object? variants) {
  if (variants is! List) return null;
  ({String url, int bitrate})? best;
  for (final v in variants) {
    if (v is! Map) continue;
    final u = _str(v['url']) ?? _str(v['src']);
    if (u == null || !_isMp4(u, v['content_type'] ?? v['type'])) continue;
    var b = v['bitrate'] is num ? (v['bitrate'] as num).toInt() : -1;
    if (b < 0) {
      final m = RegExp(r'/(\d{2,5})x(\d{2,5})/').firstMatch(u);
      if (m != null) b = (int.parse(m.group(1)!) * int.parse(m.group(2)!)) ~/ 1000 - 1000000000;
    }
    if (best == null || b > best.bitrate) best = (url: u, bitrate: b);
  }
  return best;
}

int? _int(Object? v) => v is num && v.isFinite && v >= 0 ? v.toInt() : null;

/// The first video / GIF in an fxtwitter tweet.media map (videos[], then all[] of type video / gif), using its best MP4 variant.
XVideoInfo? parseFxVideo(Object? media) {
  if (media is! Map) return null;
  final cands = <Map>[];
  for (final key in ['videos', 'all']) {
    final l = media[key];
    if (l is List) {
      for (final m in l) {
        if (m is Map && (key == 'videos' || m['type'] == 'video' || m['type'] == 'gif')) cands.add(m);
      }
    }
  }
  for (final m in cands) {
    final best = bestMp4Variant(m['variants']);
    final direct = _str(m['url']);
    final url = best?.url ?? (direct != null && _isMp4(direct, m['format']) ? direct : null);
    if (url == null) continue;
    final dur = m['duration'] is num ? ((m['duration'] as num) * 1000).round() : _int(m['duration_millis']);
    return XVideoInfo(
      url: url,
      thumbUrl: _str(m['thumbnail_url']),
      isGif: m['type'] == 'gif' || m['type'] == 'animated_gif',
      width: _int(m['width']),
      height: _int(m['height']),
      durationMs: dur,
      bitrate: best == null || best.bitrate < 0 ? null : best.bitrate,
    );
  }
  return null;
}

/// The first video / GIF in a vxtwitter payload (media_extended of type video / gif, else an .mp4 in mediaURLs).
XVideoInfo? parseVxVideo(Map vx) {
  final ext = vx['media_extended'];
  if (ext is List) {
    for (final m in ext) {
      if (m is! Map || (m['type'] != 'video' && m['type'] != 'gif')) continue;
      final best = bestMp4Variant(m['variants']);
      final direct = _str(m['url']);
      final url = best?.url ?? (direct != null && !RegExp(r'\.m3u8', caseSensitive: false).hasMatch(direct) ? direct : null);
      if (url == null) continue;
      final size = m['size'] is Map ? m['size'] as Map : const {};
      return XVideoInfo(url: url, thumbUrl: _str(m['thumbnail_url']), isGif: m['type'] == 'gif', width: _int(size['width']), height: _int(size['height']), durationMs: _int(m['duration_millis']));
    }
  }
  if (vx['mediaURLs'] is List) {
    for (final m in vx['mediaURLs'] as List) {
      final u = _str(m);
      if (u != null && _isMp4(u)) return XVideoInfo(url: u, isGif: u.contains('tweet_video/'));
    }
  }
  return null;
}

/// The quoted post of an fxtwitter tweet (tweet.quote, or quoted_tweet).
XQuotedPost? parseFxQuote(Object? t) {
  if (t is! Map) return null;
  final q = t['quote'] ?? t['quoted_tweet'];
  if (q is! Map) return null;
  final a = q['author'] is Map ? q['author'] as Map : const {};
  final handle = _str(a['screen_name']) ?? '';
  final text = _unescape('${(q['raw_text'] is Map ? (q['raw_text'] as Map)['text'] : null) ?? q['text'] ?? ''}');
  if (handle.isEmpty && text.trim().isEmpty) return null;
  return XQuotedPost(
    id: '${q['id'] ?? ''}',
    name: _str(a['name']) ?? handle,
    handle: handle,
    verified: (a['verification'] is Map && (a['verification'] as Map)['verified'] == true) || a['verified'] == true,
    avatarUrl: _str(a['avatar_url']),
    text: text,
    mediaUrl: parseFxMedia(q['media']).firstOrNull,
    createdAt: q['created_timestamp'] is num ? DateTime.fromMillisecondsSinceEpoch(((q['created_timestamp'] as num) * 1000).round()) : null,
  );
}

/// The quoted post of a vxtwitter payload (qrt, or quoted_tweet / quote).
XQuotedPost? parseVxQuote(Map vx) {
  final q = vx['qrt'] ?? vx['quoted_tweet'] ?? vx['quote'];
  if (q is! Map) return null;
  final handle = _str(q['user_screen_name']) ?? '';
  final text = _unescape('${q['text'] ?? ''}');
  if (handle.isEmpty && text.trim().isEmpty) return null;
  return XQuotedPost(
    id: '${q['tweetID'] ?? q['id'] ?? ''}',
    name: _str(q['user_name']) ?? handle,
    handle: handle,
    verified: q['user_verified'] == true || q['verified'] == true,
    avatarUrl: _str(q['user_profile_image_url']),
    text: text,
    mediaUrl: parseVxMedia(q.cast<String, dynamic>()).firstOrNull,
    createdAt: q['date_epoch'] is num ? DateTime.fromMillisecondsSinceEpoch(((q['date_epoch'] as num) * 1000).round()) : null,
  );
}

/// v2.2.0: downloads an X video / GIF MP4 to [outPath] (streamed to a temp file, then renamed). Returns the path, or null on any failure
/// (HTTP error, timeout, empty, larger than [maxBytes]). Never throws.
Future<String?> downloadXVideo(String url, String outPath, {http.Client? client, Duration timeout = const Duration(seconds: 120), int maxBytes = 512 * 1024 * 1024}) async {
  final c = client ?? http.Client();
  final tmp = File('$outPath.part');
  try {
    final req = http.Request('GET', Uri.parse(url))..headers['User-Agent'] = 'ChameleonCaptionStudio/1.0';
    final r = await c.send(req).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) return null;
    await tmp.parent.create(recursive: true);
    final sink = tmp.openWrite();
    var n = 0;
    try {
      await for (final chunk in r.stream.timeout(timeout)) {
        n += chunk.length;
        if (n > maxBytes) throw const FormatException('too big');
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    if (n == 0) return null;
    await tmp.rename(outPath);
    return outPath;
  } on Object {
    return null;
  } finally {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } on Object {
      // ignore
    }
    if (client == null) c.close();
  }
}

const maxMedia = 4;

List<String> _uniqueMedia(Iterable<String> all) {
  final out = <String>[];
  for (final u in all) {
    final t = u.trim();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
    if (out.length >= maxMedia) break;
  }
  return out;
}

bool _isVideoUrl(String u) => RegExp(r'\.(mp4|m3u8|mov|webm)(\?|$)', caseSensitive: false).hasMatch(u);

String? _str(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

/// Photo URLs from an fxtwitter `tweet.media` map: `photos[].url`, then `all[]` (photos by type, video / gif thumbnails when no photo exists).
List<String> parseFxMedia(Object? media) {
  if (media is! Map) return const [];
  final out = <String>[];
  final photos = media['photos'];
  if (photos is List) {
    for (final p in photos) {
      final u = p is Map ? _str(p['url']) : null;
      if (u != null) out.add(u);
    }
  }
  final all = media['all'];
  if (all is List) {
    for (final m in all) {
      if (m is Map && m['type'] == 'photo') {
        final u = _str(m['url']);
        if (u != null) out.add(u);
      }
    }
    if (out.isEmpty) {
      for (final m in all) {
        if (m is Map) {
          final u = _str(m['thumbnail_url']);
          if (u != null) out.add(u);
        }
      }
    }
  }
  return _uniqueMedia(out);
}

/// Photo URLs from a vxtwitter payload: `media_extended` (images by `url`, videos by `thumbnail_url`), falling back to `mediaURLs`.
List<String> parseVxMedia(Map<String, dynamic> vx) {
  final out = <String>[];
  final ext = vx['media_extended'];
  if (ext is List) {
    for (final m in ext) {
      if (m is! Map) continue;
      final u = m['type'] == 'image' ? _str(m['url']) : _str(m['thumbnail_url']);
      if (u != null) out.add(u);
    }
  }
  if (out.isEmpty && vx['mediaURLs'] is List) {
    for (final m in vx['mediaURLs'] as List) {
      final u = _str(m);
      if (u != null && !_isVideoUrl(u)) out.add(u);
    }
  }
  return _uniqueMedia(out);
}

int? _count(Object? v) => v is num && v.isFinite && v >= 0 ? v.toInt() : null;

/// Compact X-style count: 999, 1.2K, 12.4K, 999K, 1.2M, 12M, 1.2B. Truncates (never rounds up into the next unit).
String formatXMetric(int n) {
  if (n < 1000) return '${n < 0 ? 0 : n}';
  const units = [(1000000000, 'B'), (1000000, 'M'), (1000, 'K')];
  for (final (size, suffix) in units) {
    if (n < size) continue;
    final tenths = (n * 10) ~/ size; // floor to one decimal
    if (tenths >= 1000) return '${tenths ~/ 10}$suffix'; // 100+ units: whole numbers
    final whole = tenths ~/ 10, frac = tenths % 10;
    return frac == 0 ? '$whole$suffix' : '$whole.$frac$suffix';
  }
  return '$n';
}

/// Parses x.com / twitter.com / mobile / fxtwitter / vxtwitter status links, including query strings,
/// `/photo/1` and `/video/1` share URLs, and `x.com/i/web/status/ID` (handle is `i` when the link has none).
/// Returns (handle, statusId) or null.
(String, String)? parseXStatusUrl(String input) {
  final m = RegExp(
    r'(?:https?://)?(?:www\.|mobile\.|m\.)?(?:x|twitter|fxtwitter|vxtwitter|fixupx)\.com/(?:([A-Za-z0-9_]{1,15})/status(?:es)?|i(?:/web)?/status)/(\d{5,25})',
    caseSensitive: false,
  ).firstMatch(input.trim());
  if (m == null) return null;
  final handle = m.group(1);
  return (handle == null || handle.isEmpty ? 'i' : handle, m.group(2)!);
}

class XFetchError implements Exception {
  XFetchError(this.message);
  final String message;
  @override
  String toString() => message;
}

String _unescape(String s) => s.replaceAll('&amp;', '&').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&#39;', "'").replaceAll('&nbsp;', ' ');

String? _mapText(Object? v) {
  if (v is String && v.trim().isNotEmpty) return v;
  if (v is Map) {
    for (final k in const ['text', 'note_tweet', 'content']) {
      final inner = v[k];
      if (inner is String && inner.trim().isNotEmpty) return inner;
    }
  }
  return null;
}

/// Full post body: Twitter note_tweet / long-post text when present, otherwise the longer of raw_text and text.
/// Emojis are kept. Callers strip trailing t.co / media links separately.
String xFullText(Map t) {
  final note = _mapText(t['note_tweet']) ?? _mapText(t['noteTweet']);
  if (note != null) return _unescape(note);
  final raw = t['raw_text'] is Map ? _mapText((t['raw_text'] as Map)['text']) : _mapText(t['raw_text']);
  final plain = _mapText(t['text']);
  if (raw != null && (plain == null || raw.length >= plain.length)) return _unescape(raw);
  return _unescape(plain ?? raw ?? '');
}

/// Fetches public post data: api.fxtwitter.com, then api.vxtwitter.com, then publish.twitter.com/oembed.
Future<XPost> fetchXPost(String url, {http.Client? client}) async {
  final parsed = parseXStatusUrl(url);
  if (parsed == null) throw XFetchError('That is not an X post link. Paste a link like https://x.com/user/status/123...');
  final (handle, id) = parsed;
  final c = client ?? http.Client();
  var offline = 0;
  Future<Map<String, dynamic>?> getJson(String u) async {
    try {
      final r = await c.get(Uri.parse(u), headers: {'User-Agent': 'ChameleonCaptionStudio/1.0', 'Accept': 'application/json'}).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return null;
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      return j is Map<String, dynamic> ? j : null;
    } on FormatException {
      return null;
    } on Object {
      offline++;
      return null;
    }
  }

  try {
    final fxPath = handle == 'i' ? 'status/$id' : '$handle/status/$id';
    final fx = await getJson('https://api.fxtwitter.com/$fxPath');
    final t = fx?['tweet'];
    if (t is Map) {
      final a = (t['author'] as Map?) ?? const {};
      final fxVideo = parseFxVideo(t['media']);
      return XPost(
        id: id,
        name: '${a['name'] ?? handle}',
        handle: '${a['screen_name'] ?? handle}',
        text: xFullText(t is Map<String, dynamic> ? t : Map<String, dynamic>.from(t)),
        avatarUrl: a['avatar_url'] as String?,
        verified: (a['verification'] is Map && (a['verification'] as Map)['verified'] == true) || a['verified'] == true,
        createdAt: t['created_timestamp'] is num ? DateTime.fromMillisecondsSinceEpoch(((t['created_timestamp'] as num) * 1000).round()) : null,
        views: _count(t['views']),
        retweets: _count(t['retweets']),
        likes: _count(t['likes']),
        replies: _count(t['replies']),
        bookmarks: _count(t['bookmarks']),
        quotes: _count(t['quotes']),
        mediaUrls: parseFxMedia(t['media']),
        videoUrl: fxVideo?.url,
        videoThumbUrl: fxVideo?.thumbUrl,
        isGif: fxVideo?.isGif ?? false,
        videoDurationMs: fxVideo?.durationMs,
        quoted: parseFxQuote(t),
      );
    }
    final vx = await getJson('https://api.vxtwitter.com/$fxPath');
    if (vx != null && vx['text'] is String) {
      final vxVideo = parseVxVideo(vx);
      return XPost(
        id: id,
        name: '${vx['user_name'] ?? handle}',
        handle: '${vx['user_screen_name'] ?? handle}',
        text: xFullText(vx),
        avatarUrl: vx['user_profile_image_url'] as String?,
        createdAt: vx['date_epoch'] is num ? DateTime.fromMillisecondsSinceEpoch(((vx['date_epoch'] as num) * 1000).round()) : null,
        views: _count(vx['views']),
        retweets: _count(vx['retweets']),
        likes: _count(vx['likes']),
        replies: _count(vx['replies']),
        bookmarks: _count(vx['bookmarks']),
        quotes: _count(vx['quotes']),
        mediaUrls: parseVxMedia(vx),
        videoUrl: vxVideo?.url,
        videoThumbUrl: vxVideo?.thumbUrl,
        isGif: vxVideo?.isGif ?? false,
        videoDurationMs: vxVideo?.durationMs,
        quoted: parseVxQuote(vx),
      );
    }
    final oe = await getJson('https://publish.twitter.com/oembed?omit_script=1&dnt=1&url=${Uri.encodeComponent('https://twitter.com/$handle/status/$id')}');
    if (oe != null && oe['html'] is String) {
      final html = oe['html'] as String;
      final p = RegExp(r'<p[^>]*>([\s\S]*?)</p>').firstMatch(html)?.group(1) ?? '';
      final text = _unescape(p.replaceAll(RegExp(r'<br\s*/?>'), '\n').replaceAll(RegExp(r'<[^>]+>'), '')).trim();
      return XPost(id: id, name: '${oe['author_name'] ?? handle}', handle: handle, text: text);
    }
    if (offline >= 3) throw XFetchError('You look offline. Connect to the internet and try again.');
    throw XFetchError('Could not load that post. It may be private, deleted or age-restricted.');
  } finally {
    if (client == null) c.close();
  }
}

Future<ui.Image?> fetchAvatar(String? url, {http.Client? client}) async {
  if (url == null || url.isEmpty) return null;
  final c = client ?? http.Client();
  try {
    final big = url.replaceAll('_normal.', '_400x400.');
    final r = await c.get(Uri.parse(big)).timeout(const Duration(seconds: 12));
    if (r.statusCode != 200) return null;
    final codec = await ui.instantiateImageCodec(r.bodyBytes);
    return (await codec.getNextFrame()).image;
  } on Object {
    return null;
  } finally {
    if (client == null) c.close();
  }
}

/// Loads up to [maxMedia] tweet photos from `http(s)://` URLs or local device file paths. A source that fails (timeout, 404, bad file, undecodable) is skipped.
/// Very large photos are decoded at a capped width so a 12 MP camera shot cannot exhaust memory.
Future<List<ui.Image>> fetchTweetMediaImages(List<String> sources, {http.Client? client, Duration timeout = const Duration(seconds: 12)}) async {
  final list = _uniqueMedia(sources);
  if (list.isEmpty) return const [];
  final c = client ?? http.Client();
  Future<ui.Image?> one(String src) async {
    try {
      final Uint8List bytes;
      if (RegExp(r'^https?://', caseSensitive: false).hasMatch(src)) {
        final r = await getFullResImage(c, src, timeout: timeout);
        if (r == null) return null;
        bytes = r.bodyBytes;
      } else {
        final path = src.startsWith('file://') ? Uri.parse(src).toFilePath() : src;
        final f = File(path);
        if (!await f.exists()) return null;
        bytes = await f.readAsBytes().timeout(timeout);
      }
      // Decode at the photo's native resolution. Only an extreme (> 4096 px long edge) photo is capped, and only for memory safety.
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final ui.ImageDescriptor desc;
      try {
        desc = await ui.ImageDescriptor.encoded(buffer);
      } finally {
        buffer.dispose();
      }
      final long = math.max(desc.width, desc.height);
      final capIt = long > maxMediaDecodeEdge;
      final codec = await desc.instantiateCodec(
        targetWidth: capIt && desc.width >= desc.height ? maxMediaDecodeEdge : null,
        targetHeight: capIt && desc.height > desc.width ? maxMediaDecodeEdge : null,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        desc.dispose();
      }
    } on Object {
      return null;
    }
  }

  try {
    final loaded = await Future.wait(list.map(one));
    return [for (final i in loaded) if (i != null) i];
  } finally {
    if (client == null) c.close();
  }
}

/// Longest edge a decoded tweet photo may have. Normal photos (anything up to 4096 px) are never downscaled; only a larger phone photo is capped for memory safety.
const int maxMediaDecodeEdge = 4096;

/// Width of the exported Tweet Quote overlay PNG (card layout is resolution independent: 1 design unit = width / 600 px).
/// 2160 px stays tack-sharp when the card is placed on a 1080p or 4K canvas.
const double kXQuoteExportWidth = 2160;

/// Upgrades a `pbs.twimg.com/media/...` photo URL to X's full-resolution original (`name=orig`). The format (jpg / png / webp) is kept:
/// it comes from `?format=`, else from the file extension, else jpg. Any other query params are preserved. Non-X URLs are returned unchanged.
String upgradeXMediaUrl(String url) {
  final Uri u;
  try {
    u = Uri.parse(url.trim());
  } on FormatException {
    return url;
  }
  if (u.host.toLowerCase() != 'pbs.twimg.com' || !u.path.startsWith('/media/')) return url;
  var path = u.path;
  String? ext;
  final m = RegExp(r'\.([A-Za-z0-9]{3,4})$').firstMatch(path);
  if (m != null) {
    ext = m.group(1)!.toLowerCase();
    path = path.substring(0, m.start);
  }
  final fmt = (u.queryParameters['format'] ?? ext ?? 'jpg').toLowerCase();
  final rest = <String>[
    for (final e in u.queryParameters.entries)
      if (e.key != 'format' && e.key != 'name') '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
  ];
  return 'https://pbs.twimg.com$path?format=${Uri.encodeQueryComponent(fmt)}${rest.isEmpty ? '' : '&${rest.join('&')}'}&name=orig';
}

/// GETs an image, asking X for the full-resolution original first ([upgradeXMediaUrl]) and falling back to [url] itself when the
/// upgraded request is not a 200 with a body (or throws). Returns the successful response, or null when both fail. Never re-encodes.
Future<http.Response?> getFullResImage(http.Client c, String url, {Duration timeout = const Duration(seconds: 12), Map<String, String>? headers}) async {
  final up = upgradeXMediaUrl(url);
  if (up != url) {
    try {
      final r = await c.get(Uri.parse(up), headers: headers).timeout(timeout);
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) return r;
    } on Object {
      // fall through to the original URL
    }
  }
  try {
    final r = await c.get(Uri.parse(url), headers: headers).timeout(timeout);
    if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) return r;
  } on Object {
    // handled below
  }
  return null;
}

/// Parses a typed traffic count: plain numbers ("12400", "1,250,000") or shorthand ("12.4K", "1.2M", "3.5B"; case-insensitive,
/// commas and spaces ignored). Empty, negative, fractional-without-unit, or otherwise invalid input returns null.
int? parseXMetricInput(String raw) {
  final t = raw.replaceAll(RegExp(r'[,\s_]'), '').toLowerCase();
  final m = RegExp(r'^(\d*)(?:\.(\d+))?([kmb])?$').firstMatch(t);
  if (m == null) return null;
  final whole = m.group(1)!, frac = m.group(2), unit = m.group(3);
  if (whole.isEmpty && frac == null) return null;
  if (unit == null) {
    if (frac != null || whole.length > 12) return null;
    return int.parse(whole);
  }
  if (whole.length > 12) return null;
  final mult = switch (unit) { 'k' => 1000, 'm' => 1000000, _ => 1000000000 };
  var v = (whole.isEmpty ? 0 : int.parse(whole)) * mult;
  if (frac != null) {
    final digits = frac.length > 9 ? frac.substring(0, 9) : frac;
    v += int.parse(digits) * mult ~/ math.pow(10, digits.length).toInt();
  }
  return v > 999999999999 ? null : v;
}

String formatXTime(DateTime t) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'} · ${months[t.month - 1]} ${t.day}, ${t.year}';
}

/// v2.1 bold tweet customizations. The default TweetStyle() renders exactly like v2.0 (Dark / Light by [XQuoteCardPainter.dark]).
enum TweetWeight { regular, bold, heavy }
enum TweetTheme { classic, dark, boldBlack, breakingRed, editorialNavy, custom }
enum TweetShadow { none, soft, heavy }
enum TweetPadding { compact, normal, spacious }
enum TweetBadge { blue, gold, grey, off }

class TweetStyle {
  const TweetStyle({
    this.theme,
    this.weight = TweetWeight.regular,
    this.textScale = 1.0,
    this.tightLines = false,
    this.boldName = false,
    this.textShadow = false,
    this.borderWidth = 0,
    this.borderColor = 0xFFFFFFFF,
    this.accentStripe = false,
    this.accentColor = 0xFF1D9BF0,
    this.shadow = TweetShadow.none,
    this.radius = 0,
    this.padding = TweetPadding.normal,
    this.badge = TweetBadge.blue,
    this.showMetrics = true,
    this.showViews = true,
    this.showReposts = true,
    this.showLikes = true,
    this.showReplies = true,
    this.showBookmarks = false,
    this.showQuotes = false,
    this.showShareIcon = true,
    this.showMedia = true,
    this.highlightColor = 0xFFFACC15,
  });
  /// null = follow the Dark / Light switch (v2.0 look).
  final TweetTheme? theme;
  final TweetWeight weight;
  final double textScale; // 0.8 .. 1.5
  final bool tightLines, boldName, textShadow, accentStripe;
  final double borderWidth; // 0 .. 8 design px
  final int borderColor, accentColor;
  final TweetShadow shadow;
  final double radius; // 0 .. 32 design px
  final TweetPadding padding;
  final TweetBadge badge;

  /// v2.1.3 engagement bar. Rendered only when [showMetrics] and the post has a count for an enabled stat (or a manual shares count).
  final bool showMetrics, showViews, showReposts, showLikes, showReplies, showBookmarks, showQuotes, showShareIcon;

  /// v2.1.5: draw the tweet's photo(s) (fetched from X or attached by the user) between the text and the timestamp. Default on.
  final bool showMedia;

  /// v2.1.10: colour of the `==highlighted==` marker behind tweet words (default newsroom yellow).
  final int highlightColor;

  static const highlightColors = [0xFFFACC15, 0xFFE5484D, 0xFF4F8CFF, 0xFF22C55E, 0xFFF97316, 0xFFFFFFFF];

  static const minScale = 0.8, maxScale = 1.5, maxBorder = 8.0, maxRadius = 32.0;
  static const borderColors = [0xFFFFFFFF, 0xFFE5484D, 0xFFF5B301, 0xFF1D9BF0, 0xFF000000];

  /// One tap "Bold Tweet": heavy weight, pure-black high-contrast theme, gold border + red stripe, punchy 1.3x.
  static const bold = TweetStyle(
    theme: TweetTheme.boldBlack, weight: TweetWeight.heavy, textScale: 1.3, tightLines: true, boldName: true, textShadow: true,
    borderWidth: 4, borderColor: 0xFFF5B301, accentStripe: true, accentColor: 0xFFE5484D, shadow: TweetShadow.heavy, radius: 18, padding: TweetPadding.spacious, badge: TweetBadge.gold,
  );

  bool get isDefault => toJson().toString() == const TweetStyle().toJson().toString();

  TweetStyle copyWith({Object? theme = _keep, TweetWeight? weight, double? textScale, bool? tightLines, bool? boldName, bool? textShadow, double? borderWidth, int? borderColor, bool? accentStripe, int? accentColor, TweetShadow? shadow, double? radius, TweetPadding? padding, TweetBadge? badge, bool? showMetrics, bool? showViews, bool? showReposts, bool? showLikes, bool? showReplies, bool? showBookmarks, bool? showQuotes, bool? showShareIcon, bool? showMedia, int? highlightColor}) => TweetStyle(
        theme: identical(theme, _keep) ? this.theme : theme as TweetTheme?,
        weight: weight ?? this.weight,
        textScale: (textScale ?? this.textScale).clamp(minScale, maxScale).toDouble(),
        tightLines: tightLines ?? this.tightLines,
        boldName: boldName ?? this.boldName,
        textShadow: textShadow ?? this.textShadow,
        borderWidth: (borderWidth ?? this.borderWidth).clamp(0, maxBorder).toDouble(),
        borderColor: borderColor ?? this.borderColor,
        accentStripe: accentStripe ?? this.accentStripe,
        accentColor: accentColor ?? this.accentColor,
        shadow: shadow ?? this.shadow,
        radius: (radius ?? this.radius).clamp(0, maxRadius).toDouble(),
        padding: padding ?? this.padding,
        badge: badge ?? this.badge,
        showMetrics: showMetrics ?? this.showMetrics,
        showViews: showViews ?? this.showViews,
        showReposts: showReposts ?? this.showReposts,
        showLikes: showLikes ?? this.showLikes,
        showReplies: showReplies ?? this.showReplies,
        showBookmarks: showBookmarks ?? this.showBookmarks,
        showQuotes: showQuotes ?? this.showQuotes,
        showShareIcon: showShareIcon ?? this.showShareIcon,
        showMedia: showMedia ?? this.showMedia,
        highlightColor: highlightColor ?? this.highlightColor,
      );
  static const _keep = Object();

  Map<String, Object?> toJson() => {
        'theme': theme?.name, 'weight': weight.name, 'textScale': textScale, 'tightLines': tightLines, 'boldName': boldName, 'textShadow': textShadow,
        'borderWidth': borderWidth, 'borderColor': borderColor, 'accentStripe': accentStripe, 'accentColor': accentColor, 'shadow': shadow.name,
        'radius': radius, 'padding': padding.name, 'badge': badge.name,
        'showMetrics': showMetrics, 'showViews': showViews, 'showReposts': showReposts, 'showLikes': showLikes, 'showReplies': showReplies,
        'showBookmarks': showBookmarks, 'showQuotes': showQuotes, 'showShareIcon': showShareIcon, 'showMedia': showMedia,
        'highlightColor': highlightColor,
      };

  static T _enum<T extends Enum>(List<T> values, Object? v, T fb) => values.where((e) => e.name == v).firstOrNull ?? fb;
  static bool _bool(Object? v, bool fb) => v is bool ? v : fb;
  static double _num(Object? v, double fb, double lo, double hi) => v is num && v.isFinite ? v.toDouble().clamp(lo, hi).toDouble() : fb;

  /// Lenient: unknown / missing fields fall back to the v2.0 defaults.
  static TweetStyle fromJson(Object? m) {
    if (m is! Map) return const TweetStyle();
    return TweetStyle(
      theme: TweetTheme.values.where((e) => e.name == m['theme']).firstOrNull,
      weight: _enum(TweetWeight.values, m['weight'], TweetWeight.regular),
      textScale: _num(m['textScale'], 1, minScale, maxScale),
      tightLines: m['tightLines'] == true, boldName: m['boldName'] == true, textShadow: m['textShadow'] == true,
      borderWidth: _num(m['borderWidth'], 0, 0, maxBorder),
      borderColor: m['borderColor'] is int ? m['borderColor'] as int : 0xFFFFFFFF,
      accentStripe: m['accentStripe'] == true,
      accentColor: m['accentColor'] is int ? m['accentColor'] as int : 0xFF1D9BF0,
      shadow: _enum(TweetShadow.values, m['shadow'], TweetShadow.none),
      radius: _num(m['radius'], 0, 0, maxRadius),
      padding: _enum(TweetPadding.values, m['padding'], TweetPadding.normal),
      badge: _enum(TweetBadge.values, m['badge'], TweetBadge.blue),
      showMetrics: _bool(m['showMetrics'], true),
      showViews: _bool(m['showViews'], true),
      showReposts: _bool(m['showReposts'], true),
      showLikes: _bool(m['showLikes'], true),
      showReplies: _bool(m['showReplies'], true),
      showBookmarks: _bool(m['showBookmarks'], false),
      showQuotes: _bool(m['showQuotes'], false),
      showShareIcon: _bool(m['showShareIcon'], true),
      showMedia: _bool(m['showMedia'], true),
      highlightColor: m['highlightColor'] is int ? m['highlightColor'] as int : 0xFFFACC15,
    );
  }
}

/// Lays out and paints a crisp native quote card (dark or light) at [width] px. Returns the picture size.
class XQuoteCardPainter {
  XQuoteCardPainter(this.post, {this.dark = true, this.avatar, this.width = 1200, this.style = const TweetStyle(), this.media = const [], this.quotedAvatar, this.quotedMedia});
  final XPost post;

  /// v2.2.0 quote-tweet: decoded avatar and first photo of [XPost.quoted] (both optional).
  final ui.Image? quotedAvatar, quotedMedia;
  /// Decoded tweet photos (see [fetchTweetMediaImages]); at most [maxMedia] are drawn, and only when [TweetStyle.showMedia] is on.
  final List<ui.Image> media;
  final bool dark;
  final ui.Image? avatar;
  final double width;
  final TweetStyle style;

  TweetTheme get theme => style.theme ?? (dark ? TweetTheme.dark : TweetTheme.classic);
  Color get bg => switch (theme) {
        TweetTheme.classic => const Color(0xFFFFFFFF),
        TweetTheme.dark => const Color(0xFF000000),
        TweetTheme.boldBlack => const Color(0xFF000000),
        TweetTheme.breakingRed => const Color(0xFFC8102E),
        TweetTheme.editorialNavy => const Color(0xFF0B1F3A),
        TweetTheme.custom => Color(style.accentColor),
      };
  bool get _lightBg => bg.computeLuminance() > 0.5;
  Color get ink => theme == TweetTheme.dark ? const Color(0xFFE7E9EA) : theme == TweetTheme.classic ? const Color(0xFF0F1419) : (_lightBg ? const Color(0xFF0F1419) : const Color(0xFFFFFFFF));
  Color get sub => theme == TweetTheme.dark ? const Color(0xFF71767B) : theme == TweetTheme.classic ? const Color(0xFF536471) : (_lightBg ? const Color(0xFF536471) : const Color(0xCCFFFFFF));

  FontWeight get bodyWeight => switch (style.weight) { TweetWeight.regular => FontWeight.w400, TweetWeight.bold => FontWeight.w700, TweetWeight.heavy => FontWeight.w800 };
  double get _pad => switch (style.padding) { TweetPadding.compact => 20, TweetPadding.normal => 28, TweetPadding.spacious => 38 } * _k;
  double get _stripe => style.accentStripe ? 10 * _k : 0;
  double get _border => style.borderWidth * _k;
  double get _shadowPad => switch (style.shadow) { TweetShadow.none => 0, TweetShadow.soft => 14, TweetShadow.heavy => 28 } * _k;
  double get _left => _shadowPad + _border + _stripe + _pad;
  double get _cardW => width - 2 * _shadowPad;

  double get _k => width / 600; // design units: 600 px wide card
  TextPainter _tp(String t, double size, FontWeight w, Color c, {double? maxW, int? maxLines, double height = 1.3, List<Shadow>? shadows}) => TextPainter(
        text: TextSpan(text: t, style: TextStyle(fontFamily: 'Figtree', fontSize: size * _k, fontWeight: w, color: c, height: height, shadows: shadows)),
        textDirection: TextDirection.ltr,
        maxLines: maxLines,
        ellipsis: maxLines == null ? null : '…',
      )..layout(maxWidth: maxW ?? double.infinity);

  /// Contrast ink for text sitting on the highlight marker.
  Color get _markInk => Color(style.highlightColor).computeLuminance() > 0.5 ? const Color(0xFF111111) : const Color(0xFFFFFFFF);

  /// The tweet body: `==highlighted==` spans lose their markers (see [parseTweetHighlights]) and use [_markInk] on top of the marker pill
  /// painted by [paint]. Returns the painter plus the highlighted character ranges of the visible (marker-free) text.
  (TextPainter, List<TextRange>) _bodyTp(String raw, double size, FontWeight w, Color c, {required double maxW, required double height, List<Shadow>? shadows, int? maxLines}) {
    final parts = parseTweetHighlights(raw);
    final base = TextStyle(fontFamily: 'Figtree', fontSize: size * _k, fontWeight: w, color: c, height: height, shadows: shadows);
    final marks = <TextRange>[];
    var at = 0;
    final spans = <TextSpan>[];
    for (final p in parts) {
      if (p.text.isEmpty) continue;
      if (p.highlighted) {
        marks.add(TextRange(start: at, end: at + p.text.length));
        spans.add(TextSpan(text: p.text, style: base.copyWith(color: _markInk)));
      } else {
        spans.add(TextSpan(text: p.text));
      }
      at += p.text.length;
    }
    if (spans.isEmpty) spans.add(const TextSpan(text: ' '));
    final tp = TextPainter(text: TextSpan(style: base, children: spans), textDirection: TextDirection.ltr, maxLines: maxLines, ellipsis: maxLines == null ? null : '…')..layout(maxWidth: maxW);
    return (tp, marks);
  }

  void _paintMarks(Canvas c, TextPainter body, List<TextRange> marks, Offset origin) {
    if (marks.isEmpty) return;
    final paint = Paint()..color = Color(style.highlightColor)..isAntiAlias = true;
    for (final m in marks) {
      for (final b in body.getBoxesForSelection(TextSelection(baseOffset: m.start, extentOffset: m.end))) {
        final r = b.toRect();
        if (r.width <= 0) continue;
        final trim = r.height * 0.07;
        final box = Rect.fromLTRB(r.left - 4 * _k, r.top + trim, r.right + 4 * _k, r.bottom - trim).shift(origin);
        c.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(6 * _k)), paint);
      }
    }
  }

  bool get _badgeOn => post.verified && style.badge != TweetBadge.off;

  /// The enabled stats that have a value, in X order. Empty = no bar.
  List<(XMetricKind, int?)> get _metricEntries {
    if (!style.showMetrics) return const [];
    final e = <(XMetricKind, int?)>[
      if (style.showReplies && post.replies != null) (XMetricKind.reply, post.replies),
      if (style.showReposts && post.retweets != null) (XMetricKind.repost, post.retweets),
      if (style.showQuotes && post.quotes != null) (XMetricKind.quote, post.quotes),
      if (style.showLikes && post.likes != null) (XMetricKind.like, post.likes),
      if (style.showViews && post.views != null) (XMetricKind.views, post.views),
      if (style.showBookmarks && post.bookmarks != null) (XMetricKind.bookmark, post.bookmarks),
    ];
    final shareCounted = style.showShareIcon && post.shares != null;
    if (e.isEmpty && !shareCounted) return const [];
    if (style.showShareIcon) e.add((XMetricKind.share, post.shares));
    return e;
  }

  bool get hasMetricsBar => _metricEntries.isNotEmpty;
  List<ui.Image> get _photos => style.showMedia ? media.take(maxMedia).toList() : const [];
  bool get hasMedia => _photos.isNotEmpty;
  double get _mediaGap => 4 * _k;
  double get _mediaRadius => 16 * _k;

  /// Height of the photo block for a content width [w]. 1 photo: natural aspect clamped to 4:3..16:9; 2 / 4: 16:9 rows; 3: one tall + two stacked.
  double _mediaHeight(double w) {
    final p = _photos;
    if (p.isEmpty) return 0;
    switch (p.length) {
      case 1:
        final ratio = (p[0].width / math.max(1, p[0].height)).clamp(4 / 3, 16 / 9).toDouble();
        return w / ratio;
      case 2:
        return w * 0.6;
      case 3:
        return w * 0.62;
      default:
        return w * 9 / 16;
    }
  }

  /// Cell rectangles (relative to the block origin) for the current photo count.
  List<Rect> _mediaCells(double w, double h) {
    final g = _mediaGap;
    final half = (w - g) / 2, halfH = (h - g) / 2;
    return switch (_photos.length) {
      1 => [Rect.fromLTWH(0, 0, w, h)],
      2 => [Rect.fromLTWH(0, 0, half, h), Rect.fromLTWH(half + g, 0, half, h)],
      3 => [Rect.fromLTWH(0, 0, half, h), Rect.fromLTWH(half + g, 0, half, halfH), Rect.fromLTWH(half + g, halfH + g, half, halfH)],
      _ => [Rect.fromLTWH(0, 0, half, halfH), Rect.fromLTWH(half + g, 0, half, halfH), Rect.fromLTWH(0, halfH + g, half, halfH), Rect.fromLTWH(half + g, halfH + g, half, halfH)],
    };
  }

  void _paintMedia(Canvas c, double x, double y, double w, double h) {
    final cells = _mediaCells(w, h);
    final photos = _photos;
    for (var i = 0; i < cells.length && i < photos.length; i++) {
      final r = cells[i].shift(Offset(x, y));
      final rr = RRect.fromRectAndRadius(r, Radius.circular(_mediaRadius));
      c.save();
      c.clipRRect(rr);
      c.drawRect(r, Paint()..color = sub.withAlpha(40));
      drawXQuoteImageCover(c, r, photos[i]);
      c.restore();
      c.drawRRect(rr, Paint()..color = sub.withAlpha(70)..style = PaintingStyle.stroke..strokeWidth = math.max(1, _k));
    }
  }

  double get _ms => style.textScale.clamp(0.9, 1.25).toDouble();
  double get _metricIcon => 22 * _ms * _k;

  _MetricsLayout? _layoutMetrics(double avail) {
    final entries = _metricEntries;
    if (entries.isEmpty) return null;
    final items = [
      for (final (kind, n) in entries)
        (kind: kind, tp: n == null ? null : _tp(formatXMetric(n), 16 * _ms, FontWeight.w500, sub, maxLines: 1, height: 1.15)),
    ];
    final iconGap = 8 * _k, minGap = 22 * _k;
    double wOf(({XMetricKind kind, TextPainter? tp}) i) => _metricIcon + (i.tp == null ? 0 : iconGap + i.tp!.width);
    final rows = <List<({XMetricKind kind, TextPainter? tp})>>[[]];
    var used = 0.0;
    for (final i in items) {
      final w = wOf(i);
      if (rows.last.isNotEmpty && used + minGap + w > avail) {
        rows.add([]);
        used = 0;
      }
      used += (rows.last.isEmpty ? 0 : minGap) + w;
      rows.last.add(i);
    }
    var rowH = _metricIcon;
    for (final i in items) {
      if (i.tp != null) rowH = math.max(rowH, i.tp!.height);
    }
    final rowGap = 12 * _k;
    final barH = 16 * _k + 1 * _k + 14 * _k + rows.length * rowH + (rows.length - 1) * rowGap;
    return _MetricsLayout(rows: rows, rowH: rowH, rowGap: rowGap, barH: barH, iconGap: iconGap, minGap: minGap, avail: avail);
  }

  ({TextPainter name, TextPainter handle, TextPainter body, List<TextRange> marks, TextPainter? time, _MetricsLayout? metrics, double mediaH, _QuotedLayout? quoted, double height}) _layout() {
    final pad = _pad, av = 56 * _k;
    final right = _shadowPad + _border + pad;
    final textLeft = _left + av + 14 * _k;
    final nameMax = width - textLeft - right - (_badgeOn ? 26 * _k : 0);
    final name = _tp(post.name, style.boldName ? 21 : 19, style.boldName ? FontWeight.w900 : FontWeight.w800, ink, maxW: nameMax, maxLines: 1);
    final handle = _tp('@${post.handle}', 16, FontWeight.w400, sub, maxW: width - textLeft - right, maxLines: 1);
    final shadows = style.textShadow ? [Shadow(color: _lightBg ? const Color(0x33000000) : const Color(0x99000000), offset: Offset(0, 2 * _k), blurRadius: 4 * _k)] : null;
    final (body, marks) = _bodyTp(post.text.trim().isEmpty ? ' ' : post.text.trim(), 22 * style.textScale, bodyWeight, ink,
        maxW: width - _left - right, height: style.tightLines ? 1.18 : 1.38, shadows: shadows);
    final time = post.createdAt == null ? null : _tp(formatXTime(post.createdAt!), 15, FontWeight.w400, sub, maxW: width - _left - right, maxLines: 1);
    final metrics = _layoutMetrics(width - _left - right);
    final mediaH = _mediaHeight(width - _left - right);
    final quoted = _layoutQuoted(width - _left - right);
    final h = _shadowPad + _border + pad + av + 18 * _k + body.height + (mediaH == 0 ? 0 : 14 * _k + mediaH) + (quoted == null ? 0 : 14 * _k + quoted.height) + (time == null ? 0 : 16 * _k + time.height) + (metrics?.barH ?? 0) + pad + _border + _shadowPad * 1.4;
    return (name: name, handle: handle, body: body, marks: marks, time: time, metrics: metrics, mediaH: mediaH, quoted: quoted, height: h.ceilToDouble());
  }

  /// True when the nested quote-tweet card is drawn.
  bool get hasQuoted => post.quoted != null;

  _QuotedLayout? _layoutQuoted(double cw) {
    final q = post.quoted;
    if (q == null) return null;
    final qp = 14 * _k, av = 26 * _k;
    final inner = cw - 2 * qp;
    final badge = q.verified && style.badge != TweetBadge.off ? 22 * _k : 0.0;
    final name = _tp(q.name.isEmpty ? q.handle : q.name, 15.5, FontWeight.w800, ink, maxW: math.max(20 * _k, inner - av - 8 * _k - badge), maxLines: 1, height: 1.2);
    final meta = '@${q.handle}${q.createdAt == null ? '' : ' · ${formatXTime(q.createdAt!).split(' · ').last}'}';
    final rest = inner - av - 8 * _k - name.width - badge - 6 * _k;
    final handle = rest > 30 * _k ? _tp(meta, 14.5, FontWeight.w400, sub, maxW: rest, maxLines: 1, height: 1.2) : null;
    final txt = q.text.trim();
    final (body, marks) = _bodyTp(txt.isEmpty ? ' ' : txt, 17 * style.textScale, style.weight == TweetWeight.regular ? FontWeight.w400 : FontWeight.w600, ink, maxW: inner, height: style.tightLines ? 1.18 : 1.32, maxLines: 10);
    final img = style.showMedia ? quotedMedia : null;
    final mh = img == null ? 0.0 : inner / (img.width / math.max(1, img.height)).clamp(4 / 3, 16 / 9).toDouble();
    final headH = math.max(av, name.height);
    final h = qp + headH + 8 * _k + body.height + (mh == 0 ? 0 : 10 * _k + mh) + qp;
    return _QuotedLayout(name: name, handle: handle, body: body, marks: marks, mediaH: mh, headH: headH, height: h, avatar: av, pad: qp, badge: badge);
  }

  void _paintQuoted(Canvas c, _QuotedLayout l, double x, double y, double cw) {
    final q = post.quoted!;
    final box = RRect.fromRectAndRadius(Rect.fromLTWH(x, y, cw, l.height), Radius.circular(16 * _k));
    c.drawRRect(box, Paint()..color = ink.withAlpha(_lightBg ? 8 : 14));
    c.drawRRect(box, Paint()..color = sub.withAlpha(110)..style = PaintingStyle.stroke..strokeWidth = math.max(1, 1.2 * _k));
    final ax = x + l.pad, ay = y + l.pad;
    final center = Offset(ax + l.avatar / 2, ay + l.headH / 2);
    final img = quotedAvatar;
    if (img != null) {
      c.save();
      c.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: l.avatar / 2)));
      drawXQuoteImageCover(c, Rect.fromCircle(center: center, radius: l.avatar / 2), img);
      c.restore();
    } else {
      c.drawCircle(center, l.avatar / 2, Paint()..color = const Color(0xFF1D9BF0));
      final initial = _tp(q.name.isEmpty ? '?' : String.fromCharCode(q.name.runes.first).toUpperCase(), 12, FontWeight.w800, const Color(0xFFFFFFFF));
      initial.paint(c, center - Offset(initial.width / 2, initial.height / 2));
    }
    var nx = ax + l.avatar + 8 * _k;
    l.name.paint(c, Offset(nx, center.dy - l.name.height / 2));
    nx += l.name.width;
    if (l.badge > 0) {
      _badge(c, Offset(nx + 11 * _k, center.dy), 8 * _k);
      nx += l.badge;
    }
    l.handle?.paint(c, Offset(nx + 6 * _k, center.dy - l.handle!.height / 2));
    final by = ay + l.headH + 8 * _k;
    _paintMarks(c, l.body, l.marks, Offset(ax, by));
    l.body.paint(c, Offset(ax, by));
    final m = style.showMedia ? quotedMedia : null;
    if (m != null && l.mediaH > 0) {
      final r = Rect.fromLTWH(ax, by + l.body.height + 10 * _k, cw - 2 * l.pad, l.mediaH);
      final rr = RRect.fromRectAndRadius(r, Radius.circular(12 * _k));
      c.save();
      c.clipRRect(rr);
      drawXQuoteImageCover(c, r, m);
      c.restore();
    }
  }

  double get height => _layout().height;

  void paint(Canvas c) {
    final l = _layout();
    final pad = _pad, av = 56 * _k;
    final cardRect = Rect.fromLTWH(_shadowPad, _shadowPad, _cardW, l.height - _shadowPad * 2.4);
    final rr = RRect.fromRectAndRadius(cardRect, Radius.circular(style.radius * _k));
    if (style.shadow != TweetShadow.none) {
      final heavy = style.shadow == TweetShadow.heavy;
      c.drawRRect(rr.shift(Offset(0, (heavy ? 10 : 5) * _k)), Paint()..color = Color(heavy ? 0x8C000000 : 0x4D000000)..maskFilter = MaskFilter.blur(BlurStyle.normal, (heavy ? 16 : 8) * _k));
    }
    c.save();
    c.clipRRect(rr);
    c.drawRect(cardRect, Paint()..color = bg);
    if (style.accentStripe) c.drawRect(Rect.fromLTWH(cardRect.left, cardRect.top, _stripe + _border, cardRect.height), Paint()..color = Color(style.accentColor));
    c.restore();
    if (style.borderWidth > 0) c.drawRRect(rr.deflate(_border / 2), Paint()..color = Color(style.borderColor)..style = PaintingStyle.stroke..strokeWidth = _border);
    final top = _shadowPad + _border + pad;
    final center = Offset(_left + av / 2, top + av / 2);
    final img = avatar;
    if (img != null) {
      c.save();
      c.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: av / 2)));
      drawXQuoteImageCover(c, Rect.fromCircle(center: center, radius: av / 2), img);
      c.restore();
    } else {
      c.drawCircle(center, av / 2, Paint()..color = const Color(0xFF1D9BF0));
      final initial = _tp(post.name.isEmpty ? '?' : String.fromCharCode(post.name.runes.first).toUpperCase(), 24, FontWeight.w800, const Color(0xFFFFFFFF));
      initial.paint(c, center - Offset(initial.width / 2, initial.height / 2));
    }
    final textLeft = _left + av + 14 * _k;
    final nameY = top + 4 * _k;
    l.name.paint(c, Offset(textLeft, nameY));
    if (_badgeOn) _badge(c, Offset(textLeft + l.name.width + 13 * _k, nameY + l.name.height / 2), 10 * _k);
    l.handle.paint(c, Offset(textLeft, nameY + l.name.height + 1 * _k));
    final bodyY = top + av + 18 * _k;
    _paintMarks(c, l.body, l.marks, Offset(_left, bodyY));
    if (style.weight == TweetWeight.heavy) {
      // synthetic extra emboldening: a hairline offset pass thickens the w800 strokes into a genuinely heavy look
      c.save();
      c.translate(0.6 * _k, 0);
      l.body.paint(c, Offset(_left, bodyY));
      c.restore();
    }
    l.body.paint(c, Offset(_left, bodyY));
    var y = bodyY + l.body.height;
    if (l.mediaH > 0) {
      _paintMedia(c, _left, y + 14 * _k, width - _left - (_shadowPad + _border + pad), l.mediaH);
      y += 14 * _k + l.mediaH;
    }
    final ql = l.quoted;
    if (ql != null) {
      _paintQuoted(c, ql, _left, y + 14 * _k, width - _left - (_shadowPad + _border + pad));
      y += 14 * _k + ql.height;
    }
    l.time?.paint(c, Offset(_left, y + 16 * _k));
    final m = l.metrics;
    if (m != null) _paintMetrics(c, m, y + (l.time == null ? 0 : 16 * _k + l.time!.height));
  }

  void _paintMetrics(Canvas c, _MetricsLayout m, double y0) {
    final divY = y0 + 16 * _k;
    final x0 = _left;
    c.drawLine(Offset(x0, divY), Offset(x0 + m.avail, divY), Paint()..color = sub.withAlpha(style.borderWidth > 0 || theme == TweetTheme.boldBlack ? 90 : 60)..strokeWidth = math.max(1, _k));
    var y = divY + 1 * _k + 14 * _k;
    final ic = _metricIcon;
    for (var r = 0; r < m.rows.length; r++) {
      final row = m.rows[r];
      final widths = [for (final i in row) ic + (i.tp == null ? 0 : m.iconGap + i.tp!.width)];
      final total = widths.fold<double>(0, (a, b) => a + b);
      // A single-row bar is spread evenly like X; wrapped rows are packed left with a fixed gap.
      final gap = m.rows.length == 1 && row.length > 1 ? math.max(m.minGap, (m.avail - total) / (row.length - 1)) : m.minGap;
      var x = x0;
      for (var i = 0; i < row.length; i++) {
        final cy = y + m.rowH / 2;
        paintXMetricIcon(c, row[i].kind, Rect.fromCenter(center: Offset(x + ic / 2, cy), width: ic, height: ic), sub);
        final tp = row[i].tp;
        if (tp != null) tp.paint(c, Offset(x + ic + m.iconGap, cy - tp.height / 2));
        x += widths[i] + gap;
      }
      y += m.rowH + m.rowGap;
    }
  }

  Color get _badgeColor => switch (style.badge) { TweetBadge.gold => const Color(0xFFE2B719), TweetBadge.grey => const Color(0xFF829AAB), _ => const Color(0xFF1D9BF0) };

  void _badge(Canvas c, Offset center, double r) {
    final path = Path();
    for (var i = 0; i < 16; i++) {
      final a = i * math.pi / 8;
      final rr = i.isEven ? r : r * 0.82;
      final p = center + Offset(math.cos(a) * rr, math.sin(a) * rr);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    path.close();
    c.drawPath(path, Paint()..color = _badgeColor..isAntiAlias = true);
    final tick = Path()
      ..moveTo(center.dx - r * 0.42, center.dy + r * 0.02)
      ..lineTo(center.dx - r * 0.1, center.dy + r * 0.34)
      ..lineTo(center.dx + r * 0.46, center.dy - r * 0.3);
    c.drawPath(tick, Paint()..color = const Color(0xFFFFFFFF)..style = PaintingStyle.stroke..strokeWidth = r * 0.22..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
  }

  /// Renders to lossless PNG bytes.
  /// Always at least [minWidth] px wide (default [kXQuoteExportWidth]) so the card and its photos stay sharp on 1080p / 4K exports;
  /// the layout is resolution independent, so the aspect ratio is unchanged.
  Future<({Uint8List png, int width, int height})> toPng({double minWidth = kXQuoteExportWidth}) async {
    if (width < minWidth) return XQuoteCardPainter(post, dark: dark, avatar: avatar, width: minWidth, style: style, media: media, quotedAvatar: quotedAvatar, quotedMedia: quotedMedia).toPng(minWidth: minWidth);
    final h = height;
    final rec = ui.PictureRecorder();
    paint(Canvas(rec, Rect.fromLTWH(0, 0, width, h)));
    final img = await rec.endRecording().toImage(width.round(), h.round());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return (png: bytes!.buffer.asUint8List(), width: width.round(), height: h.round());
  }
}

/// The paint every tweet photo and avatar is drawn with: high-quality (bicubic / mipmapped) sampling, anti-aliased.
Paint xQuoteImagePaint() => Paint()
  ..filterQuality = FilterQuality.high
  ..isAntiAlias = true;

/// Draws [img] into [dst] with BoxFit.cover semantics (centered crop, never stretched) using [xQuoteImagePaint].
void drawXQuoteImageCover(Canvas c, Rect dst, ui.Image img) {
  final iw = img.width.toDouble(), ih = img.height.toDouble();
  if (iw <= 0 || ih <= 0 || dst.isEmpty) return;
  final s = math.max(dst.width / iw, dst.height / ih);
  final sw = dst.width / s, sh = dst.height / s;
  c.drawImageRect(img, Rect.fromLTWH((iw - sw) / 2, (ih - sh) / 2, sw, sh), dst, xQuoteImagePaint());
}

/// Pixel size of the card the painter would produce, so callers can size previews / overlays without painting.
Size measureXQuoteSize(XPost post, {bool dark = true, double width = 1200, TweetStyle style = const TweetStyle(), List<ui.Image> media = const []}) =>
    Size(width, XQuoteCardPainter(post, dark: dark, width: width, style: style, media: media).height);

enum XMetricKind { reply, repost, quote, like, views, bookmark, share }

class _QuotedLayout {
  _QuotedLayout({required this.name, required this.handle, required this.body, required this.marks, required this.mediaH, required this.headH, required this.height, required this.avatar, required this.pad, required this.badge});
  final TextPainter name, body;
  final TextPainter? handle;
  final List<TextRange> marks;
  final double mediaH, headH, height, avatar, pad, badge;
}

class _MetricsLayout {
  _MetricsLayout({required this.rows, required this.rowH, required this.rowGap, required this.barH, required this.iconGap, required this.minGap, required this.avail});
  final List<List<({XMetricKind kind, TextPainter? tp})>> rows;
  final double rowH, rowGap, barH, iconGap, minGap, avail;
}

/// Draws a crisp vector stat icon into [box] (a square) with stroked paths on the Canvas. No fonts or assets.
void paintXMetricIcon(Canvas c, XMetricKind kind, Rect box, Color color) {
  c.save();
  c.translate(box.left, box.top);
  c.scale(box.width / 24, box.height / 24);
  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.9
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  switch (kind) {
    case XMetricKind.reply:
      c.drawPath(
          Path()
            ..moveTo(9, 4)
            ..lineTo(15, 4)
            ..cubicTo(18.9, 4, 21.5, 6.6, 21.5, 10.2)
            ..cubicTo(21.5, 13.6, 19.2, 16, 15.8, 16.2)
            ..lineTo(12.5, 16.2)
            ..lineTo(8, 20.5)
            ..lineTo(8, 16.2)
            ..cubicTo(4.7, 15.9, 2.5, 13.5, 2.5, 10.2)
            ..cubicTo(2.5, 6.6, 5.1, 4, 9, 4)
            ..close(),
          stroke);
    case XMetricKind.repost:
      c.drawPath(
          Path()
            ..moveTo(4, 11.5)
            ..lineTo(4, 8.5)
            ..cubicTo(4, 6.8, 5.2, 5.8, 7, 5.8)
            ..lineTo(18.5, 5.8)
            ..moveTo(15.2, 2.6)
            ..lineTo(18.5, 5.8)
            ..lineTo(15.2, 9)
            ..moveTo(20, 12.5)
            ..lineTo(20, 15.5)
            ..cubicTo(20, 17.2, 18.8, 18.2, 17, 18.2)
            ..lineTo(5.5, 18.2)
            ..moveTo(8.8, 15)
            ..lineTo(5.5, 18.2)
            ..lineTo(8.8, 21.4),
          stroke);
    case XMetricKind.quote:
      for (final dx in [0.0, 9.0]) {
        c.drawPath(
            Path()
              ..moveTo(10.5 + dx - 1, 6.5)
              ..lineTo(4.5 + dx - 1, 6.5)
              ..lineTo(4.5 + dx - 1, 12.5)
              ..lineTo(7.5 + dx - 1, 12.5)
              ..cubicTo(7.5 + dx - 1, 15.5, 6.2 + dx - 1, 17, 4 + dx - 1, 18),
            stroke);
      }
    case XMetricKind.like:
      c.drawPath(
          Path()
            ..moveTo(12, 20.6)
            ..cubicTo(5.2, 15.6, 2.5, 11.6, 2.5, 8)
            ..cubicTo(2.5, 5.3, 4.6, 3.4, 7, 3.4)
            ..cubicTo(9.2, 3.4, 11, 4.7, 12, 6.7)
            ..cubicTo(13, 4.7, 14.8, 3.4, 17, 3.4)
            ..cubicTo(19.4, 3.4, 21.5, 5.3, 21.5, 8)
            ..cubicTo(21.5, 11.6, 18.8, 15.6, 12, 20.6)
            ..close(),
          stroke);
    case XMetricKind.views:
      c.drawPath(
          Path()
            ..moveTo(5.5, 20)
            ..lineTo(5.5, 12)
            ..moveTo(12, 20)
            ..lineTo(12, 4)
            ..moveTo(18.5, 20)
            ..lineTo(18.5, 9),
          stroke..strokeWidth = 2.4);
    case XMetricKind.bookmark:
      c.drawPath(
          Path()
            ..moveTo(6, 3.8)
            ..lineTo(18, 3.8)
            ..lineTo(18, 20.8)
            ..lineTo(12, 16.2)
            ..lineTo(6, 20.8)
            ..close(),
          stroke);
    case XMetricKind.share:
      c.drawPath(
          Path()
            ..moveTo(12, 15)
            ..lineTo(12, 3)
            ..moveTo(7.8, 7.2)
            ..lineTo(12, 3)
            ..lineTo(16.2, 7.2)
            ..moveTo(7, 11)
            ..lineTo(5, 11)
            ..lineTo(5, 20.5)
            ..lineTo(19, 20.5)
            ..lineTo(19, 11)
            ..lineTo(17, 11),
          stroke);
  }
  c.restore();
}



/// One run of tweet text: [highlighted] runs came from `==...==` and have lost their markers.
class TweetTextPart {
  const TweetTextPart(this.text, this.highlighted);
  final String text;
  final bool highlighted;
  @override
  bool operator ==(Object other) => other is TweetTextPart && other.text == text && other.highlighted == highlighted;
  @override
  int get hashCode => Object.hash(text, highlighted);
  @override
  String toString() => highlighted ? '[[$text]]' : text;
}

/// Splits tweet text on `==highlight==` markers (same rule as the headline's cc::stripHighlights): an opening `==` only counts when a closing
/// `==` follows, an unmatched `==` stays as literal text, and empty highlights (`====`) vanish. Joining the part texts gives the visible text.
List<TweetTextPart> parseTweetHighlights(String text) {
  final out = <TweetTextPart>[];
  final buf = StringBuffer();
  var on = false;
  void flush() {
    if (buf.isNotEmpty) out.add(TweetTextPart(buf.toString(), on));
    buf.clear();
  }

  var i = 0;
  while (i < text.length) {
    if (text.startsWith('==', i)) {
      if (on) {
        flush();
        on = false;
        i += 2;
        continue;
      }
      if (text.indexOf('==', i + 2) >= 0) {
        flush();
        on = true;
        i += 2;
        continue;
      }
    }
    buf.write(text[i]);
    i++;
  }
  flush();
  return out;
}

/// The visible tweet text: every `==highlight==` marker removed.
String stripTweetHighlights(String text) => parseTweetHighlights(text).map((p) => p.text).join();
