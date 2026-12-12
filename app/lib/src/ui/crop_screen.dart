import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Crop presets: (label, width / height or null for free).
const cropPresets = <(String, double?)>[('Free', null), ('16:9', 16 / 9), ('3:1', 3), ('1:1', 1)];

enum CropHandle { move, topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left }

/// Pure crop-box geometry in IMAGE pixels: drag handles, aspect locks, clamping and pixel snapping.
class CropGeometry {
  CropGeometry(this.imageW, this.imageH) : rect = Rect.fromLTWH(0, 0, imageW.toDouble(), imageH.toDouble());
  final int imageW, imageH;
  Rect rect;
  double? aspect;
  static const double minSize = 24;

  Rect get bounds => Rect.fromLTWH(0, 0, imageW.toDouble(), imageH.toDouble());

  void reset() {
    aspect = null;
    rect = bounds;
  }

  /// Largest centred rect of [a] inside the current rect (or the full image for free).
  void setAspect(double? a) {
    aspect = a;
    if (a == null) return;
    final c = rect.center;
    var w = rect.width, h = rect.width / a;
    if (h > rect.height) {
      h = rect.height;
      w = h * a;
    }
    if (w < minSize || h < minSize) {
      w = imageW.toDouble();
      h = w / a;
      if (h > imageH) {
        h = imageH.toDouble();
        w = h * a;
      }
    }
    rect = _clampInside(Rect.fromCenter(center: c, width: w, height: h));
  }

  Rect _clampInside(Rect r) {
    var dx = 0.0, dy = 0.0;
    if (r.left < 0) dx = -r.left;
    if (r.right > imageW) dx = imageW - r.right;
    if (r.top < 0) dy = -r.top;
    if (r.bottom > imageH) dy = imageH - r.bottom;
    return r.shift(Offset(dx, dy)).intersect(bounds);
  }

  /// Applies a drag of [d] image pixels on [h].
  void drag(CropHandle h, Offset d) {
    if (h == CropHandle.move) {
      rect = _clampInside(rect.shift(d));
      return;
    }
    var l = rect.left, t = rect.top, r = rect.right, b = rect.bottom;
    final moveL = h == CropHandle.left || h == CropHandle.topLeft || h == CropHandle.bottomLeft;
    final moveR = h == CropHandle.right || h == CropHandle.topRight || h == CropHandle.bottomRight;
    final moveT = h == CropHandle.top || h == CropHandle.topLeft || h == CropHandle.topRight;
    final moveB = h == CropHandle.bottom || h == CropHandle.bottomLeft || h == CropHandle.bottomRight;
    if (moveL) l = (l + d.dx).clamp(0.0, r - minSize);
    if (moveR) r = (r + d.dx).clamp(l + minSize, imageW.toDouble());
    if (moveT) t = (t + d.dy).clamp(0.0, b - minSize);
    if (moveB) b = (b + d.dy).clamp(t + minSize, imageH.toDouble());
    final a = aspect;
    if (a != null) {
      // keep the ratio: width drives for side/corner handles, height drives for top/bottom
      var w = r - l, hh = b - t;
      if (moveL || moveR) {
        hh = w / a;
      } else {
        w = hh * a;
      }
      // fit inside the image while anchored to the fixed edges
      final maxW = moveL ? r : imageW - l;
      final maxH = moveT ? b : imageH - t;
      if (w > maxW) {
        w = maxW;
        hh = w / a;
      }
      if (hh > maxH) {
        hh = maxH;
        w = hh * a;
      }
      if (moveL) {
        l = r - w;
      } else if (moveR) {
        r = l + w;
      } else {
        final cx = (l + r) / 2;
        l = (cx - w / 2).clamp(0.0, imageW - w);
        r = l + w;
      }
      if (moveT) {
        t = b - hh;
      } else if (moveB) {
        b = t + hh;
      } else {
        final cy = (t + b) / 2;
        t = (cy - hh / 2).clamp(0.0, imageH - hh);
        b = t + hh;
      }
    }
    rect = Rect.fromLTRB(l, t, r, b).intersect(bounds);
  }

  /// Integer pixel rect actually cut from the source (never resampled).
  ({int x, int y, int w, int h}) pixelRect() {
    final x = rect.left.round().clamp(0, imageW - 1), y = rect.top.round().clamp(0, imageH - 1);
    final w = (rect.right.round() - x).clamp(1, imageW - x), h = (rect.bottom.round() - y).clamp(1, imageH - y);
    return (x: x, y: y, w: w, h: h);
  }

  bool get isFull {
    final p = pixelRect();
    return p.x == 0 && p.y == 0 && p.w == imageW && p.h == imageH;
  }
}

/// Copies the pixel rect out of an RGBA buffer, byte for byte (lossless).
Uint8List cropRgba(Uint8List rgba, int width, ({int x, int y, int w, int h}) r) {
  final out = Uint8List(r.w * r.h * 4);
  for (var row = 0; row < r.h; row++) {
    final src = ((r.y + row) * width + r.x) * 4;
    out.setRange(row * r.w * 4, (row + 1) * r.w * 4, rgba, src);
  }
  return out;
}

/// Lossless crop of [path] to a new PNG at [outPath]: decoded once at full resolution,
/// pixels copied 1:1 (no scaling, no JPEG re-encode). Returns the cropped size.
Future<({int width, int height})> cropImageFile(String path, ({int x, int y, int w, int h}) r, String outPath) async {
  final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
  final src = (await codec.getNextFrame()).image;
  final data = await src.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  final cut = cropRgba(data!.buffer.asUint8List(), src.width, r);
  src.dispose();
  final buf = await ui.ImmutableBuffer.fromUint8List(cut);
  final desc = ui.ImageDescriptor.raw(buf, width: r.w, height: r.h, pixelFormat: ui.PixelFormat.rgba8888);
  final c2 = await desc.instantiateCodec();
  final img = (await c2.getNextFrame()).image;
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  await File(outPath).writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return (width: r.w, height: r.h);
}

/// Full-screen dark crop editor. Pops with the pixel rect to cut, or null when cancelled.
Future<({int x, int y, int w, int h})?> showCropScreen(BuildContext context, String path) async {
  final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
  final img = (await codec.getNextFrame()).image;
  if (!context.mounted) return null;
  final r = await Navigator.of(context).push<({int x, int y, int w, int h})>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => CropScreen(image: img)),
  );
  img.dispose();
  return r;
}

class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.image});
  final ui.Image image;
  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  late final CropGeometry g = CropGeometry(widget.image.width, widget.image.height);
  CropHandle? _active;
  String _preset = 'Free';

  CropHandle _hit(Offset p, Rect r, double tol) {
    bool near(double a, double b) => (a - b).abs() <= tol;
    final l = near(p.dx, r.left), rr = near(p.dx, r.right), t = near(p.dy, r.top), b = near(p.dy, r.bottom);
    final inX = p.dx > r.left - tol && p.dx < r.right + tol, inY = p.dy > r.top - tol && p.dy < r.bottom + tol;
    if (l && t) return CropHandle.topLeft;
    if (rr && t) return CropHandle.topRight;
    if (l && b) return CropHandle.bottomLeft;
    if (rr && b) return CropHandle.bottomRight;
    if (l && inY) return CropHandle.left;
    if (rr && inY) return CropHandle.right;
    if (t && inX) return CropHandle.top;
    if (b && inX) return CropHandle.bottom;
    return CropHandle.move;
  }

  @override
  Widget build(BuildContext context) {
    final p = g.pixelRect();
    return Scaffold(
      backgroundColor: Pro.bg,
      appBar: AppBar(
        backgroundColor: Pro.bg,
        title: const Text('Crop screenshot', style: Pro.heading),
        leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(key: const ValueKey('crop-done'), onPressed: () => Navigator.pop(context, g.pixelRect()), child: const Text('Done')),
          ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: LayoutBuilder(builder: (context, c) {
              final s = (c.maxWidth / g.imageW < c.maxHeight / g.imageH ? c.maxWidth / g.imageW : c.maxHeight / g.imageH);
              final size = Size(g.imageW * s, g.imageH * s);
              return Center(
                child: SizedBox.fromSize(
                  size: size,
                  child: GestureDetector(
                    key: const ValueKey('crop-box'),
                    onPanStart: (d) => _active = _hit(d.localPosition, Rect.fromLTRB(g.rect.left * s, g.rect.top * s, g.rect.right * s, g.rect.bottom * s), 28),
                    onPanUpdate: (d) => setState(() => g.drag(_active ?? CropHandle.move, d.delta / s)),
                    onPanEnd: (_) {
                      _active = null;
                      HapticFeedback.selectionClick();
                    },
                    child: CustomPaint(painter: _CropPainter(widget.image, g.rect, s)),
                  ),
                ),
              );
            }),
          ),
        ),
        Text('${p.w} × ${p.h} px · lossless PNG', style: Pro.mono),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Row(children: [
            for (final (label, a) in cropPresets) ...[
              Expanded(
                child: ChoiceChip(
                  key: ValueKey('crop-$label'),
                  label: Center(child: Text(label)),
                  selected: _preset == label,
                  onSelected: (_) => setState(() {
                    _preset = label;
                    g.setAspect(a);
                  }),
                ),
              ),
              const SizedBox(width: 8),
            ],
            TextButton(
              key: const ValueKey('crop-reset'),
              onPressed: () => setState(() {
                _preset = 'Free';
                g.reset();
              }),
              child: const Text('Reset'),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.image, this.rect, this.s);
  final ui.Image image;
  final Rect rect;
  final double s;
  @override
  void paint(Canvas c, Size size) {
    paintImage(canvas: c, rect: Offset.zero & size, image: image, fit: BoxFit.fill, filterQuality: FilterQuality.high);
    final r = Rect.fromLTRB(rect.left * s, rect.top * s, rect.right * s, rect.bottom * s);
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(r);
    c.drawPath(dim, Paint()..color = const Color(0xA6000000));
    final line = Paint()
      ..color = const Color(0x66FFFFFF)
      ..strokeWidth = 0.8;
    for (var i = 1; i < 3; i++) {
      c.drawLine(Offset(r.left + r.width * i / 3, r.top), Offset(r.left + r.width * i / 3, r.bottom), line);
      c.drawLine(Offset(r.left, r.top + r.height * i / 3), Offset(r.right, r.top + r.height * i / 3), line);
    }
    c.drawRect(r, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 1.2);
    final h = Paint()..color = Colors.white..strokeWidth = 3.5..strokeCap = StrokeCap.round;
    const k = 18.0;
    for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      final sx = p.dx == r.left ? 1.0 : -1.0, sy = p.dy == r.top ? 1.0 : -1.0;
      c.drawLine(p, p + Offset(k * sx, 0), h);
      c.drawLine(p, p + Offset(0, k * sy), h);
    }
    for (final p in [r.centerLeft, r.centerRight]) {
      c.drawLine(p - const Offset(0, 9), p + const Offset(0, 9), h);
    }
    for (final p in [r.topCenter, r.bottomCenter]) {
      c.drawLine(p - const Offset(9, 0), p + const Offset(9, 0), h);
    }
  }

  @override
  bool shouldRepaint(covariant _CropPainter old) => old.rect != rect || old.s != s;
}
