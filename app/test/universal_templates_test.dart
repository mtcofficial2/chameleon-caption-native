import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/templates_screen.dart';
import 'package:chameleon_studio/src/universal_templates.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.1.9: every template (built-in and saved) works for BOTH photos and videos.
void main() {
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  AppState newState() {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_ut');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine);
  }

  /// What the editor does after the gallery pick: registers the clip + trim for a video, the photo asset for a photo.
  void attachClip(AppState st, {double seconds = 12}) {
    final s = st.session!;
    st.engine.setPref('clip:${s.document['id']}', '/tmp/clip.mp4');
    s.beginGroup();
    s.set('/video/sourceDuration', seconds);
    s.set('/video/trimStart', 1);
    s.set('/video/trimEnd', seconds - 1);
    s.endGroup();
  }

  void attachPhoto(AppState st) => st.session!.set('/canvas/background/assetId', 'ast_photo');

  String styleOf(Map<String, dynamic> doc) => doc['kind'] == 'video' ? '${doc['video']['frame']}' : '${(doc['card'] as Map?)?['style'] ?? 'newsroom'}';

  group('universal templates (native core)', () {
    test('every built-in template starts a Photo project AND a Video project with its design', () {
      final state = newState();
      final tpls = starterTemplates(state.engine);
      expect(tpls.length, starterSpecs.length);
      for (final t in tpls) {
        expect(isBuiltInTemplate(t), isTrue);
        final wantStyle = templateLook(t);
        // photo
        state.startFromTemplateAs(t, TemplateStart.photo);
        var d = state.session!.document;
        expect(d['kind'], 'photo-graphic', reason: '${t['name']}');
        expect(d['templateId'], t['id']);
        expect(state.pendingPick, isTrue);
        attachPhoto(state);
        expect(state.session!.document['canvas']['background']['assetId'], 'ast_photo');
        expect(styleOf(state.session!.document), wantStyle, reason: 'photo style of ${t['name']}');
        // video
        state.startFromTemplateAs(t, TemplateStart.video);
        d = state.session!.document;
        expect(d['kind'], 'video', reason: '${t['name']}');
        expect(d['canvas']['background']['type'], 'video');
        expect(state.pendingPick, isTrue);
        attachClip(state);
        d = state.session!.document;
        expect(d['video']['trimStart'], 1);
        expect(d['video']['trimEnd'], 11);
        expect(styleOf(d), wantStyle, reason: 'video style of ${t['name']}');
        expect(d['blocks'].firstWhere((b) => b['role'] == 'headline')['text'], '');
        expect(state.engine.getPref('clip:${d['id']}'), '/tmp/clip.mp4');
        // blank keeps the template's own format and does not ask for media
        state.startFromTemplateAs(t, TemplateStart.blank);
        expect(state.session!.document['kind'], '${t['kind']}');
        expect(state.pendingPick, isFalse);
      }
    }, skip: skip);

    test('user-saved templates work identically from a photo and from a video', () {
      final state = newState();
      final engine = state.engine;
      // saved from a video: custom frame + radius + colour + brand
      state.startDesign(DesignKind.video);
      var s = state.session!;
      s.beginGroup();
      s.set('/video/frame', 'minimal');
      s.set('/video/brandName', 'Acme TV');
      s.set('/overlay/radius', 31);
      s.set('/blocks/0/color', '#12ab34');
      s.endGroup();
      engine.saveTemplate(s.makeTemplate('From video'));
      // saved from a photo: card style + watermark
      state.startDesign(DesignKind.photoGraphic);
      s = state.session!;
      s.beginGroup();
      s.set('/card', {...(s.document['card'] as Map? ?? {}), 'style': 'minimal', 'watermarkEnabled': true, 'watermarkText': 'Acme Photo', 'tagPillEnabled': true, 'tagPillText': 'LIVE'});
      s.set('/overlay/radius', 7);
      s.endGroup();
      engine.saveTemplate(s.makeTemplate('From photo'));
      final saved = engine.listTemplates();
      final fromVideo = saved.firstWhere((t) => t['name'] == 'From video');
      final fromPhoto = saved.firstWhere((t) => t['name'] == 'From photo');
      expect(fromVideo['kind'], 'video');
      expect(fromPhoto['kind'], 'photo-graphic');

      for (final t in [fromVideo, fromPhoto]) {
        for (final mode in [TemplateStart.photo, TemplateStart.video]) {
          state.startFromTemplateAs(t, mode);
          final d = state.session!.document;
          expect(d['kind'], mode.kindId, reason: '${t['name']} as ${mode.name}');
          expect(styleOf(d), 'minimal', reason: '${t['name']} as ${mode.name}');
          expect(d['overlay']['radius'], t == fromVideo ? 31 : 7);
        }
      }
      // the video look's colour and brand reach a photo project; the photo look's watermark reaches a video project
      state.startFromTemplateAs(fromVideo, TemplateStart.photo);
      expect(state.session!.document['blocks'][0]['color'], '#12ab34');
      expect(state.session!.document['card']['watermarkText'], 'Acme TV');
      state.startFromTemplateAs(fromPhoto, TemplateStart.video);
      expect(state.session!.document['video']['brandName'], 'Acme Photo');
      expect(state.session!.document['card']['tagPillText'], 'LIVE');
    }, skip: skip);

    test('applying any template onto an open video keeps its clip; onto an open photo keeps its photo', () {
      final state = newState();
      final all = [...starterTemplates(state.engine)];
      state.startDesign(DesignKind.photoGraphic);
      state.engine.saveTemplate(state.session!.makeTemplate('Saved photo look'));
      state.startDesign(DesignKind.video);
      state.session!.set('/video/frame', 'minimal');
      state.engine.saveTemplate(state.session!.makeTemplate('Saved video look'));
      all.addAll(state.engine.listTemplates().map((t) => Map<String, dynamic>.from(t)));
      expect(all.length, starterSpecs.length + 2);

      for (final t in all) {
        // video project with a clip, trim, a headline and music
        state.startDesign(DesignKind.video);
        var s = state.session!;
        attachClip(state, seconds: 20);
        s.beginGroup();
        s.set('/video/bgAudioPath', '/tmp/music.mp3');
        s.set('/blocks/1/text', 'My video headline');
        s.endGroup();
        expect(s.applyTemplate(jsonEncode(t)), isTrue, reason: '${t['name']} on video');
        var d = s.document;
        expect(d['kind'], 'video');
        expect(d['video']['trimStart'], 1);
        expect(d['video']['trimEnd'], 19);
        expect(d['video']['sourceDuration'], 20);
        expect(d['video']['bgAudioPath'], '/tmp/music.mp3');
        expect(d['blocks'][1]['text'], 'My video headline');
        expect(state.engine.getPref('clip:${d['id']}'), '/tmp/clip.mp4');
        expect(styleOf(d), templateLook(t).isEmpty ? styleOf(d) : templateLook(t), reason: '${t['name']} style on video');

        // photo project with a photo and a headline
        state.startDesign(DesignKind.photoGraphic);
        s = state.session!;
        attachPhoto(state);
        s.set('/blocks/1/text', 'My photo headline');
        expect(s.applyTemplate(jsonEncode(t)), isTrue, reason: '${t['name']} on photo');
        d = s.document;
        expect(d['kind'], 'photo-graphic');
        expect(d['canvas']['background']['assetId'], 'ast_photo');
        expect(d['blocks'][1]['text'], 'My photo headline');
        expect(styleOf(d), templateLook(t).isEmpty ? styleOf(d) : templateLook(t), reason: '${t['name']} style on photo');
        expect(d.containsKey('video'), isFalse);
      }
    }, skip: skip);

    test('switching media inside the editor keeps the template design (photo <-> video)', () {
      final state = newState();
      final minimal = starterTemplates(state.engine).firstWhere((t) => t['name'] == 'Minimal Video');
      // start blank from a template (its own video format), design applied, then swap to a photo
      state.startFromTemplateAs(minimal, TemplateStart.blank);
      state.session!.set('/blocks/1/text', 'Keep this headline');
      expect(state.convertSessionKind(DesignKind.photoGraphic), isTrue);
      var d = state.session!.document;
      expect(d['kind'], 'photo-graphic');
      expect(d['card']['style'], 'minimal');
      expect(d['blocks'][1]['text'], 'Keep this headline');
      expect(d['canvas']['background']['type'], 'image');
      // ...and back to a video with the same design
      expect(state.convertSessionKind(DesignKind.video), isTrue);
      d = state.session!.document;
      expect(d['kind'], 'video');
      expect(d['video']['frame'], 'minimal');
      expect(d['blocks'][1]['text'], 'Keep this headline');
      expect(state.convertSessionKind(DesignKind.video), isFalse); // already a video
      // one undo returns to the photo
      state.session!.undo();
      expect(state.session!.document['kind'], 'photo-graphic');
    }, skip: skip);

    testWidgets('Templates screen shows every template (no Photo/Video silos) and tapping one offers Photo, Video and Blank', (tester) async {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      final state = newState();
      state.startDesign(DesignKind.video);
      state.engine.saveTemplate(state.session!.makeTemplate('Saved reel'));
      state.startDesign(DesignKind.photoGraphic);
      state.engine.saveTemplate(state.session!.makeTemplate('Saved still'));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: TemplatesScreen(state: state))));
      await tester.pump();
      expect(find.byKey(const ValueKey('filter-Video')), findsNothing);
      expect(find.byKey(const ValueKey('filter-Photo')), findsNothing);
      for (final f in templateFilters) {
        expect(find.byKey(ValueKey('filter-$f')), findsOneWidget);
      }
      void expectAll() {
        for (final n in ['Newsroom (Classic)', 'Newsroom Video', 'Minimal Video', 'Photo Graphic', 'Saved reel', 'Saved still']) {
          expect(find.text(n), findsOneWidget, reason: n);
        }
        expect(find.byKey(const ValueKey('universal-badge')), findsNWidgets(6));
        expect(find.text('Convert to Video Template'), findsNothing);
      }
      expectAll();
      // the "All" filter after browsing other filters still lists every template
      await tester.tap(find.byKey(const ValueKey('filter-Mine')));
      await tester.pump();
      expect(find.text('Saved reel'), findsOneWidget);
      expect(find.text('Saved still'), findsOneWidget);
      expect(find.text('Newsroom Video'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('filter-Built-in')));
      await tester.pump();
      expect(find.text('Newsroom Video'), findsOneWidget);
      expect(find.text('Saved reel'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('filter-All')));
      await tester.pump();
      expectAll();

      // a built-in video-origin template offers Photo and Video (and Blank)
      await tester.tap(find.byKey(const ValueKey('starter-Newsroom Video')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tpl-start-photo')), findsOneWidget);
      expect(find.byKey(const ValueKey('tpl-start-video')), findsOneWidget);
      expect(find.byKey(const ValueKey('tpl-start-blank')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tpl-start-photo')));
      await tester.pumpAndSettle();
      expect(state.session!.document['kind'], 'photo-graphic');
      expect(state.session!.document['card']['style'], 'newsroom');
      // a saved photo-origin template offers the same three ways and starts a real video project
      await tester.tap(find.byKey(ValueKey('tpl-${state.engine.listTemplates().firstWhere((t) => t['name'] == 'Saved still')['id']}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tpl-start-photo')), findsOneWidget);
      expect(find.byKey(const ValueKey('tpl-start-video')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tpl-start-video')));
      await tester.pumpAndSettle();
      expect(state.session!.document['kind'], 'video');
      expect(state.pendingPick, isTrue);
    }, skip: skip != null);
  });

  test('template filters and search are layout based, never media based', () {
    final video = {'id': 'tpl_a', 'name': 'Reel', 'kind': 'video', 'document': {'video': {'frame': 'minimal'}}};
    final photo = {'id': 'tpl_b', 'name': 'Still', 'kind': 'photo-graphic', 'document': {'card': {'style': 'newsroom'}}};
    final starter = {'id': 'starter-x', 'name': 'Newsroom Video', 'kind': 'video', 'document': {'video': {'frame': 'newsroom'}}};
    for (final t in [video, photo, starter]) {
      expect(templateMatches(t, 'All'), isTrue);
    }
    expect(templateMatches(video, 'Minimal'), isTrue);
    expect(templateMatches(photo, 'Minimal'), isFalse);
    expect(templateMatches(photo, 'Newsroom'), isTrue);
    expect(templateMatches(starter, 'Built-in'), isTrue);
    expect(templateMatches(video, 'Built-in'), isFalse);
    expect(templateMatches(video, 'Mine'), isTrue);
    expect(templateMatches(photo, 'All', query: 'sti'), isTrue);
    expect(templateMatches(video, 'All', query: 'sti'), isFalse);
    expect(universalBadge, 'Photo & Video');
  });
}
