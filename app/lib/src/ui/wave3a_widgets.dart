import 'dart:io';

import 'package:flutter/material.dart';

import '../media.dart';
import '../wave3a.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// v2.2.0 **Photo collage** sheet: layout chips, a live preview whose slots you tap to pick / replace a photo, gap, corner radius and
/// gap colour. Pops the finished [CollageSpec] (Apply), or null.
Future<CollageSpec?> showCollageSheet(BuildContext context, {CollageSpec initial = const CollageSpec(), required Size aspect, Future<String?> Function()? pickPhoto}) =>
    showProSheet<CollageSpec>(context, heightFactor: 0.92, builder: (_) => CollageSheet(initial: initial, aspect: aspect, pickPhoto: pickPhoto));

class CollageSheet extends StatefulWidget {
  const CollageSheet({super.key, this.initial = const CollageSpec(), required this.aspect, this.pickPhoto});
  final CollageSpec initial;
  final Size aspect;

  /// Test seam: picks a photo and returns its path (default: the system photo picker).
  final Future<String?> Function()? pickPhoto;
  @override
  State<CollageSheet> createState() => _CollageSheetState();
}

class _CollageSheetState extends State<CollageSheet> {
  late CollageSpec _spec = widget.initial;
  String? _error;

  Future<void> _pick(int i) async {
    try {
      final p = await (widget.pickPhoto ?? () async => (await MediaService.pickImage())?['path'] as String?)();
      if (p == null || !mounted) return;
      setState(() => _spec = _spec.withPhoto(i, p));
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not open photo: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.aspect;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ProSheetHeader(title: 'Photo collage'),
      Flexible(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 8, 20, 8), children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final l in CollageLayout.values)
              ChoiceChip(key: ValueKey('collage-layout-${l.id}'), label: Text(l.label), selected: _spec.layout == l, onSelected: (_) => setState(() => _spec = _spec.copyWith(layout: l))),
          ]),
          const SizedBox(height: 12),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: AspectRatio(
                aspectRatio: a.width <= 0 || a.height <= 0 ? 9 / 16 : a.width / a.height,
                child: LayoutBuilder(builder: (context, c) {
                  final w = c.maxWidth, h = c.maxHeight;
                  final short = w < h ? w : h;
                  final slots = collageSlots(_spec.layout, w, h, _spec.gap * short);
                  return Container(
                    color: Color(_spec.background),
                    child: Stack(children: [
                      for (var i = 0; i < slots.length; i++)
                        Positioned.fromRect(
                          rect: slots[i],
                          child: GestureDetector(
                            key: ValueKey('collage-slot-$i'),
                            onTap: () => _pick(i),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(_spec.radius * short),
                              child: _spec.photoAt(i) == null
                                  ? Container(color: const Color(0x33808080), child: const Icon(Icons.add_photo_alternate_outlined, color: Colors.white70))
                                  : Image.file(File(_spec.photoAt(i)!), fit: BoxFit.cover, cacheWidth: 600, errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0x33808080), child: Icon(Icons.broken_image_outlined))),
                            ),
                          ),
                        ),
                    ]),
                  );
                }),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text('Tap a slot to pick or replace its photo · ${_spec.filled} of ${_spec.layout.slots} filled', style: Pro.caption),
          const SizedBox(height: 10),
          Text('Spacing ${(_spec.gap * 1000).round() / 10}%', style: Pro.caption),
          Slider(key: const ValueKey('collage-gap'), value: _spec.gap, min: 0, max: CollageSpec.maxGap, onChanged: (v) => setState(() => _spec = _spec.copyWith(gap: v))),
          Text('Corner radius ${(_spec.radius * 1000).round() / 10}%', style: Pro.caption),
          Slider(key: const ValueKey('collage-radius'), value: _spec.radius, min: 0, max: CollageSpec.maxRadius, onChanged: (v) => setState(() => _spec = _spec.copyWith(radius: v))),
          Wrap(spacing: 8, children: [
            for (final (c, n) in const [(0xFFFFFFFF, 'White'), (0xFF000000, 'Black'), (0xFF0E0F12, 'Ink'), (0xFFE5484D, 'Red')])
              ChoiceChip(key: ValueKey('collage-bg-$n'), label: Text(n), selected: _spec.background == c, onSelected: (_) => setState(() => _spec = _spec.copyWith(background: c))),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: Pro.caption.copyWith(color: Pro.red))),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: FilledButton.icon(
          key: const ValueKey('collage-apply'),
          onPressed: _spec.filled == 0 ? null : () => Navigator.of(context).pop(_spec),
          icon: const Icon(Icons.grid_view_rounded, size: 18),
          label: Text(_spec.complete ? 'Apply collage' : 'Apply collage (${_spec.layout.slots - _spec.filled} empty)'),
        ),
      ),
    ]);
  }
}
