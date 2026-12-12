import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

/// A public X / Twitter post, fetched from its status link.
class XPost {
  XPost({required this.id, required this.name, required this.handle, required this.text, this.avatarUrl, this.verified = false, this.createdAt});
  final String id;
  String name, handle, text;
  final String? avatarUrl;
  bool verified;
  DateTime? createdAt;
}

/// Parses x.com / twitter.com / mobile / fxtwitter / vxtwitter status links. Returns (handle, statusId) or null.
(String, String)? parseXStatusUrl(String input) {
  final m = RegExp(r'(?:https?://)?(?:www\.|mobile\.|m\.)?(?:x|twitter|fxtwitter|vxtwitter|fixupx)\.com/([A-Za-z0-9_]{1,15})/status(?:es)?/(\d{5,25})', caseSensitive: false)
      .firstMatch(input.trim());
  if (m == null) return null;
  return (m.group(1)!, m.group(2)!);
}

class XFetchError implements Exception {
  XFetchError(this.message);
  final String message;
  @override
  String toString() => message;
}

String _unescape(String s) => s.replaceAll('&amp;', '&').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&#39;', "'").replaceAll('&nbsp;', ' ');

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
    final fx = await getJson('https://api.fxtwitter.com/$handle/status/$id');
    final t = fx?['tweet'];
    if (t is Map) {
      final a = (t['author'] as Map?) ?? const {};
      return XPost(
        id: id,
        name: '${a['name'] ?? handle}',
        handle: '${a['screen_name'] ?? handle}',
        text: _unescape('${(t['raw_text'] is Map ? (t['raw_text'] as Map)['text'] : null) ?? t['text'] ?? ''}'),
        avatarUrl: a['avatar_url'] as String?,
        verified: (a['verification'] is Map && (a['verification'] as Map)['verified'] == true) || a['verified'] == true,
        createdAt: t['created_timestamp'] is num ? DateTime.fromMillisecondsSinceEpoch(((t['created_timestamp'] as num) * 1000).round()) : null,
      );
    }
    final vx = await getJson('https://api.vxtwitter.com/$handle/status/$id');
    if (vx != null && vx['text'] is String) {
      return XPost(
        id: id,
        name: '${vx['user_name'] ?? handle}',
        handle: '${vx['user_screen_name'] ?? handle}',
        text: _unescape(vx['text'] as String),
        avatarUrl: vx['user_profile_image_url'] as String?,
        createdAt: vx['date_epoch'] is num ? DateTime.fromMillisecondsSinceEpoch(((vx['date_epoch'] as num) * 1000).round()) : null,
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

String formatXTime(DateTime t) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'} · ${months[t.month - 1]} ${t.day}, ${t.year}';
}

/// Lays out and paints a crisp native quote card (dark or light) at [width] px. Returns the picture size.
class XQuoteCardPainter {
  XQuoteCardPainter(this.post, {this.dark = true, this.avatar, this.width = 1200});
  final XPost post;
  final bool dark;
  final ui.Image? avatar;
  final double width;

  Color get bg => dark ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
  Color get ink => dark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419);
  Color get sub => dark ? const Color(0xFF71767B) : const Color(0xFF536471);

  double get _k => width / 600; // design units: 600 px wide card
  TextPainter _tp(String t, double size, FontWeight w, Color c, {double? maxW, int? maxLines, double height = 1.3}) => TextPainter(
        text: TextSpan(text: t, style: TextStyle(fontFamily: 'Figtree', fontSize: size * _k, fontWeight: w, color: c, height: height)),
        textDirection: TextDirection.ltr,
        maxLines: maxLines,
        ellipsis: maxLines == null ? null : '…',
      )..layout(maxWidth: maxW ?? double.infinity);

  ({TextPainter name, TextPainter handle, TextPainter body, TextPainter? time, double height}) _layout() {
    final pad = 28 * _k, av = 56 * _k;
    final textLeft = pad + av + 14 * _k;
    final nameMax = width - textLeft - pad - (post.verified ? 26 * _k : 0);
    final name = _tp(post.name, 19, FontWeight.w800, ink, maxW: nameMax, maxLines: 1);
    final handle = _tp('@${post.handle}', 16, FontWeight.w400, sub, maxW: width - textLeft - pad, maxLines: 1);
    final body = _tp(post.text.trim().isEmpty ? ' ' : post.text.trim(), 22, FontWeight.w400, ink, maxW: width - 2 * pad, height: 1.38);
    final time = post.createdAt == null ? null : _tp(formatXTime(post.createdAt!), 15, FontWeight.w400, sub, maxW: width - 2 * pad, maxLines: 1);
    final h = pad + av + 18 * _k + body.height + (time == null ? 0 : 16 * _k + time.height) + pad;
    return (name: name, handle: handle, body: body, time: time, height: h.ceilToDouble());
  }

  double get height => _layout().height;

  void paint(Canvas c) {
    final l = _layout();
    final pad = 28 * _k, av = 56 * _k;
    c.drawRect(Rect.fromLTWH(0, 0, width, l.height), Paint()..color = bg);
    final center = Offset(pad + av / 2, pad + av / 2);
    final img = avatar;
    if (img != null) {
      c.save();
      c.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: av / 2)));
      paintImage(canvas: c, rect: Rect.fromCircle(center: center, radius: av / 2), image: img, fit: BoxFit.cover, filterQuality: FilterQuality.high);
      c.restore();
    } else {
      c.drawCircle(center, av / 2, Paint()..color = const Color(0xFF1D9BF0));
      final initial = _tp(post.name.isEmpty ? '?' : String.fromCharCode(post.name.runes.first).toUpperCase(), 24, FontWeight.w800, const Color(0xFFFFFFFF));
      initial.paint(c, center - Offset(initial.width / 2, initial.height / 2));
    }
    final textLeft = pad + av + 14 * _k;
    final nameY = pad + 4 * _k;
    l.name.paint(c, Offset(textLeft, nameY));
    if (post.verified) _badge(c, Offset(textLeft + l.name.width + 13 * _k, nameY + l.name.height / 2), 10 * _k);
    l.handle.paint(c, Offset(textLeft, nameY + l.name.height + 1 * _k));
    final bodyY = pad + av + 18 * _k;
    l.body.paint(c, Offset(pad, bodyY));
    l.time?.paint(c, Offset(pad, bodyY + l.body.height + 16 * _k));
  }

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
    c.drawPath(path, Paint()..color = const Color(0xFF1D9BF0)..isAntiAlias = true);
    final tick = Path()
      ..moveTo(center.dx - r * 0.42, center.dy + r * 0.02)
      ..lineTo(center.dx - r * 0.1, center.dy + r * 0.34)
      ..lineTo(center.dx + r * 0.46, center.dy - r * 0.3);
    c.drawPath(tick, Paint()..color = const Color(0xFFFFFFFF)..style = PaintingStyle.stroke..strokeWidth = r * 0.22..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
  }

  /// Renders to lossless PNG bytes.
  Future<({Uint8List png, int width, int height})> toPng() async {
    final h = height;
    final rec = ui.PictureRecorder();
    paint(Canvas(rec, Rect.fromLTWH(0, 0, width, h)));
    final img = await rec.endRecording().toImage(width.round(), h.round());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return (png: bytes!.buffer.asUint8List(), width: width.round(), height: h.round());
  }
}
