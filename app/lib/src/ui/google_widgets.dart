import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/pro_studio_theme.dart';

/// The four-colour Google "G", drawn as vector arcs (no network image, crisp at any size).
class GoogleGMark extends StatelessWidget {
  const GoogleGMark({super.key, this.size = 18});
  final double size;
  @override
  Widget build(BuildContext context) => SizedBox.square(dimension: size, child: const CustomPaint(painter: _GPainter()));
}

class _GPainter extends CustomPainter {
  const _GPainter();
  static const blue = Color(0xFF4285F4), green = Color(0xFF34A853), yellow = Color(0xFFFBBC05), red = Color(0xFFEA4335);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final stroke = s * 0.2;
    final c = Offset(size.width / 2, size.height / 2);
    final r = (s - stroke) / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    double rad(double d) => d * math.pi / 180;
    Paint p(Color col) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;
    // Angles clockwise from 3 o'clock; the mouth of the G is the gap between -45° and 0°.
    canvas.drawArc(rect, rad(0), rad(45), false, p(blue));
    canvas.drawArc(rect, rad(44), rad(97), false, p(green));
    canvas.drawArc(rect, rad(140), rad(81), false, p(yellow));
    canvas.drawArc(rect, rad(220), rad(95), false, p(red));
    // Crossbar.
    canvas.drawRect(Rect.fromLTRB(c.dx - stroke * 0.05, c.dy - stroke / 2, c.dx + r + stroke / 2, c.dy + stroke / 2), Paint()..color = blue);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// "Continue with Google": Google's dark-theme button spec mapped onto Pro Studio (12 px radius, hairline).
class GoogleSignInButton extends StatelessWidget {
  const GoogleSignInButton({super.key, required this.onPressed, this.loading = false, this.onCancel});
  final VoidCallback? onPressed;
  final bool loading;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return Semantics(
      button: true,
      label: 'Continue with Google',
      child: Material(
        color: const Color(0xFF131314),
        shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: const BorderSide(color: Color(0xFF3C4043))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('google-sign-in'),
          onTap: enabled ? onPressed : null,
          child: SizedBox(
            height: 52,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (loading)
                const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Pro.text))
              else
                const GoogleGMark(size: 20),
              const SizedBox(width: 12),
              Flexible(
                child: Text(loading ? 'Waiting for Google…' : 'Continue with Google',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: Pro.font, fontSize: 15, fontWeight: FontWeight.w700, color: Color(0xFFE3E3E3), letterSpacing: 0.1)),
              ),
              if (loading && onCancel != null) ...[
                const SizedBox(width: 10),
                GestureDetector(
                  key: const ValueKey('google-cancel'),
                  onTap: onCancel,
                  child: const Text('Cancel', style: TextStyle(fontFamily: Pro.font, fontSize: 13, fontWeight: FontWeight.w700, color: Pro.accent)),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Hairline divider with a centred label: ──── or continue with email ────
class OrDivider extends StatelessWidget {
  const OrDivider({super.key, this.label = 'or continue with email'});
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Row(children: [
          const Expanded(child: Divider(height: 1, color: Pro.line)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(label, style: Pro.caption.copyWith(color: Pro.text3))),
          const Expanded(child: Divider(height: 1, color: Pro.line)),
        ]),
      );
}

/// Profile avatar: the Google photo when it loads, otherwise a monogram. Never shows a broken image.
class AccountAvatar extends StatelessWidget {
  const AccountAvatar({super.key, this.url, required this.label, this.size = 46});
  final String? url;
  final String label;
  final double size;
  @override
  Widget build(BuildContext context) {
    final mono = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: Pro.control, shape: BoxShape.circle, border: Pro.hairlineBox),
      child: Text(label.isEmpty ? 'C' : label.characters.first.toUpperCase(), style: Pro.heading),
    );
    if (url == null || url!.isEmpty) return mono;
    return ClipOval(
      child: Image.network(url!, width: size, height: size, fit: BoxFit.cover, errorBuilder: (context, error, stack) => mono,
          loadingBuilder: (context, child, progress) => progress == null ? child : mono),
    );
  }
}

/// Small pill: [G] Signed in with Google
class ProviderBadge extends StatelessWidget {
  const ProviderBadge({super.key});
  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('google-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: Pro.control, borderRadius: BorderRadius.circular(999), border: Pro.hairlineBox),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          GoogleGMark(size: 11),
          SizedBox(width: 6),
          Text('Signed in with Google', style: TextStyle(fontFamily: Pro.font, fontSize: 11, fontWeight: FontWeight.w700, color: Pro.text2)),
        ]),
      );
}
