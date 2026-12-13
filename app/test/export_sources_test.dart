
import 'package:chameleon_studio/src/phase3.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  bool Function(String) only(Set<String> ok) => (p) => ok.contains(p);

  group('v2.1.1 exportSourceProblem', () {
    test('readable single clip passes', () {
      expect(exportSourceProblem({'src': '/d/clips/clip_1.mp4'}, only({'/d/clips/clip_1.mp4'})), isNull);
    });
    test('missing single clip gives a clear message instead of the extractor error', () {
      final m = exportSourceProblem({'src': '/d/clips/clip_1.mp4', 'segments': [VideoSegment('/d/clips/clip_1.mp4', 0, 15000).toJson()]}, only({}));
      expect(m, contains('no longer on this phone'));
      expect(m, contains('clip_1.mp4'));
      expect(m, contains('Media'));
      expect(m, isNot(contains('extractor')));
    });
    test('segments take priority over src and are each checked', () {
      final args = {
        'src': '/a.mp4',
        'segments': [VideoSegment('/a.mp4', 0, 1000).toJson(), VideoSegment('/b #1?.mp4', 0, 1000).toJson()],
      };
      expect(exportSourceProblem(args, only({'/a.mp4'})), contains('Video clip 2'));
      expect(exportSourceProblem(args, only({'/a.mp4', '/b #1?.mp4'})), isNull);
    });
    test('blank / null / absent clip asks to choose a video', () {
      expect(exportSourceProblem({'src': ''}, (_) => true), 'Choose a video first (Media).');
      expect(exportSourceProblem({'src': 'null'}, (_) => true), 'Choose a video first (Media).');
      expect(exportSourceProblem({}, (_) => true), 'Choose a video first (Media).');
    });
    test('content:// URIs are left to the native ContentResolver path', () {
      expect(exportSourceProblem({'src': 'content://media/external/video/1'}, (_) => false), isNull);
    });
  });

  group('v2.1.1 sanitizeExportAudio', () {
    test('empty music / voiceover paths are dropped, never sent as ""', () {
      final out = sanitizeExportAudio({'src': '/a.mp4', 'bgAudio': '', 'voiceover': {'path': '', 'startOutMs': 0}}, (_) => true);
      expect(out.containsKey('bgAudio'), isFalse);
      expect(out.containsKey('voiceover'), isFalse);
      expect(out['src'], '/a.mp4');
    });
    test('missing files are dropped, readable ones kept', () {
      final args = {'bgAudio': '/m.mp3', 'voiceover': {'path': '/vo.wav'}};
      expect(sanitizeExportAudio(args, only({})).keys, isEmpty);
      final kept = sanitizeExportAudio(args, only({'/m.mp3', '/vo.wav'}));
      expect(kept['bgAudio'], '/m.mp3');
      expect((kept['voiceover'] as Map)['path'], '/vo.wav');
    });
    test('input map is not mutated', () {
      final args = <String, Object?>{'bgAudio': ''};
      sanitizeExportAudio(args, (_) => true);
      expect(args.containsKey('bgAudio'), isTrue);
    });
    test('hasMediaPath', () {
      expect(hasMediaPath(null), isFalse);
      expect(hasMediaPath('  '), isFalse);
      expect(hasMediaPath('/x.mp4'), isTrue);
    });
  });
}
