import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'x_quote.dart' show drawXQuoteImageCover;

// ---------------------------------------------------------------------------------------------------------------- JPEG export
/// v2.2.0: JPEG quality presets for still exports.
enum JpegQuality {
  high(92, 'High 92%'),
  balanced(82, 'Balanced 82%'),
  small(70, 'Small 70%');

  const JpegQuality(this.value, this.label);
  final int value;
  final String label;
}

/// v2.2.0: the still image format of PNG exports. [png] (lossless) is the default.
class StillFormat {
  const StillFormat.png() : jpeg = false, quality = JpegQuality.high;
  const StillFormat.jpeg([this.quality = JpegQuality.high]) : jpeg = true;
  final bool jpeg;
  final JpegQuality quality;

  String get extension => jpeg ? '.jpg' : '.png';
  String get label => jpeg ? 'JPEG ${quality.value}%' : 'PNG (lossless)';

  /// [name] with this format's extension (.png / .jpg replaced or appended).
  String fileName(String name) {
    final base = name.replaceFirst(RegExp(r'\.(png|jpe?g)$', caseSensitive: false), '');
    return '$base$extension';
  }

  @override
  bool operator ==(Object other) => other is StillFormat && other.jpeg == jpeg && (!jpeg || other.quality == quality);
  @override
  int get hashCode => Object.hash(jpeg, jpeg ? quality : null);
}

/// Method-channel args for MainActivity "saveJpeg": the C++ PNG at [path] is re-encoded natively (Android Bitmap / libjpeg-turbo)
/// over an opaque [background] (JPEG has no alpha) and saved to Pictures/Chameleon as [name] (.jpg).
Map<String, Object?> jpegSaveArgs(String path, String name, JpegQuality q, {int background = 0xFFFFFFFF}) =>
    {'path': path, 'name': const StillFormat.jpeg().fileName(name), 'quality': q.value, 'background': background};

// ---------------------------------------------------------------------------------------------------------------- carousel video
/// v2.2.0: how one slide hands over to the next in a carousel slideshow MP4.
enum SlideshowTransition {
  cut('cut', 'Cut'),
  crossfade('crossfade', 'Crossfade'),
  dipToBlack('dip', 'Dip to black');

  const SlideshowTransition(this.id, this.label);
  final String id, label;
}

class SlideshowSettings {
  const SlideshowSettings({this.secondsPerSlide = 3, this.transition = SlideshowTransition.crossfade});
  static const secondChoices = [2, 3, 4, 5];
  final int secondsPerSlide;
  final SlideshowTransition transition;

  /// Transition length (ms): 0 for Cut, otherwise 25% of a slide capped at 600 ms.
  int get transitionMs => transition == SlideshowTransition.cut ? 0 : math.min(600, secondsPerSlide * 250);
  double durationSec(int slides) => (slides * secondsPerSlide).toDouble();
  String get summary => '${secondsPerSlide}s / slide · ${transition.label}';

  SlideshowSettings copyWith({int? secondsPerSlide, SlideshowTransition? transition}) =>
      SlideshowSettings(secondsPerSlide: (secondsPerSlide ?? this.secondsPerSlide).clamp(1, 10), transition: transition ?? this.transition);
}

/// Method-channel args for MainActivity "exportSlideshow" (SlideshowExporter.kt): rendered slide PNGs + timing + optional music.
Map<String, Object?> slideshowArgs({
  required List<String> slides,
  required SlideshowSettings settings,
  required int width,
  required int height,
  required int bitrate,
  String? audio,
  double audioVolume = 0.6,
  required String name,
  Map<String, Object?> motion = const {},
}) =>
    {
      'slides': slides,
      'secondsPerSlide': settings.secondsPerSlide.toDouble(),
      'transition': settings.transition.id,
      'transitionMs': settings.transitionMs,
      'width': width,
      'height': height,
      'bitrate': bitrate,
      if (audio != null && audio.isNotEmpty) 'bgAudio': audio,
      'bgVolume': audioVolume,
      'fadeIn': audio == null ? 0.0 : 0.8,
      'fadeOut': audio == null ? 0.0 : 1.5,
      'name': name.toLowerCase().endsWith('.mp4') ? name : '$name.mp4',
      ...motion,
    };

/// Which slide(s) are visible at [t] seconds and the blend of the next one (0..1), the same timeline SlideshowExporter.kt draws.
({int index, int? next, double mix}) slideAt(double t, int slides, SlideshowSettings s) {
  if (slides <= 0) return (index: 0, next: null, mix: 0);
  final per = s.secondsPerSlide.toDouble();
  final i = (t / per).floor().clamp(0, slides - 1);
  final tr = s.transitionMs / 1000.0;
  final local = t - i * per;
  if (tr <= 0 || i >= slides - 1 || local < per - tr) return (index: i, next: null, mix: 0);
  return (index: i, next: i + 1, mix: ((local - (per - tr)) / tr).clamp(0.0, 1.0));
}

// ---------------------------------------------------------------------------------------------------------------- photo collage
/// v2.2.0 photo collage layouts.
enum CollageLayout {
  grid2x2('grid', '2×2 Grid', 4),
  feature('feature', '1 + 2 Feature', 3),
  split2('split', '2-Photo Split', 2),
  strip3('strip', '3-Photo Strip', 3);

  const CollageLayout(this.id, this.label, this.slots);
  final String id, label;
  final int slots;
  static CollageLayout fromId(Object? id) => values.where((e) => e.id == id).firstOrNull ?? grid2x2;
}

/// Normalized (0..1) slot cells for [layout] on a canvas of aspect [w]:[h] (before the gap). Portrait canvases stack, landscape ones
/// go side by side: 1+2 Feature puts the hero on top (portrait) or on the left (landscape); 2-Photo Split is top / bottom on portrait
/// and square canvases and left / right on landscape; 3-Photo Strip is three bands across the long side.
List<Rect> collageCells(CollageLayout layout, double w, double h) {
  final land = w > h * 1.05;
  switch (layout) {
    case CollageLayout.grid2x2:
      return const [Rect.fromLTWH(0, 0, .5, .5), Rect.fromLTWH(.5, 0, .5, .5), Rect.fromLTWH(0, .5, .5, .5), Rect.fromLTWH(.5, .5, .5, .5)];
    case CollageLayout.feature:
      return land
          ? const [Rect.fromLTWH(0, 0, .6, 1), Rect.fromLTWH(.6, 0, .4, .5), Rect.fromLTWH(.6, .5, .4, .5)]
          : const [Rect.fromLTWH(0, 0, 1, .6), Rect.fromLTWH(0, .6, .5, .4), Rect.fromLTWH(.5, .6, .5, .4)];
    case CollageLayout.split2:
      return land ? const [Rect.fromLTWH(0, 0, .5, 1), Rect.fromLTWH(.5, 0, .5, 1)] : const [Rect.fromLTWH(0, 0, 1, .5), Rect.fromLTWH(0, .5, 1, .5)];
    case CollageLayout.strip3:
      const third = 1 / 3;
      return land
          ? const [Rect.fromLTWH(0, 0, third, 1), Rect.fromLTWH(third, 0, third, 1), Rect.fromLTWH(2 * third, 0, third, 1)]
          : const [Rect.fromLTWH(0, 0, 1, third), Rect.fromLTWH(0, third, 1, third), Rect.fromLTWH(0, 2 * third, 1, third)];
  }
}

/// Slot rectangles in pixels on a [w] x [h] canvas with a uniform [gap] (outer margin and between cells are both exactly [gap]).
List<Rect> collageSlots(CollageLayout layout, double w, double h, double gap) {
  final g = gap.clamp(0.0, math.min(w, h) / 4).toDouble();
  bool edge(double v) => v <= 1e-6 || v >= 1 - 1e-6;
  return [
    for (final c in collageCells(layout, w, h))
      Rect.fromLTRB(
        c.left * w + (edge(c.left) ? g : g / 2),
        c.top * h + (edge(c.top) ? g : g / 2),
        c.right * w - (edge(c.right) ? g : g / 2),
        c.bottom * h - (edge(c.bottom) ? g : g / 2),
      ),
  ];
}

/// A collage: its layout, the photo (local path) in each slot (null = empty), gap / corner radius as a fraction of the short edge, and the
/// gap colour. Saved per project (pref "collage:" + project id) so the collage can be re-edited.
class CollageSpec {
  const CollageSpec({this.layout = CollageLayout.grid2x2, this.photos = const [], this.gap = 0.012, this.radius = 0.0, this.background = 0xFFFFFFFF});
  static const maxGap = 0.05, maxRadius = 0.08;
  final CollageLayout layout;
  final List<String?> photos;
  final double gap, radius;
  final int background;

  String? photoAt(int i) => i < photos.length ? photos[i] : null;
  int get filled => [for (var i = 0; i < layout.slots; i++) photoAt(i)].where((p) => p != null && p.isNotEmpty).length;
  bool get complete => filled == layout.slots;

  CollageSpec copyWith({CollageLayout? layout, List<String?>? photos, double? gap, double? radius, int? background}) => CollageSpec(
        layout: layout ?? this.layout,
        photos: photos ?? this.photos,
        gap: (gap ?? this.gap).clamp(0.0, maxGap).toDouble(),
        radius: (radius ?? this.radius).clamp(0.0, maxRadius).toDouble(),
        background: background ?? this.background,
      );

  /// Puts [path] into slot [i] (growing the list as needed).
  CollageSpec withPhoto(int i, String? path) {
    final l = List<String?>.of(photos);
    while (l.length <= i) {
      l.add(null);
    }
    l[i] = path;
    return copyWith(photos: l);
  }

  Map<String, Object?> toJson() => {'layout': layout.id, 'photos': photos, 'gap': gap, 'radius': radius, 'background': background};
  static CollageSpec fromJson(Object? m) {
    if (m is! Map) return const CollageSpec();
    final ph = m['photos'] is List ? [for (final p in m['photos'] as List) p is String && p.isNotEmpty ? p : null] : <String?>[];
    double n(Object? v, double fb) => v is num && v.isFinite ? v.toDouble() : fb;
    return CollageSpec(
      layout: CollageLayout.fromId(m['layout']),
      photos: ph,
      gap: n(m['gap'], 0.012).clamp(0.0, maxGap).toDouble(),
      radius: n(m['radius'], 0).clamp(0.0, maxRadius).toDouble(),
      background: m['background'] is int ? m['background'] as int : 0xFFFFFFFF,
    );
  }
}

/// Output size for a collage on a canvas of aspect [aw]:[ah]: the long edge is 3840 px (4K, lossless), the short edge follows the aspect.
Size collageOutputSize(double aw, double ah, {double longEdge = 3840}) {
  if (aw <= 0 || ah <= 0) return Size(longEdge * 9 / 16, longEdge);
  return aw >= ah ? Size(longEdge, (longEdge * ah / aw).roundToDouble()) : Size((longEdge * aw / ah).roundToDouble(), longEdge);
}

/// Decodes [path] at (at least) the size it fills in a [slot] with cover fit, never above its native resolution: full quality at the
/// collage's resolution without holding four full 12 MP photos in memory.
Future<ui.Image?> decodeForSlot(String path, Size slot) async {
  try {
    final bytes = await File(path).readAsBytes();
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final ui.ImageDescriptor desc;
    try {
      desc = await ui.ImageDescriptor.encoded(buffer);
    } finally {
      buffer.dispose();
    }
    try {
      final s = math.max(slot.width / desc.width, slot.height / desc.height);
      final codec = s >= 1
          ? await desc.instantiateCodec()
          : await desc.instantiateCodec(targetWidth: math.max(1, (desc.width * s).ceil()), targetHeight: math.max(1, (desc.height * s).ceil()));
      return (await codec.getNextFrame()).image;
    } finally {
      desc.dispose();
    }
  } on Object {
    return null;
  }
}

/// Paints the collage on [c] ([w] x [h]) with already-decoded [images] (null = empty slot, drawn as a soft placeholder).
void paintCollage(Canvas c, CollageSpec spec, double w, double h, List<ui.Image?> images) {
  final short = math.min(w, h);
  c.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Color(spec.background));
  final slots = collageSlots(spec.layout, w, h, spec.gap * short);
  final r = Radius.circular(spec.radius * short);
  for (var i = 0; i < slots.length; i++) {
    final rr = RRect.fromRectAndRadius(slots[i], r);
    final img = i < images.length ? images[i] : null;
    if (img == null) {
      c.drawRRect(rr, Paint()..color = const Color(0x33808080));
      continue;
    }
    c.save();
    c.clipRRect(rr);
    drawXQuoteImageCover(c, slots[i], img);
    c.restore();
  }
}

/// Composes [spec] at [size] (default 4K long edge) into a lossless PNG at [outPath]. Returns the path, width and height.
Future<({String path, int width, int height})> composeCollage(CollageSpec spec, String outPath, {required Size size}) async {
  final w = size.width.roundToDouble(), h = size.height.roundToDouble();
  final slots = collageSlots(spec.layout, w, h, spec.gap * math.min(w, h));
  final images = <ui.Image?>[];
  try {
    for (var i = 0; i < slots.length; i++) {
      final p = spec.photoAt(i);
      images.add(p == null ? null : await decodeForSlot(p, slots[i].size));
    }
    final rec = ui.PictureRecorder();
    paintCollage(Canvas(rec, Rect.fromLTWH(0, 0, w, h)), spec, w, h, images);
    final img = await rec.endRecording().toImage(w.round(), h.round());
    final ByteData? bd;
    try {
      bd = await img.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      img.dispose();
    }
    final f = File(outPath);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bd!.buffer.asUint8List(), flush: true);
    return (path: outPath, width: w.round(), height: h.round());
  } finally {
    for (final i in images) {
      i?.dispose();
    }
  }
}
