import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../wave2.dart';
import '../wave3c.dart';
import 'wave3c_widgets.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Registers a picked image as a project asset (store + renderer + path pref) and returns its id.
String registerImageAsset(AppState state, EditorSession s, String path, String contentType, String prefix) {
  final id = '${prefix}_${DateTime.now().millisecondsSinceEpoch}';
  state.engine.registerAsset(id, contentType, path);
  state.engine.setPref('asset:$id', path);
  s.setAsset(id, path);
  return id;
}

/// Re-registers every Wave 2 asset of [doc] (image stickers, Before / After 2nd photo) on [s].
void restoreWave2Assets(ChameleonEngine e, EditorSession s, Map<String, dynamic> doc) {
  final ids = <String>[
    for (final o in StickerOps.of(doc)) if (o['assetId'] is String) o['assetId'] as String,
    if (compareOf(doc)['secondAssetId'] is String) compareOf(doc)['secondAssetId'] as String,
  ];
  for (final id in ids) {
    final p = e.getPref('asset:$id');
    if (p is String) s.setAsset(id, p);
  }
}

/// Media sheet: Stickers / Badges. Six built-in C++ news badges or any PNG (kept lossless), each with
/// label, scale, rotation and opacity; drag them directly on the canvas.
class StickersSection extends StatefulWidget {
  const StickersSection({super.key, required this.state, required this.session, required this.onChanged});
  final AppState state;
  final EditorSession session;
  final VoidCallback onChanged;
  @override
  State<StickersSection> createState() => _StickersSectionState();
}

class _StickersSectionState extends State<StickersSection> {
  EditorSession get s => widget.session;
  String? _selected;

  void _write(List<Map<String, dynamic>> l) {
    if (s.set('/overlays', l)) {
      widget.onChanged();
      if (mounted) setState(() {});
    }
  }

  Future<void> _pickPng() async {
    try {
      final r = await MediaService.pickQuote();
      if (r == null || !mounted) return;
      final w = (r['width'] as num?)?.toDouble() ?? 1, h = (r['height'] as num?)?.toDouble() ?? 1;
      final id = registerImageAsset(widget.state, s, r['path'] as String, 'image/png', 'ast_stk');
      final l = StickerOps.addImage(StickerOps.of(s.document), id, h <= 0 ? 1 : w / h);
      _selected = l.last['id'] as String;
      _write(l);
    } on Object catch (e) {
      if (mounted) proToast(context, 'Could not add that image: $e');
    }
  }

  Widget _slider(String label, double v, double min, double max, String Function(double) fmt, ValueChanged<double> on) => ProSlider(
        label: label,
        value: v.clamp(min, max),
        min: min,
        max: max,
        format: fmt,
        onStart: s.beginGroup,
        onEnd: s.endGroup,
        onChanged: on,
      );

  @override
  Widget build(BuildContext context) {
    final list = StickerOps.of(s.document);
    final sel = list.where((o) => o['id'] == _selected).firstOrNull ?? (list.isEmpty ? null : list.last);
    return ProSection(
      label: 'Stickers & badges',
      trailing: Text('${list.length} on canvas', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (id, label) in badgeTypes)
            ProPill(key: ValueKey('badge-$id'), dense: true, on: false, label: label, onTap: () {
              HapticFeedback.selectionClick();
              final l = StickerOps.addBadge(list, id);
              _selected = l.last['id'] as String;
              _write(l);
            }),
          ProPill(key: const ValueKey('sticker-png'), dense: true, on: false, icon: Icons.add_photo_alternate_outlined, label: 'PNG sticker', onTap: _pickPng),
        ]),
        if (list.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (i, o) in list.indexed)
              ChoiceChip(
                key: ValueKey('sticker-chip-$i'),
                label: Text((o['kind'] == 'image' ? 'PNG ${i + 1}' : '${o['badgeType']}'.toUpperCase()) + (TimeWindow.of(o).timed ? ' ⏱' : '')),
                selected: identical(o, sel) || o['id'] == sel?['id'],
                onSelected: (_) => setState(() => _selected = o['id'] as String),
              ),
          ]),
          if (sel != null) ...[
            if (sel['kind'] == 'badge')
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: TextFormField(
                  key: ValueKey('sticker-label-${sel['id']}'),
                  initialValue: '${sel['label'] ?? ''}',
                  maxLength: 32,
                  decoration: const InputDecoration(labelText: 'Badge label (blank = default)', counterText: ''),
                  onChanged: (t) => _write(StickerOps.update(StickerOps.of(s.document), sel['id'] as String, {'label': t})),
                ),
              ),
            _slider('Scale', (sel['scale'] as num).toDouble(), 0.25, 3, (v) => '${(v * 100).round()}%',
                (v) => _write(StickerOps.update(StickerOps.of(s.document), sel['id'] as String, {'scale': (v * 100).round() / 100}))),
            _slider('Rotation', (sel['rotation'] as num).toDouble(), -180, 180, (v) => '${v.round()}°',
                (v) => _write(StickerOps.update(StickerOps.of(s.document), sel['id'] as String, {'rotation': v.roundToDouble()}))),
            _slider('Opacity', (sel['opacity'] as num).toDouble(), 0.1, 1, (v) => '${(v * 100).round()}%',
                (v) => _write(StickerOps.update(StickerOps.of(s.document), sel['id'] as String, {'opacity': (v * 100).round() / 100}))),
            if (s.document['kind'] != 'caption-card')
              TimingControls(
                idPrefix: 'sticker-timing',
                window: TimeWindow.of(sel),
                durationMs: VideoClock.durationMs?.call() ?? timingDurationMs(s.document, clip: 'clip'),
                playheadMs: s.document['kind'] == 'video' ? VideoClock.timelineMs : null,
                onStart: s.beginGroup,
                onEnd: s.endGroup,
                onChanged: (w) => _write([for (final o in StickerOps.of(s.document)) o['id'] == sel['id'] ? w.applyTo(o) : o]),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('sticker-delete'),
                onPressed: () => _write(StickerOps.remove(StickerOps.of(s.document), sel['id'] as String)),
                icon: const Icon(Icons.delete_outline_rounded, size: 18, color: Pro.red),
                label: const Text('Delete sticker'),
              ),
            ),
          ],
        ],
        const Padding(padding: EdgeInsets.only(top: 8), child: Text('Drag stickers directly on the canvas. They render in the C++ core, so preview, PNG and MP4 match.', style: Pro.caption)),
      ]),
    );
  }
}

/// Photo Media sheet: Before / After comparison.
class BeforeAfterSection extends StatefulWidget {
  const BeforeAfterSection({super.key, required this.state, required this.session, required this.onChanged});
  final AppState state;
  final EditorSession session;
  final VoidCallback onChanged;
  @override
  State<BeforeAfterSection> createState() => _BeforeAfterSectionState();
}

class _BeforeAfterSectionState extends State<BeforeAfterSection> {
  EditorSession get s => widget.session;
  void _put(Map<String, dynamic> patch) {
    if (s.set('/compare', comparePatch(s.document, patch))) {
      widget.onChanged();
      if (mounted) setState(() {});
    }
  }

  Future<void> _pick() async {
    try {
      final r = await MediaService.pickImage();
      if (r == null || !mounted) return;
      final id = registerImageAsset(widget.state, s, r['path'] as String, '${r['contentType'] ?? 'image/jpeg'}', 'ast_b');
      _put({'secondAssetId': id, 'enabled': true});
    } on Object catch (e) {
      if (mounted) proToast(context, 'Could not open photo: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = compareOf(s.document);
    final on = c['enabled'] == true;
    return ProSection(
      label: 'Before / After',
      trailing: Switch(key: const ValueKey('compare-toggle'), value: on, onChanged: (b) => _put({'enabled': b})),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('compare-pick'),
            onPressed: _pick,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(c['secondAssetId'] == null ? 'Pick 2nd photo' : 'Change 2nd photo'),
          ),
        ),
        if (on) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, children: [
            ProPill(key: const ValueKey('compare-side'), label: 'Side-by-side', icon: Icons.view_column_outlined, on: c['orientation'] != 'topBottom', onTap: () => _put({'orientation': 'sideBySide'})),
            ProPill(key: const ValueKey('compare-top'), label: 'Top / bottom', icon: Icons.view_agenda_outlined, on: c['orientation'] == 'topBottom', onTap: () => _put({'orientation': 'topBottom'})),
          ]),
          ProSlider(
            label: 'Split',
            value: (c['splitPos'] as num).toDouble(),
            min: 0.2,
            max: 0.8,
            format: (v) => '${(v * 100).round()}%',
            onStart: s.beginGroup,
            onEnd: s.endGroup,
            onChanged: (v) => _put({'splitPos': v}),
          ),
          ProToggle(label: 'Show labels', value: c['showLabels'] != false, onChanged: (b) => _put({'showLabels': b})),
          Row(children: [
            Expanded(child: TextFormField(key: const ValueKey('compare-label-a'), initialValue: '${c['labelA']}', maxLength: 24, decoration: const InputDecoration(labelText: 'Label A', counterText: ''), onChanged: (t) => _put({'labelA': t}))),
            const SizedBox(width: 10),
            Expanded(child: TextFormField(key: const ValueKey('compare-label-b'), initialValue: '${c['labelB']}', maxLength: 24, decoration: const InputDecoration(labelText: 'Label B', counterText: ''), onChanged: (t) => _put({'labelB': t}))),
          ]),
          if (c['secondAssetId'] == null) const Text('Pick the 2nd photo to see the split.', style: Pro.caption),
        ],
      ]),
    );
  }
}

/// Compact numbered slide strip (1 2 3 +) with reorder, duplicate and delete for carousel projects.
class CarouselStrip extends StatelessWidget {
  const CarouselStrip({super.key, required this.state, required this.projectId});
  final AppState state;
  final String projectId;
  @override
  Widget build(BuildContext context) {
    final c = state.carouselFor(projectId);
    if (c == null) return const SizedBox.shrink();
    final i = c.indexOf(projectId);
    Widget icon(String key, IconData ic, String tip, VoidCallback? on) => IconButton(
          key: ValueKey(key),
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          padding: EdgeInsets.zero,
          onPressed: on,
          icon: Icon(ic, size: 18),
        );
    return Container(
      key: const ValueKey('carousel-strip'),
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(color: Pro.bg, border: Border(top: Pro.hairline)),
      child: Row(children: [
        Expanded(
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final (n, id) in c.slides.indexed)
              Padding(
                padding: const EdgeInsets.only(right: 6, top: 8, bottom: 8),
                child: ChoiceChip(
                  key: ValueKey('slide-chip-$n'),
                  label: Text('${n + 1}'),
                  selected: id == projectId,
                  onSelected: id == projectId ? null : (_) => state.switchSlide(id),
                ),
              ),
            if (c.canAdd)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: ActionChip(key: const ValueKey('slide-add'), label: const Text('+'), onPressed: () => state.addSlide(projectId)),
              ),
          ]),
        ),
        icon('slide-left', Icons.chevron_left_rounded, 'Move left', i > 0 ? () => state.moveSlide(projectId, -1) : null),
        icon('slide-right', Icons.chevron_right_rounded, 'Move right', i < c.slides.length - 1 ? () => state.moveSlide(projectId, 1) : null),
        icon('slide-dup', Icons.copy_all_rounded, 'Duplicate slide', c.canAdd ? () => state.addSlide(projectId, duplicate: true) : null),
        icon('slide-del', Icons.delete_outline_rounded, 'Delete slide', c.canRemove ? () => state.deleteSlide(projectId) : null),
      ]),
    );
  }
}
