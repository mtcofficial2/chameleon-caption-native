import 'dart:convert';
import 'dart:math' as math;

/// Wave 2 Phase C pure logic (mirrored by document.cpp / renderer.cpp and Wave2cGraphics.kt + VideoExporter.kt):
/// blurred background fill, colour & lighting grade, photo-to-video Ken Burns motion, clip transitions + freeze frames,
/// privacy blur / pixelate boxes.

double _d(Object? v, double fb) => v is num && v.isFinite ? v.toDouble() : fb;
double _r3(double v) => (v * 1000).round() / 1000;
String _uid(String prefix) => prefix + DateTime.now().microsecondsSinceEpoch.toString();

// ---------------------------------------------------------------- #6 Blurred background fill
class BlurFill {
  const BlurFill({this.enabled = false, this.radius = 0.5});
  final bool enabled;
  final double radius; // 0..1 (soft .. strong)
  factory BlurFill.of(Map<String, dynamic>? v) => BlurFill(enabled: v?['blurBg'] == true, radius: _d(v?['blurRadius'], 0.5).clamp(0.0, 1.0));
  /// Whether the fill shows: only behind a contained ("Show full video") clip.
  bool activeFor(String? fit) => enabled && fit == 'contain';
  /// Preview Gaussian sigma (logical px at [shortSide]) matching the exporter's (0.015 + 0.06 r) * min(w, h) tap radius.
  double sigma(double shortSide) => (0.015 + 0.06 * radius) * shortSide / 2;
  static const presets = <(String, double)>[('Soft', 0.2), ('Medium', 0.5), ('Strong', 0.9)];
}

// ---------------------------------------------------------------- #7 Colour & lighting grade
enum GradePreset {
  none('none', 'Normal', 0, 1, 1, 0, 0),
  crisp('crisp', 'Crisp', 0.03, 1.15, 1.12, 0, 0),
  cinematic('cinematic', 'Cinematic', -0.03, 1.12, 0.85, 0.08, 0.35),
  bw('bw', 'B&W', 0, 1.1, 0, 0, 0.2),
  warm('warm', 'Warm', 0.02, 1.03, 1.08, 0.18, 0);

  const GradePreset(this.id, this.label, this.brightness, this.contrast, this.saturation, this.warmth, this.vignette);
  final String id, label;
  final double brightness, contrast, saturation, warmth, vignette;
  static GradePreset fromId(Object? id) => values.firstWhere((p) => p.id == id, orElse: () => none);
}

const gradeWarmthShift = 0.2, vignetteStrength = 0.85, vignetteInner = 0.35, vignetteOuter = 1.0;

class ColorGrade {
  const ColorGrade({this.preset = 'none', this.brightness = 0, this.contrast = 1, this.saturation = 1, this.warmth = 0, this.vignette = 0});
  final String preset;
  final double brightness, contrast, saturation, warmth, vignette;

  factory ColorGrade.fromPreset(GradePreset p) =>
      ColorGrade(preset: p.id, brightness: p.brightness, contrast: p.contrast, saturation: p.saturation, warmth: p.warmth, vignette: p.vignette);

  /// Same clamping as readGrade in document.cpp (missing sliders take the preset's values).
  factory ColorGrade.fromJson(Object? m) {
    if (m is! Map) return const ColorGrade();
    final p = GradePreset.fromId(m['preset']);
    return ColorGrade(
      preset: p.id,
      brightness: _r3(_d(m['brightness'], p.brightness).clamp(-0.5, 0.5)),
      contrast: _r3(_d(m['contrast'], p.contrast).clamp(0.5, 1.5)),
      saturation: _r3(_d(m['saturation'], p.saturation).clamp(0.0, 2.0)),
      warmth: _r3(_d(m['warmth'], p.warmth).clamp(-0.5, 0.5)),
      vignette: _r3(_d(m['vignette'], p.vignette).clamp(0.0, 1.0)),
    );
  }

  Map<String, Object> toJson() => {'preset': preset, 'brightness': brightness, 'contrast': contrast, 'saturation': saturation, 'warmth': warmth, 'vignette': vignette};

  bool get isIdentity => colorIsIdentity && vignette < 1e-6;
  bool get colorIsIdentity => brightness.abs() < 1e-6 && (contrast - 1).abs() < 1e-6 && (saturation - 1).abs() < 1e-6 && warmth.abs() < 1e-6;

  ColorGrade copyWith({double? brightness, double? contrast, double? saturation, double? warmth, double? vignette}) => ColorGrade(
        preset: preset,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        saturation: saturation ?? this.saturation,
        warmth: warmth ?? this.warmth,
        vignette: vignette ?? this.vignette,
      );

  /// Exact 4x5 matrix (Flutter ColorFilter.matrix: offsets in 0..255) of brightness -> contrast -> saturation -> warmth,
  /// the same affine chain gradePixel (C++) and the GLES shader apply before their final clamp.
  List<double> matrix() {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final c = contrast, s = saturation;
    final k = c * brightness + 0.5 * (1 - c); // contrast(brightness(x)) = c x + k
    final sr = (1 - s) * lr, sg = (1 - s) * lg, sb = (1 - s) * lb;
    final rows = [
      [sr + s, sg, sb],
      [sr, sg + s, sb],
      [sr, sg, sb + s],
    ];
    final w = warmth * gradeWarmthShift;
    final shift = [w, 0.0, -w];
    final out = <double>[];
    for (var i = 0; i < 3; i++) {
      final r = rows[i];
      final off = (r[0] + r[1] + r[2]) * k + shift[i];
      out.addAll([r[0] * c, r[1] * c, r[2] * c, 0, off * 255]);
    }
    out.addAll([0, 0, 0, 1, 0]);
    return out;
  }

  /// Applies [matrix] to one RGB triple in 0..1 (clamped), for tests and C++ parity checks.
  List<double> apply(double r, double g, double b) {
    final m = matrix();
    return [for (var i = 0; i < 3; i++) (m[i * 5] * r + m[i * 5 + 1] * g + m[i * 5 + 2] * b + m[i * 5 + 4] / 255).clamp(0.0, 1.0)];
  }

  /// Vignette darkening (0 = none) at normalized frame position (u, v): smoothstep(0.35, 1.0, |d| / sqrt2) * 0.85 * vignette.
  double vignetteAt(double u, double v) {
    if (vignette <= 0) return 0;
    final dx = u * 2 - 1, dy = v * 2 - 1;
    final d = math.sqrt(dx * dx + dy * dy) / math.sqrt2;
    final t = ((d - vignetteInner) / (vignetteOuter - vignetteInner)).clamp(0.0, 1.0);
    return vignette * vignetteStrength * t * t * (3 - 2 * t);
  }
}

ColorGrade gradeOf(Map<String, dynamic> doc) => ColorGrade.fromJson(doc['grade']);

// ---------------------------------------------------------------- #8 Photo -> video (Ken Burns)
enum MotionStyle {
  /// v2.1.4 default: one slow cosine "breathe" 1.0x -> ~1.14x (peak at the midpoint) -> 1.0x.
  zoomInOut('zoomInOut', 'Zoom In & Out'),
  zoomIn('zoomIn', 'Zoom in'),
  zoomOut('zoomOut', 'Zoom out'),
  panLeft('panLeft', 'Pan left'),
  panRight('panRight', 'Pan right'),
  still('still', 'Still');

  const MotionStyle(this.id, this.label);
  final String id, label;
  static MotionStyle fromId(Object? id) => values.firstWhere((m) => m.id == id, orElse: () => zoomInOut);
}

/// Quick duration chips (seconds); any whole value in [motionMinSec]..[motionMaxSec] is allowed.
const motionDurations = [5, 8, 12, 15, 30, 60];
const motionDefaultSec = 8, motionMinSec = 3, motionMaxSec = 120;
const kenBurnsZoom = 0.14, kenBurnsPan = 0.06, motionFps = 30;

class MotionSettings {
  const MotionSettings({this.style = MotionStyle.zoomInOut, this.durationSec = motionDefaultSec});
  final MotionStyle style;
  final int durationSec;
  /// Backward compatible: a missing / odd value falls back to Zoom In & Out / 8 s (the C++ core reads the same range).
  factory MotionSettings.fromJson(Object? m) {
    if (m is! Map) return const MotionSettings();
    final d = m['durationSec'];
    final ok = d is num && d == d.roundToDouble() && d >= motionMinSec && d <= motionMaxSec;
    return MotionSettings(style: MotionStyle.fromId(m['style']), durationSec: ok ? d.toInt() : motionDefaultSec);
  }
  Map<String, Object> toJson() => {'style': style.id, 'durationSec': durationSec};
  MotionSettings copyWith({MotionStyle? style, int? durationSec}) =>
      MotionSettings(style: style ?? this.style, durationSec: (durationSec ?? this.durationSec).clamp(motionMinSec, motionMaxSec));
  int get frames => durationSec * motionFps;
  /// "8s · Zoom In & Out"
  String get summary => '${durationSec}s · ${style.label}';
}

/// Smooth ease-in-out cosine breathe over [t] 0..1: 0 at both ends, 1 at t = 0.5.
double breathe(double t) => 0.5 - 0.5 * math.cos(2 * math.pi * t.clamp(0.0, 1.0));

/// A template counts as a video template when it is a video design or carries a photo -> video motion.
bool isVideoTemplate(Map<String, dynamic> tpl) => tpl['kind'] == 'video' || ((tpl['document'] as Map?)?['motion'] is Map);

/// The reel motion stored in a template (default Zoom In & Out / 8 s).
MotionSettings templateMotion(Map<String, dynamic> tpl) => MotionSettings.fromJson((tpl['document'] as Map?)?['motion']);

/// Copy of a photo / card template that carries the photo-to-video motion ([motion] or the template's own, else the default).
Map<String, dynamic> templateAsVideo(Map<String, dynamic> tpl, {MotionSettings? motion}) {
  final copy = jsonDecode(jsonEncode(tpl)) as Map<String, dynamic>;
  if (copy['kind'] == 'video') return copy;
  final doc = Map<String, dynamic>.from((copy['document'] as Map?) ?? const {});
  doc['motion'] = (motion ?? templateMotion(copy)).toJson();
  copy['document'] = doc;
  return copy;
}

double easeInOutSine(double t) => 0.5 - 0.5 * math.cos(math.pi * t.clamp(0.0, 1.0));

/// (scale, dx, dy) of the photo at progress [t] 0..1; dx / dy are fractions of the frame (Wave2c.kenBurns in Kotlin).
(double, double, double) kenBurnsAt(MotionStyle s, double t) {
  final e = easeInOutSine(t);
  return switch (s) {
    MotionStyle.zoomInOut => (1 + kenBurnsZoom * breathe(t), 0.0, 0.0),
    MotionStyle.zoomIn => (1 + kenBurnsZoom * e, 0.0, 0.0),
    MotionStyle.zoomOut => (1 + kenBurnsZoom - kenBurnsZoom * e, 0.0, 0.0),
    MotionStyle.panLeft => (1 + kenBurnsZoom, kenBurnsPan - 2 * kenBurnsPan * e, 0.0),
    MotionStyle.panRight => (1 + kenBurnsZoom, -kenBurnsPan + 2 * kenBurnsPan * e, 0.0),
    MotionStyle.still => (1.0, 0.0, 0.0),
  };
}

/// True when the zoomed / panned photo still covers the whole frame (no empty edge) for a cover-fitted photo.
bool kenBurnsCovers(MotionStyle s, double t) {
  final (k, dx, dy) = kenBurnsAt(s, t);
  final margin = (k - 1) / 2;
  return dx.abs() <= margin + 1e-9 && dy.abs() <= margin + 1e-9;
}

// ---------------------------------------------------------------- #9 Transitions & freeze frames
enum ClipTransition {
  none('none', 'None'),
  crossfade('crossfade', 'Crossfade'),
  dipToBlack('dipToBlack', 'Dip to black');

  const ClipTransition(this.id, this.label);
  final String id, label;
  static ClipTransition fromId(Object? id) => values.firstWhere((t) => t.id == id, orElse: () => none);
}

const transitionMsMin = 200, transitionMsMax = 800, transitionMsDefault = 400;
int clampTransitionMs(Object? v) => v is num && v.isFinite ? v.round().clamp(transitionMsMin, transitionMsMax) : transitionMsDefault;

/// Dip-to-black brightness at [msInto] of a clip [lenMs] long (fade out the last T/2, fade in the first T/2).
double dipFactor(double msInto, double lenMs, double tMs, {required bool first, required bool last}) {
  final half = tMs / 2;
  if (half <= 0) return 1;
  var f = 1.0;
  if (!first) f = math.min(f, (msInto / half).clamp(0.0, 1.0));
  if (!last) f = math.min(f, ((lenMs - msInto) / half).clamp(0.0, 1.0));
  return f;
}

/// Weight of the previous clip's held last frame [msInto] the next clip during a crossfade.
double crossfadePrev(double msInto, double tMs, {required bool first}) => first || tMs <= 0 ? 0 : (1 - msInto / tMs).clamp(0.0, 1.0);

const freezeMsMin = 1000, freezeMsMax = 5000, freezeMsDefault = 2500, maxFreezeFrames = 20, maxCallout = 40;

class FreezeFrame {
  const FreezeFrame({required this.id, required this.atMs, this.durationMs = freezeMsDefault, this.callout = ''});
  final String id;
  final int atMs, durationMs;
  final String callout;
  static FreezeFrame? fromJson(Object? m) {
    if (m is! Map || m['atMs'] is! num) return null;
    final c = m['callout'] is String ? m['callout'] as String : '';
    return FreezeFrame(
      id: m['id'] is String && (m['id'] as String).trim().isNotEmpty ? m['id'] as String : 'fz',
      atMs: math.max(0, (m['atMs'] as num).round()),
      durationMs: m['durationMs'] is num ? (m['durationMs'] as num).round().clamp(freezeMsMin, freezeMsMax) : freezeMsDefault,
      callout: c.runes.length > maxCallout ? String.fromCharCodes(c.runes.take(maxCallout)) : c,
    );
  }
  Map<String, Object> toJson() => {'id': id, 'atMs': atMs, 'durationMs': durationMs, 'callout': callout};
  FreezeFrame copyWith({int? atMs, int? durationMs, String? callout}) =>
      FreezeFrame(id: id, atMs: atMs ?? this.atMs, durationMs: (durationMs ?? this.durationMs).clamp(freezeMsMin, freezeMsMax), callout: callout ?? this.callout);
}

List<FreezeFrame> freezeFramesOf(Map<String, dynamic>? v) {
  final out = [for (final f in (v?['freezeFrames'] as List?) ?? const []) FreezeFrame.fromJson(f)].whereType<FreezeFrame>().toList();
  out.sort((a, b) => a.atMs.compareTo(b.atMs));
  return out;
}

/// Inserts a freeze at [atMs] (replacing one within 100 ms), sorted, at most [maxFreezeFrames].
List<FreezeFrame> addFreezeAt(List<FreezeFrame> list, int atMs, {int durationMs = freezeMsDefault, String callout = '', String? id}) {
  final at = math.max(0, atMs);
  final kept = list.where((f) => (f.atMs - at).abs() >= 100).toList();
  if (kept.length >= maxFreezeFrames) return list;
  kept.add(FreezeFrame(id: id ?? _uid('fz'), atMs: at, durationMs: durationMs.clamp(freezeMsMin, freezeMsMax), callout: callout));
  kept.sort((a, b) => a.atMs.compareTo(b.atMs));
  return kept;
}

List<FreezeFrame> removeFreeze(List<FreezeFrame> list, String id) => list.where((f) => f.id != id).toList();
List<FreezeFrame> updateFreeze(List<FreezeFrame> list, FreezeFrame f) => [for (final x in list) x.id == f.id ? f : x];

int totalFreezeMs(List<FreezeFrame> list, {int? withinMs}) => list.where((f) => withinMs == null || f.atMs < withinMs).fold(0, (t, f) => t + f.durationMs);

/// Exported length (ms) of a [timelineMs] edit at [speed] with its freezes held.
double outputMsWithFreezes(List<FreezeFrame> list, double timelineMs, double speed) => timelineMs / speed + totalFreezeMs(list, withinMs: timelineMs.ceil());

/// Output position (ms) -> (edit-timeline ms, active freeze or null): what the exporter shows at that moment.
(double, FreezeFrame?) timelineAtOutput(List<FreezeFrame> list, double outMs, double speed) {
  var shift = 0.0;
  for (final f in list) {
    final start = f.atMs / speed + shift;
    if (outMs < start) break;
    if (outMs < start + f.durationMs) return (f.atMs.toDouble(), f);
    shift += f.durationMs;
  }
  return ((outMs - shift) * speed, null);
}

// ---------------------------------------------------------------- #10 Privacy boxes
enum PrivacyStyle {
  blur('blur', 'Blur'),
  pixelate('pixelate', 'Pixelate'),
  /// v2.2.2: opaque redaction bar in [PrivacyBox.color].
  solid('solid', 'Solid');

  const PrivacyStyle(this.id, this.label);
  final String id, label;
  static PrivacyStyle fromId(Object? id) => id == 'pixelate' ? pixelate : id == 'solid' ? solid : blur;
}

const privacyMin = 0.05, privacyMax = 0.9, privacyStrengthDefault = 0.7, maxPrivacyBoxes = 8;
const redactionDefaultColor = '#000000';
/// Quick swatches for solid redaction bars.
const redactionSwatches = ['#000000', '#3A3A3C', '#FFFFFF', '#D92D20', '#FFD60A'];

/// "#RRGGBB" upper-cased, or [fallback] (hexColorOr in document.cpp).
String normalizeHex(Object? v, [String fallback = redactionDefaultColor]) {
  if (v is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v)) return fallback;
  return v.toUpperCase();
}

const _keep = Object();

class PrivacyBox {
  const PrivacyBox({required this.id, this.style = PrivacyStyle.blur, this.x = 0.35, this.y = 0.3, this.w = 0.3, this.h = 0.2, this.strength = privacyStrengthDefault, this.color = redactionDefaultColor, this.startMs, this.endMs});
  final String id;
  final PrivacyStyle style;
  final double x, y, w, h, strength;
  /// v2.2.2 solid bar colour (#RRGGBB) and optional [startMs, endMs) window (edit-timeline ms).
  final String color;
  final int? startMs, endMs;

  bool get timed => startMs != null || endMs != null;
  bool isActiveAt(int ms) => (startMs == null || ms >= startMs!) && (endMs == null || ms < endMs!);

  /// Same clamping as readPrivacyBoxes in document.cpp: size 0.05..0.9, kept inside the frame, strength 0.2..1.
  factory PrivacyBox.clamped({required String id, PrivacyStyle style = PrivacyStyle.blur, double x = 0.35, double y = 0.3, double w = 0.3, double h = 0.2, double strength = privacyStrengthDefault, String color = redactionDefaultColor, int? startMs, int? endMs}) {
    final cw = w.clamp(privacyMin, privacyMax), ch = h.clamp(privacyMin, privacyMax);
    final a = startMs != null && startMs <= 0 ? null : startMs;
    final b = endMs != null && endMs >= 0 && (a == null || endMs - a >= 100) ? endMs : null;
    return PrivacyBox(
      id: id,
      style: style,
      w: _r3(cw),
      h: _r3(ch),
      x: _r3(math.min(x.clamp(0.0, 1.0), 1 - cw)),
      y: _r3(math.min(y.clamp(0.0, 1.0), 1 - ch)),
      strength: _r3(strength.clamp(0.2, 1.0)),
      color: normalizeHex(color),
      startMs: a,
      endMs: b,
    );
  }
  static PrivacyBox? fromJson(Object? m) {
    if (m is! Map) return null;
    int? ms(Object? v) => v is num && v.isFinite && v >= 0 ? v.round() : null;
    return PrivacyBox.clamped(
      id: m['id'] is String ? m['id'] as String : 'pb',
      style: PrivacyStyle.fromId(m['style']),
      x: _d(m['x'], 0.35),
      y: _d(m['y'], 0.3),
      w: _d(m['w'], 0.3),
      h: _d(m['h'], 0.2),
      strength: _d(m['strength'], privacyStrengthDefault),
      color: normalizeHex(m['color']),
      startMs: ms(m['startMs']),
      endMs: ms(m['endMs']),
    );
  }
  Map<String, Object> toJson() => {
        'id': id, 'style': style.id, 'x': x, 'y': y, 'w': w, 'h': h, 'strength': strength,
        if (style == PrivacyStyle.solid) 'color': color,
        if (startMs != null) 'startMs': startMs!,
        if (endMs != null) 'endMs': endMs!,
      };
  PrivacyBox copyWith({PrivacyStyle? style, double? x, double? y, double? w, double? h, double? strength, String? color, Object? startMs = _keep, Object? endMs = _keep}) =>
      PrivacyBox.clamped(id: id, style: style ?? this.style, x: x ?? this.x, y: y ?? this.y, w: w ?? this.w, h: h ?? this.h, strength: strength ?? this.strength, color: color ?? this.color,
          startMs: identical(startMs, _keep) ? this.startMs : startMs as int?, endMs: identical(endMs, _keep) ? this.endMs : endMs as int?);
  PrivacyBox moved(double dx, double dy) => copyWith(x: x + dx, y: y + dy);
  /// Resize from the bottom-right handle (top-left stays put).
  PrivacyBox resized(double dw, double dh) => PrivacyBox.clamped(id: id, style: style, x: x, y: y, w: math.min(w + dw, 1 - x), h: math.min(h + dh, 1 - y), strength: strength, color: color, startMs: startMs, endMs: endMs);
  /// Mosaic cell / blur radius in pixels for a frame [fw] x [fh] (privacyCellPx / privacyBlurRadiusPx in C++).
  int cellPx(double fw, double fh) => math.max(4, (strength * 0.06 * math.min(fw, fh)).round());
  int blurPx(double fw, double fh) => math.max(2, (strength * 0.04 * math.min(fw, fh)).round());
}

List<PrivacyBox> privacyBoxesOf(Map<String, dynamic> doc) => [for (final b in (doc['privacyBoxes'] as List?) ?? const []) PrivacyBox.fromJson(b)].whereType<PrivacyBox>().take(maxPrivacyBoxes).toList();

List<PrivacyBox> addPrivacyBox(List<PrivacyBox> list, PrivacyStyle style, {String? id}) {
  if (list.length >= maxPrivacyBoxes) return list;
  final n = list.length;
  return [...list, PrivacyBox.clamped(id: id ?? _uid('pb'), style: style, x: 0.35 + 0.04 * n, y: 0.3 + 0.04 * n)];
}

List<PrivacyBox> removePrivacyBox(List<PrivacyBox> list, String id) => list.where((b) => b.id != id).toList();
List<PrivacyBox> replacePrivacyBox(List<PrivacyBox> list, PrivacyBox b) => [for (final x in list) x.id == b.id ? b : x];

// ---------------------------------------------------------------- MP4 export arguments
/// Phase C keys added to the exportVideo call (VideoExporter.kt reads them).
Map<String, Object?> wave2cExportArgs(Map<String, dynamic> doc) {
  final v = (doc['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final g = gradeOf(doc);
  final boxes = privacyBoxesOf(doc);
  final fz = freezeFramesOf(v);
  final blur = BlurFill.of(v);
  final t = ClipTransition.fromId(v['transition']);
  return {
    'blurBg': blur.enabled,
    'blurRadius': blur.radius,
    if (!g.isIdentity) 'grade': g.toJson(),
    if (boxes.isNotEmpty) 'privacyBoxes': [for (final b in boxes) b.toJson()],
    'transition': t.id,
    'transitionMs': clampTransitionMs(v['transitionMs']),
    if (fz.isNotEmpty) 'freezeFrames': [for (final f in fz) f.toJson()],
  };
}
