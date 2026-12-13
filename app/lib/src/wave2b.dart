import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'engine/engine.dart';
import 'phase3.dart';
import 'ui/fonts.dart';

/// Wave 2 Phase B pure logic (mirrored by Wave2Graphics.kt for the MP4 burn-in): word-by-word subtitle
/// highlight, scrolling news ticker, timed lower-third speaker cards, custom fonts, .srt export and find/replace.

// ---------------------------------------------------------------- #1 Word-by-word highlight
enum WordHighlight {
  off('off', 'Off'),
  color('color', 'Color'),
  pop('pop', 'Pop');

  const WordHighlight(this.id, this.label);
  final String id, label;
  static WordHighlight fromId(Object? id) => values.firstWhere((w) => w.id == id, orElse: () => off);
}

const defaultHighlightColor = '#ffd60a';
const highlightColors = <String>['#ffd60a', '#22d3ee', '#4ade80', '#f472b6', '#fb923c', '#ffffff'];
const popScale = 1.15;

List<String> splitWords(String text) => text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

/// Spreads [startMs, endMs] across the words of [text] proportionally to character length (C++ interpolateWords).
List<SubtitleWord> interpolateWords(String text, int startMs, int endMs) {
  final ws = splitWords(text);
  if (ws.isEmpty) return const [];
  final end = math.max(endMs, startMs);
  final total = ws.fold<int>(0, (t, w) => t + math.max(1, w.runes.length));
  final span = (end - startMs).toDouble();
  var acc = 0;
  final out = <SubtitleWord>[];
  for (final w in ws) {
    final a = startMs + (span * acc / total).floor();
    acc += math.max(1, w.runes.length);
    out.add(SubtitleWord(w, a, startMs + (span * acc / total).floor()));
  }
  return out;
}

/// The cue's own (whisper) word timings while they still match its text, else interpolated timings.
List<SubtitleWord> wordsOf(SubtitleCue c) {
  if (c.words.isNotEmpty && listEquals([for (final w in c.words) w.text], splitWords(c.text))) return c.words;
  return interpolateWords(c.text, c.startMs, c.endMs);
}

/// Index of the word spoken at [ms] (held through short gaps until the next word starts), -1 before the first.
int activeWordIndex(List<SubtitleWord> words, int ms) {
  var hit = -1;
  for (var i = 0; i < words.length; i++) {
    if (words[i].startMs <= ms) {
      hit = i;
    } else {
      break;
    }
  }
  return hit;
}

// ---------------------------------------------------------------- #2 Scrolling news ticker
const tickerBarFraction = 0.058; // bar height / frame height
const tickerGapBars = 1.2; // gap between loops, in bar heights
const tickerSeparator = '   •   ';
const tickerColors = <String>['#d92d20', '#0750ad', '#141820', '#0f6a4c', '#f59e0b', '#7c3aed'];
const tickerSpeeds = <(String, String)>[('slow', 'Slow'), ('normal', 'Normal'), ('fast', 'Fast')];

class TickerSettings {
  const TickerSettings({this.enabled = false, this.items = const [], this.speed = 'normal', this.bgColor = '#d92d20', this.textColor = '#ffffff', this.label = 'BREAKING'});
  final bool enabled;
  final List<String> items;
  final String speed, bgColor, textColor, label;

  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  factory TickerSettings.fromJson(Object? m) {
    if (m is! Map) return const TickerSettings();
    final raw = m['items'];
    final items = raw is List ? [for (final x in raw) if (x is String && x.trim().isNotEmpty) x.trim()] : raw is String ? parseTickerItems(raw) : <String>[];
    String color(Object? v, String fb) => v is String && _hex.hasMatch(v) ? v.toLowerCase() : fb;
    final sp = m['speed'];
    return TickerSettings(
      enabled: m['enabled'] == true,
      items: items,
      speed: sp == 'slow' || sp == 'fast' ? sp as String : 'normal',
      bgColor: color(m['bgColor'], '#d92d20'),
      textColor: color(m['textColor'], '#ffffff'),
      label: m['label'] is String ? m['label'] as String : 'BREAKING',
    );
  }
  Map<String, Object> toJson() => {'enabled': enabled, 'items': items, 'speed': speed, 'bgColor': bgColor, 'textColor': textColor, 'label': label};
  TickerSettings copyWith({bool? enabled, List<String>? items, String? speed, String? bgColor, String? textColor, String? label}) => TickerSettings(
      enabled: enabled ?? this.enabled, items: items ?? this.items, speed: speed ?? this.speed, bgColor: bgColor ?? this.bgColor, textColor: textColor ?? this.textColor, label: label ?? this.label);

  String get text => items.join(tickerSeparator);
  /// Something to draw: on, with at least one headline or a badge.
  bool get visible => enabled && (items.isNotEmpty || label.trim().isNotEmpty);
  @override
  bool operator ==(Object other) => other is TickerSettings && other.enabled == enabled && listEquals(other.items, items) && other.speed == speed && other.bgColor == bgColor && other.textColor == textColor && other.label == label;
  @override
  int get hashCode => Object.hash(enabled, Object.hashAll(items), speed, bgColor, textColor, label);
}

/// "Roads closed • Schools shut" -> ['Roads closed', 'Schools shut'].
List<String> parseTickerItems(String s) => [for (final x in s.split('•')) if (x.trim().isNotEmpty) x.trim()];
String tickerItemsText(List<String> items) => items.join(' • ');

/// Scroll speed in px/s for a frame [width] px wide.
double tickerSpeedPx(String speed, double width) => width * switch (speed) { 'slow' => 0.08, 'fast' => 0.22, _ => 0.14 };

/// Left scroll offset in [0, loopPx) at [seconds] of playback; the strip repeats every [loopPx].
double tickerOffset(double seconds, double speedPx, double loopPx) {
  if (loopPx <= 0) return 0;
  final o = (seconds * speedPx) % loopPx;
  return o < 0 ? o + loopPx : o;
}

// ---------------------------------------------------------------- #3 Lower-third speaker cards
const lowerThirdAnimMs = 350;
const lowerThirdDefaultMs = 4000;
const lowerThirdColors = <String>['#d92d20', '#0750ad', '#ffd60a', '#0f6a4c', '#ffffff', '#7c3aed'];

class LowerThird {
  const LowerThird({required this.id, this.name = '', this.role = '', required this.startMs, required this.endMs, this.accentColor = '#d92d20', this.position = 'left'});
  final String id, name, role, accentColor, position;
  final int startMs, endMs;
  bool get right => position == 'right';

  static LowerThird? fromJson(Object? m) {
    if (m is! Map || m['startMs'] is! num || m['endMs'] is! num) return null;
    return LowerThird(
      id: '${m['id'] ?? ''}',
      name: '${m['name'] ?? ''}',
      role: '${m['role'] ?? ''}',
      startMs: (m['startMs'] as num).round(),
      endMs: (m['endMs'] as num).round(),
      accentColor: m['accentColor'] is String ? m['accentColor'] as String : '#d92d20',
      position: m['position'] == 'right' ? 'right' : 'left',
    );
  }

  Map<String, Object> toJson() => {'id': id, 'name': name, 'role': role, 'startMs': startMs, 'endMs': endMs, 'accentColor': accentColor, 'position': position};
  LowerThird copyWith({String? name, String? role, int? startMs, int? endMs, String? accentColor, String? position}) => LowerThird(
      id: id, name: name ?? this.name, role: role ?? this.role, startMs: startMs ?? this.startMs, endMs: endMs ?? this.endMs, accentColor: accentColor ?? this.accentColor, position: position ?? this.position);
  @override
  bool operator ==(Object other) => other is LowerThird && other.id == id && other.name == name && other.role == role && other.startMs == startMs && other.endMs == endMs && other.accentColor == accentColor && other.position == position;
  @override
  int get hashCode => Object.hash(id, name, role, startMs, endMs, accentColor, position);
}

List<LowerThird> lowerThirdsOf(Map<String, dynamic> video) =>
    [for (final m in (video['lowerThirds'] as List?) ?? const []) LowerThird.fromJson(m)].whereType<LowerThird>().toList()..sort((a, b) => a.startMs.compareTo(b.startMs));

/// 0 (hidden) .. 1 (fully in): ease-out cubic over 0.35 s after start and before end.
double lowerThirdProgress(LowerThird lt, int ms) {
  if (ms < lt.startMs || ms >= lt.endMs) return 0;
  final anim = math.min(lowerThirdAnimMs.toDouble(), (lt.endMs - lt.startMs) / 2);
  final p = math.min((ms - lt.startMs) / anim, (lt.endMs - ms) / anim).clamp(0.0, 1.0);
  return 1 - math.pow(1 - p, 3).toDouble();
}

String _ltId(List<LowerThird> l) {
  var n = l.length + 1;
  while (l.any((x) => x.id == 'lt$n')) {
    n++;
  }
  return 'lt$n';
}

List<LowerThird> addLowerThird(List<LowerThird> l, int atMs, {String name = 'Speaker name', String role = 'Title / affiliation'}) =>
    [...l, LowerThird(id: _ltId(l), name: name, role: role, startMs: math.max(0, atMs), endMs: math.max(0, atMs) + lowerThirdDefaultMs)]..sort((a, b) => a.startMs.compareTo(b.startMs));

/// Replaces the card with [lt.id]; keeps end > start (at least 500 ms) and the list sorted.
List<LowerThird> updateLowerThird(List<LowerThird> l, LowerThird lt) {
  final fixed = lt.endMs - lt.startMs < 500 ? lt.copyWith(endMs: lt.startMs + 500) : lt;
  return [for (final x in l) x.id == lt.id ? fixed : x]..sort((a, b) => a.startMs.compareTo(b.startMs));
}

List<LowerThird> removeLowerThird(List<LowerThird> l, String id) => [for (final x in l) if (x.id != id) x];

// ---------------------------------------------------------------- #4 Custom fonts (.ttf / .otf)
final _customToken = RegExp(r'^custom:[a-z0-9][a-z0-9-]{0,47}$');
bool isCustomFontToken(String t) => _customToken.hasMatch(t);

String fontSlug(String name) {
  var s = name.toLowerCase().replaceAll(RegExp(r'\.(ttf|otf)$'), '').replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  if (s.length > 40) s = s.substring(0, 40).replaceAll(RegExp(r'-+$'), '');
  return s.isEmpty ? 'font' : s;
}

/// A unique `custom:<slug>` token for [name] that is not in [taken].
String customFontToken(String name, Iterable<String> taken) {
  final base = 'custom:${fontSlug(name)}';
  final used = taken.toSet();
  if (!used.contains(base)) return base;
  for (var i = 2;; i++) {
    if (!used.contains('$base-$i')) return '$base-$i';
  }
}

/// sfnt signature check: TrueType 1.0, 'OTTO' (CFF OpenType), 'true' or 'ttcf'.
bool looksLikeFont(List<int> b) {
  if (b.length < 12) return false;
  final sig = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
  return sig == 0x00010000 || sig == 0x4F54544F || sig == 0x74727565 || sig == 0x74746366;
}

class CustomFont {
  const CustomFont(this.token, this.name, this.path);
  final String token, name, path;
  Map<String, String> toJson() => {'token': token, 'name': name, 'path': path};
  static CustomFont? fromJson(Object? m) =>
      m is Map && m['token'] is String && isCustomFontToken(m['token'] as String) && m['path'] is String ? CustomFont(m['token'] as String, '${m['name'] ?? m['token']}', m['path'] as String) : null;
  FontOption get option => FontOption(token, name, 'Custom');
}

/// Live picker state: imported fonts shown in the Font picker next to the bundled ones.
final customFonts = ValueNotifier<List<CustomFont>>(const []);

/// The Font picker's choices: bundled catalog then the user's imported fonts.
List<FontOption> fontChoices([List<CustomFont>? custom]) => [...allFonts, for (final f in custom ?? customFonts.value) f.option];

/// Imported fonts kept in the core's preference store ('custom_fonts' JSON list) and registered with the
/// C++ text engine under their `custom:<slug>` token on import and at every app start.
class CustomFontRegistry {
  CustomFontRegistry(this.engine, {this.readBytes});
  static const prefKey = 'custom_fonts';
  final ChameleonEngine engine;
  final Future<Uint8List?> Function(String path)? readBytes;

  List<CustomFont> load() {
    final raw = engine.getPref(prefKey);
    return raw is List ? [for (final m in raw) CustomFont.fromJson(m)].whereType<CustomFont>().toList() : <CustomFont>[];
  }

  void _save(List<CustomFont> l) {
    engine.setPref(prefKey, [for (final f in l) f.toJson()]);
    customFonts.value = List.unmodifiable(l);
  }

  /// Registers [bytes] (weights 400 and 700 share the file) and saves the font; null when the bytes are not a font.
  CustomFont? add(String name, String path, Uint8List bytes) {
    if (!looksLikeFont(bytes)) return null;
    final list = load();
    final token = customFontToken(name, list.map((f) => f.token));
    if (!engine.registerFont(token, 400, bytes)) return null;
    engine.registerFont(token, 700, bytes);
    final f = CustomFont(token, name.trim().isEmpty ? token.substring(7) : name.trim(), path);
    _save([...list, f]);
    return f;
  }

  CustomFont? remove(String token) {
    final list = load();
    final hit = list.where((f) => f.token == token).firstOrNull;
    _save([for (final f in list) if (f.token != token) f]);
    return hit;
  }

  /// App start: re-registers every saved font whose file is still on this device; returns how many loaded.
  Future<int> registerAll() async {
    final list = load();
    var n = 0;
    for (final f in list) {
      final b = await readBytes?.call(f.path);
      if (b != null && looksLikeFont(b) && engine.registerFont(f.token, 400, b)) {
        engine.registerFont(f.token, 700, b);
        n++;
      }
    }
    customFonts.value = List.unmodifiable(list);
    return n;
  }
}

// ---------------------------------------------------------------- #5 .srt export & find/replace
String srtFileName(String projectName) {
  final base = projectName.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return '${base.isEmpty ? 'subtitles' : base}.srt';
}

class ReplaceResult {
  const ReplaceResult(this.cues, this.matches, this.cuesChanged);
  final List<SubtitleCue> cues;
  final int matches, cuesChanged;
  String get summary => matches == 0 ? 'No matches found' : 'Replaced $matches match${matches == 1 ? '' : 'es'} across $cuesChanged cue${cuesChanged == 1 ? '' : 's'}';
}

/// Replaces every occurrence of [find] in every cue (text and word timings kept in step).
ReplaceResult findReplaceCues(List<SubtitleCue> cues, String find, String replace, {bool caseInsensitive = false}) {
  if (find.isEmpty) return ReplaceResult(cues, 0, 0);
  final re = RegExp(RegExp.escape(find), caseSensitive: !caseInsensitive);
  var matches = 0, changed = 0;
  final out = <SubtitleCue>[];
  for (final c in cues) {
    final n = re.allMatches(c.text).length;
    if (n == 0) {
      out.add(c);
      continue;
    }
    matches += n;
    changed++;
    final text = c.text.replaceAllMapped(re, (_) => replace);
    var words = const <SubtitleWord>[];
    if (c.words.isNotEmpty) {
      final toks = splitWords(text);
      if (toks.length == c.words.length) {
        words = [for (var i = 0; i < toks.length; i++) SubtitleWord(toks[i], c.words[i].startMs, c.words[i].endMs)];
      } else {
        words = interpolateWords(text, c.words.first.startMs, c.words.last.endMs);
      }
    }
    out.add(SubtitleCue(c.startMs, c.endMs, text, words));
  }
  return ReplaceResult(out, matches, changed);
}

// ---------------------------------------------------------------- MP4 export arguments
/// Phase B keys added to the exportVideo call (VideoExporter.kt reads them).
Map<String, Object?> wave2bExportArgs(Map<String, dynamic> v) {
  final t = TickerSettings.fromJson(v['ticker']);
  final lts = lowerThirdsOf(v);
  return {
    'wordHighlight': WordHighlight.fromId(v['wordHighlight']).id,
    'wordHighlightColor': v['wordHighlightColor'] is String ? v['wordHighlightColor'] : defaultHighlightColor,
    if (t.visible) 'ticker': t.toJson(),
    if (lts.isNotEmpty) 'lowerThirds': [for (final l in lts) l.toJson()],
  };
}
