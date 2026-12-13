import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_state.dart';
import 'engine/engine.dart';
import 'wave2.dart';

/// v2.2.1 Wave 3B: shape & arrow annotations, free-floating text layers, eyedropper sampling, rotate / flip of the main
/// photo or clip, headline case + length tools. Shapes and text layers are crisp transparent PNGs attached as ordinary
/// C++ image stickers ("overlays"), so drag / pinch / rotate / undo and PNG, JPEG and MP4 exports all work unchanged;
/// their editable spec lives in the per-project pref `layer:<overlayId>`.

// ------------------------------------------------------------------ #4 rotate / flip
/// Clockwise rotation then screen-axis mirrors (same order as the C++ bgTransformSource and Kotlin bgCorner).
class BgXform {
  const BgXform([this.rotation = 0, this.flipH = false, this.flipV = false]);
  final int rotation;
  final bool flipH, flipV;

  static BgXform of(Map<String, dynamic> doc) {
    final t = doc['bgTransform'];
    if (t is! Map) return const BgXform();
    final r = ((((t['rotation'] as num?) ?? 0) / 90).round() % 4 + 4) % 4 * 90;
    return BgXform(r, t['flipH'] == true, t['flipV'] == true);
  }

  bool get identity => rotation == 0 && !flipH && !flipV;
  int get quarterTurns => rotation ~/ 90;
  bool get swapsAxes => rotation == 90 || rotation == 270;
  double get mirrorX => flipH ? -1 : 1;
  double get mirrorY => flipV ? -1 : 1;

  /// Rotates what is on screen another 90 degrees clockwise: R90 * Mh = Mv * R90, so the mirrors swap axes.
  BgXform rotated() => BgXform((rotation + 90) % 360, flipV, flipH);
  BgXform toggledH() => BgXform(rotation, !flipH, flipV);
  BgXform toggledV() => BgXform(rotation, flipH, !flipV);

  Map<String, Object> toJson() => {'rotation': rotation, 'flipH': flipH, 'flipV': flipV};

  /// Args for the native exporters (exportVideo, exportPhotoVideo, coverFrame).
  Map<String, Object> exportArgs() => {'bgRotation': rotation, 'bgFlipH': flipH, 'bgFlipV': flipV};

  /// Source pixel for destination (dx, dy) in a w x h source (mirrors the C++ helper; used by tests).
  (int, int) source(int w, int h, int dx, int dy) {
    final dw = swapsAxes ? h : w, dh = swapsAxes ? w : h;
    final x = flipH ? dw - 1 - dx : dx, y = flipV ? dh - 1 - dy : dy;
    switch (rotation) {
      case 90:
        return (y, h - 1 - x);
      case 180:
        return (w - 1 - x, h - 1 - y);
      case 270:
        return (w - 1 - y, x);
      default:
        return (x, y);
    }
  }

  @override
  bool operator ==(Object other) => other is BgXform && other.rotation == rotation && other.flipH == flipH && other.flipV == flipV;
  @override
  int get hashCode => Object.hash(rotation, flipH, flipV);
}

/// Exporter args for [doc] (empty for the identity so older native code paths are untouched).
Map<String, Object> bgXformExportArgs(Map<String, dynamic> doc) {
  final t = BgXform.of(doc);
  return t.identity ? const {} : t.exportArgs();
}

// ------------------------------------------------------------------ #5 headline case + length
const _smallWords = {'a', 'an', 'and', 'as', 'at', 'but', 'by', 'for', 'in', 'nor', 'of', 'on', 'or', 'so', 'the', 'to', 'up', 'via', 'vs', 'yet'};
final _word = RegExp(r"[A-Za-z\u00C0-\u024F0-9]+(?:['\u2019][A-Za-z\u00C0-\u024F]+)*");

bool _hasLower(String s) => s != s.toUpperCase();
bool _isAcronym(String w) => w.length >= 2 && w == w.toUpperCase() && w != w.toLowerCase();
String _cap(String w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1).toLowerCase();

/// UPPERCASE; ==highlight== markers are not letters, so they survive untouched.
String headlineUpper(String s) => s.toUpperCase();

/// Title Case: every word capitalised, short joining words lower-case (except first / last / after a colon or dash),
/// acronyms (NASA, UN) kept when the headline is not all caps. ==markers== are preserved.
String headlineTitle(String s) {
  final keepAcr = _hasLower(s);
  final ms = _word.allMatches(s).toList();
  final b = StringBuffer();
  var last = 0;
  for (var i = 0; i < ms.length; i++) {
    final m = ms[i];
    b.write(s.substring(last, m.start));
    final w = m.group(0)!;
    final lower = w.toLowerCase();
    final boundary = i == 0 || i == ms.length - 1 || RegExp(r'[:.!?\u2014\u2013-]\s*(==)?\s*$').hasMatch(s.substring(0, m.start));
    if (keepAcr && _isAcronym(w)) {
      b.write(w);
    } else if (!boundary && _smallWords.contains(lower)) {
      b.write(lower);
    } else {
      b.write(_cap(w));
    }
    last = m.end;
  }
  b.write(s.substring(last));
  return b.toString();
}

/// Sentence case: the first letter of each sentence capitalised, the rest lower-case (acronyms and "I" kept when the
/// headline is not all caps). ==markers== are preserved.
String headlineSentence(String s) {
  final keepAcr = _hasLower(s);
  final b = StringBuffer();
  var last = 0;
  var start = true;
  for (final m in _word.allMatches(s)) {
    final gap = s.substring(last, m.start);
    if (RegExp(r'[.!?]').hasMatch(gap)) start = true;
    b.write(gap);
    final w = m.group(0)!;
    final lw = w.toLowerCase();
    if (keepAcr && _isAcronym(w)) {
      b.write(w);
    } else if (lw == 'i' || lw.startsWith("i'") || lw.startsWith('i\u2019')) {
      b.write('I${lw.substring(1)}');
    } else if (start) {
      b.write(_cap(w));
    } else {
      b.write(lw);
    }
    start = false;
    last = m.end;
  }
  b.write(s.substring(last));
  return b.toString();
}

enum HeadlineCase { upper, title, sentence }

String applyHeadlineCase(String s, HeadlineCase c) => switch (c) {
      HeadlineCase.upper => headlineUpper(s),
      HeadlineCase.title => headlineTitle(s),
      HeadlineCase.sentence => headlineSentence(s),
    };

/// Live counter under the headline: visible characters (==markers== excluded) and words.
class HeadlineStats {
  const HeadlineStats(this.chars, this.words);
  final int chars, words;
  static const longChars = 90, longWords = 16;

  factory HeadlineStats.of(String s) {
    final plain = s.replaceAll('==', '').trim();
    final words = plain.isEmpty ? 0 : plain.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    return HeadlineStats(plain.runes.length, words);
  }

  bool get isLong => chars > longChars || words > longWords;
  String get label => '$chars ${chars == 1 ? 'char' : 'chars'} · $words ${words == 1 ? 'word' : 'words'}';
  String? get hint => isLong ? 'Long headline - shorter lines read faster on mobile' : null;
}

// ------------------------------------------------------------------ #3 eyedropper
String hex2(int v) => v.clamp(0, 255).toRadixString(16).padLeft(2, '0');

/// '#rrggbb' of pixel (x, y) (clamped to the image) in straight-alpha RGBA bytes.
String sampleHex(Uint8List rgba, int w, int h, int x, int y) {
  final cx = x.clamp(0, w - 1), cy = y.clamp(0, h - 1);
  final i = (cy * w + cx) * 4;
  return '#${hex2(rgba[i])}${hex2(rgba[i + 1])}${hex2(rgba[i + 2])}';
}

/// A decoded image ready for sampling.
class SampleImage {
  SampleImage(this.image, this.rgba);
  final ui.Image image;
  final Uint8List rgba;
  int get width => image.width;
  int get height => image.height;
  String hexAt(int x, int y) => sampleHex(rgba, width, height, x, y);

  static Future<SampleImage?> of(ui.Image image) async {
    final bd = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (bd == null) return null;
    return SampleImage(image, bd.buffer.asUint8List());
  }

  static Future<SampleImage?> fromFile(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final f = await codec.getNextFrame();
      return await of(f.image);
    } on Object {
      return null;
    }
  }
}

/// Where the eyedropper reads its picture: set by the open editor (rendered preview frame, or the video cover frame).
class EyedropperSource {
  EyedropperSource._();
  static Future<SampleImage?> Function()? current;
}

/// '#rrggbb' -> Color.
Color colorOfHex(String hex) {
  final h = hex.replaceFirst('#', '');
  final v = int.tryParse(h.length == 6 ? 'ff$h' : h, radix: 16) ?? 0xff000000;
  return Color(v);
}

String hexOfColor(Color c) => '#${hex2((c.r * 255).round())}${hex2((c.g * 255).round())}${hex2((c.b * 255).round())}';

/// A valid 3- / 6-digit hex typed by the user -> '#rrggbb' (null when it is not a colour).
String? parseHexInput(String s) {
  var h = s.trim().replaceFirst('#', '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{3}$|^[0-9a-f]{6}$').hasMatch(h)) return null;
  if (h.length == 3) h = h.split('').map((c) => c + c).join();
  return '#$h';
}

// ------------------------------------------------------------------ #1 shapes
enum ShapeKind { arrow, circle, rect, line }

const shapeLabels = {ShapeKind.arrow: 'Arrow', ShapeKind.circle: 'Circle / Ring', ShapeKind.rect: 'Rectangle', ShapeKind.line: 'Line'};
const annotationColors = ['#ff3b30', '#ffd60a', '#ffffff', '#111111', '#0a84ff', '#30d158', '#ff9f0a', '#bf5af2'];

class ShapeSpec {
  const ShapeSpec({this.kind = ShapeKind.arrow, this.color = '#ff3b30', this.stroke = 24, this.fill = false, this.fillColor = '#ff3b30', this.fillOpacity = 0.3});
  final ShapeKind kind;
  final String color;
  /// Stroke thickness in px per 1000 px of shape width (4..80).
  final double stroke;
  final bool fill;
  final String fillColor;
  final double fillOpacity;

  ShapeSpec copyWith({ShapeKind? kind, String? color, double? stroke, bool? fill, String? fillColor, double? fillOpacity}) => ShapeSpec(
      kind: kind ?? this.kind, color: color ?? this.color, stroke: stroke ?? this.stroke, fill: fill ?? this.fill,
      fillColor: fillColor ?? this.fillColor, fillOpacity: fillOpacity ?? this.fillOpacity);

  Map<String, Object> toJson() => {'kind': kind.name, 'color': color, 'stroke': stroke, 'fill': fill, 'fillColor': fillColor, 'fillOpacity': fillOpacity};

  static ShapeSpec fromJson(Map m) => ShapeSpec(
        kind: ShapeKind.values.where((k) => k.name == m['kind']).firstOrNull ?? ShapeKind.arrow,
        color: parseHexInput(m['color']?.toString() ?? '') ?? '#ff3b30',
        stroke: ((m['stroke'] as num?) ?? 24).toDouble().clamp(4, 80),
        fill: m['fill'] == true,
        fillColor: parseHexInput(m['fillColor']?.toString() ?? '') ?? '#ff3b30',
        fillOpacity: ((m['fillOpacity'] as num?) ?? 0.3).toDouble().clamp(0, 1),
      );

  /// Pixel size of the rendered PNG (crisp at 4K: a sticker is at most 0.9 x frame width).
  (int, int) get size => switch (kind) {
        ShapeKind.arrow || ShapeKind.line => (2000, 400),
        ShapeKind.circle => (1600, 1600),
        ShapeKind.rect => (2000, 1250),
      };
}

/// Rendered layer PNG.
class LayerPng {
  const LayerPng(this.png, this.width, this.height);
  final Uint8List png;
  final int width, height;
  double get aspect => width / height;
}

Future<LayerPng> _toPng(ui.Picture pic, int w, int h) async {
  final img = await pic.toImage(w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return LayerPng(bd!.buffer.asUint8List(), w, h);
}

Future<LayerPng> renderShapePng(ShapeSpec s) async {
  final (w, h) = s.size;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  final sw = s.stroke * w / 1000;
  final ink = Paint()
    ..color = colorOfHex(s.color)
    ..style = PaintingStyle.stroke
    ..strokeWidth = sw
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  final fill = Paint()
    ..color = colorOfHex(s.fillColor).withValues(alpha: s.fillOpacity)
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;
  final inset = sw / 2 + 4;
  switch (s.kind) {
    case ShapeKind.line:
      c.drawLine(Offset(inset, h / 2), Offset(w - inset, h / 2), ink);
    case ShapeKind.arrow:
      final head = math.min(h * 0.9, sw * 3.2 + h * 0.25);
      final tip = Offset(w - inset, h / 2);
      final shaftEnd = Offset(tip.dx - head * 0.8, h / 2);
      c.drawLine(Offset(inset, h / 2), shaftEnd, ink);
      final path = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(tip.dx - head, h / 2 - head / 2)
        ..lineTo(tip.dx - head, h / 2 + head / 2)
        ..close();
      c.drawPath(path, Paint()..color = ink.color..style = PaintingStyle.fill..isAntiAlias = true);
      c.drawPath(path, ink..strokeWidth = math.max(2, sw * 0.35));
    case ShapeKind.circle:
      final r = Rect.fromLTWH(inset, inset, w - 2 * inset, h - 2 * inset);
      if (s.fill) c.drawOval(r, fill);
      c.drawOval(r, ink);
    case ShapeKind.rect:
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(inset, inset, w - 2 * inset, h - 2 * inset), Radius.circular(sw * 0.6));
      if (s.fill) c.drawRRect(r, fill);
      c.drawRRect(r, ink);
  }
  return _toPng(rec.endRecording(), w, h);
}

// ------------------------------------------------------------------ #2 text layers
/// The app's fonts for free text layers: (id, label, asset or null for the bundled Figtree family).
const textLayerFonts = <(String, String, String?)>[
  ('figtree', 'Figtree', null),
  ('oswald', 'Oswald', 'assets/fonts/Oswald-600.ttf'),
  ('playfair', 'Playfair', 'assets/fonts/PlayfairDisplay-700.ttf'),
  ('newsreader', 'Newsreader', 'assets/fonts/Newsreader-700.ttf'),
  ('roboto', 'Roboto', 'assets/fonts/Roboto-700.ttf'),
  ('lora', 'Lora', 'assets/fonts/lora-700.ttf'),
];

final _loadedFonts = <String>{};

/// Flutter family name for a text layer font id (registers the bundled TTF once).
Future<String> textLayerFamily(String id) async {
  final f = textLayerFonts.where((x) => x.$1 == id).firstOrNull ?? textLayerFonts.first;
  if (f.$3 == null) return 'Figtree';
  final fam = 'W3B_${f.$1}';
  if (_loadedFonts.add(fam)) {
    try {
      final loader = FontLoader(fam)..addFont(rootBundle.load(f.$3!));
      await loader.load();
    } on Object {
      _loadedFonts.remove(fam);
      return 'Figtree';
    }
  }
  return fam;
}

class TextLayerSpec {
  const TextLayerSpec({this.text = 'Your text', this.font = 'figtree', this.color = '#ffffff', this.box = true, this.boxColor = '#111111', this.radius = 0.35,
      this.bold = true, this.italic = false, this.align = 'center', this.size = 0.06});
  final String text;
  final String font;
  final String color;
  final bool box;
  final String boxColor;
  /// Box corner radius as a fraction of the font size (0..1).
  final double radius;
  final bool bold, italic;
  final String align; // left | center | right
  /// Font size as a fraction of the frame width when the layer was (re)rendered.
  final double size;

  TextLayerSpec copyWith({String? text, String? font, String? color, bool? box, String? boxColor, double? radius, bool? bold, bool? italic, String? align, double? size}) => TextLayerSpec(
      text: text ?? this.text, font: font ?? this.font, color: color ?? this.color, box: box ?? this.box, boxColor: boxColor ?? this.boxColor,
      radius: radius ?? this.radius, bold: bold ?? this.bold, italic: italic ?? this.italic, align: align ?? this.align, size: size ?? this.size);

  Map<String, Object> toJson() => {'text': text, 'font': font, 'color': color, 'box': box, 'boxColor': boxColor, 'radius': radius, 'bold': bold, 'italic': italic, 'align': align, 'size': size};

  static TextLayerSpec fromJson(Map m) => TextLayerSpec(
        text: m['text']?.toString() ?? '',
        font: m['font']?.toString() ?? 'figtree',
        color: parseHexInput(m['color']?.toString() ?? '') ?? '#ffffff',
        box: m['box'] != false,
        boxColor: parseHexInput(m['boxColor']?.toString() ?? '') ?? '#111111',
        radius: ((m['radius'] as num?) ?? 0.35).toDouble().clamp(0, 1),
        bold: m['bold'] != false,
        italic: m['italic'] == true,
        align: const ['left', 'center', 'right'].contains(m['align']) ? m['align'] as String : 'center',
        size: ((m['size'] as num?) ?? 0.06).toDouble().clamp(0.01, 0.3),
      );
}

const textLayerFontPx = 160.0;

Future<LayerPng> renderTextLayerPng(TextLayerSpec s) async {
  final family = await textLayerFamily(s.font);
  final align = switch (s.align) { 'left' => TextAlign.left, 'right' => TextAlign.right, _ => TextAlign.center };
  final tp = TextPainter(
    text: TextSpan(
      text: s.text.trim().isEmpty ? ' ' : s.text,
      style: TextStyle(fontFamily: family, fontSize: textLayerFontPx, height: 1.15, color: colorOfHex(s.color),
          fontWeight: s.bold ? FontWeight.w800 : FontWeight.w400, fontStyle: s.italic ? FontStyle.italic : FontStyle.normal),
    ),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: textLayerFontPx * 14);
  final padX = s.box ? textLayerFontPx * 0.45 : textLayerFontPx * 0.12, padY = s.box ? textLayerFontPx * 0.28 : textLayerFontPx * 0.08;
  final w = (tp.width + padX * 2).ceil().clamp(8, 4096), h = (tp.height + padY * 2).ceil().clamp(8, 4096);
  final rec = ui.PictureRecorder();
  final c = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  if (s.box) {
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Radius.circular(s.radius * textLayerFontPx)),
        Paint()..color = colorOfHex(s.boxColor)..isAntiAlias = true);
  }
  tp.paint(c, Offset(padX, padY));
  tp.dispose();
  return _toPng(rec.endRecording(), w, h);
}

/// Sticker scale that draws a [pxWidth]-wide text PNG at font size [size] x frame width (a sticker is 0.3 x scale x frame wide).
double textLayerScale(double size, int pxWidth) => (pxWidth * size / (textLayerFontPx * 0.3)).clamp(0.25, 3.0);

/// Font size (fraction of frame width) a text sticker currently shows at.
double textLayerSize(double scale, int pxWidth) => scale * 0.3 * textLayerFontPx / math.max(1, pxWidth);

// ------------------------------------------------------------------ layer store (per-project prefs)
/// Editable metadata of one shape / text sticker: pref `layer:<overlayId>` = {type, spec, pxW, pxH}.
class LayerMeta {
  const LayerMeta(this.type, this.spec, this.pxW, this.pxH);
  final String type; // shape | text
  final Map<String, dynamic> spec;
  final int pxW, pxH;
  bool get isText => type == 'text';
  ShapeSpec get shape => ShapeSpec.fromJson(spec);
  TextLayerSpec get textSpec => TextLayerSpec.fromJson(spec);
  Map<String, Object> toJson() => {'type': type, 'spec': spec, 'pxW': pxW, 'pxH': pxH};
  static LayerMeta? fromPref(Object? v) {
    if (v is! Map || (v['type'] != 'shape' && v['type'] != 'text') || v['spec'] is! Map) return null;
    return LayerMeta(v['type'] as String, Map<String, dynamic>.from(v['spec'] as Map), ((v['pxW'] as num?) ?? 1).toInt(), ((v['pxH'] as num?) ?? 1).toInt());
  }
}

String layerPrefKey(String overlayId) => 'layer:$overlayId';
LayerMeta? layerMetaOf(ChameleonEngine e, String overlayId) => LayerMeta.fromPref(e.getPref(layerPrefKey(overlayId)));

class Wave3bFiles {
  Wave3bFiles._();
  /// Tests point this at a temp directory so path_provider is never called.
  static Directory? debugDirectory;
  static Future<Directory> dir() async {
    final base = debugDirectory ?? Directory('${(await getApplicationDocumentsDirectory()).path}/assets');
    return Directory('${base.path}/layers')..createSync(recursive: true);
  }
}

int _n = 0;
String _stamp() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_${_n++}';

/// Adds a new shape / text sticker ([overlayId] == null) or re-renders an existing one IN PLACE (keeps x / y / rotation /
/// opacity; text keeps its on-screen font size). One undo step. Returns the overlay id, or null when the core refused.
Future<String?> putLayer(AppState state, EditorSession s, {String? overlayId, ShapeSpec? shape, TextLayerSpec? text}) async {
  assert((shape == null) != (text == null));
  final png = shape != null ? await renderShapePng(shape) : await renderTextLayerPng(text!);
  final dir = await Wave3bFiles.dir();
  final path = '${dir.path}/${shape != null ? 'shape_' : 'text_'}${_stamp()}.png';
  await File(path).writeAsBytes(png.png, flush: true);
  final assetId = 'ast_w3b_${_stamp()}';
  state.engine.registerAsset(assetId, 'image/png', path);
  state.engine.setPref('asset:$assetId', path);
  s.setAsset(assetId, path);
  var list = StickerOps.of(s.document);
  final existing = overlayId == null ? null : list.where((o) => o['id'] == overlayId).firstOrNull;
  String id;
  var spec = shape?.toJson() ?? text!.toJson();
  if (existing == null) {
    list = StickerOps.addImage(list, assetId, png.aspect);
    id = list.last['id'] as String;
    list = StickerOps.update(list, id, {
      'label': shape != null ? 'shape:${shape.kind.name}' : 'text',
      'y': 0.4,
      if (text != null) 'scale': (textLayerScale(text.size, png.width) * 100).round() / 100,
      if (shape != null) 'scale': shape.kind == ShapeKind.arrow || shape.kind == ShapeKind.line ? 1.6 : 1.2,
    });
  } else {
    id = overlayId!;
    final patch = <String, dynamic>{'assetId': assetId, 'aspect': png.aspect.clamp(0.1, 10.0)};
    if (text != null) {
      final old = layerMetaOf(state.engine, id);
      final size = old == null ? text.size : textLayerSize((existing['scale'] as num).toDouble(), old.pxW);
      spec = text.copyWith(size: size).toJson();
      patch['scale'] = (textLayerScale(size, png.width) * 100).round() / 100;
    }
    list = StickerOps.update(list, id, patch);
  }
  if (!s.set('/overlays', list)) return null;
  state.engine.setPref(layerPrefKey(id), LayerMeta(shape != null ? 'shape' : 'text', spec, png.width, png.height).toJson());
  return id;
}

/// Duplicates sticker [overlayId] (any kind) slightly offset; shape / text metadata is copied. Returns the new id.
String? duplicateLayer(AppState state, EditorSession s, String overlayId) {
  final list = StickerOps.of(s.document);
  final o = list.where((x) => x['id'] == overlayId).firstOrNull;
  if (o == null || list.length >= 24) return null;
  final id = 'stk_${_stamp()}';
  final copy = {...o, 'id': id, 'x': ((o['x'] as num).toDouble() + 0.04).clamp(0.0, 1.0), 'y': ((o['y'] as num).toDouble() + 0.04).clamp(0.0, 1.0)};
  if (!s.set('/overlays', [...list, copy])) return null;
  final meta = state.engine.getPref(layerPrefKey(overlayId));
  if (meta != null) state.engine.setPref(layerPrefKey(id), meta);
  return id;
}

/// Removes sticker [overlayId] (one undo step); its metadata stays so Undo brings back an editable layer.
bool deleteLayer(EditorSession s, String overlayId) => s.set('/overlays', StickerOps.remove(StickerOps.of(s.document), overlayId));

/// Shape / text stickers of the open project, in drawing order.
List<(Map<String, dynamic>, LayerMeta)> annotationLayers(ChameleonEngine e, Map<String, dynamic> doc) => [
      for (final o in StickerOps.of(doc))
        if (o['kind'] == 'image' && layerMetaOf(e, o['id'].toString()) != null) (o, layerMetaOf(e, o['id'].toString())!),
    ];
