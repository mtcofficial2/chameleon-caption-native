import 'dart:math' as math;

/// v2.5.2 caption-card motion: blink the small red BREAKING pill + publisher typing. Mirrors core/render/caption_motion.*.

enum CardMotion {
  none('none', 'Off'),
  breakingNews('breakingNews', 'Breaking News Blink');

  const CardMotion(this.id, this.label);
  final String id, label;
  static CardMotion fromId(Object? id) {
    if (id == 'breakingNews' || id == 'breakingNewsBlink') return breakingNews;
    return none;
  }
}

enum WordMotion {
  glowPulse('glowPulse', 'Glow Pulse'),
  pop('pop', 'Pop'),
  shimmer('shimmer', 'Shimmer'),
  colorWave('colorWave', 'Color Wave');

  const WordMotion(this.id, this.label);
  final String id, label;
  static WordMotion fromId(Object? id) => values.firstWhere((a) => a.id == id, orElse: () => glowPulse);
}

const highlightSwatches = <(String, String)>[
  ('#FFD60A', 'Alert Yellow'),
  ('#FF3B30', 'Broadcast Red'),
  ('#00E5FF', 'Electric Cyan'),
  ('#30D158', 'Neon Green'),
  ('#FF9F0A', 'Vivid Orange'),
  ('#FFFFFF', 'Pure White'),
];

const kMotionSpeedMin = 0.25;
const kMotionSpeedMax = 3.0;
const kBlinkPeriodMs = 640.0;
const kTypingCps = 14.0;
const kTypingHoldMs = 1200.0;
const kTypingGapMs = 280.0;

double clampMotionSpeed(num? v) {
  final n = (v ?? 1).toDouble();
  if (n.isNaN) return 1;
  return n.clamp(kMotionSpeedMin, kMotionSpeedMax);
}

double blinkSpeedOf(Map<String, dynamic> doc) {
  final o = doc['overlay'];
  if (o is! Map) return 1;
  if (o['blinkSpeed'] is num) return clampMotionSpeed(o['blinkSpeed'] as num);
  return switch (o['cardMotionSpeed']) {
    'slow' => 0.62,
    'fast' => 1.55,
    _ => 1.0,
  };
}

bool publisherTypingOf(Map<String, dynamic> doc) {
  final v = (doc['overlay'] as Map?)?['publisherTyping'];
  return v == true || v == 'typing' || v == 'on';
}

double typingSpeedOf(Map<String, dynamic> doc) {
  final o = doc['overlay'];
  if (o is Map && o['typingSpeed'] is num) return clampMotionSpeed(o['typingSpeed'] as num);
  return 1;
}

String formatSpeed(double s) {
  final v = (clampMotionSpeed(s) * 100).round() / 100;
  if (((v * 10).round() - v * 10).abs() < 0.001) return '${v.toStringAsFixed(1)}x';
  return '${v.toStringAsFixed(2)}x';
}

List<String> publisherWords(String text) {
  return text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
}

class PublisherHighlight {
  const PublisherHighlight({this.indices = const [], this.words = const [], this.color = '#FFD60A', this.style = WordMotion.glowPulse});
  final List<int> indices;
  final List<String> words;
  final String color;
  final WordMotion style;
  bool get active => indices.isNotEmpty || words.isNotEmpty;

  factory PublisherHighlight.of(Map<String, dynamic>? overlay) {
    final raw = overlay?['publisherHighlight'];
    if (raw is! Map) return const PublisherHighlight();
    final idx = [for (final v in (raw['indices'] as List?) ?? const []) if (v is num && v >= 0) v.round()];
    final words = [for (final v in (raw['words'] as List?) ?? const []) if (v is String && v.isNotEmpty) v];
    return PublisherHighlight(
      indices: idx,
      words: words,
      color: raw['color'] is String ? raw['color'] as String : '#FFD60A',
      style: WordMotion.fromId(raw['style']),
    );
  }

  Map<String, Object> toJson() => {
        'indices': indices,
        'words': words,
        'color': color,
        'style': style.id,
      };

  bool isOn(int index, String word) => indices.contains(index) || words.contains(word);

  PublisherHighlight toggle(int index, String word) {
    final on = isOn(index, word);
    final nextIdx = [...indices]..removeWhere((i) => i == index);
    final nextWords = [...words]..removeWhere((w) => w == word);
    if (!on) {
      nextIdx.add(index);
      nextWords.add(word);
    }
    nextIdx.sort();
    return PublisherHighlight(indices: nextIdx, words: nextWords, color: color, style: style);
  }

  PublisherHighlight copyWith({List<int>? indices, List<String>? words, String? color, WordMotion? style}) =>
      PublisherHighlight(indices: indices ?? this.indices, words: words ?? this.words, color: color ?? this.color, style: style ?? this.style);
}

CardMotion cardMotionOf(Map<String, dynamic> doc) => CardMotion.fromId((doc['overlay'] as Map?)?['cardMotion']);
PublisherHighlight highlightOf(Map<String, dynamic> doc) => PublisherHighlight.of((doc['overlay'] as Map?)?.cast<String, dynamic>());

bool captionMotionActive(Map<String, dynamic> doc) => cardMotionOf(doc) != CardMotion.none || publisherTypingOf(doc);

double blinkPeriodMs(double blinkSpeed) => kBlinkPeriodMs / clampMotionSpeed(blinkSpeed);

bool breakingBlinkOn(double ms, double blinkSpeed) {
  final period = blinkPeriodMs(blinkSpeed);
  return ms % period < period * 0.5;
}

double typingCharsPerSec(double typingSpeed) => kTypingCps * clampMotionSpeed(typingSpeed);

class TypingReveal {
  const TypingReveal({required this.visible, required this.cursor, required this.complete});
  final int visible;
  final bool cursor;
  final bool complete;
}

TypingReveal typingReveal(double ms, double typingSpeed, int totalChars) {
  if (totalChars <= 0) return const TypingReveal(visible: 0, cursor: false, complete: true);
  final cps = typingCharsPerSec(typingSpeed);
  final typeMs = totalChars / cps * 1000.0;
  final cycle = typeMs + kTypingHoldMs + kTypingGapMs;
  final t = ms % math.max(1.0, cycle);
  final caretOn = ms % 530.0 < 530.0 * 0.62;
  if (t < typeMs) {
    final vis = math.min(totalChars, (t / 1000.0 * cps).floor());
    return TypingReveal(visible: vis, cursor: caretOn, complete: vis >= totalChars);
  }
  if (t < typeMs + kTypingHoldMs) return TypingReveal(visible: totalChars, cursor: caretOn, complete: true);
  return TypingReveal(visible: 0, cursor: caretOn, complete: false);
}

/// Keep highlight indices aligned with the current publisher words after an edit.
PublisherHighlight remapHighlight(PublisherHighlight h, String publisher) {
  final words = publisherWords(publisher);
  final idx = <int>[];
  final kept = <String>[];
  for (var i = 0; i < words.length; i++) {
    if (h.isOn(i, words[i]) || h.words.contains(words[i])) {
      idx.add(i);
      kept.add(words[i]);
    }
  }
  return h.copyWith(indices: idx, words: kept);
}

String publisherTextOf(Map<String, dynamic> doc) {
  for (final b in (doc['blocks'] as List?) ?? const []) {
    if (b is Map && b['role'] == 'masthead') return '${b['text'] ?? ''}';
  }
  return '';
}

/// Discrete blink / typing state used to skip redundant overlay rasters during export.
class OverlayAnimState {
  const OverlayAnimState({required this.pillVisible, required this.typedCharCount, required this.cursorVisible});
  final bool pillVisible;
  final int typedCharCount;
  final bool cursorVisible;
  String get key => '${pillVisible ? 1 : 0}|$typedCharCount|${cursorVisible ? 1 : 0}';

  @override
  bool operator ==(Object other) => other is OverlayAnimState && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

OverlayAnimState overlayAnimState(Map<String, dynamic> doc, double ms) {
  final blink = cardMotionOf(doc) == CardMotion.breakingNews;
  final typing = publisherTypingOf(doc);
  final pill = !blink || breakingBlinkOn(ms, blinkSpeedOf(doc));
  final total = publisherTextOf(doc).runes.length;
  if (!typing) return OverlayAnimState(pillVisible: pill, typedCharCount: total, cursorVisible: false);
  final reveal = typingReveal(ms, typingSpeedOf(doc), total);
  return OverlayAnimState(pillVisible: pill, typedCharCount: reveal.visible, cursorVisible: reveal.cursor);
}

/// Unique discrete overlay states across a clip (Breaking News Blink has exactly 2).
int overlayAnimUniqueStates(Map<String, dynamic> doc, {required int durationMs, int fps = 30}) {
  final keys = <String>{};
  final step = 1000 / fps;
  for (var ms = 0.0; ms < durationMs; ms += step) {
    keys.add(overlayAnimState(doc, ms).key);
  }
  return keys.length;
}

/// Overlay rasters when a texture / bitmap cache reuses a previously rendered state.
int overlayAnimRasterCount(Map<String, dynamic> doc, {required int durationMs, int fps = 30, int cacheSize = 8}) {
  final cache = <String>{};
  var n = 0;
  final step = 1000 / fps;
  for (var ms = 0.0; ms < durationMs; ms += step) {
    final key = overlayAnimState(doc, ms).key;
    if (cache.contains(key)) continue;
    n++;
    cache.add(key);
    if (cache.length > cacheSize) cache.remove(cache.first);
  }
  return n;
}

Map<String, Object?> captionMotionExportArgs(Map<String, dynamic> doc, {required String overlayJson, Map<String, String>? assets}) {
  if (!captionMotionActive(doc)) return const {};
  return {
    'captionMotion': true,
    'overlayJson': overlayJson,
    if (assets != null && assets.isNotEmpty) 'overlayAssets': assets,
  };
}
