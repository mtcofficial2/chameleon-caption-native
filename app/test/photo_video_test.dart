import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/export_sheet.dart';
import 'package:chameleon_studio/src/wave2c.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.1.4: photo -> video (default 8 s smooth Zoom In & Out, extendable) for every non-video project + templates.
void main() {
  group('zoomInOut curve', () {
    test('starts and ends at 1.0x, peaks at ~1.14x at the midpoint', () {
      expect(kenBurnsAt(MotionStyle.zoomInOut, 0).$1, closeTo(1.0, 1e-12));
      expect(kenBurnsAt(MotionStyle.zoomInOut, 1).$1, closeTo(1.0, 1e-12));
      expect(kenBurnsAt(MotionStyle.zoomInOut, 0.5).$1, closeTo(1.14, 1e-12));
      expect(kenBurnsAt(MotionStyle.zoomInOut, 0.25).$1, closeTo(1.07, 1e-12));
      expect(kenBurnsAt(MotionStyle.zoomInOut, 0.3).$2, 0.0); // centred, no pan
      expect(breathe(0), closeTo(0, 1e-12));
      expect(breathe(0.5), closeTo(1, 1e-12));
      expect(breathe(1), closeTo(0, 1e-12));
    });
    test('smooth: symmetric about the midpoint, monotonic up then down, zero slope at the ends, clamped', () {
      for (var i = 0; i <= 50; i++) {
        final t = i / 100;
        expect(kenBurnsAt(MotionStyle.zoomInOut, t).$1, closeTo(kenBurnsAt(MotionStyle.zoomInOut, 1 - t).$1, 1e-12));
      }
      var prev = 1.0;
      for (var i = 1; i <= 50; i++) {
        final k = kenBurnsAt(MotionStyle.zoomInOut, i / 100).$1;
        expect(k, greaterThanOrEqualTo(prev));
        prev = k;
      }
      expect(kenBurnsAt(MotionStyle.zoomInOut, 0.01).$1 - 1, lessThan(0.0005)); // eased start
      expect(kenBurnsAt(MotionStyle.zoomInOut, -3).$1, closeTo(1.0, 1e-12));
      expect(kenBurnsAt(MotionStyle.zoomInOut, 9).$1, closeTo(1.0, 1e-12));
      for (var i = 0; i <= 200; i++) {
        final k = kenBurnsAt(MotionStyle.zoomInOut, i / 200).$1;
        expect(k, inInclusiveRange(1.0, 1.14 + 1e-12));
        expect(kenBurnsCovers(MotionStyle.zoomInOut, i / 200), isTrue); // never exposes an edge
      }
    });
    test('first style, labelled, and the default', () {
      expect(MotionStyle.values.first, MotionStyle.zoomInOut);
      expect(MotionStyle.zoomInOut.label, 'Zoom In & Out');
      expect(MotionStyle.fromId(null), MotionStyle.zoomInOut);
      expect(MotionStyle.fromId('nope'), MotionStyle.zoomInOut);
      expect(MotionStyle.fromId('zoomIn'), MotionStyle.zoomIn); // old projects keep their style
    });
  });

  group('duration + JSON', () {
    test('default is 8 s (240 frames at 30 fps) and "8s · Zoom In & Out"', () {
      const m = MotionSettings();
      expect(m.durationSec, 8);
      expect(m.style, MotionStyle.zoomInOut);
      expect(m.frames, 240);
      expect(m.summary, '8s · Zoom In & Out');
      expect(MotionSettings.fromJson(null).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      expect(MotionSettings.fromJson('x').durationSec, 8);
    });
    test('extended durations 15 / 30 / 60 / 120 s, any whole 3..120, bad values fall back to 8', () {
      for (final d in [15, 30, 60, 120, 3, 7, 45]) {
        final m = MotionSettings.fromJson({'style': 'zoomInOut', 'durationSec': d});
        expect(m.durationSec, d);
        expect(m.frames, d * 30);
      }
      for (final bad in [2, 121, 7.5, -1, 'x', null]) {
        expect(MotionSettings.fromJson({'durationSec': bad}).durationSec, 8, reason: '$bad');
      }
      expect(motionDurations, [5, 8, 12, 15, 30, 60]);
      expect(const MotionSettings().copyWith(durationSec: 500).durationSec, 120);
      expect(const MotionSettings().copyWith(durationSec: 0).durationSec, 3);
    });
    test('JSON round trip and backward compatibility', () {
      const m = MotionSettings(style: MotionStyle.panLeft, durationSec: 30);
      expect(MotionSettings.fromJson(jsonDecode(jsonEncode(m.toJson()))).toJson(), m.toJson());
      // an old project's saved motion keeps its style / duration; a project without motion gets the new default
      expect(MotionSettings.fromJson({'style': 'zoomIn', 'durationSec': 10}).toJson(), {'style': 'zoomIn', 'durationSec': 10});
      expect(MotionSettings.fromJson(<String, Object?>{}).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
    });
    test('templates: video-template detection, motion and conversion (pure)', () {
      final photo = {'id': 'tpl_1', 'name': 'Look', 'kind': 'photo-graphic', 'document': {'kind': 'photo-graphic'}};
      expect(isVideoTemplate(photo), isFalse);
      final v = templateAsVideo(photo);
      expect(isVideoTemplate(v), isTrue);
      expect(templateMotion(v).summary, '8s · Zoom In & Out');
      expect(photo['document'], {'kind': 'photo-graphic'}, reason: 'original untouched');
      final keep = templateAsVideo({...photo, 'document': {'kind': 'photo-graphic', 'motion': {'style': 'panRight', 'durationSec': 30}}});
      expect(templateMotion(keep).toJson(), {'style': 'panRight', 'durationSec': 30});
      final forced = templateAsVideo(photo, motion: const MotionSettings(durationSec: 15));
      expect(templateMotion(forced).durationSec, 15);
      expect(isVideoTemplate({'kind': 'video', 'document': {}}), isTrue);
    });
  });

  // Real C++ core (CI sets CHAMELEON_CORE_LIB).
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  AppState newState() {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_pv');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine);
  }

  group('native core', () {
    test('motion persists for photo, blog-imported and card-only projects', () {
      final state = newState();
      final engine = state.engine;
      // a blog / link import (From Link / Blog, Android Share) is a photo project
      final img = File('${Directory.systemTemp.path}/cc_pv_featured.jpg')..writeAsBytesSync(List.filled(32, 0));
      state.startFromPostImport(title: 'Floods hit Kampala', credit: const {'show': true, 'prefix': 'Source', 'text': 'Daily Monitor', 'url': 'https://monitor.co.ug/x'}, imagePath: img.path);
      var s = state.session!;
      expect(s.document['kind'], 'photo-graphic');
      expect(s.document['canvas']['background']['assetId'], isNotNull);
      expect(MotionSettings.fromJson(s.document['motion']).toJson(), {'style': 'zoomInOut', 'durationSec': 8}); // default
      expect(s.set('/motion', const MotionSettings(durationSec: 30).toJson()), isTrue);
      state.saveCurrent();
      var saved = jsonDecode(engine.loadDesign(s.document['id'] as String)!) as Map<String, dynamic>;
      expect(saved['motion'], {'style': 'zoomInOut', 'durationSec': 30});
      // every whole value 3..120 is accepted by the core, out-of-range ones fall back
      expect(s.set('/motion', const MotionSettings(durationSec: 120).toJson()), isTrue);
      expect(MotionSettings.fromJson(s.document['motion']).durationSec, 120);
      // a plain old project without motion loads with the new defaults
      state.startDesign(DesignKind.photoGraphic);
      s = state.session!;
      expect(s.document.containsKey('motion') ? MotionSettings.fromJson(s.document['motion']).durationSec : 8, 8);
      // card-only (caption-card) projects can be exported as video too
      state.startDesign(DesignKind.captionCard);
      s = state.session!;
      expect(s.set('/motion', const MotionSettings(durationSec: 12).toJson()), isTrue);
      expect(s.document['motion'], {'style': 'zoomInOut', 'durationSec': 12});
      // video projects never carry photo motion
      state.startDesign(DesignKind.video);
      expect(state.session!.document.containsKey('motion'), isFalse);
    }, skip: skip);

    test('photo template -> video template: save, duplicate, convert, use', () {
      final state = newState();
      final engine = state.engine;
      state.startDesign(DesignKind.photoGraphic);
      var s = state.session!;
      expect(s.set('/motion', const MotionSettings(style: MotionStyle.zoomInOut, durationSec: 30).toJson()), isTrue);
      engine.saveTemplate(s.makeTemplate('Reel look'));
      var saved = engine.listTemplates().firstWhere((t) => t['name'] == 'Reel look');
      expect(saved['kind'], 'photo-graphic');
      expect(isVideoTemplate(Map<String, dynamic>.from(saved)), isTrue);
      expect(templateMotion(Map<String, dynamic>.from(saved)).toJson(), {'style': 'zoomInOut', 'durationSec': 30}); // saving keeps it
      // duplicating keeps it
      state.duplicateTemplate('${saved['id']}');
      final copy = engine.listTemplates().firstWhere((t) => t['name'] == 'Reel look copy');
      expect(templateMotion(Map<String, dynamic>.from(copy)).durationSec, 30);
      // a template saved without motion is a plain photo template until converted: default 8 s Zoom In & Out
      state.startDesign(DesignKind.photoGraphic);
      s = state.session!;
      engine.saveTemplate(s.makeTemplate('Plain look'));
      final plain = Map<String, dynamic>.from(engine.listTemplates().firstWhere((t) => t['name'] == 'Plain look'));
      expect(isVideoTemplate(plain), isFalse);
      final nid = state.convertTemplateToVideo('${plain['id']}')!;
      final conv = Map<String, dynamic>.from(engine.listTemplates().firstWhere((t) => t['id'] == nid));
      expect(conv['name'], 'Plain look · Video');
      expect(conv['kind'], 'photo-graphic');
      expect(isVideoTemplate(conv), isTrue);
      expect(templateMotion(conv).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      expect(state.convertTemplateToVideo('missing'), isNull);
      // using it starts a photo project that carries the motion (Export & Share opens on Video (MP4) 8s)
      state.startFromTemplate(jsonEncode(conv), DesignKind.photoGraphic);
      expect(MotionSettings.fromJson(state.session!.document['motion']).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      // "Use as Video" on the plain photo template
      state.startFromTemplate(jsonEncode(templateAsVideo(plain)), DesignKind.photoGraphic);
      expect(state.session!.document['motion'], {'style': 'zoomInOut', 'durationSec': 8});
      // applying a template without motion keeps the project's own motion; applying one with motion adopts it
      expect(state.session!.set('/motion', const MotionSettings(durationSec: 45).toJson()), isTrue);
      expect(state.session!.applyTemplate(jsonEncode(plain)), isTrue);
      expect(state.session!.document['motion']['durationSec'], 45);
      expect(state.session!.applyTemplate(jsonEncode(conv)), isTrue);
      expect(state.session!.document['motion']['durationSec'], 8);
      // a photo template applied on a video project transfers the text look only: still a video project
      state.startDesign(DesignKind.video);
      expect(state.session!.applyTemplate(jsonEncode(conv)), isTrue);
      expect(state.session!.document['kind'], 'video');
      expect(state.session!.document.containsKey('motion'), isFalse);
    }, skip: skip);

    testWidgets('Export & Share opens on Video (MP4) 8s Zoom In & Out for a photo project and extends the duration', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final state = newState();
      state.startDesign(DesignKind.photoGraphic);
      final s = state.session!;
      var reelCalls = 0, pngCalls = 0;
      MotionSettings? exported;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: TextButton(
          key: const ValueKey('open'),
          onPressed: () => showExportSheet(c, session: s, onChanged: () {}, actions: ExportActions(
            single: (mp4, preset) async { pngCalls++; return const ExportOutcome(null, 'png'); },
            batch: (mp4, preset, ratios, status) async => const [],
            reel: (preset, audio) async { reelCalls++; exported = MotionSettings.fromJson(s.document['motion']); return const ExportOutcome(null, 'reel'); },
            pickMusic: () async => null,
          )),
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      expect(find.text('Video (MP4)'), findsOneWidget);
      expect(find.text('Photo (PNG)'), findsOneWidget);
      expect(find.byKey(const ValueKey('reel-section')), findsOneWidget);
      expect(find.text('8s · Zoom In & Out'), findsWidgets);
      expect(find.byKey(const ValueKey('batch-toggle')), findsNothing); // batch is for stills
      // extend: chip 30 s, then + stepper
      await tester.tap(find.byKey(const ValueKey('motion-dur-30')));
      await tester.pump();
      expect(s.document['motion']['durationSec'], 30);
      await tester.tap(find.byKey(const ValueKey('motion-plus')));
      await tester.pump();
      expect(s.document['motion']['durationSec'], 31);
      await tester.tap(find.byKey(const ValueKey('motion-dur-8')));
      await tester.pump();
      expect(find.text('8s · Zoom In & Out'), findsWidgets);
      // export goes through the video path, not PNG
      await tester.ensureVisible(find.byKey(const ValueKey('export-save')));
      await tester.tap(find.byKey(const ValueKey('export-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('export-progress-screen')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('export-progress-done')));
      await tester.pumpAndSettle();
      expect(reelCalls, 1);
      expect(pngCalls, 0);
      expect(exported!.toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      // still one tap away: Photo (PNG)
      await tester.tap(find.text('Photo (PNG)'));
      await tester.pump();
      expect(find.byKey(const ValueKey('reel-section')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('export-save')));
      await tester.tap(find.byKey(const ValueKey('export-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('export-progress-done')));
      await tester.pumpAndSettle();
      expect(pngCalls, 1);
      expect(reelCalls, 1);
    }, skip: skip != null);
  });
}
