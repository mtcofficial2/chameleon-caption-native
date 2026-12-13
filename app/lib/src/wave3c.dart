import 'dart:math' as math;

import 'phase3.dart';

/// v2.2.2 Wave 3C: solid redaction bars (see wave2c.dart PrivacyStyle.solid), timed stickers & privacy boxes, per-clip
/// volume, auto silence removal (jump cuts) and extract audio (M4A / WAV). Everything stays on-device: the C++ core
/// validates + renders, Android Kotlin decodes / mixes / encodes.

// ---------------------------------------------------------------- Timing windows (edit-timeline ms)
int? timingMs(Object? v) => v is num && v.isFinite && v >= 0 ? v.round() : null;

/// Optional [startMs, endMs) window of a sticker or privacy box; both null = the whole video.
class TimeWindow {
  const TimeWindow([this.startMs, this.endMs]);
  final int? startMs, endMs;
  static const minWindowMs = 100;
  bool get timed => startMs != null || endMs != null;
  bool isActiveAt(int ms) => (startMs == null || ms >= startMs!) && (endMs == null || ms < endMs!);
  static TimeWindow of(Object? m) => m is Map ? TimeWindow(timingMs(m['startMs']), timingMs(m['endMs'])) : const TimeWindow();
  /// Same normalisation as readTiming in document.cpp (end dropped when the window is shorter than 100 ms).
  TimeWindow normalized() {
    final a = startMs != null && startMs! <= 0 && endMs == null ? null : startMs;
    final b = endMs != null && (a == null || endMs! - a >= minWindowMs) ? endMs : null;
    return TimeWindow(a, b);
  }
  /// Writes / removes the window keys on a JSON map.
  Map<String, dynamic> applyTo(Map<String, dynamic> m) {
    final n = normalized();
    final out = Map<String, dynamic>.from(m)..remove('startMs')..remove('endMs');
    if (n.startMs != null) out['startMs'] = n.startMs;
    if (n.endMs != null) out['endMs'] = n.endMs;
    return out;
  }
  @override
  bool operator ==(Object other) => other is TimeWindow && other.startMs == startMs && other.endMs == endMs;
  @override
  int get hashCode => Object.hash(startMs, endMs);
  String label(String Function(double) clock) => !timed ? 'Whole video' : '${clock((startMs ?? 0) / 1000)} – ${endMs == null ? 'end' : clock(endMs! / 1000)}';
}

bool isActiveAt(Object? item, int ms) => TimeWindow.of(item).isActiveAt(ms);

List<Map<String, dynamic>> _overlays(Map<String, dynamic> doc) => [for (final o in (doc['overlays'] as List?) ?? const []) Map<String, dynamic>.from(o as Map)];

/// Stickers (badges, PNGs, shapes, text layers) that carry a timing window.
List<Map<String, dynamic>> timedStickers(Map<String, dynamic> doc) => _overlays(doc).where((o) => TimeWindow.of(o).timed).toList();
bool hasTimedStickers(Map<String, dynamic> doc) => _overlays(doc).any((o) => TimeWindow.of(o).timed);
/// Overlays without a window (baked into the static MP4 overlay PNG).
List<Map<String, dynamic>> untimedStickers(Map<String, dynamic> doc) => _overlays(doc).where((o) => !TimeWindow.of(o).timed).toList();
/// Key of the timed stickers visible at [ms] (the live preview re-renders only when it changes).
String activeTimedKey(Map<String, dynamic> doc, int ms) => [for (final o in timedStickers(doc)) if (isActiveAt(o, ms)) o['id']].join('|');

/// Length (ms) the timing sliders cover: the edit timeline of a video, the motion length of a photo -> MP4.
int timingDurationMs(Map<String, dynamic> doc, {String? clip}) {
  if (doc['kind'] == 'video') {
    final v = (doc['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final t = totalMs(segmentsOf(v, clip ?? 'clip'));
    return t > 0 ? t : 10000;
  }
  final m = doc['motion'];
  final sec = m is Map && m['durationSec'] is num ? (m['durationSec'] as num).toDouble() : 8.0;
  return (sec * 1000).round();
}

/// Editor playhead hooks for the timing controls inside the Media sheet ("Set from playhead").
class VideoClock {
  VideoClock._();
  static int Function()? timelineMs;
  static int Function()? durationMs;
}

// ---------------------------------------------------------------- Per-clip volume
const clipVolumeMin = 0.0, clipVolumeMax = 2.0;
double clampClipVolume(Object? v) => v is num && v.isFinite ? (v.toDouble().clamp(clipVolumeMin, clipVolumeMax) * 100).round() / 100 : 1.0;
/// Gain applied to a segment's samples (AudioMixer: clipVolume x segment.volume).
double effectiveClipGain(double clipVolume, double segmentVolume) => clipVolume.clamp(0.0, 2.0) * segmentVolume.clamp(clipVolumeMin, clipVolumeMax);
String volumeLabel(double v) => v <= 0 ? 'Muted' : '${(v * 100).round()}%';
List<VideoSegment> setSegmentVolume(List<VideoSegment> l, int i, double v) => [for (var k = 0; k < l.length; k++) k == i ? l[k].copyWith(volume: clampClipVolume(v)) : l[k]];

// ---------------------------------------------------------------- Auto silence removal
class SilenceSettings {
  const SilenceSettings({this.thresholdDb = -35, this.minPauseMs = 500, this.paddingMs = 80, this.windowMs = 20});
  final double thresholdDb;
  final int minPauseMs, paddingMs, windowMs;
  SilenceSettings copyWith({double? thresholdDb, int? minPauseMs, int? paddingMs}) =>
      SilenceSettings(thresholdDb: thresholdDb ?? this.thresholdDb, minPauseMs: minPauseMs ?? this.minPauseMs, paddingMs: paddingMs ?? this.paddingMs, windowMs: windowMs);
}

/// Merges overlapping / touching (start, end) intervals (sorted output).
List<(int, int)> mergeIntervals(List<(int, int)> l) {
  final s = [...l]..sort((a, b) => a.$1.compareTo(b.$1));
  final out = <(int, int)>[];
  for (final x in s) {
    if (x.$2 <= x.$1) continue;
    if (out.isNotEmpty && x.$1 <= out.last.$2) {
      out[out.length - 1] = (out.last.$1, math.max(out.last.$2, x.$2));
    } else {
      out.add(x);
    }
  }
  return out;
}

/// Speech intervals (ms from the start of the analysed range) from an RMS dBFS envelope: windows under the threshold
/// that form a pause of at least minPauseMs are cut; every kept interval is padded so words are never clipped.
List<(int, int)> detectSpeech(List<double> levels, SilenceSettings s) {
  final w = s.windowMs, total = levels.length * w;
  if (levels.isEmpty) return const [];
  final pauses = <(int, int)>[];
  var i = 0;
  while (i < levels.length) {
    if (levels[i] < s.thresholdDb) {
      var j = i;
      while (j < levels.length && levels[j] < s.thresholdDb) {
        j++;
      }
      if ((j - i) * w >= s.minPauseMs) pauses.add((i * w, j * w));
      i = j;
    } else {
      i++;
    }
  }
  final speech = <(int, int)>[];
  var cur = 0;
  for (final p in pauses) {
    if (p.$1 > cur) speech.add((cur, p.$1));
    cur = p.$2;
  }
  if (cur < total) speech.add((cur, total));
  return mergeIntervals([for (final x in speech) (math.max(0, x.$1 - s.paddingMs), math.min(total, x.$2 + s.paddingMs))]);
}

class JumpCutPlan {
  const JumpCutPlan(this.segments, this.pauses, this.removedMs);
  final List<VideoSegment> segments;
  final int pauses, removedMs;
  bool get changes => pauses > 0 && removedMs > 0 && segments.isNotEmpty;
  String summary() => pauses == 0 ? 'No pauses found' : 'Found $pauses pause${pauses == 1 ? '' : 's'} · removes ${(removedMs / 1000).toStringAsFixed(1)}s';
}

/// Replaces every segment by its speech parts ([levels] = one envelope per segment). Parts shorter than minSegmentMs are
/// dropped (the core would reject them); per-clip volume carries over.
JumpCutPlan planJumpCuts(List<VideoSegment> segs, List<List<double>> levels, SilenceSettings s) {
  final out = <VideoSegment>[];
  var pauses = 0;
  for (var k = 0; k < segs.length; k++) {
    final g = segs[k];
    final lv = k < levels.length ? levels[k] : const <double>[];
    if (lv.isEmpty) {
      out.add(g);
      continue;
    }
    final kept = [for (final x in detectSpeech(lv, s)) VideoSegment(g.path, g.startMs + x.$1, math.min(g.endMs, g.startMs + x.$2), volume: g.volume)]
        .where((x) => x.lengthMs >= minSegmentMs)
        .toList();
    var prev = g.startMs;
    for (final x in kept) {
      if (x.startMs > prev) pauses++;
      prev = x.endMs;
    }
    if (kept.isEmpty || prev < g.endMs) pauses++;
    out.addAll(kept);
  }
  if (out.isEmpty) return JumpCutPlan(segs, 0, 0);
  final removed = totalMs(segs) - totalMs(out);
  return JumpCutPlan(out, removed > 0 ? pauses : 0, math.max(0, removed));
}

// ---------------------------------------------------------------- Extract audio
enum AudioFormat {
  m4a('m4a', 'M4A (AAC)', 'Compact, plays everywhere'),
  wav('wav', 'WAV (Uncompressed)', 'Lossless 16-bit PCM');

  const AudioFormat(this.id, this.label, this.subtitle);
  final String id, label, subtitle;
  static AudioFormat fromId(Object? id) => id == 'wav' ? wav : m4a;
}

const _audioKeys = ['segments', 'speed', 'clipVolume', 'fadeIn', 'fadeOut', 'bgAudio', 'bgVolume', 'freezeFrames', 'voiceover', 'autoDuck', 'duckDb', 'audioCleanup'];

/// extractAudio channel payload: the audio-relevant keys of the MP4 export args (trims, segments + per-clip volume,
/// speed, fades, music, voiceover, freezes) plus the format and file name.
Map<String, Object?> extractAudioArgs(Map<String, Object?> exportArgs, AudioFormat format, String baseName) => {
      for (final k in _audioKeys)
        if (exportArgs.containsKey(k)) k: exportArgs[k],
      'format': format.id,
      'name': baseName,
    };
