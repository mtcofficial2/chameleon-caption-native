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
    expect(CardMotion.fromId('livePulse'), CardMotion.none);
    expect(CardMotion.fromId('nope'), CardMotion.none);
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
    expect(captionMotionActive({'overlay': {'publisherHighlight': h.toJson()}}), isFalse);
    expect(captionMotionActive({'overlay': {'cardMotion': 'breakingNews'}}), isTrue);
    expect(captionMotionActive({'overlay': {'publisherTyping': 'typing'}}), isTrue);
    expect(captionMotionExportArgs({'overlay': {}}, overlayJson: '{}'), isEmpty);
  });

  test('discrete animation state caching skips redundant overlay renders', () {
    final blink = {
      'overlay': {'cardMotion': 'breakingNews', 'blinkSpeed': 1.0},
      'blocks': [
        {'role': 'masthead', 'text': 'CHAMELEON NEWS'},
      ],
    };
    expect(overlayAnimUniqueStates(blink, durationMs: 60000), 2);
    expect(overlayAnimRasterCount(blink, durationMs: 60000, cacheSize: 2), 2);
    expect(overlayAnimState(blink, 0).pillVisible, isTrue);
    expect(overlayAnimState(blink, blinkPeriodMs(1) * 0.6).pillVisible, isFalse);
    expect(overlayAnimState(blink, 10).key, overlayAnimState(blink, 40).key);

    final typing = {
      'overlay': {'publisherTyping': 'typing', 'typingSpeed': 1.0},
      'blocks': [
        {'role': 'masthead', 'text': 'CHAMELEON NEWS UG'},
      ],
    };
    final first = overlayAnimState(typing, 0);
    expect(overlayAnimState(typing, 20).key, first.key);
    expect(overlayAnimState(typing, 400).typedCharCount, greaterThan(first.typedCharCount));
    final typedRenders = overlayAnimRasterCount(typing, durationMs: 60000);
    expect(typedRenders, lessThan(60 * 30));
    expect(typedRenders, greaterThan(20));
  });

  test('breaking news blink is a crisp on/off cycle whose speed is continuous', () {
    expect(breakingBlinkOn(0, 1), isTrue);
    expect(breakingBlinkOn(blinkPeriodMs(1) * 0.6, 1), isFalse);
    expect(blinkPeriodMs(0.25), greaterThan(blinkPeriodMs(3)));
    expect(breakingBlinkOn(200, 0.25), isNot(breakingBlinkOn(200, 3)));
    expect(formatSpeed(1), '1.0x');
    expect(formatSpeed(1.8), '1.8x');
    expect(formatSpeed(2.5), '2.5x');
  });

  test('live preview keeps the blue publisher bar steady and blinks only the small red BREAKING pill', () {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final session = engine.newDocument(DesignKind.captionCard) as FfiSession;
    session.set('/blocks/0/text', 'FREE JOB OPPORTUNITIES VISIT MTC.UG ON CHROME');
    session.set('/blocks/1/text', 'Floods hit the city');
    session.set('/overlay/cardMotion', 'breakingNews');
    session.set('/overlay/blinkSpeed', 1.0);

    List<int> px(PreviewFrame f, int x, int y) {
      final i = (y.clamp(0, f.height - 1) * f.width + x.clamp(0, f.width - 1)) * 4;
      return [f.rgba[i], f.rgba[i + 1], f.rgba[i + 2], f.rgba[i + 3]];
    }

    bool isBlue(List<int> p) => p[2] > 90 && p[2] > p[0] + 40 && p[1] < 140;
    bool isRed(List<int> p) => p[0] > 90 && p[0] > p[1] + 40 && p[0] > p[2] + 40;
    bool isWhite(List<int> p) => p[0] > 220 && p[1] > 220 && p[2] > 220;

    session.setAnimMs(0);
    final on = session.renderNow(500, 900)!;
    final lay = session.layout();
    final scale = on.width / (lay['frame']['width'] as num).toDouble();
    final blocks = (lay['blocks'] as List).cast<Map>();
    final mast = blocks.firstWhere((b) => b['role'] == 'masthead');
    final head = blocks.firstWhere((b) => b['role'] == 'headline');
    expect(head.containsKey('pill'), isTrue);
    expect((head['pill'] as Map)['text'], 'BREAKING');
    final pill = head['pill'] as Map;
    final mastX = (((mast['x'] as num) + 8) * scale).round();
    final mastY = (((mast['y'] as num) + (mast['height'] as num) / 2) * scale).round();
    final pillX = (((pill['x'] as num) + (pill['width'] as num) / 2) * scale).round();
    final pillY = (((pill['y'] as num) + (pill['height'] as num) / 2) * scale).round();
    final headY = ((head['y'] as num) * scale).round();

    expect(isBlue(px(on, mastX, mastY)), isTrue);
    expect(isRed(px(on, mastX, mastY)), isFalse);
    expect(isRed(px(on, pillX, pillY)), isTrue);

    session.setAnimMs((blinkPeriodMs(1) * 0.6).round());
    final off = session.renderNow(500, 900)!;
    expect(off.width, on.width);
    expect(isBlue(px(off, mastX, mastY)), isTrue);
    expect(isRed(px(off, mastX, mastY)), isFalse);
    expect(isRed(px(off, pillX, pillY)), isFalse);
    expect(isWhite(px(off, pillX, pillY)), isTrue);
    expect(((session.layout()['blocks'] as List).cast<Map>().firstWhere((b) => b['role'] == 'headline')['y'] as num) * scale, closeTo(headY, 1));

    session.set('/overlay/cardMotion', 'none');
    session.setAnimMs(null);
    final classic = session.layout();
    final classicHead = (classic['blocks'] as List).cast<Map>().firstWhere((b) => b['role'] == 'headline');
    expect(classicHead.containsKey('pill'), isFalse);
    session.dispose();
  }, skip: skipCore != null);

  test('publisher typing reveals more characters as time and speed increase', () {
    const total = 20;
    final slow = typingReveal(400, 0.5, total);
    final mid = typingReveal(400, 1.0, total);
    final fast = typingReveal(400, 2.5, total);
    expect(slow.visible, lessThan(mid.visible));
    expect(mid.visible, lessThan(fast.visible));
    expect(typingReveal(0, 1, total).visible, 0);
    final holdAt = (total / typingCharsPerSec(1) * 1000) + 200;
    expect(typingReveal(holdAt, 1, total).visible, total);
    expect(typingReveal(holdAt, 1, total).complete, isTrue);
    final loopAt = (total / typingCharsPerSec(1) * 1000) + kTypingHoldMs + kTypingGapMs + 40;
    expect(typingReveal(loopAt, 1, total).visible, lessThan(total));
  });

  test('v2.5.0 overlay fields deserialize onto blink and typing defaults', () {
    expect(blinkSpeedOf({'overlay': {'cardMotion': 'breakingNews', 'cardMotionSpeed': 'fast'}}), 1.55);
    expect(blinkSpeedOf({'overlay': {'blinkSpeed': 2.4}}), 2.4);
    expect(publisherTypingOf({'overlay': {'publisherTyping': 'typing'}}), isTrue);
    expect(typingSpeedOf({'overlay': {'typingSpeed': 0.4}}), 0.4);
    expect(cardMotionOf({'overlay': {'cardMotion': 'slideIn'}}), CardMotion.none);
  });

  test('native core persists blink, typing, highlight and templates, and undo restores Off', () {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final s = engine.newDocument(DesignKind.video);
    s.set('/blocks/0/text', 'BREAKING NEWS UGANDA');
    s.set('/overlay/cardMotion', 'breakingNews');
    s.set('/overlay/blinkSpeed', 1.8);
    s.set('/overlay/publisherTyping', 'typing');
    s.set('/overlay/typingSpeed', 2.5);
    s.set('/overlay/publisherHighlight', {
      'indices': [0],
      'words': ['BREAKING'],
      'color': '#FFD60A',
      'style': 'glowPulse',
    });
    expect(s.document['overlay']['cardMotion'], 'breakingNews');
    expect((s.document['overlay']['blinkSpeed'] as num).toDouble(), closeTo(1.8, 0.001));
    expect(s.document['overlay']['publisherTyping'], 'typing');
    expect((s.document['overlay']['typingSpeed'] as num).toDouble(), closeTo(2.5, 0.001));
    expect((s.document['overlay']['publisherHighlight'] as Map)['words'], ['BREAKING']);
    final tpl = s.makeTemplate('Alert');
    s.set('/overlay/cardMotion', 'none');
    expect(s.document['overlay']['cardMotion'], isNull);
    s.undo();
    expect(s.document['overlay']['cardMotion'], 'breakingNews');
    final photo = engine.newDocument(DesignKind.photoGraphic);
    expect(photo.applyTemplate(tpl), isTrue);
    expect(photo.document['overlay']['cardMotion'], 'breakingNews');
    expect((photo.document['overlay']['blinkSpeed'] as num).toDouble(), closeTo(1.8, 0.001));
    expect(photo.document['overlay']['publisherTyping'], 'typing');
    expect((photo.document['overlay']['publisherHighlight'] as Map)['color'], '#ffd60a');
    s.dispose();
    photo.dispose();
  }, skip: skipCore != null);

  testWidgets('Animate pane stays clear on a 360x780 phone', (tester) async {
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
                  Text('Off'),
                  Text('Breaking News Blink'),
                  Text('Typing'),
                  Text('Blink Speed'),
                  Text('Typing Speed'),
                  Text('BREAKING'),
                  Text('NEWS'),
                  Text('UGANDA'),
                ]),
              ),
            ),
          ),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Animate'), findsOneWidget);
    expect(find.text('Breaking News Blink'), findsOneWidget);
    expect(find.byKey(const ValueKey('hub-pill-animate')), findsOneWidget);
  });

  testWidgets('CaptionAnimatePanel toggles blink, typing, speed sliders and word chips', (tester) async {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final session = engine.newDocument(DesignKind.captionCard);
    session.set('/blocks/0/text', 'BREAKING NEWS UGANDA');
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: proStudioTheme(),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => CaptionAnimatePanel(session: session, onChanged: () => set(() {})),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('card-motion-breakingNews')), findsOneWidget);
    expect(find.byKey(const ValueKey('publisher-typing-on')), findsOneWidget);
    expect(find.byKey(const ValueKey('pub-word-0')), findsOneWidget);
    expect(find.text('Live Pulse'), findsNothing);
    expect(find.text('Card Shine'), findsNothing);
    expect(find.text('BREAKING'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pub-word-0')));
    await tester.pump();
    expect((session.document['overlay']['publisherHighlight'] as Map)['indices'], [0]);
    await tester.tap(find.byKey(const ValueKey('card-motion-breakingNews')));
    await tester.pump();
    expect(session.document['overlay']['cardMotion'], 'breakingNews');
    expect(find.byKey(const ValueKey('blink-speed')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('publisher-typing-on')));
    await tester.pump();
    expect(session.document['overlay']['publisherTyping'], 'typing');
    expect(find.byKey(const ValueKey('typing-speed')), findsOneWidget);
    expect(find.text('1.0x'), findsWidgets);
    session.dispose();
  }, skip: skipCore != null);

  testWidgets('Animate panel fits 390x844 without overflow', (tester) async {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final session = engine.newDocument(DesignKind.captionCard);
    session.set('/blocks/0/text', 'BREAKING NEWS UGANDA TONIGHT');
    session.set('/overlay/cardMotion', 'breakingNews');
    session.set('/overlay/publisherTyping', 'typing');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: proStudioTheme(),
      home: Scaffold(body: CaptionAnimatePanel(session: session, onChanged: () {})),
    ));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('blink-speed')), findsOneWidget);
    expect(find.byKey(const ValueKey('typing-speed')), findsOneWidget);
    session.dispose();
  }, skip: skipCore != null);
}
