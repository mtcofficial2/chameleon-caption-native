import 'package:flutter/widgets.dart';

import '../engine/engine.dart';

/// Zero-lag caption drag.
///
/// The C++ core renders the design ONCE when a touch lands, split into three layers (base, caption
/// card, top chrome; see cc_render_layers_rgba). While the finger moves, this controller only updates
/// [offset] (and [scale] for a pinch), which drives a GPU Transform around the cached card layer: no
/// engine calls, no document edits, no PNG/RGBA decoding and no editor rebuilds per pointer move.
/// On release [commit] writes X and Y (and the pinch scale) in ONE undoable group, and the editor keeps
/// the moved layer on screen until the core's single final render arrives, so nothing jumps.
///
/// The clamp is the same one computeLayout() applies (exposed as layout['drag']), so the committed
/// position renders exactly where the card was let go, in the live preview, PNG export and the MP4
/// overlay alike. No guide lines or borders are drawn while dragging.
class CaptionDrag {
  CaptionDrag({
    required this.frameW,
    required this.frameH,
    required this.cardX,
    required this.cardY,
    required this.cardW,
    required this.cardH,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.displayScale,
    this.startScale = 1,
    this.revision = -1,
  })  : _left = cardX,
        _top = cardY;

  /// Builds a drag from the core's layout JSON (frame, card, drag bounds) shown at [displayScale]
  /// screen pixels per frame unit.
  factory CaptionDrag.fromLayout(Map<String, dynamic> layout, double displayScale, {double startScale = 1, int revision = -1}) {
    double n(Object? v) => (v as num?)?.toDouble() ?? 0;
    final f = layout['frame'] as Map, c = layout['card'] as Map;
    final d = (layout['drag'] as Map?) ?? const {};
    final fw = n(f['width']), fh = n(f['height']), cx = n(c['x']), cy = n(c['y']), cw = n(c['width']), ch = n(c['height']);
    return CaptionDrag(
      frameW: fw,
      frameH: fh,
      cardX: cx,
      cardY: cy,
      cardW: cw,
      cardH: ch,
      minX: d.containsKey('minX') ? n(d['minX']) : 0,
      maxX: d.containsKey('maxX') ? n(d['maxX']) : (fw - cw).clamp(0, double.infinity).toDouble(),
      minY: d.containsKey('minY') ? n(d['minY']) : 0,
      maxY: d.containsKey('maxY') ? n(d['maxY']) : (fh - ch).clamp(0, double.infinity).toDouble(),
      displayScale: displayScale,
      startScale: startScale,
      revision: revision,
    );
  }

  final double frameW, frameH, cardX, cardY, cardW, cardH, minX, maxX, minY, maxY, displayScale, startScale;

  /// Document revision the cached layers were rendered from.
  final int revision;

  /// Card translation in screen pixels relative to where the cached card layer was rendered.
  final ValueNotifier<Offset> offset = ValueNotifier(Offset.zero);

  /// Live pinch factor relative to the rendered card (1 = unchanged).
  final ValueNotifier<double> scale = ValueNotifier(1);

  Offset _finger = Offset.zero;
  double _left, _top;
  double? _pinch;
  int updates = 0;

  double get left => _left;
  double get top => _top;
  bool get moved => (_left - cardX).abs() > 1e-3 || (_top - cardY).abs() > 1e-3;
  bool get pinched => _pinch != null && (_pinch! - startScale).abs() > 1e-3;

  /// Card centre after the drag, normalised to the frame (captionX/captionY, centerX/centerY).
  ({double x, double y}) get centre => (
        x: _round(((_left + cardW / 2) / frameW).clamp(0.0, 1.0)),
        y: _round(((_top + cardH / 2) / frameH).clamp(0.0, 1.0)),
      );

  /// Pinched captionScale (0.45..1.25), or null when no pinch happened.
  double? get captionScale => pinched ? ((_pinch!.clamp(0.45, 1.25) * 100).round() / 100) : null;

  static double _round(double v) => (v * 10000).round() / 10000;

  /// Finger moved by [delta] screen pixels. The card follows the finger 1:1 and stops cleanly at the
  /// frame edges (it picks up again once the finger comes back).
  void update(Offset delta) {
    updates++;
    _finger += delta;
    final s = displayScale <= 0 ? 1.0 : displayScale;
    _left = (cardX + _finger.dx / s).clamp(minX, maxX < minX ? minX : maxX).toDouble();
    _top = (cardY + _finger.dy / s).clamp(minY, maxY < minY ? minY : maxY).toDouble();
    final o = Offset((_left - cardX) * s, (_top - cardY) * s);
    if (o != offset.value) offset.value = o;
  }

  /// Two-finger pinch: [factor] is the gesture's cumulative scale since it started.
  void pinch(double factor) {
    _pinch = (startScale * factor).clamp(0.45, 1.25).toDouble();
    scale.value = _pinch! / (startScale <= 0 ? 1 : startScale);
  }

  /// Writes the final position (and pinch scale) as ONE undoable edit. Returns false when nothing
  /// changed, in which case the document is not touched at all.
  bool commit(EditorSession s, {required bool isVideo}) {
    final sc = captionScale;
    if (!moved && sc == null) return false;
    final c = centre;
    s.beginGroup();
    if (moved) {
      if (isVideo) {
        s.set('/video/captionX', c.x);
        s.set('/video/captionY', c.y);
      } else {
        s.set('/overlay/centerX', c.x);
        s.set('/overlay/centerY', c.y);
      }
    }
    if (sc != null) s.set('/overlay/captionScale', sc);
    s.endGroup();
    return true;
  }

  /// The card layer's transform: translate by [offset], pinch-scale about the card centre.
  Matrix4 transform() {
    final o = offset.value, k = scale.value, s = displayScale;
    final cx = (cardX + cardW / 2) * s, cy = (cardY + cardH / 2) * s;
    // translate(o + c) * scale(k) * translate(-c)
    return Matrix4.diagonal3Values(k, k, 1)..setTranslationRaw(o.dx + cx - k * cx, o.dy + cy - k * cy, 0);
  }

  void dispose() {
    offset.dispose();
    scale.dispose();
  }
}

/// Default caption placement used by Reset position / double-tap: the historic video default
/// (centre, 70%) or, for photo posts, horizontally centred at the Caption position slider's height.
({String px, String py, double x, double y}) defaultCaptionPosition(Map<String, dynamic> doc, Map<String, dynamic> layout) {
  if (doc['video'] is Map) return (px: '/video/captionX', py: '/video/captionY', x: 0.5, y: 0.7);
  final fh = ((layout['frame'] as Map)['height'] as num).toDouble(), ch = ((layout['card'] as Map)['height'] as num).toDouble();
  final top = (((doc['overlay'] as Map)['topPercent'] as num?) ?? 0).toDouble() / 100 * fh;
  final y = fh <= 0 ? 0.5 : ((top + ch / 2) / fh).clamp(0.0, 1.0);
  return (px: '/overlay/centerX', py: '/overlay/centerY', x: 0.5, y: (y * 10000).round() / 10000);
}
