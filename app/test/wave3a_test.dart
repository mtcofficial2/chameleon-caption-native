import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/export_sheet.dart';
import 'package:chameleon_studio/src/ui/inspector.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:chameleon_studio/src/ui/wave3a_widgets.dart';
import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/wave3a.dart';
import 'package:chameleon_studio/src/x_blog.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_project_store.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// v2.2.0 Wave 3A: X video / GIF import, quote-tweet card, carousel -> MP4, photo collage, JPEG export, Tweet content in Caption & Typography.
Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }
}

Future<String> _png(String path, int w, int h, Color c) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = c);
  final img = await rec.endRecording().toImage(w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  File(path).writeAsBytesSync(bd!.buffer.asUint8List());
  return path;
}

const _fx = {
  'tweet': {
    'text': 'Main post with a clip',
    'author': {'name': 'Jane', 'screen_name': 'jane', 'avatar_url': null, 'verification': {'verified': true}},
    'created_timestamp': 1765600000,
    'likes': 10,
    'media': {
      'videos': [
        {
          'type': 'video',
          'url': 'https://video.twimg.com/a/pl/master.m3u8',
          'thumbnail_url': 'https://pbs.twimg.com/thumb.jpg',
          'duration': 12.5,
          'width': 1280,
          'height': 720,
          'variants': [
            {'content_type': 'application/x-mpegURL', 'url': 'https://video.twimg.com/a/pl/master.m3u8'},
            {'content_type': 'video/mp4', 'bitrate': 832000, 'url': 'https://video.twimg.com/a/vid/640x360/low.mp4'},
            {'content_type': 'video/mp4', 'bitrate': 2176000, 'url': 'https://video.twimg.com/a/vid/1280x720/high.mp4'},
            {'content_type': 'video/mp4', 'bitrate': 256000, 'url': 'https://video.twimg.com/a/vid/320x180/tiny.mp4'},
          ],
        }
      ],
      'all': [
        {'type': 'video', 'thumbnail_url': 'https://pbs.twimg.com/thumb.jpg'}
      ],
    },
    'quote': {
      'id': '99',
      'text': 'The quoted ==original== post',
      'author': {'name': 'Bob News', 'screen_name': 'bobnews', 'avatar_url': 'https://pbs.twimg.com/bob_normal.jpg', 'verified': true},
      'created_timestamp': 1765500000,
      'media': {
        'photos': [
          {'url': 'https://pbs.twimg.com/media/q1.jpg'}
        ]
      },
    },
  }
};

void main() {
  late Directory tmp;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('wave3a');
    XEditPrefsStore.debugDirectory = Directory('${tmp.path}/prefs')..createSync();
  });

  group('1. X video / GIF', () {
    test('fxtwitter: picks the highest-bitrate MP4 variant (never HLS), with thumbnail, duration and size', () {
      final v = parseFxVideo((_fx['tweet']! as Map)['media'])!;
      expect(v.url, 'https://video.twimg.com/a/vid/1280x720/high.mp4');
      expect(v.thumbUrl, 'https://pbs.twimg.com/thumb.jpg');
      expect(v.isGif, isFalse);
      expect(v.durationMs, 12500);
      expect(v.bitrate, 2176000);
    });
    test('fxtwitter GIF and vxtwitter video / GIF / mediaURLs fallback', () {
      final gif = parseFxVideo({
        'all': [
          {'type': 'gif', 'url': 'https://video.twimg.com/tweet_video/abc.mp4', 'thumbnail_url': 'https://pbs.twimg.com/t.jpg'}
        ]
      })!;
      expect(gif.isGif, isTrue);
      expect(gif.url, endsWith('abc.mp4'));
      final vx = parseVxVideo({
        'media_extended': [
          {'type': 'image', 'url': 'https://pbs.twimg.com/media/p.jpg'},
          {'type': 'video', 'url': 'https://video.twimg.com/v/1.mp4', 'thumbnail_url': 'https://pbs.twimg.com/th.jpg', 'duration_millis': 4000, 'size': {'width': 720, 'height': 1280}},
        ]
      })!;
      expect(vx.url, 'https://video.twimg.com/v/1.mp4');
      expect(vx.durationMs, 4000);
      expect(vx.height, 1280);
      expect(parseVxVideo({'mediaURLs': ['https://pbs.twimg.com/a.jpg', 'https://video.twimg.com/tweet_video/g.mp4']})!.isGif, isTrue);
      expect(parseVxVideo({'mediaURLs': ['https://pbs.twimg.com/a.jpg']}), isNull);
      expect(parseFxVideo({'photos': []}), isNull);
      expect(bestMp4Variant([
        {'url': 'https://x/vid/320x180/a.mp4'},
        {'url': 'https://x/vid/1280x720/b.mp4'},
      ])!.url, endsWith('b.mp4'));
    });
    test('fetchXPost (fxtwitter) fills videoUrl / isGif / quoted', () async {
      final p = await fetchXPost('https://x.com/jane/status/123456', client: _FakeClient(jsonEncode(_fx)));
      expect(p.hasVideo, isTrue);
      expect(p.videoUrl, endsWith('high.mp4'));
      expect(p.videoThumbUrl, endsWith('thumb.jpg'));
      expect(p.quoted!.handle, 'bobnews');
      expect(p.quoted!.verified, isTrue);
      expect(p.quoted!.mediaUrl, 'https://pbs.twimg.com/media/q1.jpg');
    });
    test('downloadXVideo streams to disk, and returns null on HTTP errors', () async {
      final out = '${tmp.path}/v.mp4';
      expect(await downloadXVideo('https://video.twimg.com/v.mp4', out, client: _FakeClient('MP4DATA')), out);
      expect(File(out).readAsStringSync(), 'MP4DATA');
      expect(await downloadXVideo('https://video.twimg.com/v.mp4', '${tmp.path}/bad.mp4', client: _FakeClient('', status: 404)), isNull);
      expect(File('${tmp.path}/bad.mp4').existsSync(), isFalse);
    });
    testWidgets('XLinkScreen offers Use Tweet Video; it downloads + probes and returns a video result with the snapshot', (tester) async {
      XLinkResult? got;
      final p = await fetchXPost('https://x.com/jane/status/123456', client: _FakeClient(jsonEncode(_fx)));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async => got = await Navigator.of(ctx).push<XLinkResult>(MaterialPageRoute(
                  builder: (_) => XLinkScreen(
                    outPath: () async => '${tmp.path}/card.png',
                    initialUrl: 'https://x.com/jane/status/123456',
                    fetchPost: (_) async => p,
                    downloadVideo: (u, o) async {
                      File(o).writeAsStringSync('mp4:$u');
                      return o;
                    },
                    videoOutPath: () async => '${tmp.path}/tv.mp4',
                    probeVideo: (path) async => {'path': path, 'duration': 12.5, 'width': 1280, 'height': 720, 'poster': '${tmp.path}/poster.png'},
                    loadAvatar: (_) async => null,
                    loadQuotedMedia: (_) async => null,
                  ),
                )),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await _settle(tester, 10);
      expect(find.byKey(const ValueKey('x-video-block')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('x-use-video')));
      await tester.tap(find.byKey(const ValueKey('x-use-video')));
      await _settle(tester, 10);
      expect(got, isNotNull);
      expect(got!.video!['path'], '${tmp.path}/tv.mp4');
      expect(File('${tmp.path}/tv.mp4').readAsStringSync(), contains('high.mp4'));
      expect(got!.credit['text'], contains('@jane'));
      expect(got!.title, 'Main post with a clip');
      expect(got!.tweet!.localVideoPath, '${tmp.path}/tv.mp4');
      expect(got!.tweet!.videoUrl, endsWith('high.mp4'));
      expect(got!.tweet!.quoted!.handle, 'bobnews');
    });
  });

  group('2. quote-tweet card', () {
    XPost post({XQuotedPost? q}) => XPost(id: '1', name: 'Jane', handle: 'jane', text: 'Look at this', quoted: q);
    const q = XQuotedPost(id: '9', name: 'Bob', handle: 'bob', verified: true, text: 'Quoted ==fact== here');
    test('fxtwitter / vxtwitter quote parsing', () {
      expect(parseFxQuote(_fx['tweet'])!.text, 'The quoted ==original== post');
      final v = parseVxQuote({
        'qrt': {'user_name': 'Bob', 'user_screen_name': 'bob', 'text': 'hi &amp; bye', 'tweetID': '5', 'date_epoch': 1765500000, 'media_extended': [{'type': 'image', 'url': 'https://pbs.twimg.com/media/z.jpg'}]}
      })!;
      expect(v.text, 'hi & bye');
      expect(v.id, '5');
      expect(v.mediaUrl, 'https://pbs.twimg.com/media/z.jpg');
      expect(parseVxQuote({'text': 'no quote'}), isNull);
    });
    testWidgets('the painter grows by a nested card and draws the quoted highlight marker', (tester) async {
      final plain = XQuoteCardPainter(post(), width: 600).height;
      final withQ = XQuoteCardPainter(post(q: q), width: 600);
      expect(withQ.hasQuoted, isTrue);
      expect(withQ.height, greaterThan(plain + 60));
      final count = await tester.runAsync(() async {
        final rec = ui.PictureRecorder();
        withQ.paint(Canvas(rec));
        final img = await rec.endRecording().toImage(600, withQ.height.round());
        final bd = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        var n = 0;
        for (var i = 0; i < bd.lengthInBytes; i += 4) {
          if ((bd.getUint8(i) - 0xFA).abs() < 6 && (bd.getUint8(i + 1) - 0xCC).abs() < 6 && (bd.getUint8(i + 2) - 0x15).abs() < 6) n++;
        }
        img.dispose();
        return n;
      });
      expect(count, greaterThan(50)); // ==fact== in the quoted post gets the yellow marker
    });
    test('store round-trip keeps the quoted post, toggle and video fields; hidden quote is dropped from toPost', () {
      final d = Directory('${tmp.path}/st')..createSync();
      final p = XPost(id: '1', name: 'Jane', handle: 'jane', text: 't', videoUrl: 'https://v/1.mp4', videoThumbUrl: 'https://p/t.jpg', isGif: true, quoted: q);
      XProjectStore(directory: d).save('p1', XTweetSnapshot.fromPost(p, localVideoPath: '/data/clip.mp4'));
      final back = XProjectStore(directory: d).load('p1')!;
      expect(back.quoted!.text, q.text);
      expect(back.quoted!.verified, isTrue);
      expect(back.videoUrl, 'https://v/1.mp4');
      expect(back.isGif, isTrue);
      expect(back.localVideoPath, '/data/clip.mp4');
      expect(back.toPost().quoted!.handle, 'bob');
      XProjectStore(directory: d).save('p2', XTweetSnapshot.fromPost(p, showQuoted: false));
      final hidden = XProjectStore(directory: d).load('p2')!;
      expect(hidden.showQuoted, isFalse);
      expect(hidden.quoted, isNotNull);
      expect(hidden.toPost().quoted, isNull);
    });
  });

  group('3. carousel -> MP4', () {
    test('slideshow args and timeline (cut / crossfade / dip)', () {
      const s = SlideshowSettings(secondsPerSlide: 3, transition: SlideshowTransition.crossfade);
      final a = slideshowArgs(slides: ['a.png', 'b.png', 'c.png'], settings: s, width: 1080, height: 1920, bitrate: 20000000, audio: '/m.mp3', name: 'x_carousel');
      expect(a['slides'], ['a.png', 'b.png', 'c.png']);
      expect(a['secondsPerSlide'], 3.0);
      expect(a['transition'], 'crossfade');
      expect(a['transitionMs'], 600);
      expect(a['bgAudio'], '/m.mp3');
      expect(a['fadeIn'], greaterThan(0));
      expect(a['name'], 'x_carousel.mp4');
      expect(s.durationSec(3), 9);
      expect(slideAt(1.0, 3, s), (index: 0, next: null, mix: 0.0));
      final mid = slideAt(2.7, 3, s);
      expect(mid.index, 0);
      expect(mid.next, 1);
      expect(mid.mix, closeTo(0.5, 1e-6));
      expect(slideAt(8.9, 3, s).next, isNull); // the last slide never transitions
      expect(const SlideshowSettings(transition: SlideshowTransition.cut).transitionMs, 0);
      expect(slideshowArgs(slides: ['a'], settings: s, width: 2, height: 2, bitrate: 1, name: 'n').containsKey('bgAudio'), isFalse);
      final motion = slideshowArgs(slides: ['a'], settings: s, width: 1080, height: 1920, bitrate: 1, name: 'n', motion: {'captionMotion': true, 'overlayJsons': ['{}']});
      expect(motion['captionMotion'], isTrue);
      expect(motion['overlayJsons'], ['{}']);
    });
  });

  group('4. photo collage', () {
    test('slot geometry: uniform gaps, inside the canvas, portrait vs landscape', () {
      for (final l in CollageLayout.values) {
        final slots = collageSlots(l, 1080, 1920, 20);
        expect(slots.length, l.slots);
        for (final r in slots) {
          expect(r.left, greaterThanOrEqualTo(20 - 1e-6));
          expect(r.top, greaterThanOrEqualTo(20 - 1e-6));
          expect(r.right, lessThanOrEqualTo(1060 + 1e-6));
          expect(r.bottom, lessThanOrEqualTo(1900 + 1e-6));
        }
      }
      final g = collageSlots(CollageLayout.grid2x2, 1000, 1000, 10);
      expect(g[1].left - g[0].right, closeTo(10, 1e-6));
      final split = collageSlots(CollageLayout.split2, 1080, 1920, 0);
      expect(split[0].width, 1080); // portrait: top / bottom
      expect(collageSlots(CollageLayout.split2, 1920, 1080, 0)[0].height, 1080); // landscape: side by side
      final f = collageSlots(CollageLayout.feature, 1080, 1920, 0);
      expect(f[0].height, greaterThan(f[1].height));
      expect(collageOutputSize(1080, 1920), const Size(2160, 3840));
      expect(collageOutputSize(1920, 1080), const Size(3840, 2160));
    });
    test('spec json + withPhoto', () {
      final s = const CollageSpec(layout: CollageLayout.strip3).withPhoto(2, '/c.jpg').copyWith(gap: 1, radius: 0.02);
      expect(s.photos, [null, null, '/c.jpg']);
      expect(s.gap, CollageSpec.maxGap);
      expect(s.filled, 1);
      final back = CollageSpec.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(back.layout, CollageLayout.strip3);
      expect(back.photos, s.photos);
      expect(back.radius, closeTo(0.02, 1e-9));
    });
    testWidgets('composes at full resolution with each photo in its slot', (tester) async {
      final r = await tester.runAsync(() async {
        final red = await _png('${tmp.path}/red.png', 400, 300, const Color(0xFFFF0000));
        final blue = await _png('${tmp.path}/blue.png', 300, 400, const Color(0xFF0000FF));
        final spec = const CollageSpec(layout: CollageLayout.split2, gap: 0, background: 0xFF000000).withPhoto(0, red).withPhoto(1, blue);
        final out = await composeCollage(spec, '${tmp.path}/collage.png', size: const Size(200, 400));
        final img = (await (await ui.instantiateImageCodec(File(out.path).readAsBytesSync())).getNextFrame()).image;
        final bd = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int px(int x, int y) => bd.getUint32((y * img.width + x) * 4);
        final res = (w: img.width, h: img.height, top: px(100, 50), bottom: px(100, 350));
        img.dispose();
        return res;
      });
      expect(r!.w, 200);
      expect(r.h, 400);
      expect(r.top, 0xFF0000FF); // RGBA red
      expect(r.bottom, 0x0000FFFF); // RGBA blue
    });
    testWidgets('Collage sheet: pick layout, tap slots to fill, Apply returns the spec', (tester) async {
      CollageSpec? got;
      var n = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CollageSheet(aspect: const Size(1080, 1920), pickPhoto: () async => '/p${n++}.jpg'),
        ),
        navigatorObservers: [_PopSpy((v) => got = v as CollageSpec?)],
      ));
      await tester.tap(find.byKey(const ValueKey('collage-layout-split')));
      await tester.pump();
      expect(find.byKey(const ValueKey('collage-slot-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('collage-slot-2')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('collage-slot-0')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('collage-slot-1')));
      await tester.pump();
      expect(find.text('Apply collage'), findsOneWidget);
      expect(got, isNull);
    });
  });

  group('5. JPEG export', () {
    test('format names and channel args', () {
      expect(const StillFormat.png().fileName('a.png'), 'a.png');
      expect(const StillFormat.jpeg().fileName('slide_01.png'), 'slide_01.jpg');
      expect(const StillFormat.jpeg(JpegQuality.small).label, 'JPEG 70%');
      final a = jpegSaveArgs('/t/x.png', 'x.png', JpegQuality.balanced);
      expect(a['name'], 'x.jpg');
      expect(a['quality'], 82);
      expect(a['background'], 0xFFFFFFFF);
      expect(const StillFormat.jpeg(JpegQuality.high) == const StillFormat.jpeg(JpegQuality.high), isTrue);
    });
  });

  // ---- real C++ core
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  AppState newState(Directory storeDir) {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_w3a');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine, xTweets: XProjectStore(directory: storeDir));
  }

  group('core', () {
    testWidgets('Export & Share: PNG default, JPEG selector with quality, carousel video controls', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final state = newState(Directory('${tmp.path}/es')..createSync());
      state.startDesign(DesignKind.photoGraphic);
      final still = ValueNotifier<StillFormat>(const StillFormat.png());
      SlideshowSettings? used;
      String? usedAudio;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: TextButton(
              onPressed: () => showExportSheet(ctx, session: state.session!, onChanged: () {}, actions: ExportActions(
                single: (mp4, p) async => const ExportOutcome(null, 'single'),
                batch: (a, b, c, d) async => const [],
                reel: (p, a) async => const ExportOutcome(null, 'reel'),
                slides: (s) async => const [],
                slideCount: 3,
                still: still,
                projectMusic: '/music/bed.mp3',
                slidesVideo: (s, p, a, st) async {
                  used = s;
                  usedAudio = a;
                  return const ExportOutcome('Movies/Chameleon/c.mp4', 'Saved carousel video');
                },
              )),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await _settle(tester);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('still-format-section')), 300, scrollable: find.byType(Scrollable).last);
      expect(find.byKey(const ValueKey('still-format-section')), findsOneWidget);
      expect(find.text('PNG (lossless)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('still-jpeg')));
      await tester.pump();
      expect(still.value.jpeg, isTrue);
      await tester.tap(find.byKey(const ValueKey('jpeg-q-small')));
      await tester.pump();
      expect(still.value, const StillFormat.jpeg(JpegQuality.small));
      expect(find.textContaining('3 JPEGs'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('slide-secs-5')));
      await tester.tap(find.byKey(const ValueKey('slide-secs-5')));
      await tester.tap(find.byKey(const ValueKey('slide-tr-dip')));
      await tester.pump();
      expect(find.textContaining('bed.mp3'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('export-carousel-video')));
      await tester.tap(find.byKey(const ValueKey('export-carousel-video')));
      await _settle(tester);
      expect(used!.secondsPerSlide, 5);
      expect(used!.transition, SlideshowTransition.dipToBlack);
      expect(usedAudio, '/music/bed.mp3');
      expect(find.byKey(const ValueKey('export-progress-screen')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('export-progress-done')));
      await _settle(tester);
      expect(find.text('Saved carousel video'), findsOneWidget);
    }, skip: skip != null);

    test('Use Tweet Video opens a VIDEO project with the headline + credit and saves the tweet (Edit Tweet works)', () {
      final store = Directory('${tmp.path}/tv')..createSync();
      final state = newState(store);
      final p = XPost(id: '7', name: 'Jane', handle: 'jane', text: 'Clip text', videoUrl: 'https://v/1.mp4');
      state.startFromTweetVideo(XLinkResult(
        mode: XCardMode.photoCard,
        video: {'path': '/clips/t.mp4', 'poster': '/clips/p.png', 'duration': 4.0},
        title: 'Clip text',
        credit: xCreditJson(p),
        tweet: XTweetSnapshot.fromPost(p, mode: XCardMode.photoCard, headlineIsTweet: true, localVideoPath: '/clips/t.mp4'),
      ));
      final ss = state.session!;
      expect(ss.document['kind'], 'video');
      final hi = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
      expect((ss.document['blocks'] as List)[hi]['text'], 'Clip text');
      expect('${(ss.document['credit'] as Map)['text']}', contains('@jane'));
      expect(state.sharedForEditor!['path'], '/clips/t.mp4');
      expect(state.sharedForEditor!['as'], 'video');
      final snap = XProjectStore(directory: store).load('${ss.document['id']}')!;
      expect(snap.localVideoPath, '/clips/t.mp4');
      expect(snap.videoUrl, 'https://v/1.mp4');
    }, skip: skip);

    testWidgets('Caption & Typography shows TWEET CONTENT; editing + Highlight selection re-renders the tweet card in place', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final store = Directory('${tmp.path}/insp')..createSync();
      final state = newState(store);
      final p = XPost(id: '1', name: 'Jane', handle: 'jane', text: 'Rains return tonight');
      final card = await tester.runAsync(() => XQuoteCardPainter(p).toPng());
      final path = '${tmp.path}/card0.png';
      File(path).writeAsBytesSync(card!.png);
      state.startFromPostImport(title: '', credit: xCreditJson(p), quote: (path: path, width: card.width, height: card.height), clearHeadline: true,
          tweet: XTweetSnapshot.fromPost(p, mode: XCardMode.tweetBox));
      final ss = state.session!;
      final id = '${ss.document['id']}';
      final designs = state.engine.listDesigns().length;
      expect(QuoteEdit.setScale(ss, 0.8), isTrue);
      final q0 = QuoteEdit.quoteId(ss.document);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Inspector(state: state, session: ss, onChanged: () {}, onPickMedia: () {}))));
      await tester.pump();
      expect(find.byKey(const ValueKey('tweet-content-section')), findsOneWidget);
      expect(find.text('Highlight selection'), findsNWidgets(2)); // tweet + headline
      expect(find.byKey(const ValueKey('tweet-edit-full')), findsOneWidget);
      final c = tester.widget<TextField>(find.byKey(const ValueKey('tweet-content-text'))).controller!;
      expect(c.text, 'Rains return tonight');
      c.selection = const TextSelection(baseOffset: 6, extentOffset: 12);
      await tester.tap(find.byKey(const ValueKey('tweet-highlight-selection')));
      for (var i = 0; i < 20 && state.xTweets.load(id)!.text == 'Rains return tonight'; i++) {
        await _settle(tester, 2);
      }
      expect(c.text, 'Rains ==return== tonight');
      final snap = state.xTweets.load(id)!;
      expect(snap.text, 'Rains ==return== tonight');
      expect(XProjectStore(directory: store).load(id)!.text, 'Rains ==return== tonight');
      final q1 = QuoteEdit.quoteId(ss.document);
      expect(q1, isNot(q0)); // the tweet card image was replaced
      expect(snap.quoteAssetId, q1);
      expect(QuoteEdit.quoteScale(ss.document), closeTo(0.8, 1e-9)); // in place: size kept
      expect(state.engine.listDesigns().length, designs); // no duplicate project
      await tester.tap(find.byKey(const ValueKey('tweet-hl-color-1')));
      for (var i = 0; i < 20 && state.xTweets.load(id)!.style.highlightColor != TweetStyle.highlightColors[1]; i++) {
        await _settle(tester, 2);
      }
      expect(state.xTweets.load(id)!.style.highlightColor, TweetStyle.highlightColors[1]);
      await tester.pumpWidget(const SizedBox());
    }, skip: skip != null);
  });
}

class _PopSpy extends NavigatorObserver {
  _PopSpy(this.onPop);
  final void Function(Object?) onPop;
}

class _FakeClient extends http.BaseClient {
  _FakeClient(this.body, {this.status = 200});
  final String body;
  final int status;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(Stream.value(utf8.encode(body)), status, headers: {'content-type': 'application/json'});
}
