import 'dart:convert';
import 'dart:math' as math;

/// Wave 2 Phase A pure logic (no Flutter, no FFI): project duplicate, the 6 card styles, sticker / badge
/// overlays, Before / After compare and the multi-slide carousel model. The C++ core re-validates
/// every value written through EditorSession.set, so these helpers only build well-formed JSON.

// ------------------------------------------------------------------ #20 duplicate
String _id(String prefix, DateTime now) => '${prefix}_${now.microsecondsSinceEpoch.toRadixString(36)}';

/// "<Title> (Copy)", or "(Copy 2)", "(Copy 3)"... when that name is already taken.
String copyName(String name, Iterable<String> taken) {
  var base = name.replaceFirst(RegExp(r' \(Copy(?: \d+)?\)$'), '').trim();
  if (base.isEmpty) base = 'Untitled';
  final names = taken.toSet();
  var n = '$base (Copy)';
  for (var i = 2; names.contains(n); i++) {
    n = '$base (Copy $i)';
  }
  return n.length > 80 ? n.substring(0, 80) : n;
}

/// A clone of [doc] (layout, card style, brand kit, socials, tags, folder, media references, stickers)
/// with a fresh id, copy name and new timestamps.
Map<String, dynamic> duplicateDocument(Map<String, dynamic> doc, {DateTime? now, Iterable<String> takenNames = const []}) {
  final t = now ?? DateTime.now();
  final d = jsonDecode(jsonEncode(doc)) as Map<String, dynamic>;
  final stamp = t.toUtc().toIso8601String();
  d['id'] = _id('prj', t);
  d['name'] = copyName('${doc['name'] ?? 'Untitled'}', takenNames);
  d['createdAt'] = stamp;
  d['updatedAt'] = stamp;
  return d;
}

/// Per-project prefs that hold media references keyed by project id (copied onto a duplicate).
const projectPrefKeys = ['poster', 'clip'];

// ------------------------------------------------------------------ #17 card styles
const cardStyleIds = ['newsroom', 'minimal', 'fullBleed', 'splitScreen', 'pullQuote', 'magazine'];

/// Current card style: video posts keep it in /video/frame, photo graphics in /card/style.
String cardStyleOf(Map<String, dynamic> doc) {
  if (doc['kind'] == 'caption-card') return 'newsroom';
  final video = doc['video'], card = doc['card'];
  final Object? v = doc['kind'] == 'video' ? (video is Map ? video['frame'] : null) : (card is Map ? card['style'] : null);
  return v is String && cardStyleIds.contains(v) ? v : 'newsroom';
}

/// (pointer, value) to write for [style]; photo posts write the whole /card object in one set.
(String, Object) cardStylePatch(Map<String, dynamic> doc, String style, Map<String, dynamic> Function() defaultCard) {
  if (doc['kind'] == 'video') return ('/video/frame', style);
  final c = doc['card'] is Map ? Map<String, dynamic>.from(doc['card'] as Map) : defaultCard();
  c['style'] = style;
  return ('/card', c);
}

// ------------------------------------------------------------------ #18 stickers / badges
const badgeTypes = <(String, String)>[
  ('swipe', 'SWIPE →'), ('live', 'LIVE'), ('exclusive', 'EXCLUSIVE'), ('breaking', 'BREAKING'), ('verified', 'VERIFIED'), ('source', 'SOURCE'),
];

class StickerOps {
  StickerOps._();
  static List<Map<String, dynamic>> of(Map<String, dynamic> doc) =>
      [for (final o in (doc['overlays'] as List?) ?? const []) Map<String, dynamic>.from(o as Map)];

  static Map<String, dynamic> _base(String kind, DateTime now, int n) => {
        'id': 'stk_${now.microsecondsSinceEpoch.toRadixString(36)}_$n',
        'kind': kind,
        'assetId': null,
        'badgeType': null,
        'label': '',
        'x': 0.5,
        'y': (0.3 + 0.06 * (n % 5)).clamp(0.0, 1.0),
        'scale': 1.0,
        'rotation': 0.0,
        'opacity': 1.0,
        'aspect': 1.0,
      };

  static List<Map<String, dynamic>> addBadge(List<Map<String, dynamic>> l, String type, {DateTime? now}) =>
      [...l, _base('badge', now ?? DateTime.now(), l.length)..['badgeType'] = type];

  static List<Map<String, dynamic>> addImage(List<Map<String, dynamic>> l, String assetId, double aspect, {DateTime? now}) => [
        ...l,
        _base('image', now ?? DateTime.now(), l.length)
          ..['assetId'] = assetId
          ..['aspect'] = aspect.clamp(0.1, 10.0),
      ];

  static List<Map<String, dynamic>> update(List<Map<String, dynamic>> l, String id, Map<String, dynamic> patch) =>
      [for (final o in l) o['id'] == id ? {...o, ...patch} : o];

  static List<Map<String, dynamic>> remove(List<Map<String, dynamic>> l, String id) => [for (final o in l) if (o['id'] != id) o];

  /// Moves sticker [id] by a frame-unit delta, clamped to the frame (normalised x / y).
  static List<Map<String, dynamic>> moveBy(List<Map<String, dynamic>> l, String id, double dx, double dy, double fw, double fh) => [
        for (final o in l)
          o['id'] == id
              ? {
                  ...o,
                  'x': (((o['x'] as num).toDouble() * fw + dx) / fw).clamp(0.0, 1.0),
                  'y': (((o['y'] as num).toDouble() * fh + dy) / fh).clamp(0.0, 1.0),
                }
              : o
      ];

  /// Topmost sticker (from the core's layout "stickers") under [x], [y] (frame units), or null.
  static String? hitTest(List<dynamic> boxes, double x, double y, {double slop = 12}) {
    for (final b in boxes.reversed) {
      final m = b as Map;
      final w = (m['width'] as num).toDouble(), h = (m['height'] as num).toDouble();
      final cx = (m['cx'] as num).toDouble(), cy = (m['cy'] as num).toDouble();
      final r = ((m['rotation'] as num?) ?? 0).toDouble() * math.pi / 180;
      final px = x - cx, py = y - cy;
      final lx = px * math.cos(r) + py * math.sin(r), ly = -px * math.sin(r) + py * math.cos(r);
      if (lx.abs() <= w / 2 + slop && ly.abs() <= h / 2 + slop) return '${m['id']}';
    }
    return null;
  }
}

// ------------------------------------------------------------------ #19 before / after
Map<String, dynamic> defaultCompare() => {
      'enabled': false,
      'secondAssetId': null,
      'orientation': 'sideBySide',
      'splitPos': 0.5,
      'labelA': 'BEFORE',
      'labelB': 'AFTER',
      'showLabels': true,
      'dividerWidth': 4,
    };

Map<String, dynamic> compareOf(Map<String, dynamic> doc) => {...defaultCompare(), ...?(doc['compare'] as Map?)?.cast<String, dynamic>()};

Map<String, dynamic> comparePatch(Map<String, dynamic> doc, Map<String, dynamic> patch) {
  final c = {...compareOf(doc), ...patch};
  c['splitPos'] = ((c['splitPos'] as num).toDouble().clamp(0.2, 0.8) * 100).round() / 100;
  return c;
}

// ------------------------------------------------------------------ #16 carousel
const minSlides = 2, maxSlides = 10;

/// Ordered slide project ids of one carousel (each slide is a normal photo project, so single-slide
/// projects stay untouched). Stored in the "carousels" pref as {carouselId: [projectIds]}.
class Carousel {
  Carousel(this.id, List<String> slides) : slides = List.of(slides);
  final String id;
  final List<String> slides;

  int indexOf(String projectId) => slides.indexOf(projectId);
  bool get canAdd => slides.length < maxSlides;
  bool get canRemove => slides.length > minSlides;

  /// Inserts [projectId] after [after] (or at the end). Returns false at 10 slides.
  bool add(String projectId, {String? after}) {
    if (!canAdd || slides.contains(projectId)) return false;
    final i = after == null ? -1 : slides.indexOf(after);
    i < 0 ? slides.add(projectId) : slides.insert(i + 1, projectId);
    return true;
  }

  bool remove(String projectId) {
    if (!canRemove) return false;
    return slides.remove(projectId);
  }

  /// Moves a slide one step left (-1) or right (+1).
  bool move(String projectId, int dir) {
    final i = slides.indexOf(projectId), j = i + dir;
    if (i < 0 || j < 0 || j >= slides.length) return false;
    slides[i] = slides[j];
    slides[j] = projectId;
    return true;
  }
}

Map<String, Carousel> carouselsFrom(Object? pref) {
  final out = <String, Carousel>{};
  if (pref is Map) {
    pref.forEach((k, v) {
      if (v is List) out['$k'] = Carousel('$k', [for (final s in v) '$s']);
    });
  }
  return out;
}

Object carouselsToPref(Map<String, Carousel> m) => {for (final e in m.entries) e.key: e.value.slides};

Carousel? carouselOf(Map<String, Carousel> m, String projectId) {
  for (final c in m.values) {
    if (c.slides.contains(projectId)) return c;
  }
  return null;
}

/// "slide_01.png", "slide_02.png"...
String slideFileName(int index, {String prefix = ''}) => '${prefix}slide_${(index + 1).toString().padLeft(2, '0')}.png';

/// Copies the shared look (brand kit, card style, colors, fonts, socials, canvas size) from [from] onto
/// slide [to], keeping the slide's own photo, headline, quote image, stickers and before / after.
Map<String, dynamic> syncLook(Map<String, dynamic> from, Map<String, dynamic> to) {
  final d = jsonDecode(jsonEncode(to)) as Map<String, dynamic>;
  final src = jsonDecode(jsonEncode(from)) as Map<String, dynamic>;
  final srcBlocks = (src['blocks'] as List).cast<Map>();
  d['blocks'] = [
    for (final b0 in (d['blocks'] as List))
      () {
        final b = Map<String, dynamic>.from(b0 as Map);
        final s = srcBlocks.where((x) => x['role'] == b['role']).firstOrNull;
        if (s != null) {
          for (final k in ['align', 'color', 'fill', 'font']) {
            b[k] = s[k];
          }
          if (b['role'] == 'masthead' || b['role'] == 'footer') b['text'] = s['text'];
        }
        return b;
      }(),
  ];
  d['showFooter'] = src['showFooter'];
  final ownOverlay = Map<String, dynamic>.from(d['overlay'] as Map);
  final overlay = Map<String, dynamic>.from(src['overlay'] as Map)
    ..remove('centerX')
    ..remove('centerY');
  for (final k in ['centerX', 'centerY']) {
    if (ownOverlay.containsKey(k)) overlay[k] = ownOverlay[k];
  }
  d['overlay'] = overlay;
  final canvas = Map<String, dynamic>.from(d['canvas'] as Map);
  canvas['aspectRatio'] = src['canvas']['aspectRatio'];
  canvas['height'] = src['canvas']['height'];
  d['canvas'] = canvas;
  if (src['card'] is Map) {
    final own = d['card'] is Map ? Map<String, dynamic>.from(d['card'] as Map) : <String, dynamic>{};
    final card = Map<String, dynamic>.from(src['card'] as Map);
    card['quoteAssetId'] = own['quoteAssetId'];
    card['quoteAspect'] = own['quoteAspect'];
    card['quoteScale'] = own['quoteScale'] ?? 1;
    d['card'] = card;
  }
  return d;
}
