import 'package:chameleon_studio/src/ui/voiceover_track.dart';
import 'package:chameleon_studio/src/wave2d.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy single take migrates onto the clip list and delete clears it', () {
    final track = VoiceoverTrack.of({'voiceoverPath': '/vo.wav', 'voiceoverStartMs': 1200, 'voiceoverDurationMs': 2500, 'voiceoverVolume': 1.2});
    expect(track.hasTrack, isTrue);
    expect(track.clips, hasLength(1));
    expect(track.clips.first.startMs, 1200);
    expect(track.clips.first.volume, 1.2);
    final gone = track.removing(track.clips.first.id);
    expect(gone.hasTrack, isFalse);
    expect(gone.toPatch()['voiceoverPath'], isNull);
    expect(gone.toPatch()['voiceoverClips'], isEmpty);
  });

  test('multiple takes stay sorted and move / trim stay on the timeline', () {
    var track = const VoiceoverTrack();
    track = track.adding(VoiceoverClip.recorded('/a.wav', 4000, 2000, id: 'b'));
    track = track.adding(VoiceoverClip.recorded('/b.wav', 500, 1500, id: 'a'));
    expect(track.clips.map((c) => c.id), ['a', 'b']);
    final moved = moveVoiceover(track.clips.first, 800);
    expect(moved.startMs, 800);
    final trimmed = trimVoiceoverEnd(track.clips.last, 5200, 1);
    expect(trimmed.outMs, 1200);
    final head = trimVoiceoverStart(track.clips.last, 4300, 1);
    expect(head.startMs, 4300);
    expect(head.inMs, 300);
    final args = wave2dExportArgs({
      'video': {'voiceoverClips': [for (final c in track.clips) c.toJson()], 'originalVolume': 0.4},
    }, 2);
    expect((args['voiceovers'] as List), hasLength(2));
    expect((args['voiceover'] as Map)['startOutMs'], 250);
  });

  testWidgets('audio track shows takes, tap selects, delete removes the clip', (tester) async {
    var clips = [VoiceoverClip.recorded('/a.wav', 1000, 2000, id: 'take-1')];
    String? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, set) {
          return Column(children: [
            SizedBox(
              width: 360,
              child: EditorVoiceoverTrack(
                duration: 10,
                clips: clips,
                speed: 1,
                multi: false,
                trimStart: 0,
                segIndex: 0,
                segs: const [],
                selectedId: selected,
                onSelect: (id) => set(() => selected = id),
                onMove: (_, __) {},
                onTrimStart: (_, __) {},
                onTrimEnd: (_, __) {},
              ),
            ),
            if (selected != null)
              TextButton(
                key: const ValueKey('delete-voiceover'),
                onPressed: () => set(() {
                  clips = [for (final c in clips) if (c.id != selected) c];
                  selected = null;
                }),
                child: const Text('Delete'),
              ),
          ]);
        }),
      ),
    ));
    expect(find.byKey(const ValueKey('voiceover-track')), findsOneWidget);
    expect(find.byKey(const ValueKey('vo-clip-take-1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vo-clip-take-1')));
    await tester.pump();
    expect(selected, 'take-1');
    await tester.tap(find.byKey(const ValueKey('delete-voiceover')));
    await tester.pump();
    expect(find.byKey(const ValueKey('vo-clip-take-1')), findsNothing);
    expect(find.text('Record a voiceover in Audio'), findsOneWidget);
  });

  testWidgets('record bar toggles between Record and Stop', (tester) async {
    var recording = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, set) {
          return VoiceoverRecordBar(
            recording: recording,
            elapsedMs: recording ? 1500 : 0,
            levels: recording ? const [0.2, 0.8, 0.4] : const [],
            onRecord: () => set(() => recording = true),
            onStop: () => set(() => recording = false),
          );
        }),
      ),
    ));
    expect(find.byKey(const ValueKey('record-voiceover')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('record-voiceover')));
    await tester.pump();
    expect(find.byKey(const ValueKey('vo-stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('vo-rec-dot')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vo-stop')));
    await tester.pump();
    expect(find.byKey(const ValueKey('record-voiceover')), findsOneWidget);
  });
}
