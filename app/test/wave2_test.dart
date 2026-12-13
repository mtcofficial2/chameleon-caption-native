import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/fonts.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:chameleon_studio/src/wave2.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> photoDoc() => {
      'schemaVersion': 1,
      'id': 'prj_a',
      'name': 'Bridge opens',
      'kind': 'photo-graphic',
      'createdAt': '2026-12-12T10:00:00.000Z',
      'updatedAt': '2026-12-12T10:00:00.000Z',
      'canvas': {'aspectRatio': '4/5', 'height': 1350, 'background': {'type': 'image', 'assetId': 'ast_1'}},
      'overlay': {'radius': 20, 'widthPercent': 82, 'centerY': 0.4},
      'showFooter': true,
      'blocks': [
        {'role': 'masthead', 'text': 'CHAMELEON', 'align': 'center', 'color': '#ffffff', 'fill': '#0750ad', 'font': {'family': 'sans'}},
        {'role': 'headline', 'text': 'Own headline', 'align': 'left', 'color': '#161310', 'fill': '#ffffff', 'font': {'family': 'serif'}},
      ],
      'card': {'style': 'magazine', 'quoteAssetId': 'q1', 'quoteAspect': 2, 'quoteScale': 0.8, 'tagPillEnabled': true},
      'meta': {'tags': ['politics'], 'postCaption': 'x'},
      'overlays': [
        {'id': 's1', 'kind': 'badge', 'badgeType': 'live'}
      ],
    };

void main() {
  group('#20 project duplicate', () {
    test('clones everything under a fresh id and a copy name', () {
      final d = photoDoc();
      final c = duplicateDocument(d, now: DateTime.utc(2026, 12, 13), takenNames: ['Bridge opens']);
      expect(c['id'], isNot(d['id']));
      expect(c['name'], 'Bridge opens (Copy)');
      expect(c['createdAt'], '2026-12-13T00:00:00.000Z');
      for (final k in ['canvas', 'overlay', 'blocks', 'card', 'meta', 'overlays']) {
        expect(jsonEncode(c[k]), jsonEncode(d[k]), reason: k);
      }
      (c['meta'] as Map)['tags'] = ['changed'];
      expect((d['meta'] as Map)['tags'], ['politics']); // deep copy
      expect(copyName('Bridge opens (Copy)', ['Bridge opens (Copy)']), 'Bridge opens (Copy 2)');
      expect(copyName('', const []), 'Untitled (Copy)');
      expect(projectPrefKeys, containsAll(['poster', 'clip']));
    });
  });

  group('#17 six card styles', () {
    test('selector lists all 6 with Newsroom (Classic) first', () {
      expect(frameStyles.map((f) => f.$1).toList(), cardStyleIds);
      expect(frameStyles.first.$1, 'newsroom');
      expect(cardStyleIds, ['newsroom', 'minimal', 'fullBleed', 'splitScreen', 'pullQuote', 'magazine']);
    });
    test('reads and patches the right place per kind', () {
      expect(cardStyleOf(photoDoc()), 'magazine');
      expect(cardStyleOf({'kind': 'photo-graphic'}), 'newsroom');
      expect(cardStyleOf({'kind': 'caption-card', 'card': {'style': 'magazine'}}), 'newsroom');
      expect(cardStyleOf({'kind': 'video', 'video': {'frame': 'pullQuote'}}), 'pullQuote');
      final (p, v) = cardStylePatch({'kind': 'photo-graphic'}, 'fullBleed', QuoteEdit.defaultCard);
      expect(p, '/card');
      expect((v as Map)['style'], 'fullBleed');
      expect(v['watermarkCorner'], 'bottom-right');
      expect(cardStylePatch({'kind': 'video', 'video': {}}, 'splitScreen', QuoteEdit.defaultCard), ('/video/frame', 'splitScreen'));
    });
  });

  group('#18 stickers & badges', () {
    test('add / update / move / hit-test / delete', () {
      var l = StickerOps.addBadge(const [], 'live', now: DateTime(2026));
      l = StickerOps.addImage(l, 'ast_png', 2.5, now: DateTime(2026));
      expect(l, hasLength(2));
      expect(l[0]['badgeType'], 'live');
      expect(l[1]['kind'], 'image');
      expect(l[1]['aspect'], 2.5);
      expect(l[0]['id'], isNot(l[1]['id']));
      final id = l[0]['id'] as String;
      l = StickerOps.update(l, id, {'label': 'ON AIR', 'scale': 1.5});
      expect(l[0]['label'], 'ON AIR');
      l = StickerOps.moveBy(l, id, 108, -10000, 1080, 1920);
      expect(l[0]['x'], closeTo(0.6, 1e-9));
      expect(l[0]['y'], 0.0);
      final boxes = [
        {'id': 'a', 'cx': 540, 'cy': 960, 'width': 200, 'height': 60, 'rotation': 0},
        {'id': 'b', 'cx': 560, 'cy': 960, 'width': 100, 'height': 100, 'rotation': 45},
      ];
      expect(StickerOps.hitTest(boxes, 560, 960), 'b'); // topmost wins
      expect(StickerOps.hitTest(boxes, 445, 960, slop: 0), 'a');
      expect(StickerOps.hitTest(boxes, 100, 100), isNull);
      l = StickerOps.remove(l, id);
      expect(l.single['kind'], 'image');
      expect(StickerOps.of(photoDoc()).single['badgeType'], 'live');
      expect(badgeTypes.map((b) => b.$1), ['swipe', 'live', 'exclusive', 'breaking', 'verified', 'source']);
    });
  });

  group('#19 before / after', () {
    test('defaults, patch and clamp', () {
      final c = compareOf({});
      expect(c['enabled'], isFalse);
      expect(c['labelA'], 'BEFORE');
      expect(c['labelB'], 'AFTER');
      expect(c['orientation'], 'sideBySide');
      final p = comparePatch({'compare': c}, {'enabled': true, 'secondAssetId': 'b', 'splitPos': 0.95, 'orientation': 'topBottom'});
      expect(p['splitPos'], 0.8);
      expect(p['orientation'], 'topBottom');
      expect(p['secondAssetId'], 'b');
      expect(comparePatch({}, {'splitPos': 0.1})['splitPos'], 0.2);
    });
  });

  group('#16 carousel', () {
    test('add / switch / reorder / delete within 2..10 slides', () {
      final c = Carousel('car', ['a', 'b']);
      expect(c.canRemove, isFalse);
      expect(c.remove('a'), isFalse);
      expect(c.add('c', after: 'a'), isTrue);
      expect(c.slides, ['a', 'c', 'b']);
      expect(c.move('c', 1), isTrue);
      expect(c.slides, ['a', 'b', 'c']);
      expect(c.move('a', -1), isFalse);
      for (var i = 0; i < 20; i++) {
        c.add('x$i');
      }
      expect(c.slides, hasLength(maxSlides));
      expect(c.add('y'), isFalse);
      expect(c.remove('b'), isTrue);
      final m = carouselsFrom(carouselsToPref({'car': c}));
      expect(carouselOf(m, 'c')!.slides, c.slides);
      expect(carouselOf(m, 'nope'), isNull);
      expect(carouselsFrom('junk'), isEmpty);
    });
    test('batch export names and shared look', () {
      expect([for (var i = 0; i < 3; i++) slideFileName(i)], ['slide_01.png', 'slide_02.png', 'slide_03.png']);
      expect(slideFileName(9), 'slide_10.png');
      final from = photoDoc();
      final to = photoDoc()
        ..['id'] = 'prj_b'
        ..['card'] = {'quoteAssetId': 'own', 'quoteAspect': 1}
        ..['overlay'] = {'radius': 4, 'centerY': 0.7}
        ..['canvas'] = {'aspectRatio': '1/1', 'height': 1080, 'background': {'type': 'image', 'assetId': 'mine'}};
      ((to['blocks'] as List)[1] as Map)['text'] = 'Slide two';
      ((from['blocks'] as List)[0] as Map)['fill'] = '#e5484d';
      final s = syncLook(from, to);
      expect(((s['blocks'] as List)[0] as Map)['fill'], '#e5484d');
      expect(((s['blocks'] as List)[1] as Map)['text'], 'Slide two');
      expect((s['card'] as Map)['style'], 'magazine');
      expect((s['card'] as Map)['quoteAssetId'], 'own');
      expect((s['overlay'] as Map)['radius'], 20);
      expect((s['overlay'] as Map)['centerY'], 0.7);
      expect(s['canvas']['aspectRatio'], '4/5');
      expect(s['canvas']['background']['assetId'], 'mine');
      expect(s['id'], 'prj_b');
    });
  });

  // Real C++ core (CI sets CHAMELEON_CORE_LIB): duplicate, carousel store and every new field round-trip.
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  test('AppState duplicate + carousel + styles/stickers/compare through the C++ core', () {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_w2');
    engine.openStore('${dir.path}/t.db');
    final state = AppState(engine);
    state.startDesign(DesignKind.photoGraphic);
    final s = state.session!;
    final (p, v) = cardStylePatch(s.document, 'splitScreen', QuoteEdit.defaultCard);
    expect(s.set(p, v), isTrue);
    expect(cardStyleOf(s.document), 'splitScreen');
    expect(s.set('/overlays', StickerOps.addBadge(const [], 'verified')), isTrue);
    expect(s.set('/compare', comparePatch(s.document, {'enabled': true, 'secondAssetId': 'b2'})), isTrue);
    expect((s.layout()['stickers'] as List), hasLength(1));
    expect(s.layout()['style'], 'splitScreen');
    state.saveCurrent();
    final id = s.document['id'] as String;
    engine.setPref('clip:$id', '/tmp/x.mp4');
    final copy = state.duplicateDesign(id)!;
    final dup = jsonDecode(engine.loadDesign(copy)!) as Map<String, dynamic>;
    expect(dup['name'], endsWith('(Copy)'));
    expect(cardStyleOf(dup), 'splitScreen');
    expect((dup['overlays'] as List).single['badgeType'], 'verified');
    expect(dup['compare']['secondAssetId'], 'b2');
    expect(engine.getPref('clip:$copy'), '/tmp/x.mp4');
    // carousel: 2 slides, add / reorder / delete
    final car = state.makeCarousel(id)!;
    expect(car.slides, hasLength(2));
    final third = state.addSlide(id, open: false)!;
    expect(state.carouselFor(id)!.slides, [id, third, car.slides[1]]);
    final slideDoc = jsonDecode(engine.loadDesign(third)!) as Map<String, dynamic>;
    expect(cardStyleOf(slideDoc), 'splitScreen'); // shared look
    expect(slideDoc['overlays'], isNull); // own content starts empty
    state.moveSlide(third, -1);
    expect(state.carouselFor(id)!.slides.first, third);
    expect(state.deleteSlide(third), isTrue);
    expect(state.carouselFor(id)!.slides, hasLength(2));
    expect(state.deleteSlide(id), isFalse); // never below 2 slides
  }, skip: skip);
}
