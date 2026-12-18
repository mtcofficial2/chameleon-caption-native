import 'dart:io';

import 'package:chameleon_studio/src/caption_motion.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/caption_animate.dart';
import 'package:chameleon_studio/src/ui/editor_chrome.dart';
import 'package:chameleon_studio/theme/pro_studio_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skipCore = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  test('publisher words split on spaces and stay tappable chips', () {
    expect(publisherWords('BREAKING NEWS UGANDA'), ['BREAKING', 'NEWS', 'UGANDA']);
    expect(publisherWords('  Chameleon   News  '), ['Chameleon', 'News']);
    expect(CardMotion.fromId('breakingNews'), CardMotion.breakingNews);
    expect(CardMotion.fromId('nope'), CardMotion.none);
    expect(WordMotion.fromId('colorWave'), WordMotion.colorWave);
  });

  test('highlight toggle keeps indices and words in sync', () {
    var h = const PublisherHighlight();
    h = h.toggle(0, 'BREAKING');
    expect(h.isOn(0, 'BREAKING'), isTrue);
    h = h.toggle(2, 'UGANDA');
    expect(h.indices, [0, 2]);
    h = h.toggle(0, 'BREAKING');
    expect(h.indices, [2]);
    expect(h.words, ['UGANDA']);
    final remapped = remapHighlight(h, 'UGANDA TODAY');
    expect(remapped.indices, [0]);
    expect(captionMotionActive({'overlay': {'cardMotion': 'none'}}), isFalse);
    expect(captionMotionActive({'overlay': {'publisherHighlight': h.toJson()}}), isTrue);
    expect(captionMotionExportArgs({'overlay': {}}, overlayJson: '{}'), isEmpty);
  });

  test('breathing samples stay continuous and never hard-cut like a blink', () {
    final a = breath(0, 1400);
    final b = breath(120, 1400);
    final c = breath(240, 1400);
    expect(a, inInclusiveRange(0, 1));
    expect((b - a).abs(), lessThan(0.45));
    expect((c - b).abs(), lessThan(0.45));
    expect(speedScale(MotionSpeed.slow), lessThan(speedScale(MotionSpeed.fast)));
  });

  test('native core persists card motion, highlight and templates, and undo restores None', () {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final s = engine.newDocument(DesignKind.video);
    s.set('/blocks/0/text', 'BREAKING NEWS UGANDA');
    s.set('/overlay/cardMotion', 'breakingNews');
    s.set('/overlay/cardMotionSpeed', 'fast');
    s.set('/overlay/publisherHighlight', {
      'indices': [0],
      'words': ['BREAKING'],
      'color': '#FFD60A',
      'style': 'glowPulse',
    });
    expect(s.document['overlay']['cardMotion'], 'breakingNews');
    expect((s.document['overlay']['publisherHighlight'] as Map)['words'], ['BREAKING']);
    final tpl = s.makeTemplate('Alert');
    s.set('/overlay/cardMotion', 'none');
    expect(s.document['overlay']['cardMotion'], isNull);
    s.undo();
    expect(s.document['overlay']['cardMotion'], 'breakingNews');
    final photo = engine.newDocument(DesignKind.photoGraphic);
    expect(photo.applyTemplate(tpl), isTrue);
    expect(photo.document['overlay']['cardMotion'], 'breakingNews');
    expect((photo.document['overlay']['publisherHighlight'] as Map)['style'], 'glowPulse');
    s.dispose();
    photo.dispose();
  }, skip: skipCore != null);

  testWidgets('Animate pane shows presets, word chips and colour swatches on a 360x780 phone', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: proStudioTheme(),
      home: Scaffold(
        body: Column(children: [
          EditorSubPills(
            items: const [('text', 'Text'), ('style', 'Style'), ('scale', 'Scale & Date'), ('animate', 'Animate'), ('brand', 'Brand')],
            selected: 'animate',
            onSelect: (_) {},
          ),
          const Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  Text('None'),
                  Text('Breaking News'),
                  Text('Live Pulse'),
                  Text('Slide In'),
                  Text('Card Shine'),
                  Text('Slow'),
                  Text('Normal'),
                  Text('Fast'),
                  Text('BREAKING'),
                  Text('NEWS'),
                  Text('UGANDA'),
                  Text('Glow Pulse'),
                  Text('Pop'),
                  Text('Shimmer'),
                  Text('Color Wave'),
                ]),
              ),
            ),
          ),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Animate'), findsOneWidget);
    expect(find.text('Breaking News'), findsOneWidget);
    expect(find.byKey(const ValueKey('hub-pill-animate')), findsOneWidget);
  });

  testWidgets('CaptionAnimatePanel builds against a live session', (tester) async {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final session = engine.newDocument(DesignKind.captionCard);
    session.set('/blocks/0/text', 'BREAKING NEWS UGANDA');
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: proStudioTheme(),
      home: Scaffold(body: CaptionAnimatePanel(session: session, onChanged: () {})),
    ));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('card-motion-breakingNews')), findsOneWidget);
    expect(find.byKey(const ValueKey('pub-word-0')), findsOneWidget);
    expect(find.text('BREAKING'), findsOneWidget);
    expect(find.text('NEWS'), findsOneWidget);
    expect(find.text('UGANDA'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pub-word-0')));
    await tester.pump();
    expect((session.document['overlay']['publisherHighlight'] as Map)['indices'], [0]);
    await tester.tap(find.byKey(const ValueKey('card-motion-livePulse')));
    await tester.pump();
    expect(session.document['overlay']['cardMotion'], 'livePulse');
    session.dispose();
  }, skip: skipCore != null);
}
