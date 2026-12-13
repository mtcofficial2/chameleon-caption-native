import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../phase3.dart';
import '../wave3c.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// v2.2.2 Wave 3C editor UI: timing controls (stickers / privacy boxes), clip volume, silence removal, extract audio.

/// Compact "Timing" toggle with Start / End sliders and Set-from-playhead buttons.
class TimingControls extends StatelessWidget {
  const TimingControls({super.key, required this.window, required this.durationMs, required this.onChanged, this.playheadMs, this.onStart, this.onEnd, this.idPrefix = 'timing'});
  final TimeWindow window;
  final int durationMs;
  final ValueChanged<TimeWindow> onChanged;
  final int Function()? playheadMs;
  final VoidCallback? onStart, onEnd;
  final String idPrefix;

  @override
  Widget build(BuildContext context) {
    final dur = durationMs < 200 ? 200 : durationMs;
    final a = (window.startMs ?? 0).clamp(0, dur), b = (window.endMs ?? dur).clamp(0, dur);
    String fmt(double ms) => clock(ms / 1000, tenths: true);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SwitchListTile(
        key: ValueKey('$idPrefix-toggle'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('Timing'),
        subtitle: Text(window.timed ? 'Visible ${window.label((s) => clock(s, tenths: true))}' : 'Visible for the whole video', style: Pro.caption),
        value: window.timed,
        onChanged: (on) {
          if (!on) return onChanged(const TimeWindow());
          final p = (playheadMs?.call() ?? 0).clamp(0, dur);
          final start = p >= dur - TimeWindow.minWindowMs ? 0 : p;
          onChanged(TimeWindow(start, (start + 3000).clamp(start + TimeWindow.minWindowMs, dur)));
        },
      ),
      if (window.timed) ...[
        ProSlider(key: ValueKey('$idPrefix-start'), label: 'Start', value: a.toDouble(), min: 0, max: dur.toDouble(), format: fmt, onStart: onStart, onEnd: onEnd,
            onChanged: (v) => onChanged(TimeWindow(v.round(), b > v.round() + TimeWindow.minWindowMs ? b : (v.round() + TimeWindow.minWindowMs).clamp(0, dur)))),
        ProSlider(key: ValueKey('$idPrefix-end'), label: 'End', value: b.toDouble(), min: 0, max: dur.toDouble(), format: fmt, onStart: onStart, onEnd: onEnd,
            onChanged: (v) => onChanged(TimeWindow(a < v.round() - TimeWindow.minWindowMs ? a : (v.round() - TimeWindow.minWindowMs).clamp(0, dur), v.round()))),
        if (playheadMs != null)
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(key: ValueKey('$idPrefix-set-start'), onPressed: () {
              final p = playheadMs!().clamp(0, dur);
              onChanged(TimeWindow(p, b > p + TimeWindow.minWindowMs ? b : (p + 3000).clamp(p, dur)));
            }, icon: const Icon(Icons.first_page_rounded, size: 18), label: const Text('Start = playhead')),
            OutlinedButton.icon(key: ValueKey('$idPrefix-set-end'), onPressed: () {
              final p = playheadMs!().clamp(0, dur);
              onChanged(TimeWindow(a < p - TimeWindow.minWindowMs ? a : 0, p));
            }, icon: const Icon(Icons.last_page_rounded, size: 18), label: const Text('End = playhead')),
          ]),
      ],
    ]);
  }
}

/// Clip volume sheet body: one slider + mute per clip of the multi-clip edit.
class ClipVolumePanel extends StatefulWidget {
  const ClipVolumePanel({super.key, required this.segments, required this.onChanged, this.selected = 0, this.onStart, this.onEnd});
  final List<VideoSegment> segments;
  final ValueChanged<List<VideoSegment>> onChanged;
  final int selected;
  final VoidCallback? onStart, onEnd;
  @override
  State<ClipVolumePanel> createState() => _ClipVolumePanelState();
}

class _ClipVolumePanelState extends State<ClipVolumePanel> {
  late List<VideoSegment> _l = widget.segments;
  void _set(int i, double v) {
    setState(() => _l = setSegmentVolume(_l, i, v));
    widget.onChanged(_l);
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Clip volume', style: Pro.title),
        const SizedBox(height: 4),
        const Text('Each clip\'s sound level in the export (0–200%), on top of the overall clip volume.', style: Pro.caption),
        for (var i = 0; i < _l.length; i++)
          Row(children: [
            Expanded(
              child: ProSlider(
                key: ValueKey('clip-volume-$i'),
                label: 'Clip ${i + 1} · ${clock(_l[i].lengthMs / 1000)}${i == widget.selected ? ' (selected)' : ''}',
                value: _l[i].volume,
                min: clipVolumeMin,
                max: clipVolumeMax,
                format: volumeLabel,
                onStart: widget.onStart,
                onEnd: widget.onEnd,
                onChanged: (v) => _set(i, (v * 20).round() / 20),
              ),
            ),
            IconButton(
              key: ValueKey('clip-mute-$i'),
              tooltip: _l[i].volume <= 0 ? 'Unmute' : 'Mute',
              onPressed: () { HapticFeedback.selectionClick(); _set(i, _l[i].volume <= 0 ? 1.0 : 0.0); },
              icon: Icon(_l[i].volume <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded),
            ),
          ]),
      ]);
}

/// "Detect silences" panel: threshold / min pause / padding over a decoded envelope, live preview count and Apply.
class SilencePanel extends StatefulWidget {
  const SilencePanel({super.key, required this.segments, required this.analyze, required this.onApply});
  final List<VideoSegment> segments;
  /// Returns one RMS dBFS envelope (20 ms windows) per segment (SilenceDetector.kt on Android).
  final Future<List<List<double>>> Function(List<VideoSegment> segments) analyze;
  final void Function(JumpCutPlan plan) onApply;
  @override
  State<SilencePanel> createState() => _SilencePanelState();
}

class _SilencePanelState extends State<SilencePanel> {
  SilenceSettings _s = const SilenceSettings();
  List<List<double>>? _levels;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.analyze(widget.segments).then((l) { if (mounted) setState(() => _levels = l); }, onError: (Object e) { if (mounted) setState(() => _error = '$e'); });
  }

  @override
  Widget build(BuildContext context) {
    final lv = _levels;
    final plan = lv == null ? null : planJumpCuts(widget.segments, lv, _s);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Detect silences', style: Pro.title),
      const SizedBox(height: 4),
      const Text('Cuts dead air between words. Analysed on this phone; nothing is uploaded.', style: Pro.caption),
      ProSlider(key: const ValueKey('silence-threshold'), label: 'Threshold', value: _s.thresholdDb, min: -60, max: -15, format: (v) => '${v.round()} dB',
          onChanged: (v) => setState(() => _s = _s.copyWith(thresholdDb: v.roundToDouble()))),
      ProSlider(key: const ValueKey('silence-min-pause'), label: 'Min pause length', value: _s.minPauseMs.toDouble(), min: 200, max: 2000, format: (v) => '${(v / 1000).toStringAsFixed(1)}s',
          onChanged: (v) => setState(() => _s = _s.copyWith(minPauseMs: (v / 50).round() * 50))),
      ProSlider(key: const ValueKey('silence-padding'), label: 'Speech padding', value: _s.paddingMs.toDouble(), min: 0, max: 300, format: (v) => '${v.round()} ms',
          onChanged: (v) => setState(() => _s = _s.copyWith(paddingMs: (v / 10).round() * 10))),
      const SizedBox(height: 10),
      if (_error != null)
        Text('Could not analyse the audio: $_error', style: Pro.caption.copyWith(color: Pro.red))
      else if (plan == null)
        const Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Listening for pauses…', style: Pro.caption)])
      else
        Text(plan.summary(), key: const ValueKey('silence-summary'), style: Pro.body),
      const SizedBox(height: 10),
      FilledButton.icon(
        key: const ValueKey('apply-jump-cuts'),
        onPressed: plan == null || !plan.changes ? null : () => widget.onApply(plan),
        icon: const Icon(Icons.content_cut_rounded, size: 18),
        label: const Text('Apply jump-cuts'),
      ),
    ]);
  }
}

/// Export & Share: Extract Audio (M4A / WAV) for video projects.
class ExtractAudioSection extends StatefulWidget {
  const ExtractAudioSection({super.key, required this.onExtract, this.busy = false});
  final Future<void> Function(AudioFormat format) onExtract;
  final bool busy;
  @override
  State<ExtractAudioSection> createState() => _ExtractAudioSectionState();
}

class _ExtractAudioSectionState extends State<ExtractAudioSection> {
  AudioFormat _f = AudioFormat.m4a;
  @override
  Widget build(BuildContext context) => ProSection(
        label: 'Extract Audio',
        trailing: Text(_f.label, style: Pro.mono.copyWith(fontSize: 11)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, children: [
            for (final f in AudioFormat.values)
              ProPill(key: ValueKey('audio-format-${f.id}'), label: f.label, on: f == _f, onTap: widget.busy ? null : () => setState(() => _f = f)),
          ]),
          const SizedBox(height: 6),
          Text('${_f.subtitle}. Keeps your trims, clips, per-clip volume, speed, music, voiceover and fades.', style: Pro.caption),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('extract-audio'),
              onPressed: widget.busy ? null : () => widget.onExtract(_f),
              icon: const Icon(Icons.graphic_eq_rounded, size: 18),
              label: Text('Extract Audio (${_f.id.toUpperCase()})'),
            ),
          ),
        ]),
      );
}
