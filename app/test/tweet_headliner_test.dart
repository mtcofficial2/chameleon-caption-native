import 'dart:io';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.2.4/v2.2.5: when a tweet is used with no headline text, the tweet frame is the headline. The publisher band sits flush
/// above it and the classic footer band flush below. The source/credit row is not laid out.
void main() {
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  EditorSession doc(String headline, {bool quote = true}) {
    final e = ChameleonEngine.open();
    final s = e.newDocument(DesignKind.photoGraphic);
    final blocks = s.document['blocks'] as List;
    final hi = blocks.indexWhere((b) => b['role'] == 'headline');
    s.set('/blocks/$hi/text', headline);
    s.set('/credit', {'text': 'Source: X / @someone', 'show': true});
    if (quote) {
      final card = Map<String, dynamic>.from((s.document['card'] as Map?) ?? {});
      s.set('/card', card..['quoteAspect'] = 2.5..['quoteAssetId'] = 'ast_tweet');
    }
    return s;
  }

  Map<String, dynamic>? block(Map<String, dynamic> layout, String role) {
    for (final b in layout['blocks'] as List) {
      if (b['role'] == role) return Map<String, dynamic>.from(b as Map);
    }
    return null;
  }

  test('tweet-only card: frame fills the headline slot, publisher and footer bands joined, no credit row', () {
    final t = doc('').layout();
    final n = doc('Rains return to Kampala', quote: false).layout();
    final th = block(t, 'headline')!;
    final q = Map<String, dynamic>.from(th['quote'] as Map);
    final card = Map<String, dynamic>.from(t['card'] as Map);
    for (final r in ['masthead', 'footer']) {
      final tb = block(t, r), nb = block(n, r);
      expect(tb, isNotNull, reason: '$r missing on the tweet-only card');
      expect((tb!['height'] as num).toDouble(), closeTo((nb!['height'] as num).toDouble(), 0.5), reason: r);
    }
    expect(block(t, 'credit'), isNull);
    expect((th['lines'] as List), isEmpty);
    expect((q['x'] as num).toDouble(), closeTo((card['x'] as num).toDouble(), 0.5));
    expect((q['width'] as num).toDouble(), closeTo((card['width'] as num).toDouble(), 1));
    expect((q['y'] as num).toDouble(), closeTo((th['y'] as num).toDouble(), 0.5));
    final mast = block(t, 'masthead')!;
    final foot = block(t, 'footer')!;
    expect((th['y'] as num).toDouble(), closeTo((mast['y'] as num).toDouble() + (mast['height'] as num).toDouble(), 0.5));
    expect((foot['y'] as num).toDouble(), closeTo((q['y'] as num).toDouble() + (q['height'] as num).toDouble(), 0.5));
    expect((th['height'] as num).toDouble(), closeTo((q['height'] as num).toDouble(), 0.5));
  }, skip: skip);

  test('tweet with a headline keeps the classic padded quote card', () {
    final t = doc('Minister responds').layout();
    final th = block(t, 'headline')!;
    final q = Map<String, dynamic>.from(th['quote'] as Map);
    final card = Map<String, dynamic>.from(t['card'] as Map);
    expect((q['x'] as num).toDouble(), greaterThan((card['x'] as num).toDouble() + 4));
    expect(block(t, 'masthead'), isNotNull);
  }, skip: skip);
}
