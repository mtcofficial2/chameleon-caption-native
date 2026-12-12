import '../engine/engine.dart';

/// Quote screenshot edits for a design's headline card.
///
/// Video posts keep the quote in /video; photo graphics (and text cards) keep it in the optional
/// /card object (same fields, same look, rendered by the same C++ code).
///
/// The C++ core re-validates the whole design after every single set(), and its rule is
/// "a quote needs both an asset id and an aspect". Setting the aspect and then the id one by one
/// therefore wipes each value as it lands, while both calls still report success. So the pair is
/// always written in ONE set of the whole object, which is also a single undo/redo step.
class QuoteEdit {
  QuoteEdit._();

  static const double minAspect = 0.2, maxAspect = 8.0;

  /// Default caption-card extras (mirrors cc::defaultCardSettings()).
  static Map<String, dynamic> defaultCard() => <String, dynamic>{
        'quoteAssetId': null,
        'quoteAspect': null,
        'quoteScale': 1,
        'tagPillEnabled': false,
        'watermarkEnabled': false,
        'watermarkText': '',
        'watermarkCorner': 'bottom-right',
        'watermarkOpacity': 0.35,
        'tagPillText': '',
        'tagPillColor': '#e5484d',
        'highlightColor': '#facc15',
        'highlightStyle': 'marker',
      };

  /// "video" for video posts, "card" for photo graphics and text cards.
  static String targetKey(Map<String, dynamic> doc) => doc['kind'] == 'video' ? 'video' : 'card';

  /// The object holding the quote fields (null when a video post has no video settings).
  static Map<String, dynamic>? settings(Map<String, dynamic> doc) {
    final key = targetKey(doc);
    final v = doc[key];
    if (v is Map) return Map<String, dynamic>.from(v);
    return key == 'card' ? defaultCard() : null;
  }

  static String? quoteId(Map<String, dynamic> doc) {
    final id = settings(doc)?['quoteAssetId'];
    return id is String && id.isNotEmpty ? id : null;
  }

  static double quoteScale(Map<String, dynamic> doc) => ((settings(doc)?['quoteScale'] as num?) ?? 1).toDouble();

  /// Puts the quote image [id] with pixel size [width] x [height] on the card.
  /// Returns null on success, or a short, human readable reason it did not stick.
  static String? apply(EditorSession s, {required String id, required double width, required double height}) {
    if (width <= 0 || height <= 0) return 'That image has no size';
    final key = targetKey(s.document);
    final v = settings(s.document);
    if (v == null) return 'This design has no headline card settings';
    final aspect = (width / height).clamp(minAspect, maxAspect).toDouble();
    final next = v
      ..['quoteAssetId'] = id
      ..['quoteAspect'] = aspect;
    if (!s.set('/$key', next)) return s.lastError ?? 'The editor rejected the image';
    if (quoteId(s.document) != id) return 'The image did not attach to the card';
    return null;
  }

  /// Removes the quote image (id and aspect together, one undo step).
  static bool clear(EditorSession s) {
    final key = targetKey(s.document);
    final v = settings(s.document);
    if (v == null) return false;
    final next = v
      ..['quoteAssetId'] = null
      ..['quoteAspect'] = null;
    return s.set('/$key', next);
  }

  static bool setScale(EditorSession s, double scale) {
    final key = targetKey(s.document);
    final v = settings(s.document);
    if (v == null) return false;
    return s.set('/$key', v..['quoteScale'] = scale);
  }
}

/// Editorial tag pill + ==keyword== highlight settings, stored in the optional /card object.
class CardEdit {
  CardEdit._();

  static const pillPresets = <(String, String, String)>[
    ('BREAKING', 'Breaking', '#e5484d'),
    ('EXCLUSIVE', 'Exclusive', '#f59e0b'),
    ('DEVELOPING', 'Developing', '#2563eb'),
    ('LIVE', 'Live', '#e5484d'),
  ];
  static const pillColors = <String>['#e5484d', '#f59e0b', '#2563eb', '#16a34a', '#111827', '#ffffff'];
  static const highlightColors = <String>['#facc15', '#e5484d', '#4f8cff', '#22c55e', '#f97316', '#ffffff'];

  static Map<String, dynamic> card(Map<String, dynamic> doc) {
    final c = doc['card'];
    return c is Map ? {...QuoteEdit.defaultCard(), ...Map<String, dynamic>.from(c)} : QuoteEdit.defaultCard();
  }

  /// Writes [changes] into /card in one validated set (one undo step).
  static bool update(EditorSession s, Map<String, Object?> changes) => s.set('/card', card(s.document)..addAll(changes));

  /// The pill preset currently shown: 'off', a preset label, or 'custom'.
  static String pillPreset(Map<String, dynamic> doc) {
    final c = card(doc);
    final t = '${c['tagPillText']}'.trim().toUpperCase();
    if (c['tagPillEnabled'] != true || t.isEmpty) return 'off';
    for (final p in pillPresets) {
      if (p.$1 == t) return p.$1;
    }
    return 'custom';
  }
}

/// ==keyword== helpers for the headline field.
class Highlight {
  Highlight._();

  /// Wraps the selected range of [text] in ==...== (or unwraps it when it is already wrapped).
  /// Returns the new text and the new selection. Leading/trailing spaces stay outside the markers.
  /// With no selection the word under the cursor is wrapped.
  static (String, int, int) toggle(String text, int start, int end) {
    if (start > end) (start, end) = (end, start);
    start = start.clamp(0, text.length);
    end = end.clamp(0, text.length);
    if (start == end) {
      var a = start, b = end;
      while (a > 0 && !_space(text[a - 1])) {
        a--;
      }
      while (b < text.length && !_space(text[b])) {
        b++;
      }
      if (a == b) return (text, start, end);
      start = a;
      end = b;
    }
    while (start < end && _space(text[start])) {
      start++;
    }
    while (end > start && _space(text[end - 1])) {
      end--;
    }
    if (start == end) return (text, start, end);
    final inner = text.substring(start, end);
    if (inner.length >= 4 && inner.startsWith('==') && inner.endsWith('==')) {
      final plain = inner.substring(2, inner.length - 2);
      return (text.replaceRange(start, end, plain), start, start + plain.length);
    }
    if (start >= 2 && end + 2 <= text.length && text.substring(start - 2, start) == '==' && text.substring(end, end + 2) == '==') {
      return (text.replaceRange(start - 2, end + 2, inner), start - 2, end - 2);
    }
    final wrapped = '==${inner.replaceAll('==', '')}==';
    return (text.replaceRange(start, end, wrapped), start, start + wrapped.length);
  }

  /// Visible headline text without markers (mirrors cc::stripHighlights).
  static String strip(String text) {
    final out = StringBuffer();
    var on = false;
    var i = 0;
    while (i < text.length) {
      if (text.startsWith('==', i)) {
        if (on) {
          on = false;
          i += 2;
          continue;
        }
        if (text.indexOf('==', i + 2) >= 0) {
          on = true;
          i += 2;
          continue;
        }
      }
      out.write(text[i]);
      i++;
    }
    return out.toString();
  }

  static bool _space(String c) => c == ' ' || c == '\n' || c == '\t';
}
