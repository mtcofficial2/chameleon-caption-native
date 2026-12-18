import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../crop.dart';
import 'crop_screen.dart';
import 'editor_chrome.dart';
import 'pro_widgets.dart';
import 'theme.dart';

const mediaCropPresets = <(String, double?)>[
  ('Free', null),
  ('Original', null),
  ('9:16', 9 / 16),
  ('4:5', 4 / 5),
  ('1:1', 1),
  ('16:9', 16 / 9),
];

/// Interactive freeform crop over the live preview. Default mode is unconstrained.
class CropOverlay extends StatefulWidget {
  const CropOverlay({
    super.key,
    required this.crop,
    required this.onChanged,
    required this.onChangeEnd,
  });
  final MediaCrop crop;
  final ValueChanged<MediaCrop> onChanged;
  final VoidCallback onChangeEnd;

  @override
  State<CropOverlay> createState() => _CropOverlayState();
}

class _CropOverlayState extends State<CropOverlay> {
  CropHandle? _active;
  bool _dragging = false;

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

  MediaCrop _drag(MediaCrop c, CropHandle h, Offset d, Size size) {
    final dx = d.dx / size.width, dy = d.dy / size.height;
    if (h == CropHandle.move) {
      final w = c.width, ht = c.height;
      final l = (c.left + dx).clamp(0.0, 1.0 - w);
      final t = (c.top + dy).clamp(0.0, 1.0 - ht);
      return MediaCrop.normalized(l, t, l + w, t + ht);
    }
    var l = c.left, t = c.top, r = c.right, b = c.bottom;
    if (h == CropHandle.left || h == CropHandle.topLeft || h == CropHandle.bottomLeft) l += dx;
    if (h == CropHandle.right || h == CropHandle.topRight || h == CropHandle.bottomRight) r += dx;
    if (h == CropHandle.top || h == CropHandle.topLeft || h == CropHandle.topRight) t += dy;
    if (h == CropHandle.bottom || h == CropHandle.bottomLeft || h == CropHandle.bottomRight) b += dy;
    return MediaCrop.normalized(l, t, r, b);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      final r = Rect.fromLTRB(widget.crop.left * size.width, widget.crop.top * size.height, widget.crop.right * size.width, widget.crop.bottom * size.height);
      return GestureDetector(
        key: const ValueKey('crop-overlay'),
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) {
          _active = _hit(d.localPosition, r, 28);
          setState(() => _dragging = true);
          HapticFeedback.selectionClick();
        },
        onPanUpdate: (d) => widget.onChanged(_drag(widget.crop, _active ?? CropHandle.move, d.delta, size)),
        onPanEnd: (_) {
          _active = null;
          setState(() => _dragging = false);
          widget.onChangeEnd();
        },
        child: CustomPaint(painter: _LiveCropPainter(widget.crop, showGrid: _dragging), child: const SizedBox.expand()),
      );
    });
  }
}

class _LiveCropPainter extends CustomPainter {
  _LiveCropPainter(this.crop, {required this.showGrid});
  final MediaCrop crop;
  final bool showGrid;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(crop.left * size.width, crop.top * size.height, crop.right * size.width, crop.bottom * size.height);
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(r);
    canvas.drawPath(dim, Paint()..color = const Color(0xA6000000));
    if (showGrid) {
      final line = Paint()
        ..color = const Color(0x66FFFFFF)
        ..strokeWidth = 0.8;
      for (var i = 1; i < 3; i++) {
        canvas.drawLine(Offset(r.left + r.width * i / 3, r.top), Offset(r.left + r.width * i / 3, r.bottom), line);
        canvas.drawLine(Offset(r.left, r.top + r.height * i / 3), Offset(r.right, r.top + r.height * i / 3), line);
      }
    }
    canvas.drawRect(r, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2);
    final h = Paint()
      ..color = Colors.white
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round;
    const k = 18.0;
    for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      final sx = p.dx == r.left ? 1.0 : -1.0, sy = p.dy == r.top ? 1.0 : -1.0;
      canvas.drawLine(p, p + Offset(k * sx, 0), h);
      canvas.drawLine(p, p + Offset(0, k * sy), h);
    }
    for (final p in [r.centerLeft, r.centerRight]) {
      canvas.drawLine(p - const Offset(0, 9), p + const Offset(0, 9), h);
    }
    for (final p in [r.topCenter, r.bottomCenter]) {
      canvas.drawLine(p - const Offset(9, 0), p + const Offset(9, 0), h);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveCropPainter old) => old.crop.left != crop.left || old.crop.top != crop.top || old.crop.right != crop.right || old.crop.bottom != crop.bottom || old.showGrid != showGrid;
}

/// Ratio pills + Reset / Apply under the crop overlay.
class CropTrayBar extends StatelessWidget {
  const CropTrayBar({
    super.key,
    required this.preset,
    required this.onPreset,
    required this.onReset,
    required this.onApply,
  });
  final String preset;
  final ValueChanged<String> onPreset;
  final VoidCallback onReset;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Drag any corner or edge. Free crop is unconstrained — pick a ratio only if you want one.', style: Pro.caption),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (label, _) in mediaCropPresets) ...[
              ProPill(key: ValueKey('media-crop-$label'), dense: true, label: label, on: preset == label, onTap: () => onPreset(label)),
              const SizedBox(width: 8),
            ],
          ]),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('media-crop-reset'),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), foregroundColor: Pro.text),
              onPressed: onReset,
              child: const Text('Reset'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              key: const ValueKey('media-crop-apply'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: onApply,
              child: const Text('Apply'),
            ),
          ),
        ]),
      ]),
    );
  }
}

/// CapCut-style export progress: aspect-aware rounded rectangle with a glowing perimeter.
class ExportProgressStage extends StatelessWidget {
  const ExportProgressStage({super.key, required this.progress, required this.aspect, this.label = 'Exporting'});
  final double progress;
  final double aspect;
  final String label;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: const ValueKey('export-progress-stage'),
      color: const Color(0xF209090D),
      child: SafeArea(
        child: Column(children: [
          const Spacer(),
          Expanded(
            flex: 6,
            child: Center(
              child: AspectRatio(
                aspectRatio: aspect <= 0 ? 9 / 16 : aspect,
                child: CustomPaint(
                  painter: _PerimeterPainter(progress.clamp(0.0, 1.0)),
                  child: Center(
                    child: Text('${(progress.clamp(0.0, 1.0) * 100).round()}%', style: Pro.title.copyWith(fontSize: 28)),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(label, style: Pro.heading),
          const SizedBox(height: 6),
          Text('Encoding on this phone', style: Pro.caption),
          const Spacer(),
        ]),
      ),
    );
  }
}

class _PerimeterPainter extends CustomPainter {
  _PerimeterPainter(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(22));
    canvas.drawRRect(rect, Paint()..color = Cinema.elevated);
    canvas.drawRRect(
      rect,
      Paint()
        ..color = const Color(0x33FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final path = Path()..addRRect(rect.deflate(1));
    for (final metric in path.computeMetrics()) {
      final extract = metric.extractPath(0, metric.length * progress);
      canvas.drawPath(
        extract,
        Paint()
          ..color = const Color(0x664F8CFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 10
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
      );
      canvas.drawPath(
        extract,
        Paint()
          ..color = Pro.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PerimeterPainter old) => old.progress != progress;
}
