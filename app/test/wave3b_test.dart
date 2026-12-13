import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/pro_widgets.dart';
import 'package:chameleon_studio/src/ui/wave3b_widgets.dart';
import 'package:chameleon_studio/src/wave2.dart';
import 'package:chameleon_studio/src/wave3b.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_project_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.2.1 Wave 3B: shapes & arrows, free text layers, eyedropper, rotate / flip, headline case + counter.
Future<ui.Image> _quadImage() async {
  // 4 x 2: top row red, green, blue, white; bottom row black, (12,34,56), magenta, yellow
  const px = [
    [255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255],
    [0, 0, 0], [12, 34, 56], [255, 0, 255], [255, 255, 0],
  ];
  final bytes = Uint8List(4 * 2 * 4);
  for (var i = 0; i < 8; i++) {
    bytes[i * 4] = px[i][0];
    bytes[i * 4 + 1] = px[i][1];
    bytes[i * 4 + 2] = px[i][2];
    bytes[i * 4 + 3] = 255;
  }
  final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
  final desc = ui.ImageDescriptor.raw(buf, width: 4, height: 2, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  return (await codec.getNextFrame()).image;
}

Future<Uint8List> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  return bd!.buffer.asUint8List();
}

void main() {
  late Directory tmp;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('wave3b');
    XEditPrefsStore.debugDirectory = Directory('${tmp.path}/prefs')..createSync();
    Wave3bFiles.debugDirectory = Directory('${tmp.path}/assets')..createSync();
  });
  tearDown(() => EyedropperSource.current = null);

  group('4. rotate / flip', () {
    test('state: rotate cycles, flips toggle, rotating swaps mirrors, export args', () {
      expect(BgXform.of({}).identity, isTrue);
      expect(bgXformExportArgs({}), isEmpty);
      var t = const BgXform().rotated();
      expect(t.rotation, 90);
      expect(t.swapsAxes, isTrue);
      t = t.rotated().rotated().rotated();
      expect(t.rotation, 0);
      t = const BgXform().toggledH();
      expect(t.flipH, isTrue);
      expect(t.rotated(), const BgXform(90, false, true)); // R90 * Mh = Mv * R90
      expect(t.toggledH().identity, isTrue);
      expect(BgXform.of({'bgTransform': {'rotation': 450, 'flipV': true}}), const BgXform(90, false, true));
      expect(BgXform.of({'bgTransform': {'rotation': -90}}).rotation, 270);
      expect(bgXformExportArgs({'bgTransform': {'rotation': 180, 'flipH': true}}), {'bgRotation': 180, 'bgFlipH': true, 'bgFlipV': false});
    });
    test('pixel mapping matches the C++ core (clockwise, then mirror)', () {
      expect(const BgXform(90).source(3, 2, 0, 0), (0, 1));
      expect(const BgXform(90).source(3, 2, 1, 0), (0, 0));
      expect(const BgXform(90).source(3, 2, 1, 2), (2, 0));
      expect(const BgXform(180).source(3, 2, 0, 0), (2, 1));
      expect(const BgXform(270).source(3, 2, 0, 0), (2, 0));
      expect(const BgXform(0, true).source(3, 2, 0, 0), (2, 0));
      expect(const BgXform(0, false, true).source(3, 2, 0, 0), (0, 1));
      expect(const BgXform(90, true).source(3, 2, 0, 0), (0, 0));
      expect(const BgXform(90, true).source(3, 2, 1, 0), (0, 1));
    });
    testWidgets('live video preview wraps the texture in RotatedBox + mirror Transform', (tester) async {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: bgTransformed(const BgXform(90, true), const SizedBox(key: ValueKey('clip'), width: 40, height: 20))),
      ));
      final rb = tester.widget<RotatedBox>(find.byType(RotatedBox));
      expect(rb.quarterTurns, 1);
      final tr = tester.widget<Transform>(find.ancestor(of: find.byType(RotatedBox), matching: find.byType(Transform)).first);
      expect(tr.transform.storage[0], -1);
      expect(tr.transform.storage[5], 1);
      expect(tester.getSize(find.byType(RotatedBox)), const Size(20, 40));
      expect(bgTransformed(const BgXform(), const SizedBox()), isA<SizedBox>());
    });
  });

  group('5. headline case & length', () {
    test('UPPER / Title / Sentence keep ==highlight== markers intact', () {
      const h = 'police ==seal off== the market in kampala after NASA alert';
      expect(headlineUpper(h), 'POLICE ==SEAL OFF== THE MARKET IN KAMPALA AFTER NASA ALERT');
      expect(headlineTitle(h), 'Police ==Seal Off== the Market in Kampala After NASA Alert');
      expect(headlineSentence('POLICE ==SEAL OFF== THE MARKET. NEW CURFEW'), 'Police ==seal off== the market. New curfew');
      expect(headlineSentence('==breaking==: i think the UN vote passed. AGAIN today'), '==Breaking==: I think the UN vote passed. AGAIN today');
      expect(headlineTitle('==the end== of an era'), '==The End== of an Era');
      for (final c in HeadlineCase.values) {
        final out = applyHeadlineCase(h, c);
        expect('=='.allMatches(out).length, 2, reason: c.name);
      }
    });
    test('counter ignores markers and flags long headlines', () {
      final s = HeadlineStats.of('Police ==seal off== the market');
      expect(s.chars, 'Police seal off the market'.length);
      expect(s.words, 5);
      expect(s.label, '26 chars · 5 words');
      expect(s.isLong, isFalse);
      expect(HeadlineStats.of('').label, '0 chars · 0 words');
      expect(HeadlineStats.of('x ' * 60).isLong, isTrue);
      expect(HeadlineStats.of('a').label, '1 char · 1 word');
    });
    testWidgets('chips transform the headline and the live counter updates', (tester) async {
      final ctl = TextEditingController(text: 'big ==win== for uganda cranes');
      String? applied;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [
        TextField(controller: ctl),
        HeadlineTools(controller: ctl, onApply: (t) => applied = t),
      ]))));
      expect(find.text(HeadlineStats.of(ctl.text).label), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('case-upper')));
      await tester.pump();
      expect(applied, 'BIG ==WIN== FOR UGANDA CRANES');
      expect(ctl.text, applied);
      await tester.tap(find.byKey(const ValueKey('case-title')));
      await tester.pump();
      expect(ctl.text, 'Big ==Win== for Uganda Cranes');
      await tester.tap(find.byKey(const ValueKey('case-sentence')));
      await tester.pump();
      expect(ctl.text, 'Big ==win== for uganda cranes');
      await tester.enterText(find.byType(TextField), 'One two');
      await tester.pump();
      expect(find.text('7 chars · 2 words'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'word ' * 20);
      await tester.pump();
      expect(find.byKey(const ValueKey('headline-long-hint')), findsOneWidget);
    });
  });

  group('3. eyedropper', () {
    test('exact RGBA -> hex sampling with clamping', () {
      final rgba = Uint8List.fromList([255, 0, 0, 255, 12, 34, 56, 255, 1, 2, 3, 128, 250, 251, 252, 255]);
      expect(sampleHex(rgba, 2, 2, 0, 0), '#ff0000');
      expect(sampleHex(rgba, 2, 2, 1, 0), '#0c2238');
      expect(sampleHex(rgba, 2, 2, 0, 1), '#010203');
      expect(sampleHex(rgba, 2, 2, 9, 9), '#fafbfc');
      expect(sampleHex(rgba, 2, 2, -3, -3), '#ff0000');
      expect(parseHexInput('#ABC'), '#aabbcc');
      expect(parseHexInput('12345g'), isNull);
      expect(hexOfColor(colorOfHex('#0c2238')), '#0c2238');
    });
    testWidgets('picker samples the exact pixel and Use color returns it; swatches show the button', (tester) async {
      final img = (await tester.runAsync(_quadImage))!;
      final sample = (await tester.runAsync(() => SampleImage.of(img)))!;
      expect(sample.hexAt(1, 1), '#0c2238');
      expect(sample.hexAt(3, 0), '#ffffff');
      EyedropperSource.current = () async => sample;
      String? picked;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ProSwatches(colors: const ['#ffffff'], current: '#ffffff', onPick: (c) => picked = c))));
      expect(find.byKey(const ValueKey('eyedropper')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('eyedropper')));
      await tester.pumpAndSettle();
      expect(find.byType(EyedropperScreen), findsOneWidget);
      final canvas = tester.getRect(find.byKey(const ValueKey('eyedropper-canvas')));
      // image is 4 x 2, fitted (contain) and centred: tap the centre of pixel (1, 1)
      final s = (canvas.width / 4) < (canvas.height / 2) ? canvas.width / 4 : canvas.height / 2;
      final left = canvas.left + (canvas.width - 4 * s) / 2, top = canvas.top + (canvas.height - 2 * s) / 2;
      await tester.tapAt(Offset(left + 1.5 * s, top + 1.5 * s));
      await tester.pump();
      expect(find.text('#0C2238'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('eyedropper-use')));
      await tester.pumpAndSettle();
      expect(picked, '#0c2238');
      EyedropperSource.current = null;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ProSwatches(colors: const ['#ffffff'], current: '#ffffff', onPick: (c) {}))));
      expect(find.byKey(const ValueKey('eyedropper')), findsNothing);
    });
  });

  group('1 + 2. shape & text PNG rendering', () {
    testWidgets('shapes render crisp transparent PNGs in the chosen colour', (tester) async {
      await tester.runAsync(() async {
        final arrow = await renderShapePng(const ShapeSpec(kind: ShapeKind.arrow, color: '#ff3b30', stroke: 30));
        expect((arrow.width, arrow.height), (2000, 400));
        final a = await _decode(arrow.png);
        int at(int x, int y, int c) => a[(y * 2000 + x) * 4 + c];
        expect(at(1000, 200, 3), 255); // shaft
        expect(at(1000, 200, 0), 255);
        expect(at(1000, 200, 1), 0x3b);
        expect(at(1000, 20, 3), 0); // transparent outside
        expect(at(1950, 200, 3), greaterThan(0)); // arrow head tip
        final ring = await renderShapePng(const ShapeSpec(kind: ShapeKind.circle, color: '#0a84ff', stroke: 20));
        final r = await _decode(ring.png);
        expect(r[(800 * 1600 + 800) * 4 + 3], 0); // hollow ring
        final disc = await renderShapePng(const ShapeSpec(kind: ShapeKind.circle, fill: true, fillColor: '#00ff00', fillOpacity: 1));
        final d = await _decode(disc.png);
        expect(d[(800 * 1600 + 800) * 4 + 1], 255);
        final rect = await renderShapePng(const ShapeSpec(kind: ShapeKind.rect));
        expect(rect.aspect, closeTo(1.6, 0.01));
        final line = await renderShapePng(const ShapeSpec(kind: ShapeKind.line, color: '#ffffff'));
        final l = await _decode(line.png);
        expect(l[(200 * 2000 + 1000) * 4], 255);
      });
    });
    testWidgets('text layers render with a box, any app font, bold / italic', (tester) async {
      await tester.runAsync(() async {
        final t = await renderTextLayerPng(const TextLayerSpec(text: 'BREAKING', boxColor: '#ff0000'));
        expect(t.width, greaterThan(t.height));
        final px = await _decode(t.png);
        expect(px[((t.height ~/ 2) * t.width + 4) * 4], 255); // red box at the left edge
        expect(px[((t.height ~/ 2) * t.width + 4) * 4 + 3], 255);
        final plain = await renderTextLayerPng(const TextLayerSpec(text: 'hi', box: false, font: 'oswald', italic: true, bold: false));
        final p = await _decode(plain.png);
        expect(p[3], 0); // transparent corner without a box
        expect(textLayerSize(textLayerScale(0.06, t.width), t.width), closeTo(0.06, 0.005));
      });
    });
    test('specs round-trip through JSON', () {
      const s = ShapeSpec(kind: ShapeKind.rect, color: '#123456', stroke: 40, fill: true, fillColor: '#abcdef', fillOpacity: 0.5);
      expect(ShapeSpec.fromJson(s.toJson()).toJson(), s.toJson());
      const t = TextLayerSpec(text: 'Hello', font: 'lora', color: '#000000', box: false, align: 'left', italic: true, size: 0.08);
      expect(TextLayerSpec.fromJson(t.toJson()).toJson(), t.toJson());
      expect(LayerMeta.fromPref({'type': 'text', 'spec': t.toJson(), 'pxW': 10, 'pxH': 5})!.textSpec.text, 'Hello');
      expect(LayerMeta.fromPref({'type': 'bogus'}), isNull);
    });
  });

  // ---- real C++ core
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  AppState newState() {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_w3b');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine, xTweets: XProjectStore(directory: Directory('${dir.path}/x')..createSync()));
  }

  group('core', () {
    testWidgets('shapes: add, restyle in place, duplicate, delete + undo, metadata persists', (tester) async {
      final state = newState();
      state.startDesign(DesignKind.photoGraphic);
      final s = state.session!;
      final id = (await tester.runAsync(() => putLayer(state, s, shape: const ShapeSpec(kind: ShapeKind.arrow))))!;
      var o = StickerOps.of(s.document).single;
      expect(o['id'], id);
      expect(o['kind'], 'image');
      expect(o['label'], 'shape:arrow');
      expect((o['aspect'] as num).toDouble(), closeTo(5, 0.01));
      final aid = o['assetId'] as String;
      final assetPath = state.engine.getPref('asset:$aid');
      expect(File(assetPath! as String).existsSync(), isTrue);
      expect(layerMetaOf(state.engine, id)!.shape.kind, ShapeKind.arrow);
      // user moves / rotates it, then restyles: position, rotation and scale stay
      s.set('/overlays', StickerOps.update(StickerOps.of(s.document), id, {'x': 0.2, 'y': 0.7, 'rotation': 30.0, 'scale': 2.0}));
      final oldAsset = o['assetId'];
      await tester.runAsync(() => putLayer(state, s, overlayId: id, shape: const ShapeSpec(kind: ShapeKind.circle, color: '#ffd60a')));
      o = StickerOps.of(s.document).single;
      expect(o['assetId'], isNot(oldAsset));
      expect((o['x'] as num).toDouble(), closeTo(0.2, 1e-6));
      expect((o['rotation'] as num).toDouble(), 30);
      expect((o['scale'] as num).toDouble(), 2);
      expect((o['aspect'] as num).toDouble(), closeTo(1, 0.01));
      expect(layerMetaOf(state.engine, id)!.shape.color, '#ffd60a');
      expect(annotationLayers(state.engine, s.document).length, 1);
      final dup = duplicateLayer(state, s, id)!;
      expect(StickerOps.of(s.document).length, 2);
      expect(layerMetaOf(state.engine, dup)!.shape.kind, ShapeKind.circle);
      expect(deleteLayer(s, dup), isTrue);
      expect(StickerOps.of(s.document).length, 1);
      s.undo();
      expect(StickerOps.of(s.document).length, 2);
      expect(annotationLayers(state.engine, s.document).length, 2);
      expect((s.layout()['stickers'] as List).length, 2);
      final out = '${tmp.path}/shape_export.png';
      expect(await tester.runAsync(() => s.exportPng(out)), isNull);
      expect(File(out).lengthSync(), greaterThan(1000));
    }, skip: skip != null);

    testWidgets('text layers: create, persist, re-edit in place keeping position / size / rotation', (tester) async {
      final state = newState();
      state.startDesign(DesignKind.video);
      final s = state.session!;
      final id = (await tester.runAsync(() => putLayer(state, s, text: const TextLayerSpec(text: 'LIVE from Kampala'))))!;
      var o = StickerOps.of(s.document).single;
      expect(o['label'], 'text');
      final meta = layerMetaOf(state.engine, id)!;
      expect(meta.isText, isTrue);
      expect(meta.textSpec.text, 'LIVE from Kampala');
      final size0 = textLayerSize((o['scale'] as num).toDouble(), meta.pxW);
      expect(size0, closeTo(0.06, 0.01));
      s.set('/overlays', StickerOps.update(StickerOps.of(s.document), id, {'x': 0.3, 'y': 0.25, 'rotation': -12.0}));
      await tester.runAsync(() => putLayer(state, s, overlayId: id, text: meta.textSpec.copyWith(text: 'LIVE', color: '#ffd60a', italic: true)));
      o = StickerOps.of(s.document).single;
      final meta2 = layerMetaOf(state.engine, id)!;
      expect(meta2.textSpec.text, 'LIVE');
      expect(meta2.textSpec.italic, isTrue);
      expect((o['x'] as num).toDouble(), closeTo(0.3, 1e-6));
      expect((o['rotation'] as num).toDouble(), -12);
      expect(textLayerSize((o['scale'] as num).toDouble(), meta2.pxW), closeTo(size0, 0.01));
      final reopened = state.engine.openDocument(s.toJson());
      expect(StickerOps.of(reopened.document).single['id'], id);
      reopened.dispose();
    }, skip: skip != null);

    testWidgets('rotate / flip writes bgTransform through the core and the section reflects it', (tester) async {
      final state = newState();
      state.startDesign(DesignKind.photoGraphic);
      final s = state.session!;
      var changed = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
        builder: (ctx, setState) => ListView(children: [BgTransformSection(session: s, onChanged: () => changed++, refresh: () => setState(() {}))]),
      ))));
      expect(find.text('Original'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bg-rotate')));
      await tester.pump();
      expect(BgXform.of(s.document), const BgXform(90));
      await tester.tap(find.byKey(const ValueKey('bg-flip-h')));
      await tester.pump();
      expect(BgXform.of(s.document), const BgXform(90, true));
      expect(find.text('90° · H'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bg-flip-v')));
      await tester.pump();
      expect(s.document['bgTransform'], {'rotation': 90, 'flipH': true, 'flipV': true});
      await tester.tap(find.byKey(const ValueKey('bg-transform-reset')));
      await tester.pump();
      expect(BgXform.of(s.document).identity, isTrue);
      expect(changed, 4);
      s.undo();
      expect(BgXform.of(s.document), const BgXform(90, true, true));
      expect(bgXformExportArgs(s.document), {'bgRotation': 90, 'bgFlipH': true, 'bgFlipV': true});
    }, skip: skip != null);

    testWidgets('Annotations section adds a shape and a text layer from the UI', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final state = newState();
      state.startDesign(DesignKind.photoGraphic);
      final s = state.session!;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(children: [AnnotationsSection(state: state, session: s, onChanged: () {})]))));
      await tester.tap(find.byKey(const ValueKey('shape-rect')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('add-shape')));
      for (var i = 0; i < 20 && StickerOps.of(s.document).isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(StickerOps.of(s.document).single['label'], 'shape:rect');
      await tester.tap(find.text('Text layer'));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('text-layer-input')), 'Hello Kampala');
      await tester.ensureVisible(find.byKey(const ValueKey('add-text-layer')));
      await tester.tap(find.byKey(const ValueKey('add-text-layer')));
      for (var i = 0; i < 20 && StickerOps.of(s.document).length < 2; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(StickerOps.of(s.document).length, 2);
      expect(find.byKey(const ValueKey('layer-chip-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('layer-duplicate')), findsOneWidget);
    }, skip: skip != null);
  });
}
