import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/brand_kits.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/palette.dart';
import 'package:chameleon_studio/src/ui/crop_screen.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:chameleon_studio/src/ui/safe_zones.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Prefs implements ChameleonEngine {
  final prefs = <String, Object?>{};
  @override
  void setPref(String key, Object? value) => prefs[key] = value;
  @override
  Object? getPref(String key) => prefs[key];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements EditorSession {
  _Session(this.doc);
  Map<String, dynamic> doc;
  int groups = 0, sets = 0;
  @override
  Map<String, dynamic> get document => doc;
  @override
  bool set(String pointer, Object? value) {
    sets++;
    final parts = pointer.split('/').skip(1).toList();
    dynamic node = doc;
    for (final k in parts.take(parts.length - 1)) {
      node = node is List ? node[int.parse(k)] : node[k];
    }
    final v = value is Map ? Map<String, dynamic>.from(value) : value;
    if (node is List) {
      node[int.parse(parts.last)] = v;
    } else {
      (node as Map)[parts.last] = v;
    }
    return true;
  }

  @override
  void beginGroup() => groups++;
  @override
  void endGroup() {}
  @override
  String? get lastError => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _videoDoc() => jsonDecode(jsonEncode(_videoLiteral)) as Map<String, dynamic>;

const _videoLiteral = {
      'kind': 'video',
      'blocks': [
        {'role': 'masthead', 'fill': '#0750ad', 'font': {'family': 'sans'}},
        {'role': 'headline', 'fill': '#ffffff', 'text': '', 'font': {'family': 'serif'}},
        {'role': 'footer', 'fill': '#0750ad', 'font': {'family': 'sans'}},
      ],
      'video': {
        'brandName': 'Daily Monitor',
        'footerText': 'MONITOR',
        'logoAssetId': 'ast_logo_1',
        'dateStrip': '#e5484d',
        'dateInk': '#141820',
        'showBrand': true,
        'socials': {'x': true, 'tiktok': false},
      },
    };

void main() {
  group('Brand kits', () {
    test('save, reload, rename, delete persist through the pref store', () {
      final e = _Prefs();
      final store = BrandKitStore(e);
      final kit = store.saveCurrent(_videoDoc(), 'Monitor');
      expect(store.load().single.name, 'Monitor');
      expect(store.load().single.brandName, 'Daily Monitor');
      expect(store.load().single.fontFamily, 'serif');
      store.rename(kit.id, 'Monitor TV');
      expect(store.load().single.name, 'Monitor TV');
      store.saveCurrent(_videoDoc(), '');
      expect(store.load().length, 2);
      expect(store.load().last.name, 'Brand kit 2');
      store.delete(kit.id);
      expect(store.load().map((k) => k.name), ['Brand kit 2']);
      e.prefs[BrandKitStore.prefKey] = 'not json';
      expect(store.load(), isEmpty);
    });

    test('apply writes the whole identity in one undo group', () {
      final kit = BrandKit.fromJson(BrandKit.capture(_videoDoc(), name: 'K').toJson())!;
      final target = _videoDoc();
      (target['video'] as Map)['brandName'] = 'Other';
      (target['video'] as Map)['logoAssetId'] = null;
      (target['blocks'] as List)[0]['fill'] = '#111111';
      (target['blocks'] as List)[1]['font']['family'] = 'sans';
      final s = _Session(target);
      kit.apply(s);
      expect(s.groups, 1);
      final v = s.doc['video'] as Map;
      expect(v['brandName'], 'Daily Monitor');
      expect(v['logoAssetId'], 'ast_logo_1');
      expect(v['dateStrip'], '#e5484d');
      expect((v['socials'] as Map)['x'], isTrue);
      expect((s.doc['blocks'] as List)[0]['fill'], '#0750ad');
      expect((s.doc['blocks'] as List)[2]['fill'], '#0750ad');
      expect((s.doc['blocks'] as List)[1]['font']['family'], 'serif');
    });
  });

  group('X link quote card', () {
    test('parses x.com / twitter.com / mobile links and rejects others', () {
      expect(parseXStatusUrl('https://x.com/NBSTVUganda/status/1866000000000000000?s=46'), ('NBSTVUganda', '1866000000000000000'));
      expect(parseXStatusUrl('twitter.com/jack/status/20'), isNull); // too short to be a status id
      expect(parseXStatusUrl('https://mobile.twitter.com/jack/status/1234567890'), ('jack', '1234567890'));
      expect(parseXStatusUrl('  https://www.fxtwitter.com/a_b/status/99999 '), ('a_b', '99999'));
      expect(parseXStatusUrl('https://x.com/jane/status/1234567890?s=20&t=abc'), ('jane', '1234567890'));
      expect(parseXStatusUrl('https://twitter.com/jane/status/1234567890/video/1'), ('jane', '1234567890'));
      expect(parseXStatusUrl('https://x.com/i/web/status/1234567890'), ('i', '1234567890'));
      expect(parseXStatusUrl('https://example.com/jack/status/1234567890'), isNull);
      expect(parseXStatusUrl('https://x.com/jack'), isNull);
    });

    test('bad link gives a clear error without any network call', () async {
      await expectLater(fetchXPost('hello'), throwsA(isA<XFetchError>()));
    });

    testWidgets('renders a 2160 px quote card PNG in dark and light themes', (tester) async {
      await tester.runAsync(() async {
        final post = XPost(id: '1', name: 'Jane Reporter', handle: 'jane', text: 'Breaking: rains return to Kampala this evening. More updates soon.', verified: true, createdAt: DateTime(2026, 12, 12, 21, 5));
        for (final dark in [true, false]) {
          final r = await XQuoteCardPainter(post, dark: dark).toPng();
          expect(r.width, kXQuoteExportWidth.round());
          expect(r.height, greaterThan(250));
          expect(r.png.sublist(1, 4), [0x50, 0x4E, 0x47]); // "PNG"
          final codec = await ui.instantiateImageCodec(r.png);
          final img = (await codec.getNextFrame()).image;
          final px = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          expect(px.getUint8(4 * 1190 + 0), dark ? 0 : 255); // background corner
        }
      });
    });

    test('formats the post time like X', () {
      expect(formatXTime(DateTime(2026, 12, 12, 21, 5)), '9:05 PM · Dec 12, 2026');
    });
  });

  group('Lossless cropper', () {
    test('presets, handles and clamping stay inside the image', () {
      final g = CropGeometry(1200, 900);
      expect(g.isFull, isTrue);
      g.setAspect(16 / 9);
      expect(g.rect.width / g.rect.height, closeTo(16 / 9, 1e-6));
      expect(g.rect.width, 1200);
      g.drag(CropHandle.move, const Offset(5000, 5000));
      expect(g.rect.right, lessThanOrEqualTo(1200));
      expect(g.rect.bottom, lessThanOrEqualTo(900));
      g.drag(CropHandle.left, const Offset(300, 0));
      expect(g.rect.width / g.rect.height, closeTo(16 / 9, 1e-6));
      g.setAspect(null);
      g.drag(CropHandle.topLeft, const Offset(-99999, -99999));
      expect(g.rect.left, 0);
      expect(g.rect.top, 0);
      g.drag(CropHandle.right, const Offset(-99999, 0));
      expect(g.rect.width, CropGeometry.minSize);
      g.reset();
      g.setAspect(3);
      expect(g.pixelRect().w / g.pixelRect().h, closeTo(3, 0.01));
      g.setAspect(1);
      final p = g.pixelRect();
      expect(p.w, p.h);
    });

    test('cropRgba copies pixels byte for byte', () {
      const w = 4, h = 3;
      final src = Uint8List(w * h * 4);
      for (var i = 0; i < src.length; i++) {
        src[i] = i % 251;
      }
      final out = cropRgba(src, w, (x: 1, y: 1, w: 2, h: 2));
      expect(out.length, 16);
      expect(out.sublist(0, 8), src.sublist((1 * w + 1) * 4, (1 * w + 3) * 4));
      expect(out.sublist(8, 16), src.sublist((2 * w + 1) * 4, (2 * w + 3) * 4));
    });
  });

  group('Safe zones', () {
    test('every platform has action, caption and status zones; Off has none', () {
      expect(safeZonesFor(SafeZoneMode.off), isEmpty);
      for (final m in [SafeZoneMode.tiktok, SafeZoneMode.reels, SafeZoneMode.shorts]) {
        final z = safeZonesFor(m);
        expect(z.length, 4);
        for (final s in z) {
          expect(s.rect.left >= 0 && s.rect.top >= 0 && s.rect.right <= 1 && s.rect.bottom <= 1, isTrue);
        }
        expect(z.any((s) => s.rect.left > 0.8), isTrue); // right-side action buttons
      }
      expect(SafeZoneMode.fromName('reels'), SafeZoneMode.reels);
      expect(SafeZoneMode.fromName('nope'), SafeZoneMode.off);
    });

    testWidgets('overlay is non-interactive and absent when off', (tester) async {
      await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: SafeZoneOverlay(mode: SafeZoneMode.off)));
      expect(find.byType(CustomPaint), findsNothing);
      await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: SafeZoneOverlay(mode: SafeZoneMode.tiktok)));
      expect(find.byKey(const ValueKey('safe-zones-tiktok')), findsOneWidget);
      expect(find.ancestor(of: find.byKey(const ValueKey('safe-zones-tiktok')), matching: find.byType(IgnorePointer)), findsWidgets);
    });
  });

  group('Auto-colour', () {
    test('extracts distinct vivid swatches and skips greys', () {
      const w = 60, h = 40;
      final px = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4;
          final c = x < 20 ? [200, 30, 40] : x < 35 ? [20, 90, 200] : x < 45 ? [240, 180, 20] : [128, 128, 128];
          px.setAll(i, [...c, 255]);
        }
      }
      final p = extractPalette(px, w, h);
      expect(p.length, 3);
      expect(p.every((c) => RegExp(r'^#[0-9a-f]{6}$').hasMatch(c)), isTrue);
      expect(p.first.substring(1, 3), isNot('80')); // grey never wins
      int hueBucket(String hex) {
        final r = int.parse(hex.substring(1, 3), radix: 16), g = int.parse(hex.substring(3, 5), radix: 16), b = int.parse(hex.substring(5, 7), radix: 16);
        return r > g && r > b ? (g > 100 ? 1 : 0) : 2;
      }

      expect(p.map(hueBucket).toSet(), {0, 1, 2});
      expect(extractPalette(Uint8List(16), 2, 2), isEmpty); // fully transparent
    });
  });

  group('Card extras', () {
    test('photo posts keep the quote in /card with one atomic set', () {
      final s = _Session({'kind': 'photo-graphic', 'blocks': []});
      expect(QuoteEdit.apply(s, id: 'ast_q', width: 1200, height: 400), isNull);
      expect(s.sets, 1);
      expect((s.doc['card'] as Map)['quoteAssetId'], 'ast_q');
      expect((s.doc['card'] as Map)['quoteAspect'], closeTo(3, 1e-9));
      expect(QuoteEdit.quoteId(s.doc), 'ast_q');
      expect(QuoteEdit.setScale(s, 0.8), isTrue);
      expect(QuoteEdit.quoteScale(s.doc), 0.8);
      expect(QuoteEdit.clear(s), isTrue);
      expect(QuoteEdit.quoteId(s.doc), isNull);
    });

    test('tag pill presets', () {
      final s = _Session({'kind': 'video', 'video': {}, 'blocks': []});
      expect(CardEdit.pillPreset(s.doc), 'off');
      CardEdit.update(s, {'tagPillEnabled': true, 'tagPillText': 'breaking'});
      expect(CardEdit.pillPreset(s.doc), 'BREAKING');
      CardEdit.update(s, {'tagPillText': 'ELECTION 2026'});
      expect(CardEdit.pillPreset(s.doc), 'custom');
      expect((s.doc['card'] as Map)['highlightColor'], '#facc15'); // defaults filled in
    });

    test('highlight selection wraps, unwraps and handles the cursor word', () {
      const t = 'President announces 50% fuel cut today';
      final (a, s1, e1) = Highlight.toggle(t, 20, 32);
      expect(a, 'President announces ==50% fuel cut== today');
      expect(a.substring(s1, e1), '==50% fuel cut==');
      final (b, _, _) = Highlight.toggle(a, s1, e1);
      expect(b, t);
      final (c, _, _) = Highlight.toggle(a, s1 + 2, e1 - 2); // inner selection unwraps too
      expect(c, t);
      final (d, _, _) = Highlight.toggle(t, 3, 3); // cursor inside "President"
      expect(d, '==President== announces 50% fuel cut today');
      final (e, _, _) = Highlight.toggle(t, 19, 24); // spaces stay outside
      expect(e, 'President announces ==50%== fuel cut today');
      expect(Highlight.strip('a ==b c== d == e'), 'a b c d == e');
    });
  });
}
