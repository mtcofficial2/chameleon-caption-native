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
class Voiceover {
  const Voiceover({this.path, this.startMs = 0, this.durationMs = 0, this.volume = 1, this.originalVolume = 1});
  final String? path;
  final int startMs; // edit-timeline position of the playhead when recording started
  final int durationMs; // real (output) time recorded
  final double volume, originalVolume;
  bool get hasTrack => path != null && path!.isNotEmpty;

  factory Voiceover.of(Map<String, dynamic>? v) {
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
  static const cleared = <String, Object?>{'voiceoverPath': null, 'voiceoverStartMs': 0, 'voiceoverDurationMs': 0};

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
  return Voiceover.of(v).hasTrack || audioCleanupOf(v) || waveformOf(doc).enabled;
}

/// Phase D keys added to the exportVideo call (VideoExporter.kt reads them).
Map<String, Object?> wave2dExportArgs(Map<String, dynamic> doc, double speed) {
  final v = (doc['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final duck = AutoDuck.of(v);
  final vo = Voiceover.of(v);
  final w = waveformOf(doc);
  return {
    'autoDuck': duck.enabled,
    'duckDb': duck.level.db,
    'audioCleanup': audioCleanupOf(v),
    if (vo.hasTrack) 'voiceover': vo.toExport(speed),
    if (w.enabled) 'waveform': w.toJson(),
  };
}

/// Photo -> Reel: only the waveform applies (driven by the music).
Map<String, Object?> wave2dReelArgs(Map<String, dynamic> doc) {
  final w = waveformOf(doc);
  return {if (w.enabled) 'waveform': w.toJson()};
}
