import 'package:chameleon_studio/src/phase2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WhatsApp-Ready preset', () {
    test('bitrate keeps H.264 + AAC under 15.5 MB for any duration', () {
      for (final s in [3.0, 15.0, 30.0, 60.0, 90.0, 120.0, 180.0]) {
        final v = whatsappVideoBitrate(s);
        final bytes = (v + defaultAudioBps) * s / 8 * 1.02;
        if (v > 400000) expect(bytes, lessThan(whatsappTargetBytes), reason: '${s}s');
        expect(bytes, lessThan(whatsappLimitBytes), reason: '${s}s');
        expect(v, inInclusiveRange(400000, 8000000));
      }
    });
    test('short clips are capped at 8 Mbps, long clips drop to 720p', () {
      expect(whatsappVideoBitrate(5), 8000000);
      final short = presetPlan(ExportPreset.whatsapp, 1080, 1920, 10);
      expect(short.width, 1080);
      final long = presetPlan(ExportPreset.whatsapp, 1080, 1920, 170);
      expect(long.width, 720);
      expect(long.height, 1280);
      expect(long.estimatedBytes, lessThan(whatsappLimitBytes));
    });
    test('1080p Pro and Fast 720p plans', () {
      final pro = presetPlan(ExportPreset.pro1080, 1080, 1350, 20);
      expect((pro.width, pro.height, pro.videoBps), (1080, 1350, pro1080Bps));
      final fast = presetPlan(ExportPreset.fast720, 1080, 1920, 20);
      expect((fast.width, fast.height, fast.videoBps), (720, 1280, fast720Bps));
      expect(fast.estimatedMb, closeTo((9000000 + 128000) * 20 / 8 * 1.02 / 1048576, 0.01));
      expect(ExportPreset.fromId('whatsapp'), ExportPreset.whatsapp);
      expect(ExportPreset.fromId('nope'), ExportPreset.pro1080);
    });
  });

  group('Multi-ratio batch', () {
    test('suffixes, file names, canonical order and progress label', () {
      expect(ratioSuffix('9/16'), '_9x16');
      expect(ratioSuffix('4/5'), '_4x5');
      expect(ratioSuffix('1/1'), '_1x1');
      expect(batchFileName('Story', '4/5', 'mp4'), 'Story_4x5.mp4');
      expect(normalizeBatch({'1/1', '9/16', '3/2'}), ['9/16', '1/1']);
      expect(batchProgressLabel(1, 3, '4/5'), 'Exporting 2 of 3 (4:5)…');
      expect(safeBaseName('Breaking: Storm / Kampala!'), 'Breaking-Storm-Kampala');
      expect(safeBaseName('***'), 'chameleon');
    });
  });

  group('Tags and folders', () {
    final projects = [
      {'id': 'a', 'meta': {'tags': ['Breaking', 'Politics']}},
      {'id': 'b', 'meta': {'tags': ['Sports']}},
      {'id': 'c'},
      {'id': 'd', 'meta': {'tags': ['Client Work', 'Weddings']}},
    ];
    test('filter row lists All, defaults, then custom tags', () {
      final f = tagFilters([for (final p in projects) projectTags(p)], custom: ['Music']);
      expect(f.take(5), ['All', 'Breaking', 'Sports', 'Politics', 'Client Work']);
      expect(f, containsAll(['Music', 'Weddings']));
      expect(f.where((x) => x == 'Breaking').length, 1);
    });
    test('filtering is case-insensitive and All shows everything', () {
      List<String> ids(String tag) => [for (final p in projects) if (matchesTag(projectTags(p), tag)) p['id'] as String];
      expect(ids('All'), ['a', 'b', 'c', 'd']);
      expect(ids('breaking'), ['a']);
      expect(ids('Sports'), ['b']);
      expect(ids('Weddings'), ['d']);
      expect(ids('Music'), isEmpty);
    });
    test('cleanTags trims, de-dupes, clips and caps', () {
      expect(cleanTags([' Sports ', 'sports', '', 'x' * 40]), ['Sports', 'x' * 24]);
      expect(cleanTags([for (var i = 0; i < 20; i++) 't$i']).length, 12);
      expect(projectTags({'id': 'old'}), isEmpty); // backwards compatible
    });
  });

  group('Companion post text', () {
    test('reads post caption + hashtags with safe defaults', () {
      expect(postCaption({'id': 'x'}), '');
      final doc = {'meta': {'tags': ['A'], 'postCaption': 'Storm hits Kampala #breaking #UgandaNews'}};
      expect(postCaption(doc), 'Storm hits Kampala #breaking #UgandaNews');
      expect(hashtags(postCaption(doc)), ['#breaking', '#UgandaNews']);
      expect(projectMeta(doc)['tags'], ['A']);
    });
  });

  group('Share to Chameleon routing', () {
    test('videos open a Video post, images ask only when a project is open', () {
      expect(routeShared({'type': 'video', 'path': '/c.mp4'}, hasOpenProject: true), ShareRoute.videoPost);
      expect(routeShared({'type': 'image', 'path': '/s.png'}, hasOpenProject: false), ShareRoute.photoPost);
      expect(routeShared({'type': 'image', 'path': '/s.png'}, hasOpenProject: true), ShareRoute.askImage);
      expect(routeShared({'type': 'text', 'path': '/a'}, hasOpenProject: true), ShareRoute.ignore);
      expect(routeShared({'type': 'image'}, hasOpenProject: true), ShareRoute.ignore);
      expect(routeShared(null, hasOpenProject: true), ShareRoute.ignore);
    });
  });

  group('Background export queue', () {
    test('runs jobs one at a time and reports progress / completion', () async {
      final done = <String>[];
      final q = ExportQueue(onJobDone: (j) => done.add('${j.label}:${j.state.name}'));
      var running = 0, maxRunning = 0;
      Future<String?> job(void Function(double) p) async {
        running++;
        maxRunning = running > maxRunning ? running : maxRunning;
        p(0.5);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        running--;
        return 'Movies/Chameleon/x.mp4';
      }
      q.add('A', job);
      q.add('B', job);
      q.add('C', (p) async => throw StateError('boom'));
      expect(q.busy, isTrue);
      expect(q.active, 3);
      expect(q.pillLabel, startsWith('Exporting 50%'));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(maxRunning, 1);
      expect(done, ['A:done', 'B:done', 'C:failed']);
      expect(q.busy, isFalse);
      expect(q.pillLabel, '');
      expect(q.jobs.first.saved, 'Movies/Chameleon/x.mp4');
      q.clearFinished();
      expect(q.jobs, isEmpty);
    });
    test('cancelled exports are reported as cancelled', () async {
      final q = ExportQueue();
      final j = q.add('X', (p) async => throw Exception('PlatformException(cancelled, Export cancelled)'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(j.state, ExportJobState.cancelled);
    });
  });
}
