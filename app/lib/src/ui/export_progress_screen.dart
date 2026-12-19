import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// CapCut export canvas. Never white: Android window / decoder blanks fall back to this.
const exportProgressBg = Color(0xFF0A0B0F);
const exportPreviewFallback = Color(0xFF14161D);

/// Width / height of an export canvas. Caption cards fall back to a square.
double exportAspectRatio(String? ratio, {double fallback = 9 / 16}) {
  if (ratio == null || !ratio.contains('/')) return fallback;
  final p = ratio.split('/');
  final w = double.tryParse(p[0]) ?? 0, h = double.tryParse(p[1]) ?? 0;
  if (w <= 0 || h <= 0) return fallback;
  return w / h;
}

/// Size of the CapCut-style preview rectangle inside [max].
Size exportPreviewSize(Size max, double aspect, {double inset = 28}) {
  final aw = math.max(80.0, max.width - inset * 2);
  final ah = math.max(80.0, max.height - inset * 2);
  var w = aw, h = w / aspect;
  if (h > ah) {
    h = ah;
    w = h * aspect;
  }
  return Size(w, h);
}

/// Rounded-rect path that starts at the top centre and runs clockwise.
Path exportPerimeterPath(Size size, {double radius = 18, double inset = 3}) {
  final r = math.min(radius, math.min(size.width, size.height) / 2 - inset);
  final left = inset, top = inset, right = size.width - inset, bottom = size.height - inset;
  final cx = size.width / 2;
  return Path()
    ..moveTo(cx, top)
    ..lineTo(right - r, top)
    ..arcToPoint(Offset(right, top + r), radius: Radius.circular(r))
    ..lineTo(right, bottom - r)
    ..arcToPoint(Offset(right - r, bottom), radius: Radius.circular(r))
    ..lineTo(left + r, bottom)
    ..arcToPoint(Offset(left, bottom - r), radius: Radius.circular(r))
    ..lineTo(left, top + r)
    ..arcToPoint(Offset(left + r, top), radius: Radius.circular(r))
    ..lineTo(cx, top);
}

/// Track + glowing accent stroke that sweeps the preview perimeter from 0 to 1.
class ExportPerimeterPainter extends CustomPainter {
  ExportPerimeterPainter({required this.progress, this.radius = 18});
  final double progress;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final path = exportPerimeterPath(size, radius: radius);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = const Color(0xFF2A2A32)
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, track);
    final t = progress.clamp(0.0, 1.0);
    if (t <= 0) return;
    for (final metric in path.computeMetrics()) {
      final sweep = metric.extractPath(0, metric.length * t);
      final glow = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = Pro.accent.withOpacity(0.35)
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..color = Pro.accent
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(sweep, glow);
      canvas.drawPath(sweep, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant ExportPerimeterPainter oldDelegate) => oldDelegate.progress != progress || oldDelegate.radius != radius;
}

/// Full-screen CapCut-style exporting view: aspect-ratio preview + perimeter progress.
class ExportProgressView extends StatelessWidget {
  const ExportProgressView({
    super.key,
    required this.aspectRatio,
    required this.progress,
    required this.status,
    this.preview,
    this.done = false,
    this.error,
    this.onCancel,
    this.onShare,
    this.onDone,
  });

  final double aspectRatio, progress;
  final String status;
  final ui.Image? preview;
  final bool done;
  final String? error;
  final VoidCallback? onCancel, onShare, onDone;

  @override
  Widget build(BuildContext context) {
    final pct = (progress.clamp(0.0, 1.0) * 100).round();
    return Scaffold(
      key: const ValueKey('export-progress-screen'),
      backgroundColor: exportProgressBg,
      body: Material(
        color: exportProgressBg,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(children: [
              Text(done ? 'Saved' : (error != null ? 'Export failed' : 'Exporting'), style: Pro.heading),
              const SizedBox(height: 16),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  final size = exportPreviewSize(Size(box.maxWidth, box.maxHeight), aspectRatio);
                  return Center(
                    child: SizedBox(
                      key: const ValueKey('export-preview-rect'),
                      width: size.width,
                      height: size.height,
                      child: CustomPaint(
                        painter: ExportPerimeterPainter(progress: done ? 1 : progress),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: ColoredBox(
                              key: const ValueKey('export-preview-fallback'),
                              color: exportPreviewFallback,
                              child: preview == null
                                  ? const Center(child: Icon(Icons.movie_outlined, color: Pro.text3, size: 36))
                                  : RawImage(image: preview, fit: BoxFit.cover, filterQuality: FilterQuality.medium),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 18),
              Text('$pct%', key: const ValueKey('export-progress-percent'), style: Pro.timecode.copyWith(fontSize: 28)),
              const SizedBox(height: 6),
              Text(
                error ?? status,
                key: const ValueKey('export-progress-status'),
                textAlign: TextAlign.center,
                style: Pro.caption,
              ),
              const SizedBox(height: 18),
              if (done) ...[
                Row(children: [
                  if (onShare != null)
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('export-progress-share'),
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          onShare!();
                        },
                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                        label: const Text('Share'),
                      ),
                    ),
                  if (onShare != null) const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('export-progress-done'),
                      onPressed: onDone,
                      child: const Text('Done'),
                    ),
                  ),
                ]),
              ] else if (error != null)
                FilledButton(key: const ValueKey('export-progress-done'), onPressed: onDone, child: const Text('Done'))
              else
                OutlinedButton(
                  key: const ValueKey('export-progress-cancel'),
                  onPressed: onCancel,
                  child: const Text('Cancel'),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Push the exporting overlay. Completes when the user taps Done (or the route is popped).
Future<void> showExportProgressScreen(
  BuildContext context, {
  required double aspectRatio,
  required ValueNotifier<double> progress,
  required ValueNotifier<String> status,
  required ValueNotifier<bool> done,
  required ValueNotifier<String?> error,
  ui.Image? preview,
  VoidCallback? onCancel,
  VoidCallback? onShare,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder(
    opaque: true,
    fullscreenDialog: true,
    barrierColor: exportProgressBg,
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (ctx, _, __) => PopScope(
      canPop: false,
      child: AnimatedBuilder(
        animation: Listenable.merge([progress, status, done, error]),
        builder: (_, __) => ExportProgressView(
          aspectRatio: aspectRatio,
          progress: progress.value,
          status: status.value,
          preview: preview,
          done: done.value,
          error: error.value,
          onCancel: onCancel,
          onShare: onShare,
          onDone: () => Navigator.of(ctx).pop(),
        ),
      ),
    ),
  ));
}
