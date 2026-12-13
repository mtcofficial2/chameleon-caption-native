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

  static const minScale = 0.8, maxScale = 1.5, maxBorder = 8.0, maxRadius = 32.0;
  static const borderColors = [0xFFFFFFFF, 0xFFE5484D, 0xFFF5B301, 0xFF1D9BF0, 0xFF000000];

  /// One tap "Bold Tweet": heavy weight, pure-black high-contrast theme, gold border + red stripe, punchy 1.3x.
  static const bold = TweetStyle(
    theme: TweetTheme.boldBlack, weight: TweetWeight.heavy, textScale: 1.3, tightLines: true, boldName: true, textShadow: true,
    borderWidth: 4, borderColor: 0xFFF5B301, accentStripe: true, accentColor: 0xFFE5484D, shadow: TweetShadow.heavy, radius: 18, padding: TweetPadding.spacious, badge: TweetBadge.gold,
  );

  bool get isDefault => toJson().toString() == const TweetStyle().toJson().toString();

  TweetStyle copyWith({Object? theme = _keep, TweetWeight? weight, double? textScale, bool? tightLines, bool? boldName, bool? textShadow, double? borderWidth, int? borderColor, bool? accentStripe, int? accentColor, TweetShadow? shadow, double? radius, TweetPadding? padding, TweetBadge? badge}) => TweetStyle(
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
      );
  static const _keep = Object();

  Map<String, Object?> toJson() => {
        'theme': theme?.name, 'weight': weight.name, 'textScale': textScale, 'tightLines': tightLines, 'boldName': boldName, 'textShadow': textShadow,
        'borderWidth': borderWidth, 'borderColor': borderColor, 'accentStripe': accentStripe, 'accentColor': accentColor, 'shadow': shadow.name,
        'radius': radius, 'padding': padding.name, 'badge': badge.name,
      };

  static T _enum<T extends Enum>(List<T> values, Object? v, T fb) => values.where((e) => e.name == v).firstOrNull ?? fb;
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
    );
  }
}

/// Lays out and paints a crisp native quote card (dark or light) at [width] px. Returns the picture size.
class XQuoteCardPainter {
  XQuoteCardPainter(this.post, {this.dark = true, this.avatar, this.width = 1200, this.style = const TweetStyle()});
  final XPost post;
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

  bool get _badgeOn => post.verified && style.badge != TweetBadge.off;

  ({TextPainter name, TextPainter handle, TextPainter body, TextPainter? time, double height}) _layout() {
    final pad = _pad, av = 56 * _k;
    final right = _shadowPad + _border + pad;
    final textLeft = _left + av + 14 * _k;
    final nameMax = width - textLeft - right - (_badgeOn ? 26 * _k : 0);
    final name = _tp(post.name, style.boldName ? 21 : 19, style.boldName ? FontWeight.w900 : FontWeight.w800, ink, maxW: nameMax, maxLines: 1);
    final handle = _tp('@${post.handle}', 16, FontWeight.w400, sub, maxW: width - textLeft - right, maxLines: 1);
    final shadows = style.textShadow ? [Shadow(color: _lightBg ? const Color(0x33000000) : const Color(0x99000000), offset: Offset(0, 2 * _k), blurRadius: 4 * _k)] : null;
    final body = _tp(post.text.trim().isEmpty ? ' ' : post.text.trim(), 22 * style.textScale, bodyWeight, ink,
        maxW: width - _left - right, height: style.tightLines ? 1.18 : 1.38, shadows: shadows);
    final time = post.createdAt == null ? null : _tp(formatXTime(post.createdAt!), 15, FontWeight.w400, sub, maxW: width - _left - right, maxLines: 1);
    final h = _shadowPad + _border + pad + av + 18 * _k + body.height + (time == null ? 0 : 16 * _k + time.height) + pad + _border + _shadowPad * 1.4;
    return (name: name, handle: handle, body: body, time: time, height: h.ceilToDouble());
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
      paintImage(canvas: c, rect: Rect.fromCircle(center: center, radius: av / 2), image: img, fit: BoxFit.cover, filterQuality: FilterQuality.high);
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
    if (style.weight == TweetWeight.heavy) {
      // synthetic extra emboldening: a hairline offset pass thickens the w800 strokes into a genuinely heavy look
      c.save();
      c.translate(0.6 * _k, 0);
      l.body.paint(c, Offset(_left, bodyY));
      c.restore();
    }
    l.body.paint(c, Offset(_left, bodyY));
    l.time?.paint(c, Offset(_left, bodyY + l.body.height + 16 * _k));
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
