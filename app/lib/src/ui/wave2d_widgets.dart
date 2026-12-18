import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../phase3.dart';
import '../wave2d.dart';
import 'pro_widgets.dart';
import 'theme.dart';
import 'voiceover_track.dart';

/// Native voiceover recorder (VoiceoverRecorder.kt) + preview levels (C++ waveform analyzer via AudioDsp.kt).
class VoiceoverService {
  static const _ch = MethodChannel('chameleon/voiceover');
  static const _levels = EventChannel('chameleon/voiceover/levels');
  static Stream<(double, int)> levels() => _levels.receiveBroadcastStream().map((e) {
        final m = (e as Map).cast<String, dynamic>();
        return (((m['level'] as num?) ?? 0).toDouble(), ((m['ms'] as num?) ?? 0).toInt());
      });
  /// Asks for RECORD_AUDIO only now (when Record Voiceover is tapped).
  static Future<bool> requestPermission() async => (await _ch.invokeMethod<bool>('requestPermission')) ?? false;
  static Future<String?> start() => _ch.invokeMethod<String>('start');
  static Future<Map<String, dynamic>?> stop() async => (await _ch.invokeMethod<Map>('stop'))?.cast<String, dynamic>();
  static Future<void> cancel() => _ch.invokeMethod('cancel');
  static Future<void> delete(String path) => _ch.invokeMethod('delete', {'path': path});
  static Future<void> preview(String path) => _ch.invokeMethod('preview', {'path': path});
  static Future<void> stopPreview() => _ch.invokeMethod('stopPreview');
  /// Keep every recorded take in sync with the editor playhead (preview playback + scrub).
  static Future<void> syncPreview({
    required List<Map<String, Object?>> clips,
    required int timelineMs,
    required bool playing,
    required double speed,
    required bool muted,
  }) =>
      _ch.invokeMethod('syncPreview', {'clips': clips, 'timelineMs': timelineMs, 'playing': playing, 'speed': speed, 'muted': muted});
  static Future<void> stopSync() => _ch.invokeMethod('stopSync');
  static Future<Float32List?> envelope(List<Map<String, Object?>> segments, {int fps = waveformPreviewFps}) =>
      _ch.invokeMethod<Float32List>('waveformEnvelope', {'segments': segments, 'fps': fps});
}

Map<String, dynamic> _video(EditorSession s) => (s.document['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};

void applyVoiceoverTrack(EditorSession s, VoiceoverTrack track) {
  track.toPatch().forEach((k, v) => s.set('/video/$k', v));
  s.set('/video/originalVolume', track.originalVolume);
  s.set('/video/voiceoverVolume', track.volume);
}

/// Audio sections added by Phase D (video): auto-duck, voiceover, cleanup. [onRecord] opens the recorder.
List<Widget> wave2dAudioSections(
  BuildContext context,
  EditorSession s,
  VoidCallback changed,
  VoidCallback rebuild, {
  VoidCallback? onRecord,
  VoidCallback? onStopRecord,
  bool recording = false,
  int recordingMs = 0,
  List<double> recordingLevels = const [],
  String? selectedId,
  VoidCallback? onKeep,
}) {
  final v = _video(s);
  final duck = AutoDuck.of(v);
  final track = VoiceoverTrack.of(v);
  final selected = track.byId(selectedId) ?? (track.clips.length == 1 ? track.clips.first : null);
  final speed = snapSpeed(v['playbackSpeed']);
  final hasMusic = (v['bgAudioPath'] as String?)?.isNotEmpty == true;
  void put(String p, Object? x) {
    if (s.set(p, x)) changed();
    rebuild();
  }

  void write(VoiceoverTrack next) {
    s.beginGroup();
    applyVoiceoverTrack(s, next);
    s.endGroup();
    changed();
    rebuild();
  }

  return [
    VoiceoverRecordBar(
      recording: recording,
      elapsedMs: recordingMs,
      levels: recordingLevels,
      hasClips: track.hasTrack,
      onRecord: onRecord ?? () {},
      onStop: onStopRecord ?? () {},
    ),
    ProSection(
      label: 'Background music · Auto-duck',
      trailing: Text(duck.enabled ? '${duck.level.db} dB' : 'Off', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProToggle(
          key: const ValueKey('auto-duck'),
          label: 'Auto-duck music',
          subtitle: hasMusic ? 'Dips the music while someone speaks, then brings it back in the pauses.' : 'Pick a background track above to use it.',
          value: duck.enabled,
          onChanged: (b) => put('/video/autoDuck', b),
        ),
        if (duck.enabled)
          Wrap(spacing: 8, children: [
            for (final l in DuckLevel.values) ProPill(key: ValueKey('duck-${l.db}'), dense: true, label: '${l.label} ${l.db} dB', on: l == duck.level, onTap: () => put('/video/duckDb', l.db)),
          ]),
      ]),
    ),
    ProSection(
      label: 'Voiceover',
      trailing: Text(track.hasTrack ? '${track.clips.length} take${track.clips.length == 1 ? '' : 's'}' : 'None', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (selected != null) ...[
          Text('Selected · ${clock(selected.startMs / 1000)} · ${clock(selected.playDurationMs / 1000)}', key: const ValueKey('vo-selected-label'), style: Pro.caption),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('delete-voiceover'),
                onPressed: () {
                  write(track.removing(selected.id));
                  VoiceoverService.delete(selected.path).catchError((Object _) {});
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Delete'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                key: const ValueKey('keep-voiceover'),
                onPressed: onKeep,
                child: const Text('Keep'),
              ),
            ),
          ]),
          ProSlider(
            label: 'Voiceover volume',
            value: selected.volume * 100,
            min: 0,
            max: 200,
            format: (x) => '${x.round()}%',
            onStart: s.beginGroup,
            onEnd: s.endGroup,
            onChanged: (x) {
              applyVoiceoverTrack(s, track.replacing(selected.copyWith(volume: (x / 5).round() * 5 / 100)));
              changed();
              rebuild();
            },
          ),
          Text('Drag the pill on the Audio track to move it. Drag the ends to trim.', style: Pro.caption),
        ] else
          const Padding(padding: EdgeInsets.only(bottom: 6), child: Text('Tap Record, speak over the video, then Stop. The take lands on the Audio track under the filmstrip.', style: Pro.caption)),
        ProSlider(
          label: 'Original clip under voiceover',
          value: track.originalVolume * 100,
          min: 0,
          max: 100,
          format: (x) => '${x.round()}%',
          onStart: s.beginGroup,
          onEnd: s.endGroup,
          onChanged: (x) => put('/video/originalVolume', (x / 5).round() * 5 / 100),
        ),
        if (track.hasTrack)
          Text(
            selected == null
                ? 'Tap a take on the Audio track to delete, trim or change its volume.'
                : 'Plays from ${clock(selected.startMs / 1000)} to ${clock(selected.endTimelineMs(speed) / 1000)} of the edit.',
            style: Pro.caption,
          ),
      ]),
    ),
    ProSection(
      label: 'Audio cleanup',
      trailing: Text(audioCleanupOf(v) ? '-16 LUFS' : 'Off', style: Pro.mono.copyWith(fontSize: 11)),
      child: ProToggle(
        key: const ValueKey('audio-cleanup'),
        label: 'Clean & normalize audio',
        subtitle: 'Removes rumble (80 Hz) and room hiss, then sets broadcast loudness with a -1 dBFS limiter. Clip speech + voiceover.',
        value: audioCleanupOf(v),
        onChanged: (b) => put('/video/audioCleanup', b),
      ),
    ),
  ];
}

/// Waveform overlay controls (video + photo reels).
Widget waveformSection(EditorSession s, VoidCallback changed, VoidCallback rebuild, {required bool isVideo}) {
  final w = waveformOf(s.document);
  void put(WaveformSettings n) {
    if (s.set('/waveform', n.toJson())) changed();
    rebuild();
  }

  return ProSection(
    label: 'Audio waveform',
    trailing: Text(w.enabled ? w.style.label : 'Off', style: Pro.mono.copyWith(fontSize: 11)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ProToggle(
        key: const ValueKey('waveform-toggle'),
        label: 'Animated soundwave',
        subtitle: isVideo ? 'Bars follow the mixed audio in the MP4.' : 'Bars follow the music in the Reel export.',
        value: w.enabled,
        onChanged: (b) => put(w.copyWith(enabled: b)),
      ),
      if (w.enabled) ...[
        Wrap(spacing: 8, children: [for (final st in WaveformStyle.values) ProPill(key: ValueKey('waveform-${st.id}'), dense: true, label: st.label, on: st == w.style, onTap: () => put(w.copyWith(style: st)))]),
        const SizedBox(height: 8),
        Wrap(spacing: 10, children: [
          for (final c in waveformColors)
            GestureDetector(
              onTap: () => put(w.copyWith(color: c)),
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(color: Color(0xFF000000 | int.parse(c.substring(1), radix: 16)), shape: BoxShape.circle, border: Border.all(color: c == w.color ? Pro.accent : Pro.line, width: c == w.color ? 3 : 1)),
              ),
            ),
        ]),
        ProSlider(label: 'Position', value: w.yPos * 100, min: 10, max: 90, format: (x) => '${x.round()}%', onStart: s.beginGroup, onEnd: s.endGroup, onChanged: (x) => put(w.copyWith(yPos: x.round() / 100))),
        ProSlider(label: 'Height', value: w.height * 100, min: 4, max: 16, format: (x) => '${x.round()}%', onStart: s.beginGroup, onEnd: s.endGroup, onChanged: (x) => put(w.copyWith(height: x.round() / 100))),
      ],
    ]),
  );
}

/// Live preview of the waveform overlay (same geometry as the exporter).
class WaveformOverlay extends StatelessWidget {
  const WaveformOverlay({super.key, required this.settings, required this.levels});
  final WaveformSettings settings;
  final List<double> levels;
  @override
  Widget build(BuildContext context) => settings.enabled ? IgnorePointer(child: CustomPaint(painter: WaveformPainter(settings, levels), size: Size.infinite)) : const SizedBox.shrink();
}

class WaveformPainter extends CustomPainter {
  WaveformPainter(this.s, this.levels);
  final WaveformSettings s;
  final List<double> levels;
  @override
  void paint(Canvas canvas, Size size) {
    final pill = waveformPill(size, s, bars: levels.length);
    if (pill != null) canvas.drawRRect(RRect.fromRectAndRadius(pill, Radius.circular(pill.height / 2)), Paint()..color = const Color(0x73000000));
    final p = Paint()..color = Color(s.argb);
    for (final r in waveformBarRects(size, s, levels)) {
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.width / 2)), p);
    }
  }

  @override
  bool shouldRepaint(covariant WaveformPainter oldDelegate) => oldDelegate.s != s || oldDelegate.levels != levels;
}

/// Countdown -> record (live scrolling waveform + timer) -> Stop. Returns {path, durationMs} or null.
Future<Map<String, dynamic>?> showVoiceoverRecorder(BuildContext context, {required Future<void> Function() onStart, required Future<void> Function() onStop}) =>
    showDialog<Map<String, dynamic>>(context: context, barrierDismissible: false, builder: (_) => _RecorderDialog(onStart: onStart, onStop: onStop));

class _RecorderDialog extends StatefulWidget {
  const _RecorderDialog({required this.onStart, required this.onStop});
  final Future<void> Function() onStart, onStop;
  @override
  State<_RecorderDialog> createState() => _RecorderDialogState();
}

class _RecorderDialogState extends State<_RecorderDialog> {
  int _count = 3;
  bool _recording = false;
  int _ms = 0;
  final _levels = <double>[];
  StreamSubscription<(double, int)>? _sub;
  Timer? _t;
  String? _error;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (!mounted) return;
      if (_count > 1) {
        setState(() => _count--);
        return;
      }
      t.cancel();
      try {
        _sub = VoiceoverService.levels().listen((e) {
          if (!mounted) return;
          setState(() {
            _levels.add(e.$1);
            if (_levels.length > 80) _levels.removeAt(0);
            _ms = e.$2;
          });
        });
        await VoiceoverService.start();
        await widget.onStart();
        if (mounted) setState(() => _recording = true);
      } on Object catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _stop() async {
    final r = await VoiceoverService.stop();
    await widget.onStop();
    if (mounted) Navigator.pop(context, r);
  }

  Future<void> _cancel() async {
    _t?.cancel();
    await VoiceoverService.cancel().catchError((Object _) {});
    if (_recording) await widget.onStop();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(_recording ? 'Recording voiceover' : 'Get ready'),
        content: SizedBox(
          width: 280,
          height: 120,
          child: _error != null
              ? Text('Could not record: $_error')
              : !_recording
                  ? Center(child: Text('$_count', key: const ValueKey('vo-countdown'), style: const TextStyle(fontSize: 56, fontWeight: FontWeight.w800)))
                  : Column(children: [
                      Text(clock(_ms / 1000), style: Pro.mono.copyWith(fontSize: 18, color: Pro.accent)),
                      const SizedBox(height: 10),
                      Expanded(child: CustomPaint(painter: _LivePainter(List.of(_levels)), size: Size.infinite)),
                    ]),
        ),
        actions: [
          TextButton(onPressed: _cancel, child: const Text('Cancel')),
          if (_recording) FilledButton.icon(key: const ValueKey('vo-stop'), onPressed: _stop, icon: const Icon(Icons.stop_rounded), label: const Text('Stop')),
        ],
      );
}

class _LivePainter extends CustomPainter {
  _LivePainter(this.levels);
  final List<double> levels;
  @override
  void paint(Canvas canvas, Size size) {
    const n = 80;
    final slot = size.width / n;
    final p = Paint()..color = Pro.accent;
    for (var i = 0; i < levels.length; i++) {
      final x = size.width - (levels.length - i) * slot;
      final h = math.max(2.0, levels[i] * size.height);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x + slot / 2, size.height / 2), width: slot * 0.6, height: h), const Radius.circular(2)), p);
    }
  }

  @override
  bool shouldRepaint(covariant _LivePainter oldDelegate) => true;
}
