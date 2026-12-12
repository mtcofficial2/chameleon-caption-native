import 'package:flutter/material.dart';

/// The six social marks as the official Simple Icons glyphs in a white badge (same art the C++ renderer draws).
class SocialBadge extends StatelessWidget {
  const SocialBadge({super.key, required this.id, this.size = 24});
  final String id;
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset('assets/social/$id.png', width: size, height: size, filterQuality: FilterQuality.medium);
}
