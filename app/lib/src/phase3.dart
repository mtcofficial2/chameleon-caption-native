import 'dart:convert';
import 'dart:math' as math;

/// Phase 3 pure logic (mirrored by VideoExporter.kt): card entrance easing, playback speed math,
/// audio mixer helpers, multi-clip segments and timed subtitles (.srt).

// ---------------------------------------------------------------- #13 Card entrance animation
enum CardAnimation {
  none('none', 'Off'),
  fadeIn('fadeIn', 'Fade in'),
  slideUp('slideUp', 'Slide up');

  const CardAnimation(this.id, this.label);
  final String id, label;
  static CardAnimation fromId(Object? id) => values.firstWhere((a) => a.id == id, orElse: () => none);
}

const double cardAnimSeconds = 0.65;
const double cardSlideFraction = 0.06;

double easeOutCubic(double t) {
  final x = t.clamp(0.0, 1.0);
  return 1 - math.pow(1 - x, 3).toDouble();
}

/// (alpha 0..1, downward offset as a fraction of the frame height) of the caption card at [seconds].
(double, double) cardAnimAt(CardAnimation a, double seconds) {
  if (a == CardAnimation.none) return (1.0, 0.0);
  final p = easeOutCubic(seconds / cardAnimSeconds);
  return (p, a == CardAnimation.slideUp ? (1 - p) * cardSlideFraction : 0.0);
}

// ---------------------------------------------------------------- #9 Playback speed
const playbackSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
String speedLabel(double s) => '${s == s.roundToDouble() ? s.toInt() : s}×';
double snapSpeed(Object? v) {
  if (v is! num || v < 0.5 - 1e-9 || v > 2 + 1e-9) return 1;
  return playbackSpeeds.reduce((a, b) => (a - v).abs() <= (b - v).abs() ? a : b);
}

/// Exported duration of [timelineSeconds] of footage played at [speed].
double outputSeconds(double timelineSeconds, double speed) => timelineSeconds / (speed <= 0 ? 1 : speed);
/// Output presentation time (µs) of a source frame at [ptsUs] in a segment starting at [segStartUs] placed at [offsetUs].
int outputPtsUs(int ptsUs, int segStartUs, int offsetUs, double speed) => offsetUs + ((ptsUs - segStartUs) / speed).round();
/// Longest timeline (seconds) whose output stays within [capSeconds].
double timelineCapSeconds(double speed, {double capSeconds = 180}) => capSeconds * speed;

// ---------------------------------------------------------------- #8 Audio mixer
class AudioMix {
  const AudioMix({this.clipVolume = 1, this.fadeIn = 0, this.fadeOut = 0, this.bgPath, this.bgVolume = 0.25, this.speed = 1, this.segments = 1});
  final double clipVolume, fadeIn, fadeOut, bgVolume, speed;
  final String? bgPath;
  final int segments;
  factory AudioMix.of(Map<String, dynamic> v) => AudioMix(
        clipVolume: ((v['clipVolume'] as num?) ?? 1).toDouble(),
        fadeIn: ((v['audioFadeInSec'] as num?) ?? 0).toDouble(),
        fadeOut: ((v['audioFadeOutSec'] as num?) ?? 0).toDouble(),
        bgPath: v['bgAudioPath'] as String?,
        bgVolume: ((v['bgAudioVolume'] as num?) ?? 0.25).toDouble(),
        speed: snapSpeed(v['playbackSpeed']),
        segments: math.max(1, (v['segments'] as List?)?.length ?? 1),
      );

  /// Untouched audio keeps the ultra-fast AAC passthrough; anything else is decoded, mixed and re-encoded.
  bool get passthrough => (clipVolume - 1).abs() < 1e-6 && fadeIn <= 0 && fadeOut <= 0 && (bgPath == null || bgPath!.isEmpty) && speed == 1 && segments <= 1;
}

/// Linear fade gain at [t] seconds of an output that lasts [total] seconds.
double fadeGain(double t, double total, double fadeIn, double fadeOut) {
  var g = 1.0;
  if (fadeIn > 0 && t < fadeIn) g = math.min(g, (t / fadeIn).clamp(0.0, 1.0));
  if (fadeOut > 0 && t > total - fadeOut) g = math.min(g, ((total - t) / fadeOut).clamp(0.0, 1.0));
  return g;
}

/// Soft-knee limiter: linear up to 0.8, then smoothly compresses so the output never exceeds 1.0.
double softLimit(double x) {
  final a = x.abs();
  if (a <= 0.8) return x;
  final y = 0.8 + 0.2 * _tanh((a - 0.8) / 0.2);
  return x < 0 ? -y : y;
}

double _tanh(double x) {
  final e = math.exp(2 * x);
  return (e - 1) / (e + 1);
}

/// One output sample: clip * gain + music * bgVolume, faded, limited (all -1..1).
double mixSample(double clip, double music, {double clipVolume = 1, double bgVolume = 0, double fade = 1}) =>
    softLimit((clip * clipVolume + music * bgVolume) * fade);

// ---------------------------------------------------------------- #7 Multi-clip segments
class VideoSegment {
  const VideoSegment(this.path, this.startMs, this.endMs, {this.volume = 1.0});
  final String path;
  final int startMs, endMs;
  /// v2.2.2 per-clip volume 0..2 (1 = unchanged; only written when it differs).
  final double volume;
  int get lengthMs => endMs - startMs;
  Map<String, Object> toJson() => {'path': path, 'startMs': startMs, 'endMs': endMs, if (volume != 1.0) 'volume': volume};
  static VideoSegment? fromJson(Object? m) {
    if (m is! Map || m['path'] is! String || m['startMs'] is! num || m['endMs'] is! num) return null;
    final v = m['volume'];
    return VideoSegment(m['path'] as String, (m['startMs'] as num).round(), (m['endMs'] as num).round(),
        volume: v is num && v.isFinite ? (v.toDouble().clamp(0.0, 2.0) * 100).round() / 100 : 1.0);
  }

  VideoSegment copyWith({int? startMs, int? endMs, double? volume}) => VideoSegment(path, startMs ?? this.startMs, endMs ?? this.endMs, volume: volume ?? this.volume);
  @override
  bool operator ==(Object other) => other is VideoSegment && other.path == path && other.startMs == startMs && other.endMs == endMs && other.volume == volume;
  @override
  int get hashCode => Object.hash(path, startMs, endMs, volume);
  @override
  String toString() => 'Seg(${path.split('/').last} $startMs-$endMs${volume == 1.0 ? '' : ' v$volume'})';
}

const int minSegmentMs = 300;

/// The project's edit as segments: the explicit list, or the single clip + trim (backwards compatible).
List<VideoSegment> segmentsOf(Map<String, dynamic> video, String? clip) {
  final list = [for (final s in (video['segments'] as List?) ?? const []) VideoSegment.fromJson(s)].whereType<VideoSegment>().toList();
  if (list.isNotEmpty) return list;
  if (clip == null) return const [];
  final dur = ((video['sourceDuration'] as num?) ?? 0).toDouble();
  final a = ((video['trimStart'] as num?) ?? 0).toDouble();
  var b = ((video['trimEnd'] as num?) ?? 0).toDouble();
  if (b <= a) b = dur;
  if (b <= a) return const [];
  return [VideoSegment(clip, (a * 1000).round(), (b * 1000).round())];
}

int totalMs(List<VideoSegment> s) => s.fold(0, (t, x) => t + x.lengthMs);

/// Splits segment [index] at source time [atMs]; unchanged when either half would be shorter than [minSegmentMs].
List<VideoSegment> splitSegment(List<VideoSegment> s, int index, int atMs) {
  if (index < 0 || index >= s.length) return s;
  final g = s[index];
  if (atMs - g.startMs < minSegmentMs || g.endMs - atMs < minSegmentMs) return s;
  return [...s.sublist(0, index), g.copyWith(endMs: atMs), g.copyWith(startMs: atMs), ...s.sublist(index + 1)];
}

List<VideoSegment> removeSegment(List<VideoSegment> s, int index) =>
    s.length <= 1 || index < 0 || index >= s.length ? s : [...s.sublist(0, index), ...s.sublist(index + 1)];

List<VideoSegment> moveSegment(List<VideoSegment> s, int from, int to) {
  if (from < 0 || from >= s.length || to < 0 || to >= s.length || from == to) return s;
  final l = [...s];
  final g = l.removeAt(from);
  l.insert(to, g);
  return l;
}

List<VideoSegment> appendClip(List<VideoSegment> s, String path, int durationMs) =>
    durationMs < minSegmentMs ? s : [...s, VideoSegment(path, 0, durationMs)];

/// Keeps the edit within [capMs] of timeline (the last kept segment is shortened).
List<VideoSegment> capSegments(List<VideoSegment> s, int capMs) {
  final out = <VideoSegment>[];
  var left = capMs;
  for (final g in s) {
    if (left < minSegmentMs) break;
    out.add(g.lengthMs <= left ? g : g.copyWith(endMs: g.startMs + left));
    left -= out.last.lengthMs;
  }
  return out;
}

/// Edit-timeline ms at source time [sourceMs] inside segment [index].
int timelineMsAt(List<VideoSegment> s, int index, int sourceMs) {
  var t = 0;
  for (var i = 0; i < index && i < s.length; i++) {
    t += s[i].lengthMs;
  }
  if (index < 0 || index >= s.length) return t;
  return t + (sourceMs.clamp(s[index].startMs, s[index].endMs) - s[index].startMs);
}

/// (segment index, source ms) for an edit-timeline position.
(int, int) locate(List<VideoSegment> s, int timelineMs) {
  var t = timelineMs;
  for (var i = 0; i < s.length; i++) {
    if (t < s[i].lengthMs || i == s.length - 1) return (i, s[i].startMs + t.clamp(0, s[i].lengthMs));
    t -= s[i].lengthMs;
  }
  return (-1, 0);
}

// ---------------------------------------------------------------- #6 Timed subtitles
/// One spoken word inside a cue (edit-timeline ms), from whisper word timestamps.
class SubtitleWord {
  const SubtitleWord(this.text, this.startMs, this.endMs);
  final String text;
  final int startMs, endMs;
  Map<String, Object> toJson() => {'text': text, 'startMs': startMs, 'endMs': endMs};
  static SubtitleWord? fromJson(Object? m) =>
      m is Map && m['text'] is String && m['startMs'] is num && m['endMs'] is num ? SubtitleWord(m['text'] as String, (m['startMs'] as num).round(), (m['endMs'] as num).round()) : null;
  @override
  bool operator ==(Object other) => other is SubtitleWord && other.text == text && other.startMs == startMs && other.endMs == endMs;
  @override
  int get hashCode => Object.hash(text, startMs, endMs);
  @override
  String toString() => 'W($text $startMs-$endMs)';
}

class SubtitleCue {
  const SubtitleCue(this.startMs, this.endMs, this.text, [this.words = const []]);
  final int startMs, endMs;
  final String text;
  /// Optional per-word timings (empty for manual / .srt cues: they are interpolated when highlighting).
  final List<SubtitleWord> words;
  Map<String, Object> toJson() => {'startMs': startMs, 'endMs': endMs, 'text': text, if (words.isNotEmpty) 'words': [for (final w in words) w.toJson()]};
  static SubtitleCue? fromJson(Object? m) {
    if (m is! Map || m['startMs'] is! num || m['endMs'] is! num) return null;
    final ws = m['words'] is List ? [for (final w in m['words'] as List) SubtitleWord.fromJson(w)] : const <SubtitleWord?>[];
    return SubtitleCue((m['startMs'] as num).round(), (m['endMs'] as num).round(), '${m['text'] ?? ''}', ws.contains(null) ? const [] : ws.whereType<SubtitleWord>().toList());
  }
  @override
  bool operator ==(Object other) =>
      other is SubtitleCue && other.startMs == startMs && other.endMs == endMs && other.text == text && other.words.length == words.length && Iterable.generate(words.length).every((i) => other.words[i] == words[i]);
  @override
  int get hashCode => Object.hash(startMs, endMs, text, Object.hashAll(words));
  @override
  String toString() => 'Cue($startMs-$endMs "$text")';
}

List<SubtitleCue> cuesOf(Map<String, dynamic> video) => [for (final c in (video['subtitles'] as List?) ?? const []) SubtitleCue.fromJson(c)].whereType<SubtitleCue>().toList();

final _srtTime = RegExp(r'(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})');

int _ms(String h, String m, String s, String f) => ((int.parse(h) * 60 + int.parse(m)) * 60 + int.parse(s)) * 1000 + int.parse(f.padRight(3, '0'));

/// Parses SubRip (.srt) text (BOM, CRLF, missing indexes and simple tags tolerated), sorted by start.
List<SubtitleCue> parseSrt(String src) {
  final out = <SubtitleCue>[];
  final blocks = src.replaceAll('\uFEFF', '').replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n\s*\n'));
  for (final b in blocks) {
    final lines = b.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final i = lines.indexWhere(_srtTime.hasMatch);
    if (i < 0) continue;
    final m = _srtTime.firstMatch(lines[i])!;
    final a = _ms(m[1]!, m[2]!, m[3]!, m[4]!), e = _ms(m[5]!, m[6]!, m[7]!, m[8]!);
    final text = lines.sublist(i + 1).join('\n').replaceAll(RegExp(r'<[^>]+>|\{\\[^}]*\}'), '').trim();
    if (e > a) out.add(SubtitleCue(a, e, text));
  }
  out.sort((x, y) => x.startMs.compareTo(y.startMs));
  return out;
}

String _two(int v) => v.toString().padLeft(2, '0');
String _ts(int ms) => '${_two(ms ~/ 3600000)}:${_two(ms ~/ 60000 % 60)}:${_two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';

String toSrt(List<SubtitleCue> cues) => [for (var i = 0; i < cues.length; i++) '${i + 1}\n${_ts(cues[i].startMs)} --> ${_ts(cues[i].endMs)}\n${cues[i].text}\n'].join('\n');

/// The cue showing at edit-timeline [ms] (latest-starting cue wins on overlap), or null.
SubtitleCue? cueAt(List<SubtitleCue> cues, int ms) {
  SubtitleCue? hit;
  for (final c in cues) {
    if (c.startMs > ms) break;
    if (ms < c.endMs) hit = c;
  }
  return hit;
}

/// Inserts a new cue at [ms] (default 2 s, trimmed so it never overlaps the next cue), keeping order.
List<SubtitleCue> addCueAt(List<SubtitleCue> cues, int ms, {String text = '', int lengthMs = 2000}) {
  int? next;
  for (final c in cues) {
    if (c.startMs > ms && (next == null || c.startMs < next)) next = c.startMs;
  }
  final end = next == null ? ms + lengthMs : math.min(ms + lengthMs, math.max(next, ms + 300));
  return [...cues, SubtitleCue(ms, end, text)]..sort((a, b) => a.startMs.compareTo(b.startMs));
}

// ---------------------------------------------------------------- On-device Auto-caption (whisper.cpp)
/// Speech models WhisperPlugin.kt downloads once into app storage (multilingual, quantized).
class WhisperModel {
  const WhisperModel(this.id, this.label, this.sizeMb);
  final String id, label;
  final int sizeMb;
  String get title => '$label ($sizeMb MB)';
}

const whisperModels = [WhisperModel('tiny', 'Fast', 31), WhisperModel('base', 'Accurate', 57)];

/// Language codes passed to whisper.cpp; 'auto' detects the spoken language.
const whisperLanguages = <(String, String)>[
  ('auto', 'Auto'), ('en', 'English'), ('sw', 'Swahili'), ('fr', 'French'), ('ar', 'Arabic'),
  ('es', 'Spanish'), ('pt', 'Portuguese'), ('de', 'German'), ('hi', 'Hindi'), ('zh', 'Chinese'),
];

enum WhisperStage {
  idle('idle', ''),
  downloadingModel('downloading_model', 'Downloading model'),
  extractingAudio('extracting_audio', 'Reading audio'),
  loadingModel('loading_model', 'Loading model'),
  transcribing('transcribing', 'Transcribing'),
  done('done', 'Done'),
  cancelled('cancelled', 'Cancelled'),
  error('error', 'Error');

  const WhisperStage(this.wire, this.label);
  final String wire, label;
  static WhisperStage fromWire(Object? s) => values.firstWhere((x) => x.wire == s, orElse: () => idle);
}

/// One progress event from the native transcriber ({stage, progress 0..1, message}).
class WhisperProgress {
  const WhisperProgress(this.stage, [this.progress = 0, this.message = '']);
  final WhisperStage stage;
  final double progress;
  final String message;
  static WhisperProgress fromEvent(Object? e) {
    if (e is! Map) return const WhisperProgress(WhisperStage.idle);
    final p = e['progress'];
    final v = p is num && p.isFinite ? p.toDouble().clamp(0.0, 1.0) : 0.0;
    return WhisperProgress(WhisperStage.fromWire(e['stage']), v, '${e['message'] ?? ''}');
  }

  bool get busy => const {WhisperStage.downloadingModel, WhisperStage.extractingAudio, WhisperStage.loadingModel, WhisperStage.transcribing}.contains(stage);
  int get percent => (progress * 100).round();
  @override
  bool operator ==(Object other) => other is WhisperProgress && other.stage == stage && other.progress == progress && other.message == message;
  @override
  int get hashCode => Object.hash(stage, progress, message);
}

/// Parses the JSON cue array from whisper_jni.cpp: tolerant of junk, sorted, trimmed, no empty or zero-length cues.
List<SubtitleCue> parseWhisperCues(String? src) {
  if (src == null || src.trim().isEmpty) return const [];
  Object? data;
  try {
    data = jsonDecode(src);
  } on FormatException {
    return const [];
  }
  if (data is! List) return const [];
  final out = <SubtitleCue>[];
  for (final m in data) {
    final c = SubtitleCue.fromJson(m);
    if (c == null) continue;
    final t = c.text.trim();
    if (t.isEmpty || c.endMs <= c.startMs || c.startMs < 0) continue;
    out.add(SubtitleCue(c.startMs, c.endMs, t, c.words));
  }
  out.sort((x, y) => x.startMs.compareTo(y.startMs));
  return out;
}

String autoCaptionSummary(int n) => n == 0 ? 'No speech detected in this clip.' : 'Generated $n subtitle cue${n == 1 ? '' : 's'}';

// ---------------------------------------------------------------- v2.1.1 export source checks
/// True for a non-blank path (or content:// URI) — blank / "null" paths are treated as absent.
bool hasMediaPath(Object? p) => p is String && p.trim().isNotEmpty && p.trim() != 'null';

/// Checks every clip an exportVideo call will decode ('segments', else 'src') with [readable] before the
/// native exporter runs. Returns a message the Export sheet can show, or null when all clips are readable.
/// (A missing clip used to surface as Android's cryptic "Failed to instantiate extractor.")
String? exportSourceProblem(Map<String, Object?> args, bool Function(String path) readable) {
  final segs = [for (final s in (args['segments'] as List?) ?? const []) VideoSegment.fromJson(s)].whereType<VideoSegment>().toList();
  final paths = segs.isNotEmpty ? [for (final s in segs) s.path] : [if (args['src'] != null) '${args['src']}'];
  if (paths.isEmpty || paths.every((p) => !hasMediaPath(p))) return 'Choose a video first (Media).';
  final seen = <String>{};
  for (var i = 0; i < paths.length; i++) {
    final p = paths[i];
    if (!seen.add(p)) continue;
    final label = paths.length > 1 ? 'Video clip ${i + 1}' : 'The video clip';
    if (!hasMediaPath(p)) return '$label has no file. Choose it again in Media, then export.';
    if (p.startsWith('content://')) continue;
    if (!readable(p)) {
      return '$label for this project is no longer on this phone (${p.split('/').last}). '
          'It may have been deleted or the app was reinstalled. Choose the video again in Media, then export.';
    }
  }
  return null;
}

/// Drops optional audio inputs (background music, voiceover) whose path is blank or unreadable, so the
/// native mixer never receives "" or a stale file. The video still exports with the remaining audio.
Map<String, Object?> sanitizeExportAudio(Map<String, Object?> args, bool Function(String path) readable) {
  final out = Map<String, Object?>.from(args);
  final bg = out['bgAudio'];
  if (bg != null && (!hasMediaPath(bg) || !readable('$bg'))) out.remove('bgAudio');
  final vo = out['voiceover'];
  if (vo is Map) {
    final p = vo['path'];
    if (!hasMediaPath(p) || !readable('$p')) out.remove('voiceover');
  } else if (vo != null) {
    out.remove('voiceover');
  }
  final vos = out['voiceovers'];
  if (vos is List) {
    final kept = [
      for (final e in vos)
        if (e is Map && hasMediaPath(e['path']) && readable('${e['path']}')) e,
    ];
    if (kept.isEmpty) {
      out.remove('voiceovers');
    } else {
      out['voiceovers'] = kept;
      out['voiceover'] ??= kept.first;
    }
  } else if (vos != null) {
    out.remove('voiceovers');
  }
  return out;
}


// ---------------------------------------------------------------- v2.1.2 clip replacement / re-link
/// JSON-pointer edits applied when the project's main video is picked, replaced or re-linked: the new clip's
/// duration, a full-length trim and NO stale multi-clip segments (they may still point at a clip that was
/// deleted by an uninstall, which kept export failing even after re-picking the video).
List<(String, Object)> clipReplacementEdits(double durationSec) => [
      ('/video/sourceDuration', durationSec.isFinite && durationSec > 0 ? durationSec : 0),
      ('/video/trimStart', 0),
      ('/video/trimEnd', 0),
      ('/video/segments', const <Object>[]),
    ];

/// Applies [clipReplacementEdits] through [set] (EditorSession.set). Returns false when any edit was rejected.
bool applyClipReplacement(bool Function(String pointer, Object? value) set, double durationSec) {
  var ok = true;
  for (final (p, v) in clipReplacementEdits(durationSec)) {
    ok = set(p, v) && ok;
  }
  return ok;
}

/// True when a video project's main clip is set but no longer readable on this phone (needs a re-link).
bool clipNeedsRelink(Object? clip, bool Function(String path) readable) {
  if (!hasMediaPath(clip)) return false;
  final p = '$clip'.trim();
  if (p.startsWith('content://')) return false;
  return !readable(p);
}

/// Segments to export. Explicit segments win, except when EVERY segment points at a missing file while the
/// project's main [clip] IS readable (stale paths left over from a deleted clip): then the main clip is exported
/// with the project's own trim (clamped to its duration) instead of failing.
List<VideoSegment> exportSegments(Map<String, dynamic> video, String clip, double trimStart, double trimEnd, bool Function(String path) readable) {
  bool ok(String p) => hasMediaPath(p) && (p.startsWith('content://') || readable(p));
  final explicit = [for (final s in (video['segments'] as List?) ?? const []) VideoSegment.fromJson(s)].whereType<VideoSegment>().toList();
  if (explicit.isNotEmpty && !(explicit.every((s) => !ok(s.path)) && ok(clip))) return explicit;
  final single = Map<String, dynamic>.from(video)..remove('segments');
  final dur = ((single['sourceDuration'] as num?) ?? 0).toDouble();
  final a = ((single['trimStart'] as num?) ?? 0).toDouble();
  if (dur > 0 && a >= dur) single['trimStart'] = 0;
  final b = ((single['trimEnd'] as num?) ?? 0).toDouble();
  if (dur > 0 && b > dur) single['trimEnd'] = dur;
  final fromDoc = segmentsOf(single, clip);
  if (fromDoc.isNotEmpty) return fromDoc;
  final s = (trimStart * 1000).round(), e = (trimEnd * 1000).round();
  return e > s ? [VideoSegment(clip, s, e)] : const [];
}
