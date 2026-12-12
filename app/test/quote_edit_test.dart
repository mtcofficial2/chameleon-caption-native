import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mirrors the C++ core: every set() re-validates the whole design, and a quote is kept only
/// when BOTH quoteAssetId and quoteAspect are present (core/document/document.cpp).
class _CoreLikeSession implements EditorSession {
  Map<String, dynamic> doc = {
    'kind': 'video',
    'video': <String, dynamic>{'trimStart': 0, 'quoteScale': 1}, // a design saved before quotes existed
  };
  int sets = 0;

  @override
  Map<String, dynamic> get document => doc;

  @override
  bool set(String pointer, Object? value) {
    sets++;
    final parts = pointer.split('/').skip(1).toList();
    Map<String, dynamic> node = doc;
    for (final k in parts.take(parts.length - 1)) {
      node = node[k] as Map<String, dynamic>;
    }
    node[parts.last] = value is Map ? Map<String, dynamic>.from(value) : value;
    final v = doc['video'];
    if (v is! Map<String, dynamic>) return true;
    final has = v['quoteAssetId'] is String && (v['quoteAssetId'] as String).isNotEmpty && v['quoteAspect'] is num;
    if (!has) {
      v['quoteAssetId'] = null;
      v['quoteAspect'] = null;
    }
    return true; // like the core: normalisation is not an error
  }

  @override
  String? get lastError => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('old two-step quote write is wiped by per-set validation (the AQUOS R7 failure)', () {
    final s = _CoreLikeSession();
    s.set('/video/quoteAspect', 1.5);
    s.set('/video/quoteAssetId', 'ast_quote_1');
    expect((s.document['video'] as Map)['quoteAssetId'], isNull);
  });

  test('QuoteEdit.apply attaches id + aspect in one atomic set, on a design without quote keys', () {
    final s = _CoreLikeSession();
    expect(QuoteEdit.apply(s, id: 'ast_quote_1', width: 1179, height: 655), isNull);
    final v = s.document['video'] as Map;
    expect(v['quoteAssetId'], 'ast_quote_1');
    expect(v['quoteAspect'], closeTo(1179 / 655, 1e-9));
    expect(v['trimStart'], 0); // other video settings untouched
    expect(s.sets, 1); // one write = one undo step
  });

  test('QuoteEdit.apply works for tall screenshots on 9:16 posts and clamps extreme aspects', () {
    final s = _CoreLikeSession();
    expect(QuoteEdit.apply(s, id: 'ast_quote_2', width: 1080, height: 2400), isNull);
    expect((s.document['video'] as Map)['quoteAspect'], closeTo(0.45, 1e-9));
    expect(QuoteEdit.apply(s, id: 'ast_quote_3', width: 4000, height: 100), isNull);
    expect((s.document['video'] as Map)['quoteAspect'], QuoteEdit.maxAspect);
  });

  test('QuoteEdit reports real failures instead of failing silently', () {
    final s = _CoreLikeSession();
    expect(QuoteEdit.apply(s, id: 'x', width: 0, height: 100), isNotNull);
    final photo = _CoreLikeSession()..doc = {'kind': 'photo-graphic', 'video': null};
    expect(QuoteEdit.apply(photo, id: 'x', width: 10, height: 10), 'Quote images are for Video posts');
  });

  test('QuoteEdit.clear removes the quote in one step', () {
    final s = _CoreLikeSession();
    QuoteEdit.apply(s, id: 'ast_quote_1', width: 2, height: 1);
    expect(QuoteEdit.clear(s), isTrue);
    expect((s.document['video'] as Map)['quoteAssetId'], isNull);
  });
}
