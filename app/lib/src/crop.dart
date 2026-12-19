import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';

import 'engine/bindings.dart';
import 'engine/engine.dart';

/// Normalized freeform crop of a photo or video canvas. Coordinates are 0..1.
class MediaCrop {
  const MediaCrop({this.left = 0, this.top = 0, this.right = 1, this.bottom = 1});

  final double left, top, right, bottom;

  static const identity = MediaCrop();
  static const minSize = 0.08;

  double get width => (right - left).clamp(minSize, 1.0);
  double get height => (bottom - top).clamp(minSize, 1.0);
  bool get isIdentity => left <= 1e-6 && top <= 1e-6 && right >= 1 - 1e-6 && bottom >= 1 - 1e-6;
  bool get isActive => !isIdentity;

  Map<String, double> toJson() => {'left': left, 'top': top, 'right': right, 'bottom': bottom};

  static MediaCrop of(Map? doc) {
    final canvas = doc?['canvas'];
    final raw = canvas is Map ? canvas['crop'] : null;
    if (raw is! Map) return identity;
    return MediaCrop.normalized(
      (raw['left'] as num?)?.toDouble() ?? 0,
      (raw['top'] as num?)?.toDouble() ?? 0,
      (raw['right'] as num?)?.toDouble() ?? 1,
      (raw['bottom'] as num?)?.toDouble() ?? 1,
    );
  }

  static MediaCrop normalized(double left, double top, double right, double bottom) {
    var l = left.clamp(0.0, 1.0), t = top.clamp(0.0, 1.0), r = right.clamp(0.0, 1.0), b = bottom.clamp(0.0, 1.0);
    if (r < l) {
      final s = l;
      l = r;
      r = s;
    }
    if (b < t) {
      final s = t;
      t = b;
      b = s;
    }
    if (r - l < minSize) {
      final mid = (l + r) / 2;
      l = (mid - minSize / 2).clamp(0.0, 1.0 - minSize);
      r = l + minSize;
    }
    if (b - t < minSize) {
      final mid = (t + b) / 2;
      t = (mid - minSize / 2).clamp(0.0, 1.0 - minSize);
      b = t + minSize;
    }
    double q(double v) => (v * 10000).round() / 10000;
    return MediaCrop(left: q(l), top: q(t), right: q(r), bottom: q(b));
  }

  MediaCrop copyWith({double? left, double? top, double? right, double? bottom}) =>
      MediaCrop.normalized(left ?? this.left, top ?? this.top, right ?? this.right, bottom ?? this.bottom);

  /// Snap the current rect to [aspect] (width / height) inside the canvas, keeping the centre.
  MediaCrop withAspect(double? aspect) {
    if (aspect == null || aspect <= 0) return this;
    final cx = (left + right) / 2, cy = (top + bottom) / 2;
    var w = width, h = w / aspect;
    if (h > height) {
      h = height;
      w = h * aspect;
    }
    if (w > 1) {
      w = 1;
      h = w / aspect;
    }
    if (h > 1) {
      h = 1;
      w = h * aspect;
    }
    w = math.max(w, minSize);
    h = math.max(h, minSize);
    var l = (cx - w / 2).clamp(0.0, 1.0 - w);
    var t = (cy - h / 2).clamp(0.0, 1.0 - h);
    return MediaCrop.normalized(l, t, l + w, t + h);
  }

  /// Pixel rect on a [w] x [h] canvas.
  ({int x, int y, int w, int h}) pixels(int canvasW, int canvasH) {
    final x = (left * canvasW).round().clamp(0, canvasW - 1);
    final y = (top * canvasH).round().clamp(0, canvasH - 1);
    final cw = ((right * canvasW).round() - x).clamp(1, canvasW - x);
    final ch = ((bottom * canvasH).round() - y).clamp(1, canvasH - y);
    return (x: x, y: y, w: cw, h: ch);
  }
}

int evenPx(num v) {
  final n = v.round().clamp(2, 4096);
  return n.isEven ? n : n - 1;
}

/// Cropped export size. Width stays at the original 1080-class canvas width so captions stay sharp.
({int width, int height}) croppedExportSize(int origW, int origH, MediaCrop crop) {
  if (crop.isIdentity) return (width: evenPx(origW), height: evenPx(origH));
  final aspect = (origW * crop.width) / (origH * crop.height);
  var w = origW.toDouble();
  var h = w / aspect;
  if (h < 2) h = 2;
  return (width: evenPx(w), height: evenPx(h));
}

Map<String, Object?> cropExportArgs(Map doc, {required int origW, required int origH}) {
  final c = MediaCrop.of(doc);
  return {
    'cropLeft': c.left,
    'cropTop': c.top,
    'cropRight': c.right,
    'cropBottom': c.bottom,
    'origWidth': origW,
    'origHeight': origH,
  };
}

Uint8List cropRgbaRect(Uint8List rgba, int width, int x, int y, int w, int h) {
  final native = _nativeCrop(rgba, width, rgba.length ~/ (width * 4), x, y, w, h);
  if (native != null) return native;
  final out = Uint8List(w * h * 4);
  for (var row = 0; row < h; row++) {
    final src = ((y + row) * width + x) * 4;
    out.setRange(row * w * 4, (row + 1) * w * 4, rgba, src);
  }
  return out;
}

Uint8List? _nativeCrop(Uint8List rgba, int width, int height, int x, int y, int w, int h) {
  try {
    final b = CoreBindings(openCoreLibrary());
    final src = malloc<Uint8>(rgba.length);
    final dst = malloc<Uint8>(w * h * 4);
    try {
      src.asTypedList(rgba.length).setAll(0, rgba);
      if (b.cropRgba(src, width, height, x, y, w, h, dst) != 0) return null;
      return Uint8List.fromList(dst.asTypedList(w * h * 4));
    } finally {
      malloc.free(src);
      malloc.free(dst);
    }
  } on Object {
    return null;
  }
}

/// Crops a decoded image to [crop] and scales so the result is at least [minWidth] wide.
Future<ui.Image> cropAndScaleImage(ui.Image src, MediaCrop crop, {int minWidth = 1080}) async {
  if (crop.isIdentity) return src;
  final r = crop.pixels(src.width, src.height);
  final data = await src.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  final cut = cropRgbaRect(data!.buffer.asUint8List(), src.width, r.x, r.y, r.w, r.h);
  final buf = await ui.ImmutableBuffer.fromUint8List(cut);
  final desc = ui.ImageDescriptor.raw(buf, width: r.w, height: r.h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  var img = (await codec.getNextFrame()).image;
  if (img.width >= minWidth) return img;
  final scale = minWidth / img.width;
  final tw = evenPx(minWidth), th = evenPx(img.height * scale);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(img, ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), ui.Rect.fromLTWH(0, 0, tw.toDouble(), th.toDouble()), ui.Paint()..filterQuality = ui.FilterQuality.high);
  img.dispose();
  return recorder.endRecording().toImage(tw, th);
}

/// Crops a PNG on disk in place (or to [outPath]) and keeps captions sharp at 1080.
Future<void> cropPngFile(String path, MediaCrop crop, {String? outPath, int minWidth = 1080}) async {
  if (crop.isIdentity) return;
  final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
  final src = (await codec.getNextFrame()).image;
  final out = await cropAndScaleImage(src, crop, minWidth: minWidth);
  src.dispose();
  final png = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  await File(outPath ?? path).writeAsBytes(png!.buffer.asUint8List(), flush: true);
}
