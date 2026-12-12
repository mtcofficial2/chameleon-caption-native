import 'package:chameleon_studio/main.dart';
import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/phase3.dart';
import 'package:chameleon_studio/src/ui/phase3_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory store so the Projects home lists real cards (no native core needed).
class _FakeEngine extends UnavailableEngine {
  final designs = <Map<String, dynamic>>[
    for (var i = 0; i < 4; i++) {'id': 'prj_$i', 'name': 'Story $i', 'kind': 'caption-card', 'updatedAt': '2026-12-12T20:00:00Z'},
  ];
  final deleted = <String>[];
  @override
  List<Map<String, dynamic>> listDesigns() => List.of(designs);
  @override
  void deleteDesign(String id) {
    deleted.add(id);
    designs.removeWhere((d) => d['id'] == id);
  }
}

void main() {
  group('Card entrance animation', () {
    test('ease-out cubic and alpha / slide offset', () {
      expect(easeOutCubic(0), 0);
      expect(easeOutCubic(1), 1);
      expect(easeOutCubic(0.5), closeTo(0.875, 1e-9));
      expect(cardAnimAt(CardAnimation.none, 0), (1.0, 0.0));
      final (a0, d0) = cardAnimAt(CardAnimation.slideUp, 0);
      expect((a0, d0), (0.0, cardSlideFraction));
      final (a1, d1) = cardAnimAt(CardAnimation.slideUp, cardAnimSeconds);
      expect((a1, d1), (1.0, 0.0));
      final (af, df) = cardAnimAt(CardAnimation.fadeIn, cardAnimSeconds / 2);
      expect(af, closeTo(0.875, 1e-9));
      expect(df, 0);
      expect(CardAnimation.fromId('slideUp'), CardAnimation.slideUp);
      expect(CardAnimation.fromId('bogus'), CardAnimation.none);
    });
  });

  group('Playback speed', () {
    test('duration and timestamp math', () {
      expect(outputSeconds(60, 2), 30);
      expect(outputSeconds(30, 0.5), 60);
      expect(outputPtsUs(3000000, 1000000, 500000, 2), 1500000);
      expect(timelineCapSeconds(1.5), 270);
      expect(snapSpeed(1.3), 1.25);
      expect(snapSpeed(9), 1);
      expect(speedLabel(1.5), '1.5×');
      expect(speedLabel(2), '2×');
    });
  });

  group('Audio mixer', () {
    test('passthrough only when untouched', () {
      expect(AudioMix.of({}).passthrough, isTrue);
      expect(AudioMix.of({'clipVolume': 1.5}).passthrough, isFalse);
      expect(AudioMix.of({'playbackSpeed': 2}).passthrough, isFalse);
      expect(AudioMix.of({'bgAudioPath': '/m.mp3'}).passthrough, isFalse);
      expect(AudioMix.of({'segments': [{}, {}]}).passthrough, isFalse);
    });
    test('fades, limiter and mix', () {
      expect(fadeGain(0.25, 10, 0.5, 1), 0.5);
      expect(fadeGain(9.5, 10, 0.5, 1), 0.5);
      expect(fadeGain(5, 10, 0.5, 1), 1);
      expect(softLimit(0.5), 0.5);
      expect(softLimit(3), lessThanOrEqualTo(1.0));
      expect(softLimit(-3), greaterThanOrEqualTo(-1.0));
      expect(softLimit(0.9), greaterThan(0.8));
      expect(mixSample(0.4, 0.4, clipVolume: 1, bgVolume: 0.25), closeTo(0.5, 1e-9));
      expect(mixSample(0.9, 0, clipVolume: 2).abs(), lessThan(1.0));
    });
  });

  group('Segments', () {
    const a = VideoSegment('/a.mp4', 0, 10000), b = VideoSegment('/b.mp4', 2000, 6000);
    test('backwards compatible single clip + trim', () {
      expect(segmentsOf({'trimStart': 1.5, 'trimEnd': 4, 'sourceDuration': 9}, '/c.mp4'), [const VideoSegment('/c.mp4', 1500, 4000)]);
      expect(segmentsOf({'trimStart': 0, 'trimEnd': 0, 'sourceDuration': 9}, '/c.mp4'), [const VideoSegment('/c.mp4', 0, 9000)]);
      expect(segmentsOf({'segments': [a.toJson()]}, '/c.mp4'), [a]);
    });
    test('split, cut middle, stitch, reorder, cap', () {
      final split = splitSegment([a], 0, 4000);
      expect(split, [const VideoSegment('/a.mp4', 0, 4000), const VideoSegment('/a.mp4', 4000, 10000)]);
      expect(splitSegment([a], 0, 100), [a]); // too close to the edge
      final cut = removeSegment(splitSegment(split, 1, 7000), 1); // drop 4–7 s dead air
      expect(totalMs(cut), 7000);
      final stitched = appendClip(cut, '/b.mp4', 5000);
      expect(stitched.length, 3);
      expect(totalMs(stitched), 12000);
      expect(moveSegment(stitched, 2, 0).first.path, '/b.mp4');
      expect(removeSegment([a], 0), [a]);
      expect(totalMs(capSegments([a, b, a], 15000)), 15000);
    });
    test('timeline position mapping', () {
      final l = [a, b];
      expect(timelineMsAt(l, 1, 3000), 11000);
      expect(locate(l, 11000), (1, 3000));
      expect(locate(l, 500), (0, 500));
    });
  });

  group('Subtitles', () {
    const srt = '\uFEFF1\r\n00:00:01,000 --> 00:00:02,500\r\nHello <i>Kampala</i>\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\nSecond line\r\nwraps\r\n\r\n00:00:00,200 --> 00:00:00,900\r\nNo index\r\n';
    test('.srt parser', () {
      final c = parseSrt(srt);
      expect(c.length, 3);
      expect(c.first, const SubtitleCue(200, 900, 'No index'));
      expect(c[1], const SubtitleCue(1000, 2500, 'Hello Kampala'));
      expect(c[2].text, 'Second line\nwraps');
      expect(parseSrt(toSrt(c)), c);
    });
    test('cue lookup at timestamp, add at playhead, speech phrases', () {
      final c = parseSrt(srt);
      expect(cueAt(c, 1200)?.text, 'Hello Kampala');
      expect(cueAt(c, 2700), isNull);
      expect(cueAt(c, 3999)?.text, 'Second line\nwraps');
      final added = addCueAt(c, 2500);
      expect(added.length, 4);
      expect(added.firstWhere((x) => x.startMs == 2500).endMs, 3000); // trimmed to the next cue
      final p = cuesFromPhrase('one two three four five six seven eight nine', 0, 9000);
      expect(p.length, 2);
      expect(p.first.text.split(' ').length, 7);
      expect(p.last.endMs, 9000);
    });
  });

  testWidgets('Share to Chameleon dialog offers both choices', (tester) async {
    ShareChoice? got;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) => TextButton(onPressed: () async => got = await showShareChoiceDialog(ctx), child: const Text('go')))));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('New Photo Post'), findsOneWidget);
    expect(find.text('Use as Quote Screenshot'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('share-as-quote')));
    await tester.pumpAndSettle();
    expect(got, ShareChoice.quote);
  });

  testWidgets('Recents multi-select: toggle, select all, bulk delete', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final engine = _FakeEngine();
    final state = AppState(engine);
    await tester.pumpWidget(ChameleonApp(state: state));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-bar')), findsNothing);
    // long-press enters selection with that card selected
    await tester.longPress(find.byKey(const ValueKey('project-prj_0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-bar')), findsOneWidget);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-prj_1')));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-prj_1')));
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('select-all')));
    await tester.pump();
    expect(find.text('4 selected'), findsOneWidget);
    expect(find.text('Deselect all'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('select-all')));
    await tester.pump();
    expect(find.text('0 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('select-all')));
    await tester.pump();
    expect(find.text('4 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bulk-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 4 projects?'), findsOneWidget);
    expect(find.text('This cannot be undone.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete').last);
    await tester.pumpAndSettle();
    expect(engine.deleted, unorderedEquals(['prj_0', 'prj_1', 'prj_2', 'prj_3']));
    expect(engine.designs, isEmpty);
    expect(find.byKey(const ValueKey('selection-bar')), findsNothing);
    expect(find.text('Deleted 4 projects'), findsOneWidget);
  });
}
