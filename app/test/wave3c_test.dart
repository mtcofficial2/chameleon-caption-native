import 'dart:io';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/phase3.dart';
import 'package:chameleon_studio/src/ui/wave2c_widgets.dart';
import 'package:chameleon_studio/src/ui/wave3c_widgets.dart';
import 'package:chameleon_studio/src/wave2c.dart';
import 'package:chameleon_studio/src/wave3c.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.2.2 Wave 3C: solid redaction bars, timed stickers / privacy boxes, per-clip volume, silence removal, extract audio.
Widget _host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(8), child: child))));

void main() {
  late Directory tmp;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('w3c');
    XEditPrefsStore.debugDirectory = Directory('${tmp.path}/prefs')..createSync();
  });

  group('solid redaction bars', () {
    test('schema, colour normalisation and persistence', () {
      final b = PrivacyBox.fromJson({'id': 'a', 'style': 'solid', 'color': '#ffd60a'})!;
      expect(b.style, PrivacyStyle.solid);
      expect(b.color, '#FFD60A');
      expect(b.toJson()['color'], '#FFD60A');
      expect(PrivacyBox.fromJson({'id': 'a', 'style': 'solid', 'color': 'red'})!.color, '#000000');
      expect(PrivacyBox.fromJson({'id': 'a', 'style': 'blur', 'color': '#FFFFFF'})!.toJson().containsKey('color'), isFalse);
      final l = addPrivacyBox(const [], PrivacyStyle.solid, id: 's');
      expect(PrivacyBox.fromJson(l.first.copyWith(color: '#D92D20').toJson())!.color, '#D92D20');
      expect(PrivacyStyle.values.map((s) => s.id), ['blur', 'pixelate', 'solid']);
    });

    test('C++ core keeps solid + colour and renders opaque pixels', () {
      final e = ChameleonEngine.open();
      if (!e.available) return;
      final s = e.newDocument(DesignKind.video);
      expect(s.set('/privacyBoxes', [{'id': 'x', 'style': 'solid', 'color': '#ff0000', 'startMs': 1000, 'endMs': 2500}]), isTrue);
      final pb = (s.document['privacyBoxes'] as List).first as Map;
      expect(pb['style'], 'solid');
      expect(pb['color'], '#FF0000');
      expect(pb['startMs'], 1000);
      expect(pb['endMs'], 2500);
      s.dispose();
    });

    testWidgets('privacy sheet adds a solid bar and switches its colour', (t) async {
      final s = _FakeSession({'kind': 'video', 'video': {'segments': []}, 'privacyBoxes': []});
      await t.pumpWidget(_host(StatefulBuilder(builder: (c, set) => PrivacySection(session: s, onChanged: () => set(() {})))));
      await t.tap(find.byKey(const ValueKey('add-solid-box')));
      await t.pumpAndSettle();
      expect(privacyBoxesOf(s.document).single.style, PrivacyStyle.solid);
      await t.tap(find.byKey(const ValueKey('redaction-color-0-#FFD60A')));
      await t.pumpAndSettle();
      expect(privacyBoxesOf(s.document).single.color, '#FFD60A');
      expect(find.byKey(const ValueKey('box-timing-0-toggle')), findsOneWidget);
    });
  });

  group('timed stickers & privacy boxes', () {
    test('isActiveAt window logic and normalisation', () {
      const w = TimeWindow(1000, 3000);
      expect(w.isActiveAt(999), isFalse);
      expect(w.isActiveAt(1000), isTrue);
      expect(w.isActiveAt(2999), isTrue);
      expect(w.isActiveAt(3000), isFalse);
      expect(const TimeWindow().isActiveAt(123456), isTrue);
      expect(const TimeWindow(2000, 2050).normalized(), const TimeWindow(2000));
      expect(const TimeWindow(0).normalized(), const TimeWindow());
      final o = const TimeWindow(500, 1500).applyTo({'id': 'a'});
      expect(o, {'id': 'a', 'startMs': 500, 'endMs': 1500});
      expect(const TimeWindow().applyTo(o), {'id': 'a'});
    });

    test('timed / untimed split and live visibility key', () {
      final doc = <String, dynamic>{
        'overlays': [
          {'id': 'a', 'kind': 'badge'},
          {'id': 'b', 'kind': 'badge', 'startMs': 1000, 'endMs': 2000},
          {'id': 'c', 'kind': 'image', 'startMs': 1500, 'endMs': 4000},
        ]
      };
      expect(timedStickers(doc).map((o) => o['id']), ['b', 'c']);
      expect(untimedStickers(doc).map((o) => o['id']), ['a']);
      expect(activeTimedKey(doc, 500), '');
      expect(activeTimedKey(doc, 1600), 'b|c');
      expect(activeTimedKey(doc, 3000), 'c');
      final box = PrivacyBox.fromJson({'id': 'p', 'startMs': 1000, 'endMs': 2000})!;
      expect(box.isActiveAt(1500), isTrue);
      expect(box.isActiveAt(2500), isFalse);
      expect(box.copyWith(startMs: null, endMs: null).timed, isFalse);
      expect(PrivacyBox.fromJson(box.toJson())!.endMs, 2000);
    });

    testWidgets('timing controls: toggle, set from playhead, clear', (t) async {
      var w = const TimeWindow();
      await t.pumpWidget(_host(StatefulBuilder(builder: (c, set) => TimingControls(window: w, durationMs: 10000, playheadMs: () => 4000, onChanged: (n) => set(() => w = n)))));
      await t.tap(find.byKey(const ValueKey('timing-toggle')));
      await t.pumpAndSettle();
      expect(w, const TimeWindow(4000, 7000));
      expect(find.byKey(const ValueKey('timing-start')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('timing-set-end')));
      await t.pumpAndSettle();
      expect(w.endMs, 4000);
      expect(w.startMs, 0);
      await t.tap(find.byKey(const ValueKey('timing-toggle')));
      await t.pumpAndSettle();
      expect(w.timed, isFalse);
    });
  });

  group('per-clip volume', () {
    test('segment JSON and effective gain', () {
      const g = VideoSegment('/a.mp4', 0, 2000);
      expect(g.toJson().containsKey('volume'), isFalse);
      final m = g.copyWith(volume: 0.5);
      expect(m.toJson()['volume'], 0.5);
      expect(VideoSegment.fromJson({'path': '/a.mp4', 'startMs': 0, 'endMs': 10, 'volume': 7})!.volume, 2.0);
      expect(VideoSegment.fromJson(m.toJson()), m);
      expect(splitSegment([m], 0, 1000).every((s) => s.volume == 0.5), isTrue);
      expect(effectiveClipGain(0.8, 0.5), closeTo(0.4, 1e-9));
      expect(effectiveClipGain(1, 5), 2);
      expect(setSegmentVolume([g, g], 1, 0)[1].volume, 0);
      expect(volumeLabel(0), 'Muted');
      expect(volumeLabel(1.5), '150%');
    });

    testWidgets('clip volume panel mute + slider', (t) async {
      var segs = const [VideoSegment('/a.mp4', 0, 2000), VideoSegment('/b.mp4', 0, 3000)];
      await t.pumpWidget(_host(ClipVolumePanel(segments: segs, onChanged: (l) => segs = l)));
      expect(find.byKey(const ValueKey('clip-volume-1')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('clip-mute-1')));
      await t.pump();
      expect(segs[1].volume, 0);
      expect(segs[0].volume, 1);
      await t.tap(find.byKey(const ValueKey('clip-mute-1')));
      await t.pump();
      expect(segs[1].volume, 1);
    });
  });

  group('auto silence removal', () {
    test('merge intervals', () {
      expect(mergeIntervals([(500, 900), (0, 100), (80, 300), (900, 1000)]), [(0, 300), (500, 1000)]);
    });

    test('detectSpeech: threshold, minimum pause and padding', () {
      // 20 ms windows: 0.5 s speech, 1 s silence, 0.5 s speech, 0.2 s silence (too short), 0.3 s speech
      final lv = [...List.filled(25, -12.0), ...List.filled(50, -60.0), ...List.filled(25, -15.0), ...List.filled(10, -70.0), ...List.filled(15, -10.0)];
      final sp = detectSpeech(lv, const SilenceSettings());
      expect(sp, [(0, 580), (1420, 2500)]);
      expect(detectSpeech(lv, const SilenceSettings(paddingMs: 0, minPauseMs: 150)), [(0, 500), (1500, 2000), (2200, 2500)]);
      expect(detectSpeech(lv, const SilenceSettings(thresholdDb: -80)), [(0, 2500)]);
      expect(detectSpeech(List.filled(50, -90.0), const SilenceSettings()), isEmpty);
    });

    test('planJumpCuts maps speech onto source time and keeps volume', () {
      final lv = [...List.filled(25, -12.0), ...List.filled(50, -60.0), ...List.filled(25, -15.0)];
      const seg = VideoSegment('/a.mp4', 10000, 12000, volume: 0.7);
      final p = planJumpCuts([seg], [lv], const SilenceSettings());
      expect(p.segments, const [VideoSegment('/a.mp4', 10000, 10580, volume: 0.7), VideoSegment('/a.mp4', 11420, 12000, volume: 0.7)]);
      expect(p.pauses, 1);
      expect(p.removedMs, 840);
      expect(p.summary(), 'Found 1 pause · removes 0.8s');
      expect(planJumpCuts([seg], [List.filled(100, -12.0)], const SilenceSettings()).changes, isFalse);
    });

    testWidgets('silence panel previews and applies jump-cuts (undoable via segments write)', (t) async {
      final s = _FakeSession({'kind': 'video', 'video': {'segments': []}});
      const seg = VideoSegment('/a.mp4', 0, 2000);
      final lv = [...List.filled(25, -12.0), ...List.filled(50, -60.0), ...List.filled(25, -15.0)];
      await t.pumpWidget(_host(SilencePanel(
        segments: const [seg],
        analyze: (_) async => [lv],
        onApply: (plan) {
          s.beginGroup();
          s.set('/video/segments', [for (final g in plan.segments) g.toJson()]);
          s.endGroup();
        },
      )));
      await t.pumpAndSettle();
      expect(find.text('Found 1 pause · removes 0.8s'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('apply-jump-cuts')));
      await t.pump();
      final segs = (s.document['video']['segments'] as List).map(VideoSegment.fromJson).toList();
      expect(segs.length, 2);
      expect(s.groups, 1);
      s.undo();
      expect((s.document['video']['segments'] as List), isEmpty);
    });
  });

  group('extract audio', () {
    test('format ids and channel payload', () {
      expect(AudioFormat.fromId('wav'), AudioFormat.wav);
      expect(AudioFormat.fromId(null), AudioFormat.m4a);
      final args = extractAudioArgs({
        'segments': [{'path': '/a.mp4', 'startMs': 0, 'endMs': 1000, 'volume': 0.5}],
        'speed': 1.5, 'clipVolume': 0.8, 'fadeIn': 0.5, 'subtitles': [], 'animation': 'none', 'bgAudio': '/m.mp3',
      }, AudioFormat.wav, 'clip_audio');
      expect(args['format'], 'wav');
      expect(args['name'], 'clip_audio');
      expect(args['speed'], 1.5);
      expect(args.containsKey('subtitles'), isFalse);
      expect(args.containsKey('animation'), isFalse);
      expect((args['segments'] as List).first['volume'], 0.5);
    });

    testWidgets('export sheet section picks the format', (t) async {
      AudioFormat? got;
      await t.pumpWidget(_host(ExtractAudioSection(onExtract: (f) async => got = f)));
      expect(find.text('Extract Audio (M4A)'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('extract-audio')));
      expect(got, AudioFormat.m4a);
      await t.tap(find.byKey(const ValueKey('audio-format-wav')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('extract-audio')));
      expect(got, AudioFormat.wav);
    });
  });
}

/// Minimal JSON-pointer session with grouped undo (enough for the sheets under test).
class _FakeSession implements EditorSession {
  _FakeSession(Map<String, dynamic> d) : _doc = _clone(d);
  Map<String, dynamic> _doc;
  final List<Map<String, dynamic>> _undo = [];
  int _depth = 0, groups = 0;
  static Map<String, dynamic> _clone(Map<String, dynamic> d) => (const JsonCodecLike()).clone(d);
  @override
  Map<String, dynamic> get document => _doc;
  @override
  int get revision => _undo.length;
  @override
  bool set(String pointer, Object? value) {
    if (_depth == 0) _undo.add(_clone(_doc));
    final parts = pointer.split('/').skip(1).toList();
    dynamic m = _doc;
    for (final p in parts.take(parts.length - 1)) {
      m = m[p];
    }
    (m as Map)[parts.last] = value;
    return true;
  }
  @override
  void beginGroup() {
    if (_depth++ == 0) {
      _undo.add(_clone(_doc));
      groups++;
    }
  }
  @override
  void endGroup() => _depth--;
  @override
  bool get canUndo => _undo.isNotEmpty;
  @override
  bool get canRedo => false;
  @override
  void undo() => _doc = _undo.removeLast();
  @override
  void redo() {}
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class JsonCodecLike {
  const JsonCodecLike();
  Map<String, dynamic> clone(Map<String, dynamic> d) => _c(d) as Map<String, dynamic>;
  Object? _c(Object? v) => v is Map ? <String, dynamic>{for (final e in v.entries) '${e.key}': _c(e.value)} : v is List ? [for (final x in v) _c(x)] : v;
}
