import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'x_quote.dart';

/// v2.1 Universal Blog & Post import: pulls the title, source credit, author, featured image and excerpt
/// out of any shared / pasted link natively (Dart http + HTML metadata parsing, no WebView).

const creditPrefixes = ['Source', 'Credit', 'Via', 'From'];

/// What the sharing app sent: the first http(s) URL and any text around it (often the post title).
class SharedLink {
  const SharedLink(this.url, this.sharedTitle);
  final String? url;
  final String sharedTitle;
}

final _urlRe = RegExp(r'''https?://[^\s<>"'\u201c\u201d]+''', caseSensitive: false);

/// Extracts the first http:// or https:// URL from shared text (trailing punctuation trimmed) and keeps the
/// rest as a fallback title ("Breaking: ... https://example.com/post" -> title "Breaking: ...").
SharedLink parseSharedText(String raw) {
  final m = _urlRe.firstMatch(raw);
  if (m == null) {
    final t = raw.trim();
    final bare = RegExp(r'^(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)+(?:/\S*)?$', caseSensitive: false);
    if (bare.hasMatch(t) && t.contains('.')) return SharedLink('https://$t', '');
    return SharedLink(null, cleanSharedTitle(t));
  }
  var url = m.group(0)!;
  while (url.isNotEmpty && '.,;:!?)]}\''.contains(url[url.length - 1])) {
    if (url.endsWith(')') && '('.allMatches(url).length >= ')'.allMatches(url).length) break;
    url = url.substring(0, url.length - 1);
  }
  final rest = '${raw.substring(0, m.start)} ${raw.substring(m.end)}'.replaceAll(_urlRe, ' ');
  return SharedLink(url, cleanSharedTitle(rest));
}

/// Tidies the text a sharing app put next to the URL ("Check out this post: ...", trailing " -").
String cleanSharedTitle(String t) {
  var s = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceFirst(RegExp(r'^(check out|read|look at|shared|sharing)( this post| this article| this)?\s*[:\-–—]?\s*', caseSensitive: false), '');
  s = s.replaceAll(RegExp(r'\s*[\-–—|:]\s*$'), '').replaceAll(RegExp(r'^["“”]+|["“”]+$'), '').trim();
  return s;
}

const _namedEntities = {
  'amp': '&', 'quot': '"', 'apos': "'", 'lt': '<', 'gt': '>', 'nbsp': ' ', 'mdash': '—', 'ndash': '–', 'hellip': '…',
  'lsquo': '‘', 'rsquo': '’', 'ldquo': '“', 'rdquo': '”', 'laquo': '«', 'raquo': '»', 'copy': '©', 'reg': '®', 'trade': '™',
  'bull': '•', 'middot': '·', 'eacute': 'é', 'egrave': 'è', 'aacute': 'á', 'oacute': 'ó', 'uacute': 'ú', 'iacute': 'í',
  'ntilde': 'ñ', 'uuml': 'ü', 'ouml': 'ö', 'auml': 'ä', 'ccedil': 'ç', 'pound': '£', 'euro': '€', 'yen': '¥', 'cent': '¢', 'deg': '°',
};

/// Decodes HTML entities (&amp; &quot; &#39; &#x2019; &mdash; ...).
String decodeEntities(String s) => s.replaceAllMapped(RegExp(r'&(#[xX][0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]*);'), (m) {
      final e = m.group(1)!;
      if (e.startsWith('#')) {
        final hex = e.length > 1 && (e[1] == 'x' || e[1] == 'X');
        final code = int.tryParse(hex ? e.substring(2) : e.substring(1), radix: hex ? 16 : 10);
        if (code == null || code <= 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return m.group(0)!;
        return String.fromCharCode(code);
      }
      return _namedEntities[e] ?? _namedEntities[e.toLowerCase()] ?? m.group(0)!;
    });

String _clean(String? s) => s == null ? '' : decodeEntities(decodeEntities(s.replaceAll(RegExp(r'<[^>]*>'), ' '))).replaceAll(RegExp(r'\s+'), ' ').trim();

/// Clean host for a credit: lower-case, without www. / m. / amp. / mobile.
String cleanDomain(String url) {
  final u = Uri.tryParse(url.trim());
  var h = (u?.host ?? '').toLowerCase();
  if (h.isEmpty) return '';
  while (true) {
    final next = h.replaceFirst(RegExp(r'^(www\d?|m|amp|mobile)\.'), '');
    if (next == h || !next.contains('.')) break;
    h = next;
  }
  return h;
}

/// Everything the import sheet shows. Fields are already cleaned + entity-decoded.
class PostMetadata {
  PostMetadata({required this.sourceUrl, required this.sourceDomain, this.title = '', this.siteName = '', this.author = '', this.imageUrl, this.imageUrls = const [], this.excerpt = '', this.fetched = false, this.error, this.xPost});
  final String sourceUrl, sourceDomain;
  String title, siteName, author, excerpt;
  String? imageUrl, error;

  /// Every photo the post offers (an X post can have up to 4); [imageUrl] is the first. A blog has at most its one featured image.
  List<String> imageUrls;

  /// The fetched X / Twitter post (text, author, traffic counts, photos) when the link is a tweet, so the tweet card / stats are one tap away without re-fetching.
  XPost? xPost;
  bool fetched;

  bool get isXPost => xPost != null;

  /// Site name for the credit: the parsed name, else the clean domain.
  String get creditName => siteName.trim().isNotEmpty ? siteName.trim() : sourceDomain;

  String creditLine({String prefix = 'Source', bool withAuthor = true}) => formatCredit(creditName, author: withAuthor ? author : '', prefix: prefix);
}

/// "Source: Daily Monitor" or "Source: Daily Monitor • Jane Doe" (short, distinct, human author only).
String formatCredit(String site, {String author = '', String prefix = 'Source'}) {
  final p = creditPrefixes.contains(prefix) ? prefix : 'Source';
  final s = site.trim();
  if (s.isEmpty) return '';
  final a = author.trim();
  final useAuthor = a.isNotEmpty && a.length <= 40 && isHumanName(a) && a.toLowerCase() != s.toLowerCase() && !s.toLowerCase().contains(a.toLowerCase());
  return useAuthor ? '$p: $s • $a' : '$p: $s';
}

/// Swaps the "Source:" / "Credit:" / "Via:" / "From:" prefix of an existing credit line (or adds one).
String switchCreditPrefix(String line, String prefix) {
  final body = line.trim().replaceFirst(RegExp(r'^(source|credit|via|from)\s*:\s*', caseSensitive: false), '');
  if (body.isEmpty) return '';
  return '$prefix: $body';
}

/// Which prefix chip a credit line uses ("Source" when it has none).
String creditPrefixOf(String line) {
  final m = RegExp(r'^(source|credit|via|from)\s*:', caseSensitive: false).firstMatch(line.trim());
  if (m == null) return 'Source';
  final w = m.group(1)!.toLowerCase();
  return creditPrefixes.firstWhere((p) => p.toLowerCase() == w);
}

bool isHumanName(String a) =>
    a.trim().isNotEmpty && !a.contains('://') && !a.startsWith('www.') && !a.contains('@') && !RegExp(r'\.(com|org|net|co|io)\b').hasMatch(a.toLowerCase()) && RegExp(r'[A-Za-z\u00C0-\u024F\u0400-\u04FF]').hasMatch(a);

// ---------------------------------------------------------------- HTML parsing
final _attrRe = RegExp(r'''([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+))''');
Map<String, String> _attrs(String tag) {
  final out = <String, String>{};
  for (final m in _attrRe.allMatches(tag)) {
    out[m.group(1)!.toLowerCase()] = m.group(3) ?? m.group(4) ?? m.group(5) ?? '';
  }
  return out;
}

Map<String, String> _metaTags(String html) {
  final meta = <String, String>{};
  for (final m in RegExp(r'<meta\b[^>]*>', caseSensitive: false).allMatches(html)) {
    final a = _attrs(m.group(0)!);
    final key = (a['property'] ?? a['name'] ?? a['itemprop'] ?? '').toLowerCase().trim();
    final content = a['content'];
    if (key.isEmpty || content == null || content.trim().isEmpty) continue;
    meta.putIfAbsent(key, () => content);
  }
  return meta;
}

List<Map<String, dynamic>> _jsonLd(String html) {
  final out = <Map<String, dynamic>>[];
  void walk(Object? v) {
    if (v is List) {
      for (final x in v) {
        walk(x);
      }
    } else if (v is Map) {
      final m = v.cast<String, dynamic>();
      out.add(m);
      if (m['@graph'] != null) walk(m['@graph']);
      if (m['mainEntity'] is Map) walk(m['mainEntity']);
    }
  }

  for (final m in RegExp(r'''<script\b[^>]*type\s*=\s*["']?application/ld\+json["']?[^>]*>([\s\S]*?)<\/script>''', caseSensitive: false).allMatches(html)) {
    var body = m.group(1)!.trim();
    if (body.startsWith('<!--')) body = body.replaceFirst('<!--', '').replaceFirst(RegExp(r'-->\s*$'), '');
    try {
      walk(jsonDecode(body));
    } on Object {
      try {
        walk(jsonDecode(body.replaceAll(RegExp(r'[\u0000-\u001f]'), ' ')));
      } on Object {
        // malformed JSON-LD is common; ignore it
      }
    }
  }
  return out;
}

const _articleTypes = {'article', 'newsarticle', 'blogposting', 'socialmediaposting', 'reportagenewsarticle', 'analysisnewsarticle', 'opinionnewsarticle', 'techarticle', 'scholarlyarticle', 'liveblogposting', 'posting', 'discussionforumposting', 'videoobject', 'webpage'};

bool _isArticle(Map<String, dynamic> m, {bool includeWebPage = false}) {
  final t = m['@type'];
  final types = t is List ? t.map((e) => '$e'.toLowerCase()) : ['${t ?? ''}'.toLowerCase()];
  return types.any((x) => _articleTypes.contains(x) && (includeWebPage || x != 'webpage'));
}

String _typeOf(Map<String, dynamic> m) => '${m['@type'] ?? ''}'.toLowerCase();

String _nameOf(Object? v) {
  if (v is String) return v;
  if (v is Map) return '${v['name'] ?? ''}';
  if (v is List && v.isNotEmpty) {
    final names = [for (final x in v) _nameOf(x)].where((s) => s.trim().isNotEmpty).toList();
    return names.take(2).join(', ');
  }
  return '';
}

String? _imageOf(Object? v) {
  if (v is String) return v;
  if (v is Map) return (v['url'] ?? v['contentUrl'])?.toString();
  if (v is List && v.isNotEmpty) return _imageOf(v.first);
  return null;
}

/// Strips a trailing " | Site Name" / " - Site Name" / " — Site Name" from a page title.
String stripTitleSuffix(String title, {String siteName = '', String domain = ''}) {
  final t = title.trim();
  final seps = RegExp(r'\s+[|\-–—·•]\s+');
  final matches = seps.allMatches(t).toList();
  if (matches.isEmpty) return t;
  final last = t.substring(matches.last.end).trim();
  final l = last.toLowerCase();
  final site = siteName.trim().toLowerCase();
  final domRoot = domain.toLowerCase().split('.').first;
  final looksLikeSite = (site.isNotEmpty && (l == site || l.contains(site) || site.contains(l))) ||
      (domRoot.isNotEmpty && l.replaceAll(RegExp(r'[^a-z0-9]'), '').contains(domRoot.replaceAll('-', ''))) ||
      (last.split(' ').length <= 3 && t.substring(matches.last.end).trim().length < t.substring(0, matches.last.start).trim().length);
  if (!looksLikeSite) return t;
  final head = t.substring(0, matches.last.start).trim();
  return head.length >= 8 ? head : t;
}

/// Parses metadata out of [html] fetched from [finalUrl]; [oembed] (optional) fills gaps; [sharedTitle] is the last resort.
PostMetadata parsePostHtml(String html, {required String finalUrl, Map<String, dynamic>? oembed, String sharedTitle = '', String? originalUrl}) {
  final meta = _metaTags(html);
  final ld = _jsonLd(html);
  final article = ld.where((m) => _isArticle(m)).firstOrNull ?? ld.where((m) => _isArticle(m, includeWebPage: true)).firstOrNull;
  final org = ld.where((m) => _typeOf(m) == 'organization' || _typeOf(m) == 'newsmediaorganization').firstOrNull;
  final websiteLd = ld.where((m) => _typeOf(m) == 'website').firstOrNull;
  final domain = cleanDomain(finalUrl).isNotEmpty ? cleanDomain(finalUrl) : cleanDomain(originalUrl ?? '');
  String mt(String k) => _clean(meta[k]);

  var site = mt('og:site_name');
  if (site.isEmpty && article != null) site = _clean(_nameOf(article['publisher']));
  if (site.isEmpty && org != null) site = _clean('${org['name'] ?? ''}');
  if (site.isEmpty && websiteLd != null) site = _clean('${websiteLd['name'] ?? ''}');
  if (site.isEmpty && oembed != null) site = _clean('${oembed['provider_name'] ?? ''}');
  if (site.isEmpty) {
    final tw = mt('twitter:site').replaceFirst('@', '');
    if (tw.isNotEmpty && !tw.contains('/')) site = tw;
  }
  if (site.isEmpty) site = mt('application-name');

  var title = mt('og:title');
  if (title.isEmpty) title = mt('twitter:title');
  if (title.isEmpty && article != null) title = _clean('${article['headline'] ?? article['name'] ?? ''}');
  if (title.isEmpty && oembed != null) title = _clean('${oembed['title'] ?? ''}');
  if (title.isEmpty) {
    final h1 = RegExp(r'<h1\b[^>]*>([\s\S]*?)</h1>', caseSensitive: false).firstMatch(html);
    if (h1 != null) title = _clean(h1.group(1));
  }
  if (title.isEmpty) {
    final t = RegExp(r'<title\b[^>]*>([\s\S]*?)</title>', caseSensitive: false).firstMatch(html);
    if (t != null) title = _clean(t.group(1));
  }
  title = stripTitleSuffix(title, siteName: site, domain: domain);
  if (title.isEmpty) title = sharedTitle.trim();

  var author = article != null ? _clean(_nameOf(article['author'] ?? article['creator'])) : '';
  if (!isHumanName(author)) author = mt('author');
  if (!isHumanName(author)) author = mt('article:author');
  if (!isHumanName(author) && oembed != null) author = _clean('${oembed['author_name'] ?? ''}');
  if (!isHumanName(author)) author = '';

  String? image;
  for (final k in ['og:image:secure_url', 'og:image', 'og:image:url', 'twitter:image', 'twitter:image:src']) {
    final v = meta[k];
    if (v != null && v.trim().isNotEmpty) {
      image = decodeEntities(v.trim());
      break;
    }
  }
  image ??= article != null ? _imageOf(article['image'] ?? article['thumbnailUrl']) : null;
  image ??= oembed != null && oembed['thumbnail_url'] is String ? oembed['thumbnail_url'] as String : null;
  if (image != null) image = resolveUrl(finalUrl, image);

  var excerpt = mt('og:description');
  if (excerpt.isEmpty) excerpt = mt('description');
  if (excerpt.isEmpty) excerpt = mt('twitter:description');
  if (excerpt.isEmpty && article != null) excerpt = _clean('${article['description'] ?? ''}');

  return PostMetadata(sourceUrl: originalUrl ?? finalUrl, sourceDomain: domain, title: title, siteName: site, author: author, imageUrl: image, excerpt: excerpt, fetched: true);
}

/// Resolves a (possibly relative / protocol-relative) URL against the page URL; null when it is not http(s).
String? resolveUrl(String base, String ref) {
  try {
    final r = Uri.parse(base).resolve(ref.trim());
    return r.scheme == 'http' || r.scheme == 'https' ? r.toString() : null;
  } on Object {
    return null;
  }
}

/// Known oEmbed endpoints for sites that serve minimal HTML to plain HTTP clients.
Uri? oembedEndpoint(String url) {
  final d = cleanDomain(url);
  final e = Uri.encodeComponent(url);
  if (d == 'youtube.com' || d == 'youtu.be' || d == 'music.youtube.com') return Uri.parse('https://www.youtube.com/oembed?format=json&url=$e');
  if (d == 'reddit.com' || d == 'old.reddit.com' || d == 'redd.it') return Uri.parse('https://www.reddit.com/oembed?url=$e');
  if (d == 'tiktok.com' || d.endsWith('.tiktok.com')) return Uri.parse('https://www.tiktok.com/oembed?url=$e');
  if (d == 'vimeo.com') return Uri.parse('https://vimeo.com/api/oembed.json?url=$e');
  if (d == 'x.com' || d == 'twitter.com') return Uri.parse('https://publish.twitter.com/oembed?omit_script=1&dnt=1&url=$e');
  if (d == 'soundcloud.com') return Uri.parse('https://soundcloud.com/oembed?format=json&url=$e');
  if (d == 'open.spotify.com' || d == 'spotify.com') return Uri.parse('https://open.spotify.com/oembed?url=$e');
  return null;
}

const mobileUserAgent = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Decodes a body as UTF-8 (charset header / <meta charset> aware), falling back to Latin-1.
String decodeBody(List<int> bytes, String? contentType) {
  final ct = (contentType ?? '').toLowerCase();
  var cs = RegExp(r'charset=([\w-]+)').firstMatch(ct)?.group(1);
  if (cs == null) {
    final head = latin1.decode(bytes.take(4096).toList(), allowInvalid: true).toLowerCase();
    cs = RegExp(r'''<meta[^>]+charset=["']?([\w-]+)''').firstMatch(head)?.group(1);
  }
  if (cs == 'iso-8859-1' || cs == 'latin1' || cs == 'windows-1252' || cs == 'latin-1') return latin1.decode(bytes, allowInvalid: true);
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes, allowInvalid: true);
  }
}

class FetchedPage {
  FetchedPage(this.status, this.body, this.finalUrl);
  final int status;
  final String body, finalUrl;
}

/// GET with a mobile browser User-Agent, manual redirect following (up to [maxRedirects] hops) and one overall timeout.
Future<FetchedPage> fetchPage(http.Client c, String url, {Duration timeout = const Duration(seconds: 10), int maxRedirects = 5, int maxBytes = 3 * 1024 * 1024}) async {
  var current = Uri.parse(url);
  final deadline = DateTime.now().add(timeout);
  Duration left() {
    final d = deadline.difference(DateTime.now());
    if (d.isNegative) throw TimeoutException('timed out');
    return d;
  }

  for (var hop = 0; hop <= maxRedirects; hop++) {
    final req = http.Request('GET', current)
      ..followRedirects = false
      ..headers.addAll({
        'User-Agent': mobileUserAgent,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.8,*/*;q=0.7',
        'Accept-Language': 'en-US,en;q=0.9',
      });
    final res = await c.send(req).timeout(left());
    final loc = res.headers['location'];
    if (res.statusCode >= 300 && res.statusCode < 400 && loc != null) {
      await res.stream.drain<void>();
      current = current.resolve(loc);
      continue;
    }
    final bytes = <int>[];
    await for (final chunk in res.stream.timeout(left())) {
      bytes.addAll(chunk);
      if (bytes.length >= maxBytes) break;
    }
    return FetchedPage(res.statusCode, decodeBody(bytes, res.headers['content-type']), current.toString());
  }
  throw const HttpException('Too many redirects');
}

/// Removes trailing t.co links and a trailing media link (pic.twitter.com / twimg) that X appends to a post.
/// Links in the middle of the text, and emojis, stay.
String stripTrailingTcoLinks(String text) {
  var s = text.replaceAll('\u00A0', ' ').trimRight();
  final re = RegExp(r'(?:\s*https?://(?:t\.co/\w+|pic\.twitter\.com/\S+|pbs\.twimg\.com/\S+|video\.twimg\.com/\S+))+\s*$', caseSensitive: false);
  while (re.hasMatch(s)) {
    s = s.replaceFirst(re, '').trimRight();
  }
  return s.trim();
}

/// "Source: X (@handle)" style credit pieces for a tweet: site name and the author's "Name (@handle)".
String xAuthorLine(XPost p) {
  final h = p.handle.replaceAll('@', '').trim();
  final n = p.name.trim();
  if (h.isEmpty) return n;
  return n.isEmpty || n.toLowerCase() == h.toLowerCase() ? '@$h' : '$n (@$h)';
}

/// Blog-style metadata for an X / Twitter post: the tweet text as the headline, "X (@handle)" as the credit site,
/// "Name (@handle)" as the author and the tweet photo(s) as the featured image(s).
PostMetadata postMetadataFromX(XPost post, String url) {
  final h = post.handle.replaceAll('@', '').trim();
  final photos = post.mediaSources;
  return PostMetadata(
    sourceUrl: url,
    sourceDomain: 'x.com',
    title: stripTrailingTcoLinks(post.text),
    siteName: h.isEmpty ? 'X' : 'X (@$h)',
    author: xAuthorLine(post),
    imageUrl: photos.isEmpty ? null : photos.first,
    imageUrls: photos,
    excerpt: '',
    fetched: true,
    xPost: post,
  );
}

/// Fetches + parses a shared link (blog, news, social). X / Twitter status links go through [fetchXPost] (full text, photos,
/// traffic counts) instead of generic HTML scraping. Never throws.
Future<PostMetadata> fetchPostMetadata(String rawShared, {http.Client? client, Duration timeout = const Duration(seconds: 10), Future<XPost> Function(String url)? fetchX}) async {
  final shared = parseSharedText(rawShared);
  final url = shared.url;
  if (url != null && parseXStatusUrl(url) != null) {
    try {
      final post = await (fetchX ?? (u) => fetchXPost(u, client: client))(url);
      return postMetadataFromX(post, url);
    } on Object {
      // X API is down / the post is private: fall through to the generic importer (oEmbed + HTML) as before
    }
  }
  return importPost(rawShared, client: client, timeout: timeout);
}

/// Fetches + parses a shared link. Never throws: a blocked (403), offline or timed-out site still returns the
/// clean-domain credit and whatever title text came with the link, with [PostMetadata.error] set.
Future<PostMetadata> importPost(String rawShared, {http.Client? client, Duration timeout = const Duration(seconds: 10)}) async {
  final shared = parseSharedText(rawShared);
  final url = shared.url;
  if (url == null) {
    return PostMetadata(sourceUrl: '', sourceDomain: '', title: shared.sharedTitle, error: 'No link found. Paste a link that starts with http:// or https://');
  }
  final c = client ?? http.Client();
  try {
    final endpoint = oembedEndpoint(url);
    Future<Map<String, dynamic>?> oembed() async {
      if (endpoint == null) return null;
      try {
        final r = await fetchPage(c, endpoint.toString(), timeout: timeout);
        if (r.status != 200) return null;
        final j = jsonDecode(r.body);
        return j is Map ? j.cast<String, dynamic>() : null;
      } on Object {
        return null;
      }
    }

    final oeFuture = oembed();
    FetchedPage? page;
    Object? err;
    try {
      page = await fetchPage(c, url, timeout: timeout);
    } on Object catch (e) {
      err = e;
    }
    final oe = await oeFuture;
    if (page != null && page.status >= 200 && page.status < 300) {
      return parsePostHtml(page.body, finalUrl: page.finalUrl, oembed: oe, sharedTitle: shared.sharedTitle, originalUrl: url);
    }
    final md = PostMetadata(sourceUrl: url, sourceDomain: cleanDomain(url), title: shared.sharedTitle);
    if (oe != null) {
      final t = _clean('${oe['title'] ?? ''}');
      if (t.isNotEmpty) md.title = t;
      md.siteName = _clean('${oe['provider_name'] ?? ''}');
      final a = _clean('${oe['author_name'] ?? ''}');
      md.author = isHumanName(a) ? a : '';
      md.imageUrl = oe['thumbnail_url'] is String ? resolveUrl(url, oe['thumbnail_url'] as String) : null;
      md.fetched = true;
    } else {
      md.error = page != null
          ? 'The site answered ${page.status}; using the link domain as the credit.'
          : 'Could not reach the site (${err is TimeoutException ? 'timed out' : 'offline'}); using the link domain as the credit.';
    }
    return md;
  } finally {
    if (client == null) c.close();
  }
}

/// Downloads the featured image to [path]; returns the path or null (never throws).
Future<String?> downloadImage(String url, String path, {http.Client? client, Duration timeout = const Duration(seconds: 15)}) async {
  final c = client ?? http.Client();
  try {
    // X photos: ask for the full-resolution original (name=orig) and fall back to the plain URL. The bytes are written untouched below.
    final res = await getFullResImage(c, url, timeout: timeout, headers: {'User-Agent': mobileUserAgent, 'Accept': 'image/png,image/jpeg,image/*;q=0.8'});
    if (res == null) return null;
    final b = res.bodyBytes;
    if (b.length < 64) return null;
    final isPng = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E, isJpg = b[0] == 0xFF && b[1] == 0xD8;
    if (!isPng && !isJpg) return null;  // the C++ renderer decodes PNG + JPEG
    await File(path).writeAsBytes(b, flush: true);
    return path;
  } on Object {
    return null;
  } finally {
    if (client == null) c.close();
  }
}

/// The document "credit" object written by the sheet / editor.
Map<String, Object> creditJson({required String text, String url = '', bool show = true, String prefix = 'Source'}) =>
    {'text': text, 'url': url, 'show': show, 'prefix': creditPrefixes.contains(prefix) ? prefix : 'Source'};
