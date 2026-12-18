import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

/// Wave 2 Phase D pure logic (mirrored by document.cpp, core/audio/audio_dsp.cpp and VideoExporter.kt / AudioDsp.kt):
/// pitch-preserving speed presets, auto-ducking, in-app voiceover alignment, one-tap audio cleanup, waveform overlay.

double _d(Object? v, double fb) => v is num && v.isFinite ? v.toDouble() : fb;
double _r3(double v) => (v * 1000).round() / 1000;

// ---------------------------------------------------------------- #11 Pitch-preserving speed
/// Presets shown in Audio / Media (WSOLA keeps the pitch natural; 0.5x stays readable for older projects).
const speedPresets = [0.75, 1.0, 1.25, 1.5, 2.0];
List<double> speedPresetsFor(double current) => speedPresets.contains(current) ? speedPresets : ([current, ...speedPresets]..sort());
/// Expected WSOLA output length (frames) for [frames] of input at [speed].
int stretchedFrames(int frames, double speed) => (frames / speed.clamp(0.5, 2.0)).round();

// ---------------------------------------------------------------- #12 Auto-duck
enum DuckLevel {
  low(-6, 'Low'),
  medium(-12, 'Medium'),
  strong(-18, 'Strong');

  const DuckLevel(this.db, this.label);
  final int db;
  final String label;
  static DuckLevel fromDb(Object? v) => values.firstWhere((l) => v is num && l.db == v, orElse: () => medium);
}

class AutoDuck {
  const AutoDuck({this.enabled = false, this.level = DuckLevel.medium});
  final bool enabled;
  final DuckLevel level;
  factory AutoDuck.of(Map<String, dynamic>? v) => AutoDuck(enabled: v?['autoDuck'] == true, level: DuckLevel.fromDb(v?['duckDb']));
  /// Linear music gain while someone speaks.
  double get duckGain => math.pow(10, level.db / 20).toDouble();
  static const attackMs = 40, releaseMs = 250;
}

// ---------------------------------------------------------------- #13 Voiceover
const kMaxVoiceoverClips = 16;
const kMinVoiceoverMs = 120;

double _speedOf(double speed) => speed <= 0 ? 1.0 : speed;

/// One recorded take on the voiceover track. [startMs] is the edit-timeline position of the
/// playhead when recording started; [inMs]/[outMs] trim inside the WAV (defaults = full take).
class VoiceoverClip {
  const VoiceoverClip({
    required this.id,
    required this.path,
    this.startMs = 0,
    this.durationMs = 0,
    this.inMs = 0,
    int? outMs,
    this.volume = 1,
  }) : outMs = outMs ?? durationMs;

  final String id, path;
  final int startMs, durationMs, inMs, outMs;
  final double volume;

  int get playDurationMs => (outMs - inMs).clamp(0, 1 << 30);
  bool get hasAudio => path.trim().isNotEmpty && playDurationMs >= kMinVoiceoverMs;

  int outputStartMs(double speed) => (startMs / _speedOf(speed)).round();
  int endTimelineMs(double speed) => startMs + (playDurationMs * _speedOf(speed)).round();
  bool coversTimeline(int timelineMs, double speed) => hasAudio && timelineMs >= startMs && timelineMs < endTimelineMs(speed);
  /// Offset inside the WAV at edit-timeline [timelineMs].
  int wavOffsetMs(int timelineMs, double speed) => (inMs + ((timelineMs - startMs) / _speedOf(speed))).round().clamp(inMs, math.max(inMs, outMs - 1));

  VoiceoverClip copyWith({String? id, String? path, int? startMs, int? durationMs, int? inMs, int? outMs, double? volume}) => VoiceoverClip(
        id: id ?? this.id,
        path: path ?? this.path,
        startMs: startMs ?? this.startMs,
        durationMs: durationMs ?? this.durationMs,
        inMs: inMs ?? this.inMs,
        outMs: outMs ?? this.outMs,
        volume: volume ?? this.volume,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'path': path,
        'startMs': startMs,
        'durationMs': durationMs,
        'inMs': inMs,
        'outMs': outMs,
        'volume': volume,
      };

  Map<String, Object?> toExport(double speed, double originalVolume) => {
        'id': id,
        'path': path,
        'startOutMs': outputStartMs(speed),
        'durationMs': playDurationMs,
        'inMs': inMs,
        'outMs': outMs,
        'volume': volume,
        'originalVolume': originalVolume,
      };

  factory VoiceoverClip.fromJson(Map raw, {double fallbackVolume = 1}) {
    final path = raw['path'] is String ? (raw['path'] as String).trim() : '';
    final duration = _d(raw['durationMs'], 0).round().clamp(0, 1 << 30);
    var inn = _d(raw['inMs'], 0).round().clamp(0, duration);
    var out = raw['outMs'] == null ? duration : _d(raw['outMs'], duration.toDouble()).round().clamp(0, duration);
    if (out - inn < kMinVoiceoverMs && duration >= kMinVoiceoverMs) {
      inn = 0;
      out = duration;
    }
    final id = raw['id'] is String && (raw['id'] as String).trim().isNotEmpty ? (raw['id'] as String).trim() : 'vo_${path.hashCode.abs()}';
    return VoiceoverClip(
      id: id,
      path: path,
      startMs: _d(raw['startMs'], 0).round().clamp(0, 1 << 30),
      durationMs: duration,
      inMs: inn,
      outMs: out,
      volume: (_d(raw['volume'], fallbackVolume).clamp(0.0, 2.0) * 100).round() / 100,
    );
  }

  static VoiceoverClip recorded(String path, int startTimelineMs, int durationMs, {double volume = 1, String? id}) => VoiceoverClip(
        id: id ?? 'vo_${DateTime.now().microsecondsSinceEpoch}',
        path: path,
        startMs: math.max(0, startTimelineMs),
        durationMs: math.max(0, durationMs),
        inMs: 0,
        outMs: math.max(0, durationMs),
        volume: volume,
      );
}

/// All recorded takes plus the shared "original clip under voiceover" gain.
class VoiceoverTrack {
  const VoiceoverTrack({this.clips = const [], this.originalVolume = 1, this.volume = 1});
  final List<VoiceoverClip> clips;
  final double originalVolume, volume;
  bool get hasTrack => clips.any((c) => c.hasAudio);
  VoiceoverClip? byId(String? id) {
    if (id == null) return null;
    for (final c in clips) {
      if (c.id == id) return c;
    }
    return null;
  }

  bool coversTimeline(int timelineMs, double speed) => clips.any((c) => c.coversTimeline(timelineMs, speed));

  factory VoiceoverTrack.of(Map<String, dynamic>? v) {
    final vol = (_d(v?['voiceoverVolume'], 1).clamp(0.0, 2.0) * 100).round() / 100;
    final orig = (_d(v?['originalVolume'], 1).clamp(0.0, 1.0) * 100).round() / 100;
    final raw = v?['voiceoverClips'];
    final clips = <VoiceoverClip>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final c = VoiceoverClip.fromJson(e, fallbackVolume: vol);
        if (c.hasAudio) clips.add(c);
        if (clips.length >= kMaxVoiceoverClips) break;
      }
    }
    if (clips.isEmpty) {
      final p = v?['voiceoverPath'];
      if (p is String && p.trim().isNotEmpty) {
        clips.add(VoiceoverClip.recorded(
          p,
          _d(v?['voiceoverStartMs'], 0).round().clamp(0, 1 << 30),
          _d(v?['voiceoverDurationMs'], 0).round().clamp(0, 1 << 30),
          volume: vol,
          id: 'vo_legacy',
        ));
      }
    }
    clips.sort((a, b) => a.startMs.compareTo(b.startMs));
    return VoiceoverTrack(clips: clips, originalVolume: orig, volume: vol);
  }

  /// Document patch: clips array + legacy single-clip keys kept in sync with the first take.
  Map<String, Object?> toPatch() {
    final first = clips.where((c) => c.hasAudio).toList();
    return {
      'voiceoverClips': [for (final c in first) c.toJson()],
      'voiceoverPath': first.isEmpty ? null : first.first.path,
      'voiceoverStartMs': first.isEmpty ? 0 : first.first.startMs,
      'voiceoverDurationMs': first.isEmpty ? 0 : first.first.playDurationMs,
    };
  }

  VoiceoverTrack adding(VoiceoverClip clip) {
    final next = [...clips.where((c) => c.id != clip.id), clip]..sort((a, b) => a.startMs.compareTo(b.startMs));
    return VoiceoverTrack(clips: next.take(kMaxVoiceoverClips).toList(), originalVolume: originalVolume, volume: volume);
  }

  VoiceoverTrack removing(String id) => VoiceoverTrack(clips: [for (final c in clips) if (c.id != id) c], originalVolume: originalVolume, volume: volume);

  VoiceoverTrack replacing(VoiceoverClip clip) => VoiceoverTrack(
        clips: [for (final c in clips) c.id == clip.id ? clip : c]..sort((a, b) => a.startMs.compareTo(b.startMs)),
        originalVolume: originalVolume,
        volume: volume,
      );

  VoiceoverTrack withOriginalVolume(double v) => VoiceoverTrack(clips: clips, originalVolume: (v.clamp(0.0, 1.0) * 100).round() / 100, volume: volume);
}

/// Move [clip] so it starts at [startMs], clamped to the edit.
VoiceoverClip moveVoiceover(VoiceoverClip clip, int startMs, {int maxStartMs = 1 << 30}) =>
    clip.copyWith(startMs: startMs.clamp(0, math.max(0, maxStartMs)));

/// Trim the head: the remaining audio stays aligned with the picture (start and in-point move together).
VoiceoverClip trimVoiceoverStart(VoiceoverClip clip, int newStartMs, double speed) {
  final end = clip.endTimelineMs(speed);
  final start = newStartMs.clamp(0, end - (kMinVoiceoverMs * _speedOf(speed)).round());
  final deltaTimeline = start - clip.startMs;
  final deltaWav = (deltaTimeline / _speedOf(speed)).round();
  final inn = (clip.inMs + deltaWav).clamp(0, clip.outMs - kMinVoiceoverMs);
  return clip.copyWith(startMs: clip.startMs + ((inn - clip.inMs) * _speedOf(speed)).round(), inMs: inn);
}

/// Trim the tail by moving the out-point; the start stays put.
VoiceoverClip trimVoiceoverEnd(VoiceoverClip clip, int newEndTimelineMs, double speed) {
  final minEnd = clip.startMs + (kMinVoiceoverMs * _speedOf(speed)).round();
  final end = newEndTimelineMs.clamp(minEnd, clip.startMs + ((clip.durationMs - clip.inMs) * _speedOf(speed)).round());
  final play = ((end - clip.startMs) / _speedOf(speed)).round().clamp(kMinVoiceoverMs, clip.durationMs - clip.inMs);
  return clip.copyWith(outMs: clip.inMs + play);
}

/// Source-time window of [clip] on the current filmstrip (seconds). Null when it does not overlap.
({double start, double end})? voiceoverFilmstripRange({
  required VoiceoverClip clip,
  required double speed,
  required bool multi,
  required double trimStart,
  required int segIndex,
  required List<({int startMs, int endMs})> segs,
}) {
  final t0 = clip.startMs, t1 = clip.endTimelineMs(speed);
  if (!multi) {
    return (start: trimStart + t0 / 1000.0, end: trimStart + t1 / 1000.0);
  }
  if (segIndex < 0 || segIndex >= segs.length) return null;
  var acc = 0;
  for (var i = 0; i < segIndex; i++) {
    acc += segs[i].endMs - segs[i].startMs;
  }
  final seg0 = acc, seg1 = acc + (segs[segIndex].endMs - segs[segIndex].startMs);
  final a = math.max(t0, seg0), b = math.min(t1, seg1);
  if (b <= a) return null;
  return (start: (segs[segIndex].startMs + (a - seg0)) / 1000.0, end: (segs[segIndex].startMs + (b - seg0)) / 1000.0);
}

class Voiceover {
  const Voiceover({this.path, this.startMs = 0, this.durationMs = 0, this.volume = 1, this.originalVolume = 1});
  final String? path;
  final int startMs; // edit-timeline position of the playhead when recording started
  final int durationMs; // real (output) time recorded
  final double volume, originalVolume;
  bool get hasTrack => path != null && path!.isNotEmpty;

  factory Voiceover.of(Map<String, dynamic>? v) {
    final track = v == null ? null : v['voiceoverClips'];
    if (track is List && track.isNotEmpty) {
      final t = VoiceoverTrack.of(v);
      if (t.hasTrack) {
        final c = t.clips.first;
        return Voiceover(path: c.path, startMs: c.startMs, durationMs: c.playDurationMs, volume: c.volume, originalVolume: t.originalVolume);
      }
    }
    final p = v?['voiceoverPath'];
    final has = p is String && p.trim().isNotEmpty;
    return Voiceover(
      path: has ? p : null,
      startMs: has ? _d(v?['voiceoverStartMs'], 0).round().clamp(0, 1 << 30) : 0,
      durationMs: has ? _d(v?['voiceoverDurationMs'], 0).round().clamp(0, 1 << 30) : 0,
      volume: (_d(v?['voiceoverVolume'], 1).clamp(0.0, 2.0) * 100).round() / 100,
      originalVolume: (_d(v?['originalVolume'], 1).clamp(0.0, 1.0) * 100).round() / 100,
    );
  }

  /// The voiceover was recorded while the clip played at [speed], so it starts at timeline / speed in the export.
  int outputStartMs(double speed) => (startMs / (speed <= 0 ? 1 : speed)).round();
  /// Edit-timeline span covered by the voiceover (for the preview and the "original under voiceover" gain).
  int endTimelineMs(double speed) => startMs + (durationMs * speed).round();
  bool coversTimeline(int timelineMs, double speed) => hasTrack && timelineMs >= startMs && timelineMs < endTimelineMs(speed);

  /// Patch for a fresh recording aligned to [startTimelineMs].
  static Map<String, Object?> recorded(String path, int startTimelineMs, int durationMs) =>
      {'voiceoverPath': path, 'voiceoverStartMs': math.max(0, startTimelineMs), 'voiceoverDurationMs': math.max(0, durationMs)};
  static const cleared = <String, Object?>{'voiceoverPath': null, 'voiceoverStartMs': 0, 'voiceoverDurationMs': 0, 'voiceoverClips': <Map<String, Object?>>[]};

  Map<String, Object?> toExport(double speed) =>
      {'path': path, 'startOutMs': outputStartMs(speed), 'durationMs': durationMs, 'volume': volume, 'originalVolume': originalVolume};
}

// ---------------------------------------------------------------- #14 Audio cleanup
bool audioCleanupOf(Map<String, dynamic>? v) => v?['audioCleanup'] == true;
const cleanupTargetLufs = -16.0, cleanupCeilingDb = -1.0, cleanupHighPassHz = 80;

// ---------------------------------------------------------------- #15 Waveform overlay
enum WaveformStyle {
  bars('bars', 'Bars'),
  mirror('mirror', 'Mirror'),
  pill('pill', 'Pill');

  const WaveformStyle(this.id, this.label);
  final String id, label;
  static WaveformStyle fromId(Object? id) => values.firstWhere((s) => s.id == id, orElse: () => bars);
}

const waveformBars = 28, waveformSpan = 0.84, waveformMinLevel = 0.06, waveformPreviewFps = 15;
const waveformColors = ['#ffffff', '#ffd60a', '#d92d20', '#0750ad', '#22c55e'];

class WaveformSettings {
  const WaveformSettings({this.enabled = false, this.style = WaveformStyle.bars, this.color = '#ffffff', this.yPos = 0.78, this.height = 0.08});
  final bool enabled;
  final WaveformStyle style;
  final String color;
  final double yPos, height;

  factory WaveformSettings.fromJson(Object? m) {
    if (m is! Map) return const WaveformSettings();
    final c = m['color'];
    return WaveformSettings(
      enabled: m['enabled'] == true,
      style: WaveformStyle.fromId(m['style']),
      color: c is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(c) ? c.toLowerCase() : '#ffffff',
      yPos: _r3(_d(m['yPos'], 0.78).clamp(0.1, 0.9)),
      height: _r3(_d(m['height'], 0.08).clamp(0.04, 0.16)),
    );
  }
  Map<String, Object> toJson() => {'enabled': enabled, 'style': style.id, 'color': color, 'yPos': yPos, 'height': height};
  WaveformSettings copyWith({bool? enabled, WaveformStyle? style, String? color, double? yPos, double? height}) => WaveformSettings.fromJson(
      {'enabled': enabled ?? this.enabled, 'style': (style ?? this.style).id, 'color': color ?? this.color, 'yPos': yPos ?? this.yPos, 'height': height ?? this.height});
  int get argb => 0xFF000000 | int.parse(color.substring(1), radix: 16);
}

WaveformSettings waveformOf(Map<String, dynamic> doc) => WaveformSettings.fromJson(doc['waveform']);

/// Strip rect in a frame (centred on yPos, same as WaveformGraphics.stripTop / stripH in Kotlin).
Rect waveformStrip(Size frame, WaveformSettings s) {
  final h = math.max(8.0, frame.height * s.height);
  final top = (frame.height * s.yPos - h / 2).clamp(0.0, math.max(0.0, frame.height - h)).toDouble();
  return Rect.fromLTWH(0, top, frame.width, h);
}

/// Pill background behind the bars (pill style only).
Rect? waveformPill(Size frame, WaveformSettings s, {int bars = waveformBars}) {
  if (s.style != WaveformStyle.pill) return null;
  final r = waveformStrip(frame, s);
  final span = frame.width * waveformSpan, slot = span / bars, x0 = (frame.width - span) / 2;
  return Rect.fromLTRB(x0 - slot, r.top, x0 + span + slot, r.bottom);
}

/// One rect per bar for [levels] (0..1) in frame coordinates; mirrors WaveformGraphics.render.
List<Rect> waveformBarRects(Size frame, WaveformSettings s, List<double> levels) {
  final strip = waveformStrip(frame, s);
  final n = levels.length;
  if (n == 0) return const [];
  final span = frame.width * waveformSpan, x0 = (frame.width - span) / 2, slot = span / n, bw = slot * 0.62, sh = strip.height;
  return [
    for (var i = 0; i < n; i++)
      () {
        final v = math.max(waveformMinLevel, levels[i].clamp(0.0, 1.0));
        final left = x0 + i * slot + (slot - bw) / 2;
        switch (s.style) {
          case WaveformStyle.mirror:
            return Rect.fromLTRB(left, strip.top + sh / 2 - v * sh / 2, left + bw, strip.top + sh / 2 + v * sh / 2);
          case WaveformStyle.pill:
            return Rect.fromLTRB(left, strip.top + sh / 2 - v * sh * 0.35, left + bw, strip.top + sh / 2 + v * sh * 0.35);
          case WaveformStyle.bars:
            return Rect.fromLTRB(left, strip.top + sh * (1 - v), left + bw, strip.bottom);
        }
      }(),
  ];
}

/// Bars at [timelineMs] from a frames x [bars] envelope sampled at [fps]; a gentle idle motion when there is none.
List<double> levelsAt(Float32List? env, int fps, int timelineMs, {int bars = waveformBars}) {
  if (env != null && env.length >= bars) {
    final frames = env.length ~/ bars;
    final f = (timelineMs * fps / 1000).floor().clamp(0, frames - 1);
    return [for (var i = 0; i < bars; i++) env[f * bars + i].toDouble().clamp(0.0, 1.0)];
  }
  final t = timelineMs / 1000;
  return [for (var i = 0; i < bars; i++) (0.25 + 0.2 * math.sin(t * 6 + i * 0.55) * math.sin(t * 2.3 + i * 0.21)).clamp(0.0, 1.0)];
}

// ---------------------------------------------------------------- export
/// Whether Phase D forces the mixed (non-passthrough) audio path.
bool phaseDNeedsMix(Map<String, dynamic> doc) {
  final v = (doc['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  return VoiceoverTrack.of(v).hasTrack || audioCleanupOf(v) || waveformOf(doc).enabled;
}

/// Phase D keys added to the exportVideo call (VideoExporter.kt reads them).
Map<String, Object?> wave2dExportArgs(Map<String, dynamic> doc, double speed) {
  final v = (doc['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final duck = AutoDuck.of(v);
  final track = VoiceoverTrack.of(v);
  final w = waveformOf(doc);
  return {
    'autoDuck': duck.enabled,
    'duckDb': duck.level.db,
    'audioCleanup': audioCleanupOf(v),
    if (track.hasTrack) 'voiceover': track.clips.first.toExport(speed, track.originalVolume),
    if (track.hasTrack) 'voiceovers': [for (final c in track.clips) c.toExport(speed, track.originalVolume)],
    if (w.enabled) 'waveform': w.toJson(),
  };
}

/// Photo -> Reel: only the waveform applies (driven by the music).
Map<String, Object?> wave2dReelArgs(Map<String, dynamic> doc) {
  final w = waveformOf(doc);
  return {if (w.enabled) 'waveform': w.toJson()};
}
