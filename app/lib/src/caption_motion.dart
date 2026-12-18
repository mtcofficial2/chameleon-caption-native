import 'dart:math' as math;

/// v2.5.0 caption-card motion + publisher word highlight. Mirrors core/render/caption_motion.*.

enum CardMotion {
  none('none', 'None'),
  breakingNews('breakingNews', 'Breaking News'),
  livePulse('livePulse', 'Live Pulse'),
  slideIn('slideIn', 'Slide In'),
  cardShine('cardShine', 'Card Shine');

  const CardMotion(this.id, this.label);
  final String id, label;
  static CardMotion fromId(Object? id) => values.firstWhere((a) => a.id == id, orElse: () => none);
}

enum MotionSpeed {
  slow('slow', 'Slow'),
  normal('normal', 'Normal'),
  fast('fast', 'Fast');

  const MotionSpeed(this.id, this.label);
  final String id, label;
  static MotionSpeed fromId(Object? id) => values.firstWhere((a) => a.id == id, orElse: () => normal);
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
MotionSpeed motionSpeedOf(Map<String, dynamic> doc) => MotionSpeed.fromId((doc['overlay'] as Map?)?['cardMotionSpeed']);
PublisherHighlight highlightOf(Map<String, dynamic> doc) => PublisherHighlight.of((doc['overlay'] as Map?)?.cast<String, dynamic>());

bool captionMotionActive(Map<String, dynamic> doc) => cardMotionOf(doc) != CardMotion.none || highlightOf(doc).active;

/// Smooth 0..1 breath. Used by tests to prove the motion never hard-cuts on/off.
double breath(double ms, double periodMs) {
  if (periodMs <= 1) return 0.5;
  return 0.5 + 0.5 * math.sin(2 * math.pi * ms / periodMs);
}

double speedScale(MotionSpeed s) => s == MotionSpeed.slow ? 0.62 : s == MotionSpeed.fast ? 1.55 : 1.0;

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

Map<String, Object?> captionMotionExportArgs(Map<String, dynamic> doc, {required String overlayJson, Map<String, String>? assets}) {
  if (!captionMotionActive(doc)) return const {};
  return {
    'captionMotion': true,
    'overlayJson': overlayJson,
    if (assets != null && assets.isNotEmpty) 'overlayAssets': assets,
  };
}
