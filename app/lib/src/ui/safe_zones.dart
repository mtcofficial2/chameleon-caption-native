import 'package:flutter/material.dart';

/// Platform safe-zone guides for the live editor (TikTok / Reels / Shorts).
/// Editor preview only: drawn by a non-interactive overlay widget, never by the C++ renderer,
/// so they can never appear in PNG or MP4 exports.
enum SafeZoneMode {
  off('Off'),
  tiktok('TikTok'),
  reels('Reels'),
  shorts('Shorts');

  const SafeZoneMode(this.label);
  final String label;

  static SafeZoneMode fromName(Object? n) => SafeZoneMode.values.firstWhere((m) => m.name == n, orElse: () => SafeZoneMode.off);
}

/// Shared editor state: the top-bar menu and the Layout sheet toggle the same value.
final safeZoneMode = ValueNotifier<SafeZoneMode>(SafeZoneMode.off);

class SafeZone {
  const SafeZone(this.label, this.rect);
  final String label;
  /// Fraction of the frame (0..1) covered by platform UI.
  final Rect rect;
}

/// Approximate 9:16 UI regions per platform (fractions of a 1080x1920 frame).
List<SafeZone> safeZonesFor(SafeZoneMode mode) => switch (mode) {
      SafeZoneMode.off => const [],
      SafeZoneMode.tiktok => const [
          SafeZone('Status & tabs', Rect.fromLTRB(0, 0, 1, 0.105)),
          SafeZone('Actions', Rect.fromLTRB(0.86, 0.38, 1, 0.84)),
          SafeZone('Username & caption', Rect.fromLTRB(0, 0.80, 0.86, 0.93)),
          SafeZone('Nav bar', Rect.fromLTRB(0, 0.93, 1, 1)),
        ],
      SafeZoneMode.reels => const [
          SafeZone('Status & camera', Rect.fromLTRB(0, 0, 1, 0.09)),
          SafeZone('Actions', Rect.fromLTRB(0.86, 0.50, 1, 0.88)),
          SafeZone('Username & caption', Rect.fromLTRB(0, 0.81, 0.86, 0.92)),
          SafeZone('Nav bar', Rect.fromLTRB(0, 0.92, 1, 1)),
        ],
      SafeZoneMode.shorts => const [
          SafeZone('Status & search', Rect.fromLTRB(0, 0, 1, 0.08)),
          SafeZone('Actions', Rect.fromLTRB(0.85, 0.46, 1, 0.86)),
          SafeZone('Channel & title', Rect.fromLTRB(0, 0.79, 0.85, 0.90)),
          SafeZone('Nav bar', Rect.fromLTRB(0, 0.90, 1, 1)),
        ],
    };

/// Translucent guides over the canvas. Wrapped in IgnorePointer so drags pass straight through.
class SafeZoneOverlay extends StatelessWidget {
  const SafeZoneOverlay({super.key, required this.mode});
  final SafeZoneMode mode;
  @override
  Widget build(BuildContext context) {
    if (mode == SafeZoneMode.off) return const SizedBox.shrink();
    return IgnorePointer(child: RepaintBoundary(child: CustomPaint(key: ValueKey('safe-zones-${mode.name}'), painter: SafeZonePainter(mode), size: Size.infinite)));
  }
}

class SafeZonePainter extends CustomPainter {
  SafeZonePainter(this.mode);
  final SafeZoneMode mode;
  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = const Color(0x40FF3B5C);
    final edge = Paint()
      ..color = const Color(0xB3FF3B5C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final z in safeZonesFor(mode)) {
      final r = Rect.fromLTRB(z.rect.left * size.width, z.rect.top * size.height, z.rect.right * size.width, z.rect.bottom * size.height);
      canvas.drawRect(r, fill);
      canvas.drawRect(r.deflate(0.5), edge);
      if (r.width > 60 && r.height > 14) {
        final tp = TextPainter(
          text: TextSpan(text: z.label, style: const TextStyle(color: Color(0xE6FFFFFF), fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 0.4)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '...',
        )..layout(maxWidth: r.width - 8);
        tp.paint(canvas, Offset(r.left + 4, r.top + 3));
      }
    }
    final label = TextPainter(
      text: TextSpan(text: '${mode.label} safe zones - preview only', style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 9, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width);
    label.paint(canvas, Offset((size.width - label.width) / 2, size.height * 0.115));
  }

  @override
  bool shouldRepaint(covariant SafeZonePainter old) => old.mode != mode;
}
