import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../engine/engine.dart';
import '../wave2c.dart';
import '../wave3c.dart';
import 'wave3c_widgets.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Wave 2 Phase C editor UI: blur fill, colour & lighting, privacy boxes (sheet + on-canvas), transitions and
/// freeze frames, photo motion (Reel / Short export).

String _pct(double v) => '${(v * 100).round()}%';
String _signed(double v) => '${v >= 0 ? '+' : ''}${(v * 100).round()}';

/// Media sheet sections added by Phase C. [onExportReel] opens the photo-to-video export.
List<Widget> wave2cMediaSections(BuildContext context, EditorSession s, VoidCallback onChanged, VoidCallback refresh, {VoidCallback? onExportReel}) {
  final doc = s.document;
  final kind = doc['kind'] as String;
  final isVideo = kind == 'video';
  final bg = doc['canvas']['background'] as Map<String, dynamic>;
  bool put(String p, Object? v) {
    final ok = s.set(p, v);
    if (ok) {
      onChanged();
      refresh();
    }
    return ok;
  }

  void changed() {
    onChanged();
    refresh();
  }

  final v = (doc['video'] as Map?)?.cast<String, dynamic>();
  // v2.1.4: a card-only project (no photo) can still be exported as a Zoom In & Out video (the card on a plain backdrop)
  if (kind == 'caption-card') return [_motionSection(MotionSettings.fromJson(doc['motion']), put, onExportReel)];
  return [
    if (isVideo && v != null) _blurFillSection(BlurFill.of(v), bg['fit'] as String?, put),
    ColorGradeSection(session: s, onChanged: changed),
    PrivacySection(session: s, onChanged: changed),
    if (isVideo && v != null) _transitionSection(v, put, s),
    if (isVideo && v != null) FreezeListSection(session: s, onChanged: changed),
    if (kind != 'video' && kind != 'caption-card') _motionSection(MotionSettings.fromJson(doc['motion']), put, onExportReel),
  ];
}

Widget _blurFillSection(BlurFill b, String? fit, bool Function(String, Object?) put) => ProSection(
      label: 'Fit / framing · Blur fill',
      trailing: Text(b.enabled ? 'On' : 'Off', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProToggle(
          key: const ValueKey('blur-fill'),
          label: 'Blur fill behind the clip',
          subtitle: fit == 'contain' ? 'Fills the empty bars with a soft blurred copy of the video.' : 'Shows when "Show full video" is on (landscape / square clips on 9:16).',
          value: b.enabled,
          onChanged: (on) => put('/video/blurBg', on),
        ),
        if (b.enabled)
          Wrap(spacing: 8, children: [
            for (final (label, r) in BlurFill.presets)
              ProPill(dense: true, label: label, on: (b.radius - r).abs() < 0.11, onTap: () => put('/video/blurRadius', r)),
          ]),
        if (b.enabled && fit != 'contain')
          Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => put('/canvas/background/fit', 'contain'), child: const Text('Switch to "Show full video"'))),
      ]),
    );

Widget _transitionSection(Map<String, dynamic> v, bool Function(String, Object?) put, EditorSession s) {
  final t = ClipTransition.fromId(v['transition']);
  final ms = clampTransitionMs(v['transitionMs']);
  final clips = ((v['segments'] as List?) ?? const []).length;
  return ProSection(
    label: 'Clip transitions',
    trailing: Text(clips > 1 ? '$clips clips' : 'Add clips to use', style: Pro.mono.copyWith(fontSize: 11)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, children: [for (final x in ClipTransition.values) ProPill(key: ValueKey('transition-${x.id}'), dense: true, label: x.label, on: x == t, onTap: () => put('/video/transition', x.id))]),
      if (t != ClipTransition.none)
        ProSlider(
          label: 'Length',
          value: ms.toDouble(),
          min: transitionMsMin.toDouble(),
          max: transitionMsMax.toDouble(),
          format: (x) => '${x.round()} ms',
          onStart: s.beginGroup,
          onEnd: s.endGroup,
          onChanged: (x) => put('/video/transitionMs', (x / 50).round() * 50),
        ),
    ]),
  );
}

/// Photo -> video controls shared by the editor (Media panel) and the Export & Share sheet: motion style, quick duration
/// chips (5 / 8 / 12 / 15 / 30 / 60 s), a - / + stepper and a 3..120 s slider.
class MotionControls extends StatelessWidget {
  const MotionControls({super.key, required this.motion, required this.onChanged, this.enabled = true, this.showStyles = true});
  final MotionSettings motion;
  final ValueChanged<MotionSettings> onChanged;
  final bool enabled, showStyles;

  @override
  Widget build(BuildContext context) {
    final m = motion;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (showStyles)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final st in MotionStyle.values)
            ProPill(key: ValueKey('motion-${st.id}'), dense: true, label: st.label, on: st == m.style, onTap: enabled ? () => onChanged(m.copyWith(style: st)) : null),
        ]),
      if (showStyles) const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final d in motionDurations)
          ProPill(key: ValueKey('motion-dur-$d'), dense: true, label: '${d}s', on: d == m.durationSec, onTap: enabled ? () => onChanged(m.copyWith(durationSec: d)) : null),
      ]),
      const SizedBox(height: 4),
      Row(children: [
        IconButton(key: const ValueKey('motion-minus'), tooltip: 'Shorter', onPressed: enabled && m.durationSec > motionMinSec ? () => onChanged(m.copyWith(durationSec: m.durationSec - 1)) : null, icon: const Icon(Icons.remove_circle_outline)),
        Expanded(
          child: ProSlider(
            label: 'Duration',
            value: m.durationSec.toDouble(),
            min: motionMinSec.toDouble(),
            max: motionMaxSec.toDouble(),
            format: (v) => '${v.round()} s',
            onChanged: (v) { if (enabled) onChanged(m.copyWith(durationSec: v.round())); },
          ),
        ),
        IconButton(key: const ValueKey('motion-plus'), tooltip: 'Longer', onPressed: enabled && m.durationSec < motionMaxSec ? () => onChanged(m.copyWith(durationSec: m.durationSec + 1)) : null, icon: const Icon(Icons.add_circle_outline)),
      ]),
    ]);
  }
}

Widget _motionSection(MotionSettings m, bool Function(String, Object?) put, VoidCallback? onExportReel) => ProSection(
      label: 'Photo to Video · Reel / Short',
      trailing: Text(m.summary, style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        MotionControls(motion: m, onChanged: (n) => put('/motion', n.toJson())),
        const SizedBox(height: 8),
        const Text('Default: 8 s smooth Zoom In & Out (slow cosine breathe, never shows an edge). 30 fps H.264 MP4 with your caption card on top. Optional background music comes from the picker in the export.', style: Pro.caption),
        if (onExportReel != null)
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(key: const ValueKey('export-reel'), onPressed: onExportReel, icon: const Icon(Icons.movie_creation_outlined, size: 18), label: Text('Export as ${m.durationSec}s Video (MP4)')),
          ),
      ]),
    );

// ---------------------------------------------------------------- Colour & lighting
class ColorGradeSection extends StatelessWidget {
  const ColorGradeSection({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;

  void _set(ColorGrade g) {
    if (session.set('/grade', g.toJson())) onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final g = gradeOf(session.document);
    Widget sl(String label, double value, double min, double max, String Function(double) f, ColorGrade Function(double) apply) => ProSlider(
          label: label,
          value: value.clamp(min, max),
          min: min,
          max: max,
          format: f,
          onStart: session.beginGroup,
          onEnd: session.endGroup,
          onChanged: (x) => _set(apply((x * 100).round() / 100)),
        );
    return ProSection(
      label: 'Color & lighting',
      trailing: TextButton(key: const ValueKey('grade-reset'), onPressed: g.isIdentity ? null : () => _set(ColorGrade.fromPreset(GradePreset.none)), child: const Text('Reset')),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in GradePreset.values) ProPill(key: ValueKey('grade-${p.id}'), dense: true, label: p.label, on: g.preset == p.id, onTap: () => _set(ColorGrade.fromPreset(p))),
        ]),
        const SizedBox(height: 6),
        sl('Brightness', g.brightness, -0.5, 0.5, _signed, (x) => g.copyWith(brightness: x)),
        sl('Contrast', g.contrast, 0.5, 1.5, _pct, (x) => g.copyWith(contrast: x)),
        sl('Saturation', g.saturation, 0, 2, _pct, (x) => g.copyWith(saturation: x)),
        sl('Warmth', g.warmth, -0.5, 0.5, _signed, (x) => g.copyWith(warmth: x)),
        sl('Vignette', g.vignette, 0, 1, _pct, (x) => g.copyWith(vignette: x)),
      ]),
    );
  }
}

/// Live-preview grade for the platform video texture (photos are graded by the C++ renderer).
Widget gradedVideo(ColorGrade g, Widget child) => g.colorIsIdentity ? child : ColorFiltered(colorFilter: ColorFilter.matrix(g.matrix()), child: child);

class VignetteOverlay extends StatelessWidget {
  const VignetteOverlay({super.key, required this.grade});
  final ColorGrade grade;
  @override
  Widget build(BuildContext context) => grade.vignette <= 0 ? const SizedBox.shrink() : IgnorePointer(child: CustomPaint(painter: _VignettePainter(grade), size: Size.infinite));
}

class _VignettePainter extends CustomPainter {
  _VignettePainter(this.g);
  final ColorGrade g;
  @override
  void paint(Canvas canvas, Size size) {
    // elliptical radial gradient (unit circle scaled to the frame) sampled from the same smoothstep the exporter uses
    const n = 12;
    final stops = <double>[], colors = <Color>[];
    for (var i = 0; i <= n; i++) {
      final d = i / n; // |d| / sqrt2 in 0..1 at radius sqrt2
      stops.add(d);
      colors.add(Colors.black.withValues(alpha: g.vignetteAt(0.5 + d * 0.5, 0.5 + d * 0.5)));
    }
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 2, size.height / 2);
    final paint = Paint()..shader = ui.Gradient.radial(Offset.zero, math.sqrt2, colors, stops);
    canvas.drawRect(const Rect.fromLTRB(-1, -1, 1, 1), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VignettePainter old) => old.g.vignette != g.vignette;
}

Color _hexColor(String hex) => Color(0xFF000000 | int.parse(normalizeHex(hex).substring(1), radix: 16));

// ---------------------------------------------------------------- Privacy boxes
class PrivacySection extends StatelessWidget {
  const PrivacySection({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;

  void _save(List<PrivacyBox> l) {
    if (session.set('/privacyBoxes', [for (final b in l) b.toJson()])) onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final l = privacyBoxesOf(session.document);
    final timeable = session.document['kind'] != 'caption-card';
    final dur = timingDurationMs(session.document, clip: 'clip');
    return ProSection(
      label: 'Privacy blur',
      trailing: Text('${l.length}/$maxPrivacyBoxes', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Hide faces, plates or private text. Drag a box on the preview to move it; drag its corner to resize.', style: Pro.caption),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(key: const ValueKey('add-blur-box'), onPressed: l.length >= maxPrivacyBoxes ? null : () => _save(addPrivacyBox(l, PrivacyStyle.blur)), icon: const Icon(Icons.blur_on, size: 18), label: const Text('+ Add Blur Box')),
          OutlinedButton.icon(key: const ValueKey('add-pixelate-box'), onPressed: l.length >= maxPrivacyBoxes ? null : () => _save(addPrivacyBox(l, PrivacyStyle.pixelate)), icon: const Icon(Icons.grid_on, size: 18), label: const Text('+ Add Pixelate Box')),
          OutlinedButton.icon(key: const ValueKey('add-solid-box'), onPressed: l.length >= maxPrivacyBoxes ? null : () => _save(addPrivacyBox(l, PrivacyStyle.solid)), icon: const Icon(Icons.rectangle, size: 18), label: const Text('+ Add Solid Bar')),
        ]),
        for (var i = 0; i < l.length; i++)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Text('Box ${i + 1}', style: Pro.mono.copyWith(fontSize: 12)),
                const SizedBox(width: 10),
                for (final st in PrivacyStyle.values) ...[
                  ProPill(dense: true, label: st.label, on: l[i].style == st, onTap: () => _save(replacePrivacyBox(l, l[i].copyWith(style: st)))),
                  const SizedBox(width: 6),
                ],
                const Spacer(),
                IconButton(key: ValueKey('delete-box-$i'), tooltip: 'Delete', onPressed: () => _save(removePrivacyBox(l, l[i].id)), icon: const Icon(Icons.delete_outline_rounded, size: 20)),
              ]),
              if (l[i].style == PrivacyStyle.solid)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('Bar colour', style: Pro.caption),
                    for (final c in redactionSwatches)
                      GestureDetector(
                        key: ValueKey('redaction-color-$i-$c'),
                        onTap: () => _save(replacePrivacyBox(l, l[i].copyWith(color: c))),
                        child: Container(width: 28, height: 28, decoration: BoxDecoration(color: _hexColor(c), shape: BoxShape.circle,
                            border: Border.all(color: l[i].color == c ? Pro.accent : Pro.text3, width: l[i].color == c ? 3 : 1))),
                      ),
                    SizedBox(
                      width: 96,
                      child: TextFormField(
                        key: ValueKey('redaction-hex-$i-${l[i].color}'),
                        initialValue: l[i].color,
                        maxLength: 7,
                        decoration: const InputDecoration(isDense: true, counterText: '', labelText: 'Hex'),
                        onFieldSubmitted: (t) { final h = normalizeHex(t.trim().startsWith('#') ? t.trim() : '#${t.trim()}', ''); if (h.isNotEmpty) _save(replacePrivacyBox(l, l[i].copyWith(color: h))); },
                      ),
                    ),
                  ]),
                ),
              if (l[i].style != PrivacyStyle.solid)
              ProSlider(
                label: 'Strength',
                value: l[i].strength,
                min: 0.2,
                max: 1,
                format: _pct,
                onStart: session.beginGroup,
                onEnd: session.endGroup,
                onChanged: (x) => _save(replacePrivacyBox(l, l[i].copyWith(strength: (x * 100).round() / 100))),
              ),
              if (timeable)
                TimingControls(
                  idPrefix: 'box-timing-$i',
                  window: TimeWindow(l[i].startMs, l[i].endMs),
                  durationMs: VideoClock.durationMs?.call() ?? dur,
                  playheadMs: session.document['kind'] == 'video' ? VideoClock.timelineMs : null,
                  onStart: session.beginGroup,
                  onEnd: session.endGroup,
                  onChanged: (w) => _save(replacePrivacyBox(l, l[i].copyWith(startMs: w.normalized().startMs, endMs: w.normalized().endMs))),
                ),
            ]),
          ),
      ]),
    );
  }
}

/// On-canvas privacy boxes: for video a live frosted blur / mosaic over the playing clip (photos are blurred by the C++
/// renderer underneath), plus drag-to-move and a corner handle to resize. Outlines are editor-only.
class PrivacyBoxesOverlay extends StatefulWidget {
  const PrivacyBoxesOverlay({super.key, required this.session, required this.onChanged, required this.isVideo, this.timelineMs});
  final EditorSession session;
  final VoidCallback onChanged;
  final bool isVideo;
  /// v2.2.2: playhead (edit-timeline ms); a timed box outside its window shows only a dim dashed-style outline.
  final int? timelineMs;
  @override
  State<PrivacyBoxesOverlay> createState() => _PrivacyBoxesOverlayState();
}

class _PrivacyBoxesOverlayState extends State<PrivacyBoxesOverlay> {
  List<PrivacyBox>? _live; // boxes while a finger is down (written to the document on release)

  void _commit() {
    final l = _live;
    _live = null;
    if (l != null && widget.session.set('/privacyBoxes', [for (final b in l) b.toJson()])) widget.onChanged();
    setState(() {});
  }

  void _edit(List<PrivacyBox> boxes, String id, PrivacyBox Function(PrivacyBox) f) => setState(() {
        final list = _live ?? boxes;
        _live = replacePrivacyBox(list, f(list.firstWhere((x) => x.id == id)));
      });

  @override
  Widget build(BuildContext context) {
    final boxes = _live ?? privacyBoxesOf(widget.session.document);
    if (boxes.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      return Stack(children: [
        for (final b in boxes)
          Positioned(
            left: b.x * w,
            top: b.y * h,
            width: b.w * w,
            height: b.h * h,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => _live = List.of(boxes),
              onPanUpdate: (d) => _edit(boxes, b.id, (x) => x.moved(d.delta.dx / w, d.delta.dy / h)),
              onPanEnd: (_) => _commit(),
              child: Stack(fit: StackFit.expand, children: [
                if (widget.isVideo && b.style == PrivacyStyle.solid && (widget.timelineMs == null || b.isActiveAt(widget.timelineMs!)))
                  ColoredBox(key: ValueKey('solid-bar-${b.id}'), color: _hexColor(b.color))
                else if (widget.isVideo && (widget.timelineMs == null || b.isActiveAt(widget.timelineMs!)))
                  ClipRect(
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(
                        sigmaX: b.style == PrivacyStyle.pixelate ? b.cellPx(w, h) * 0.6 : b.blurPx(w, h) * 0.5,
                        sigmaY: b.style == PrivacyStyle.pixelate ? b.cellPx(w, h) * 0.6 : b.blurPx(w, h) * 0.5,
                        tileMode: TileMode.clamp,
                      ),
                      child: b.style == PrivacyStyle.pixelate ? CustomPaint(painter: _MosaicGrid(b.cellPx(w, h).toDouble())) : const SizedBox.expand(),
                    ),
                  ),
                IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: Colors.white.withValues(alpha: widget.timelineMs != null && !b.isActiveAt(widget.timelineMs!) ? 0.3 : 0.8), width: 1)))),
                Positioned(
                  right: 0,
                  bottom: 0,
                  width: 26,
                  height: 26,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (_) => _live = List.of(boxes),
                    onPanUpdate: (d) => _edit(boxes, b.id, (x) => x.resized(d.delta.dx / w, d.delta.dy / h)),
                    onPanEnd: (_) => _commit(),
                    child: const Align(alignment: Alignment.bottomRight, child: Icon(Icons.open_in_full_rounded, size: 16, color: Colors.white)),
                  ),
                ),
              ]),
            ),
          ),
      ]);
    });
  }
}

class _MosaicGrid extends CustomPainter {
  _MosaicGrid(this.cell);
  final double cell;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x22000000)
      ..strokeWidth = 1;
    for (var x = cell; x < size.width; x += cell) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
    for (var y = cell; y < size.height; y += cell) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_MosaicGrid old) => old.cell != cell;
}

// ---------------------------------------------------------------- Freeze frames
class FreezeListSection extends StatelessWidget {
  const FreezeListSection({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;

  List<FreezeFrame> get _list => freezeFramesOf((session.document['video'] as Map?)?.cast<String, dynamic>());

  void _save(List<FreezeFrame> l) {
    if (session.set('/video/freezeFrames', [for (final f in l) f.toJson()])) onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final l = _list;
    return ProSection(
      label: 'Freeze frames',
      trailing: Text('${l.length}', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Tap "Freeze frame" under the timeline to hold the picture at the playhead (clip sound pauses, music keeps playing).', style: Pro.caption),
        for (final f in l)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Text('At ${(f.atMs / 1000).toStringAsFixed(1)} s', style: Pro.mono.copyWith(fontSize: 12)),
                const Spacer(),
                IconButton(key: ValueKey('delete-freeze-${f.id}'), tooltip: 'Delete', onPressed: () => _save(removeFreeze(_list, f.id)), icon: const Icon(Icons.delete_outline_rounded, size: 20)),
              ]),
              ProSlider(
                label: 'Hold',
                value: f.durationMs.toDouble(),
                min: freezeMsMin.toDouble(),
                max: freezeMsMax.toDouble(),
                format: (x) => '${(x / 1000).toStringAsFixed(1)} s',
                onStart: session.beginGroup,
                onEnd: session.endGroup,
                onChanged: (x) => _save(updateFreeze(_list, f.copyWith(durationMs: (x / 100).round() * 100))),
              ),
              TextFormField(
                key: ValueKey('callout-${f.id}'),
                initialValue: f.callout,
                maxLength: maxCallout,
                decoration: const InputDecoration(labelText: 'Callout (optional, e.g. LOOK CLOSELY)', counterText: ''),
                onChanged: (t) => _save(updateFreeze(_list, f.copyWith(callout: t))),
              ),
            ]),
          ),
      ]),
    );
  }
}

/// Callout badge shown on the preview while the playhead sits on a freeze point.
class FreezeCalloutOverlay extends StatelessWidget {
  const FreezeCalloutOverlay({super.key, required this.video, required this.timelineMs});
  final Map<String, dynamic> video;
  final int timelineMs;
  @override
  Widget build(BuildContext context) {
    final hit = freezeFramesOf(video).where((f) => (f.atMs - timelineMs).abs() <= 120).firstOrNull;
    if (hit == null) return const SizedBox.shrink();
    final label = hit.callout.isEmpty ? 'FREEZE ${(hit.durationMs / 1000).toStringAsFixed(1)} s' : hit.callout.toUpperCase();
    return IgnorePointer(
      child: Align(
        alignment: const Alignment(0, -0.62),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(color: const Color(0xFFD92D20), borderRadius: BorderRadius.circular(6)),
          child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: 1)),
        ),
      ),
    );
  }
}
