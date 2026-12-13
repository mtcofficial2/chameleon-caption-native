import 'dart:io';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/phase3.dart';
import 'package:chameleon_studio/src/ui/export_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal JSON-pointer setter over a document map (like EditorSession.set for /video/* keys).
bool Function(String, Object?) setterFor(Map<String, dynamic> doc) => (p, v) {
      final parts = p.split('/').where((s) => s.isNotEmpty).toList();
      var m = doc;
      for (final k in parts.take(parts.length - 1)) {
        m = (m[k] ??= <String, dynamic>{}) as Map<String, dynamic>;
      }
      m[parts.last] = v;
      return true;
    };

void main() {
  bool Function(String) only(Set<String> ok) => (p) => ok.contains(p);
  const dead = '/data/user/0/app/files/clip_1797122014035.mp4';
  const fresh = '/data/user/0/app/files/clip_1800000000000.mp4';

  group('v2.1.2 replacing a video', () {
    test('clears stale /video/segments and resets trimStart', () {
      final doc = <String, dynamic>{
        'video': <String, dynamic>{
          'sourceDuration': 42.0,
          'trimStart': 12.5,
          'trimEnd': 30.0,
          'segments': [VideoSegment(dead, 12500, 30000).toJson(), VideoSegment(dead, 31000, 40000).toJson()],
          'playbackSpeed': 1.5,
        },
      };
      expect(applyClipReplacement(setterFor(doc), 18.2), isTrue);
      final v = doc['video'] as Map<String, dynamic>;
      expect(v['segments'], isEmpty);
      expect(v['trimStart'], 0);
      expect(v['trimEnd'], 0);
      expect(v['sourceDuration'], 18.2);
      expect(v['playbackSpeed'], 1.5, reason: 'other edits are kept');
      // the export now resolves to the new clip, full length
      expect(segmentsOf(v, fresh), [const VideoSegment(fresh, 0, 18200)]);
      expect(exportSourceProblem({'src': fresh, 'segments': [for (final s in segmentsOf(v, fresh)) s.toJson()]}, only({fresh})), isNull);
    });
    test('invalid duration is stored as 0 (the player fills it in)', () {
      final edits = Map.fromEntries(clipReplacementEdits(double.nan).map((e) => MapEntry(e.$1, e.$2)));
      expect(edits['/video/sourceDuration'], 0);
      expect(edits.keys, containsAll(['/video/segments', '/video/trimStart', '/video/trimEnd']));
    });
    test('reports a rejected edit', () {
      expect(applyClipReplacement((p, v) => p != '/video/segments', 5), isFalse);
    });
  });

  group('v2.1.2 exportSegments fallback', () {
    test('only-missing segments fall back to the readable main clip', () {
      final v = {'sourceDuration': 20.0, 'trimStart': 2.0, 'trimEnd': 8.0, 'segments': [VideoSegment(dead, 0, 9000).toJson()]};
      final segs = exportSegments(v, fresh, 0, 9, only({fresh}));
      expect(segs, [const VideoSegment(fresh, 2000, 8000)]);
      expect(exportSourceProblem({'src': fresh, 'segments': [for (final s in segs) s.toJson()]}, only({fresh})), isNull);
    });
    test('stale trimStart past the new clip is clamped, trimEnd capped to the duration', () {
      final v = {'sourceDuration': 10.0, 'trimStart': 25.0, 'trimEnd': 0, 'segments': [VideoSegment(dead, 25000, 40000).toJson()]};
      expect(exportSegments(v, fresh, 25, 40, only({fresh})), [const VideoSegment(fresh, 0, 10000)]);
      final w = {'sourceDuration': 10.0, 'trimStart': 1.0, 'trimEnd': 30.0, 'segments': [VideoSegment(dead, 0, 1000).toJson()]};
      expect(exportSegments(w, fresh, 0, 30, only({fresh})), [const VideoSegment(fresh, 1000, 10000)]);
    });
    test('readable explicit segments are kept as they are', () {
      final segs = [const VideoSegment('/a.mp4', 0, 1000), const VideoSegment('/b.mp4', 500, 2500)];
      final v = {'segments': [for (final s in segs) s.toJson()]};
      expect(exportSegments(v, '/a.mp4', 0, 1, only({'/a.mp4', '/b.mp4'})), segs);
    });
    test('a partly missing edit is not silently changed (the user is asked to re-link)', () {
      final segs = [const VideoSegment('/a.mp4', 0, 1000), VideoSegment(dead, 0, 1000)];
      final v = {'segments': [for (final s in segs) s.toJson()]};
      final out = exportSegments(v, '/a.mp4', 0, 1, only({'/a.mp4'}));
      expect(out, segs);
      expect(exportSourceProblem({'segments': [for (final s in out) s.toJson()]}, only({'/a.mp4'})), contains('Video clip 2'));
    });
    test('missing segments AND missing clip still fail with the clear message', () {
      final v = {'segments': [VideoSegment(dead, 0, 1000).toJson()]};
      final out = exportSegments(v, fresh, 0, 1, only({}));
      expect(out.single.path, dead);
      expect(exportSourceProblem({'src': fresh, 'segments': [for (final s in out) s.toJson()]}, only({})), contains('no longer on this phone'));
    });
    test('no segments: single clip from the trim, else the passed trim', () {
      expect(exportSegments({'sourceDuration': 6.0}, fresh, 0, 6, only({fresh})), [const VideoSegment(fresh, 0, 6000)]);
      expect(exportSegments({}, fresh, 1, 3, only({fresh})), [const VideoSegment(fresh, 1000, 3000)]);
      expect(exportSegments({}, fresh, 0, 0, only({fresh})), isEmpty);
    });
  });

  group('v2.1.2 missing-clip detection', () {
    test('clipNeedsRelink', () {
      expect(clipNeedsRelink(dead, only({})), isTrue);
      expect(clipNeedsRelink(fresh, only({fresh})), isFalse);
      expect(clipNeedsRelink(null, only({})), isFalse, reason: 'no clip yet: "Choose video", not re-link');
      expect(clipNeedsRelink('', only({})), isFalse);
      expect(clipNeedsRelink('content://media/external/video/7', only({})), isFalse);
    });
    testWidgets('Re-link notice and editor pill call back', (t) async {
      var relinks = 0, taps = 0;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [
        MissingClipNotice(onRelink: () => relinks++),
        MissingClipPill(onTap: () => taps++),
      ]))));
      expect(find.text('Re-link video'), findsOneWidget);
      expect(find.text('Video file missing · Re-link'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('export-relink')));
      await t.tap(find.byKey(const ValueKey('editor-missing-clip')));
      expect(relinks, 1);
      expect(taps, 1);
    });
  });

  group('v2.1.2 C++ core accepts the replacement edits', () {
    final lib = Platform.environment['CHAMELEON_CORE_LIB'];
    final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
    test('stale segments are cleared on the real document', () {
      final engine = ChameleonEngine.open();
      final s = engine.newDocument(DesignKind.video);
      expect(s.set('/video/sourceDuration', 30.0), isTrue);
      expect(s.set('/video/trimStart', 12.0), isTrue);
      expect(s.set('/video/segments', [VideoSegment(dead, 12000, 20000).toJson()]), isTrue, reason: s.lastError);
      expect((s.document['video']['segments'] as List), hasLength(1));
      s.beginGroup();
      expect(applyClipReplacement(s.set, 18.0), isTrue, reason: s.lastError);
      s.endGroup();
      final v = (s.document['video'] as Map).cast<String, dynamic>();
      expect((v['segments'] as List?) ?? const [], isEmpty);
      expect(v['trimStart'], 0);
      expect(segmentsOf(v, fresh), [const VideoSegment(fresh, 0, 18000)]);
      s.dispose();
    }, skip: skip);
  });
}
