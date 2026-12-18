import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../wave2d.dart';
import 'editor_chrome.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Mini amplitude bars for a recorded take. Falls back to a gentle idle shape when [peaks] is empty.
List<double> voiceoverBars(List<double>? peaks, {int bars = 18}) {
  if (peaks != null && peaks.isNotEmpty) {
    if (peaks.length == bars) return [for (final p in peaks) p.clamp(0.08, 1.0)];
    return [
      for (var i = 0; i < bars; i++) peaks[(i * peaks.length / bars).floor().clamp(0, peaks.length - 1)].clamp(0.08, 1.0),
    ];
  }
  return [for (var i = 0; i < bars; i++) 0.28 + 0.22 * math.sin(i * 0.7)];
}

/// Peak envelope of a 16-bit PCM WAV (the in-app recorder writes 44.1 kHz mono).
List<double> wavPeaks(Uint8List bytes, {int bars = 24}) {
  if (bytes.length < 44) return const [];
  final data = ByteData.sublistView(bytes);
  var offset = 12;
  var bits = 16, channels = 1, dataOff = 44, dataBytes = bytes.length - 44;
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    if (id == 'fmt ' && offset + 16 <= bytes.length) {
      channels = data.getUint16(offset + 10, Endian.little).clamp(1, 8);
      bits = data.getUint16(offset + 22, Endian.little);
    } else if (id == 'data') {
      dataOff = offset + 8;
      dataBytes = size.clamp(0, bytes.length - dataOff);
      break;
    }
    offset += 8 + size + (size.isOdd ? 1 : 0);
  }
  if (bits != 16 || dataBytes < 2) return const [];
  final frames = dataBytes ~/ (2 * channels);
  if (frames <= 0) return const [];
  final out = List<double>.filled(bars, 0);
  final per = math.max(1, frames ~/ bars);
  for (var b = 0; b < bars; b++) {
    var peak = 0.0;
    final start = b * per;
    final end = math.min(frames, start + per);
    for (var f = start; f < end; f++) {
      final s = data.getInt16(dataOff + f * channels * 2, Endian.little).abs() / 32768.0;
      if (s > peak) peak = s;
    }
    out[b] = peak;
  }
  return out;
}

/// Dedicated voiceover lane under the filmstrip, CapCut / InShot / Edits style.
class EditorVoiceoverTrack extends StatelessWidget {
  const EditorVoiceoverTrack({
    super.key,
    required this.duration,
    required this.clips,
    required this.speed,
    required this.multi,
    required this.trimStart,
    required this.segIndex,
    required this.segs,
    required this.selectedId,
    required this.onSelect,
    required this.onMove,
    required this.onTrimStart,
    required this.onTrimEnd,
    this.peaks = const {},
    this.recordingStartMs,
    this.recordingMs = 0,
    this.recordingLevels = const [],
  });

  final double duration, speed, trimStart;
  final List<VoiceoverClip> clips;
  final bool multi;
  final int segIndex;
  final List<({int startMs, int endMs})> segs;
  final String? selectedId;
  final ValueChanged<String?> onSelect;
  final void Function(VoiceoverClip clip, int startMs) onMove;
  final void Function(VoiceoverClip clip, int startMs) onTrimStart;
  final void Function(VoiceoverClip clip, int endMs) onTrimEnd;
  final Map<String, List<double>> peaks;
  final int? recordingStartMs;
  final int recordingMs;
  final List<double> recordingLevels;

  static const handle = 14.0;
  static const height = 36.0;

  double _x(double t, double w) => handle + (duration <= 0 ? 0 : (t / duration).clamp(0.0, 1.0)) * (w - handle * 2);
  double _t(double x, double w) => ((x - handle) / (w - handle * 2)).clamp(0.0, 1.0) * duration;

  ({double start, double end})? _range(VoiceoverClip clip) => voiceoverFilmstripRange(
        clip: clip,
        speed: speed,
        multi: multi,
        trimStart: trimStart,
        segIndex: segIndex,
        segs: segs,
      );

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('voiceover-track'),
      height: height,
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            final hit = _hit(d.localPosition.dx, w);
            onSelect(hit?.id);
          },
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: 0,
              top: 10,
              width: 52,
              child: Text('Audio', style: TextStyle(fontFamily: Pro.font, fontSize: 10, fontWeight: FontWeight.w700, color: Pro.text3, letterSpacing: 0.2)),
            ),
            Positioned(
              left: handle,
              right: handle,
              top: 4,
              bottom: 4,
              child: DecoratedBox(decoration: BoxDecoration(color: Cinema.elevated, borderRadius: BorderRadius.circular(6))),
            ),
            if (clips.isEmpty && recordingStartMs == null)
              Positioned(
                left: handle + 8,
                right: handle + 8,
                top: 0,
                bottom: 0,
                child: const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Record a voiceover in Audio', style: TextStyle(fontFamily: Pro.font, fontSize: 10, color: Pro.text3)),
                ),
              ),
            for (final clip in clips)
              if (_range(clip) case final r?)
                _pill(clip, r, w, selected: clip.id == selectedId),
            if (recordingStartMs != null) _recordingPill(w),
          ]),
        );
      }),
    );
  }

  VoiceoverClip? _hit(double x, double w) {
    for (final clip in clips.reversed) {
      final r = _range(clip);
      if (r == null) continue;
      if (x >= _x(r.start, w) - 4 && x <= _x(r.end, w) + 4) return clip;
    }
    return null;
  }

  Widget _pill(VoiceoverClip clip, ({double start, double end}) r, double w, {required bool selected}) {
    final left = _x(r.start, w);
    final width = math.max(18.0, _x(r.end, w) - left);
    final bars = voiceoverBars(peaks[clip.id] ?? peaks[clip.path]);
    return Positioned(
      key: ValueKey('vo-clip-${clip.id}'),
      left: left,
      width: width,
      top: 5,
      bottom: 5,
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          onSelect(clip.id);
        },
        onHorizontalDragStart: (_) {
          HapticFeedback.selectionClick();
          onSelect(clip.id);
        },
        onHorizontalDragUpdate: (d) {
          if (!selected && selectedId != clip.id) return;
          final box = d.localPosition.dx;
          if (selected && box < 16) {
            final src = _t(left + box, w);
            final startMs = multi ? clip.startMs : ((src - trimStart) * 1000).round();
            onTrimStart(clip, startMs);
          } else if (selected && box > width - 16) {
            final src = _t(left + box, w);
            final endMs = multi ? clip.endTimelineMs(speed) : ((src - trimStart) * 1000).round();
            onTrimEnd(clip, endMs);
          } else {
            final src = _t(left + d.delta.dx + width / 2, w);
            final startMs = multi ? clip.startMs + (d.delta.dx / math.max(1, w - handle * 2) * duration * 1000).round() : ((src - trimStart) * 1000 - clip.playDurationMs * speed / 2).round();
            onMove(clip, startMs);
          }
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF1F6F5B),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: selected ? Pro.accent : const Color(0xFF2F9B80), width: selected ? 2 : 1),
            boxShadow: selected ? const [BoxShadow(color: Color(0x664F8CFF), blurRadius: 8)] : null,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(children: [
              if (selected) Container(width: 3, height: 14, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(1))),
              Expanded(
                child: CustomPaint(painter: _MiniWavePainter(bars), size: Size.infinite),
              ),
              if (width > 64)
                Text(clock(clip.playDurationMs / 1000), style: const TextStyle(fontFamily: Pro.font, fontSize: 9, fontWeight: FontWeight.w700, color: Colors.white)),
              if (selected) Container(width: 3, height: 14, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(1))),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _recordingPill(double w) {
    final startSec = multi ? 0.0 : trimStart + (recordingStartMs! / 1000.0);
    final endSec = startSec + recordingMs / 1000.0;
    final left = _x(startSec, w);
    final width = math.max(18.0, _x(endSec, w) - left);
    return Positioned(
      key: const ValueKey('vo-recording-pill'),
      left: left,
      width: width,
      top: 5,
      bottom: 5,
      child: DecoratedBox(
        decoration: BoxDecoration(color: const Color(0xFF8B1E2D), borderRadius: BorderRadius.circular(6), border: Border.all(color: Pro.red, width: 1.5)),
        child: CustomPaint(painter: _MiniWavePainter(voiceoverBars(recordingLevels, bars: 16), color: Colors.white), size: Size.infinite),
      ),
    );
  }
}

class _MiniWavePainter extends CustomPainter {
  _MiniWavePainter(this.bars, {this.color = const Color(0xFFE8FFF6)});
  final List<double> bars;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty || size.width <= 0) return;
    final slot = size.width / bars.length;
    final p = Paint()..color = color.withOpacity(0.9);
    for (var i = 0; i < bars.length; i++) {
      final h = math.max(3.0, bars[i] * size.height * 0.78);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(i * slot + slot / 2, size.height / 2), width: math.max(1.4, slot * 0.45), height: h), const Radius.circular(1)),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniWavePainter oldDelegate) => oldDelegate.bars != bars || oldDelegate.color != color;
}

/// CapCut-style record / stop strip used in the Audio tray while a take is captured.
class VoiceoverRecordBar extends StatelessWidget {
  const VoiceoverRecordBar({
    super.key,
    required this.recording,
    required this.elapsedMs,
    required this.levels,
    required this.onRecord,
    required this.onStop,
    this.hasClips = false,
  });
  final bool recording, hasClips;
  final int elapsedMs;
  final List<double> levels;
  final VoidCallback onRecord, onStop;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('voiceover-record-bar'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Material(
            color: recording ? Pro.red : const Color(0xFFE5484D),
            shape: const CircleBorder(),
            child: InkWell(
              key: ValueKey(recording ? 'vo-stop' : 'record-voiceover'),
              customBorder: const CircleBorder(),
              onTap: () {
                HapticFeedback.mediumImpact();
                recording ? onStop() : onRecord();
              },
              child: SizedBox(
                width: 56,
                height: 56,
                child: Icon(recording ? Icons.stop_rounded : Icons.mic_rounded, color: Colors.white, size: 28),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(recording ? 'Recording voiceover' : (hasClips ? 'Record another take' : 'Record voiceover'), style: Pro.bodyStrong),
              const SizedBox(height: 2),
              Text(recording ? clock(elapsedMs / 1000, tenths: true) : 'Starts at the playhead. The video plays while you speak.', style: Pro.caption),
            ]),
          ),
          if (recording)
            Container(
              key: const ValueKey('vo-rec-dot'),
              width: 10,
              height: 10,
              decoration: const BoxDecoration(color: Pro.red, shape: BoxShape.circle),
            ),
        ]),
        if (recording) ...[
          const SizedBox(height: 10),
          SizedBox(height: 36, child: CustomPaint(painter: _MiniWavePainter(voiceoverBars(levels, bars: 32), color: Pro.red), size: Size.infinite)),
        ],
      ]),
    );
  }
}
