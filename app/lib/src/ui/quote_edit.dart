import '../engine/engine.dart';

/// Quote screenshot edits for a video design.
///
/// The C++ core re-validates the whole design after every single `set()`, and its rule is
/// "a quote needs both an asset id and an aspect". Setting `/video/quoteAspect` and then
/// `/video/quoteAssetId` one by one therefore wipes each value as it lands (the aspect is
/// dropped because there is no id yet, then the id is dropped because the aspect is gone),
/// while both calls still report success. So the pair is always written in ONE set of the
/// whole `/video` object, which is also a single undo/redo step.
class QuoteEdit {
  QuoteEdit._();

  static const double minAspect = 0.2, maxAspect = 8.0;

  /// Puts the quote image [id] with pixel size [width] x [height] on the card.
  /// Returns null on success, or a short, human readable reason it did not stick.
  static String? apply(EditorSession s, {required String id, required double width, required double height}) {
    if (width <= 0 || height <= 0) return 'That image has no size';
    final v = s.document['video'];
    if (v is! Map) return 'Quote images are for Video posts';
    final aspect = (width / height).clamp(minAspect, maxAspect).toDouble();
    final next = Map<String, dynamic>.from(v)
      ..['quoteAssetId'] = id
      ..['quoteAspect'] = aspect;
    if (!s.set('/video', next)) return s.lastError ?? 'The editor rejected the image';
    final after = s.document['video'];
    if (after is! Map || after['quoteAssetId'] != id) return 'The image did not attach to the card';
    return null;
  }

  /// Removes the quote image (id and aspect together, one undo step).
  static bool clear(EditorSession s) {
    final v = s.document['video'];
    if (v is! Map) return false;
    final next = Map<String, dynamic>.from(v)
      ..['quoteAssetId'] = null
      ..['quoteAspect'] = null;
    return s.set('/video', next);
  }
}
