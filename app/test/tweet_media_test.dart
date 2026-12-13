import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object o) => http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json'});

Future<ui.Image> _solid(Color c, int w, int h) async {
  final rec = ui.PictureRecorder();
  final cv = Canvas(rec);
  cv.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = c);
  cv.drawRect(Rect.fromLTWH(0, 0, w / 2, h / 2), Paint()..color = Colors.white);
  return rec.endRecording().toImage(w, h);
}

Future<Uint8List> _pngBytes(Color c, int w, int h) async {
  final img = await _solid(c, w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bd!.buffer.asUint8List();
}

XPost _post({List<String> urls = const [], List<String> local = const []}) => XPost(
      id: '1', name: 'Jane Reporter', handle: 'jane', text: 'Breaking: rains return to Kampala this evening. More updates soon.', verified: true, createdAt: DateTime(2026, 12, 12, 21, 5),
      views: 1234567, retweets: 4321, likes: 98765, replies: 321, bookmarks: 1500, quotes: 88, shares: 12, mediaUrls: urls, localMediaPaths: local,
    );

int _redCount(ByteData px) {
  var n = 0;
  for (var i = 0; i < px.lengthInBytes; i += 4) {
    if (px.getUint8(i) > 200 && px.getUint8(i + 1) < 60 && px.getUint8(i + 2) < 60) n++;
  }
  return n;
}

Future<ByteData> _rawPixels(XQuoteCardPainter p) async {
  final r = await p.toPng();
  final codec = await ui.instantiateImageCodec(r.png);
  final img = (await codec.getNextFrame()).image;
  final px = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  img.dispose();
  return px;
}

void main() {
  group('fxtwitter media', () {
    test('media.photos then media.all photos, unique, max 4', () async {
      final client = MockClient((r) async {
        expect(r.url.host, 'api.fxtwitter.com');
        return _json({
          'tweet': {
            'text': 'hi', 'author': {'name': 'A', 'screen_name': 'a'},
            'media': {
              'photos': [
                {'url': 'https://pbs.twimg.com/media/1.jpg'},
                {'url': 'https://pbs.twimg.com/media/2.jpg'},
                {'url': 'https://pbs.twimg.com/media/2.jpg'},
                {'nope': 1},
              ],
              'all': [
                {'type': 'photo', 'url': 'https://pbs.twimg.com/media/2.jpg'},
                {'type': 'photo', 'url': 'https://pbs.twimg.com/media/3.jpg'},
                {'type': 'photo', 'url': 'https://pbs.twimg.com/media/4.jpg'},
                {'type': 'photo', 'url': 'https://pbs.twimg.com/media/5.jpg'},
              ],
            },
          }
        });
      });
      final p = await fetchXPost('https://x.com/a/status/1234567890', client: client);
      expect(p.mediaUrls, ['https://pbs.twimg.com/media/1.jpg', 'https://pbs.twimg.com/media/2.jpg', 'https://pbs.twimg.com/media/3.jpg', 'https://pbs.twimg.com/media/4.jpg']);
      expect(p.localMediaPaths, isEmpty);
      expect(p.mediaSources.length, 4);
    });

    test('media.all only (photo url) and video thumbnail fallback', () async {
      Future<XPost> go(Map<String, Object?> media) => fetchXPost('https://x.com/a/status/1234567890',
          client: MockClient((r) async => _json({'tweet': {'text': 'hi', 'author': {'name': 'A', 'screen_name': 'a'}, 'media': media}})));
      expect((await go({'all': [{'type': 'photo', 'url': 'https://x/p.jpg'}]})).mediaUrls, ['https://x/p.jpg']);
      expect((await go({'all': [{'type': 'video', 'url': 'https://video.twimg.com/v.mp4', 'thumbnail_url': 'https://x/thumb.jpg'}]})).mediaUrls, ['https://x/thumb.jpg']);
      expect((await go({'photos': [], 'all': [{'type': 'gif', 'thumbnail_url': 'https://x/gif.jpg'}]})).mediaUrls, ['https://x/gif.jpg']);
    });

    test('no media / junk media keep an empty list', () async {
      for (final media in <Object?>[null, 'x', 5, <String, Object?>{}, {'photos': 'nope', 'all': 3}]) {
        final p = await fetchXPost('https://x.com/a/status/1234567890',
            client: MockClient((r) async => _json({'tweet': {'text': 'hi', 'author': {'name': 'A', 'screen_name': 'a'}, 'media': media}})));
        expect(p.mediaUrls, isEmpty);
        expect(p.hasMedia, isFalse);
      }
    });
  });

  group('vxtwitter media', () {
    Future<XPost> vx(Map<String, Object?> extra) => fetchXPost('https://x.com/v/status/1234567890',
        client: MockClient((r) async => r.url.host == 'api.vxtwitter.com' ? _json({'text': 'yo', 'user_name': 'V', 'user_screen_name': 'v', ...extra}) : http.Response('nope', 404)));

    test('media_extended images by url and videos by thumbnail_url', () async {
      final p = await vx({
        'media_extended': [
          {'type': 'image', 'url': 'https://pbs.twimg.com/media/a.jpg'},
          {'type': 'video', 'url': 'https://video.twimg.com/a.mp4', 'thumbnail_url': 'https://pbs.twimg.com/thumb/b.jpg'},
          {'type': 'image', 'url': 'https://pbs.twimg.com/media/a.jpg'},
        ],
        'mediaURLs': ['https://ignored/should-not-be-used.jpg'],
      });
      expect(p.mediaUrls, ['https://pbs.twimg.com/media/a.jpg', 'https://pbs.twimg.com/thumb/b.jpg']);
    });

    test('falls back to mediaURLs (videos filtered), capped at 4', () async {
      final p = await vx({
        'mediaURLs': ['https://m/1.jpg', 'https://v/clip.mp4?tag=1', 'https://m/2.jpg', 'https://m/3.jpg', 'https://m/4.jpg', 'https://m/5.jpg'],
      });
      expect(p.mediaUrls, ['https://m/1.jpg', 'https://m/2.jpg', 'https://m/3.jpg', 'https://m/4.jpg']);
    });

    test('no media keys', () async {
      expect((await vx({})).mediaUrls, isEmpty);
    });
  });

  group('parseXMetricInput', () {
    test('plain numbers and commas', () {
      expect(parseXMetricInput('12400'), 12400);
      expect(parseXMetricInput('1,250,000'), 1250000);
      expect(parseXMetricInput(' 1 250 000 '), 1250000);
      expect(parseXMetricInput('0'), 0);
      expect(parseXMetricInput('007'), 7);
    });
    test('K / M / B shorthand, case-insensitive', () {
      expect(parseXMetricInput('12.4K'), 12400);
      expect(parseXMetricInput('12.4k'), 12400);
      expect(parseXMetricInput('1.2M'), 1200000);
      expect(parseXMetricInput('1.2 m'), 1200000);
      expect(parseXMetricInput('3.5B'), 3500000000);
      expect(parseXMetricInput('3b'), 3000000000);
      expect(parseXMetricInput('999k'), 999000);
      expect(parseXMetricInput('1,2K'), 12000); // commas are ignored, not decimal separators
      expect(parseXMetricInput('.5k'), 500);
      expect(parseXMetricInput('0.1M'), 100000);
      expect(parseXMetricInput('1.234567K'), 1234); // truncates below 1
      expect(parseXMetricInput('1.1K'), 1100); // no float drift
      expect(parseXMetricInput('2.675M'), 2675000);
    });
    test('empty and invalid inputs are null', () {
      for (final bad in ['', '   ', 'abc', 'K', '.', '-5', '12.5', '1.2.3M', '12KK', '1e5', 'views', '1.2T', '9999999999999', '9999999999k']) {
        expect(parseXMetricInput(bad), isNull, reason: bad);
      }
    });
    test('round-trips with formatXMetric', () {
      for (final n in [0, 5, 999, 1000, 12400, 98700, 1200000, 3500000000]) {
        expect(parseXMetricInput(formatXMetric(n)), n);
      }
    });
  });

  group('TweetStyle showMedia', () {
    test('default on, round-trips, old json stays compatible', () {
      expect(const TweetStyle().showMedia, isTrue);
      expect(const TweetStyle().isDefault, isTrue);
      final off = const TweetStyle().copyWith(showMedia: false);
      expect(off.isDefault, isFalse);
      expect(TweetStyle.fromJson(jsonDecode(jsonEncode(off.toJson()))).showMedia, isFalse);
      expect(TweetStyle.fromJson(jsonDecode(jsonEncode(TweetStyle.bold.toJson()))).toJson(), TweetStyle.bold.toJson());
      final legacy = TweetStyle.fromJson({'theme': 'boldBlack', 'showMetrics': false});
      expect(legacy.showMedia, isTrue);
      expect(legacy.showMetrics, isFalse);
      expect(TweetStyle.fromJson({'showMedia': 'junk'}).showMedia, isTrue);
      expect(TweetStyle.fromJson({'showMedia': false}).showMedia, isFalse);
      expect(off.copyWith(textScale: 1.2).showMedia, isFalse);
    });
  });

  group('fetchTweetMediaImages', () {
    testWidgets('urls + local files, failures skipped, capped at 4', (tester) async {
      await tester.runAsync(() async {
        final good = await _pngBytes(Colors.red, 40, 30);
        final dir = await Directory.systemTemp.createTemp('tweetmedia');
        final f = File('${dir.path}/local.png')..writeAsBytesSync(await _pngBytes(Colors.green, 20, 20));
        final junk = File('${dir.path}/junk.png')..writeAsBytesSync([1, 2, 3, 4]);
        final client = MockClient((r) async {
          if (r.url.path.endsWith('ok.png')) return http.Response.bytes(good, 200);
          if (r.url.path.endsWith('bad.png')) return http.Response.bytes([9, 9, 9], 200);
          if (r.url.path.endsWith('slow.png')) {
            await Future<void>.delayed(const Duration(seconds: 2));
            return http.Response.bytes(good, 200);
          }
          return http.Response('no', 404);
        });
        final imgs = await fetchTweetMediaImages(
            ['https://h/ok.png', 'https://h/404.png', 'https://h/bad.png', f.path, '${dir.path}/missing.png', junk.path, 'https://h/slow.png'],
            client: client, timeout: const Duration(milliseconds: 300));
        // the cap is applied to the first 4 sources (ok, 404, bad, local) -> 2 load
        expect(imgs.length, 2);
        expect(imgs[0].width, 40);
        expect(imgs[1].width, 20);
        final timed = await fetchTweetMediaImages(['https://h/slow.png', 'https://h/ok.png'], client: client, timeout: const Duration(milliseconds: 300));
        expect(timed.length, 1);
        final fileUri = await fetchTweetMediaImages([Uri.file(f.path).toString()]);
        expect(fileUri.length, 1);
        expect(await fetchTweetMediaImages(const []), isEmpty);
        expect(await fetchTweetMediaImages(['', '  ']), isEmpty);
        final dup = await fetchTweetMediaImages(List.filled(6, f.path)); // duplicates collapse
        expect(dup.length, 1);
        dir.deleteSync(recursive: true);
      });
    });
  });

  group('render media', () {
    test('XPost media sources: urls first, locals after, unique, max 4', () {
      final p = _post(urls: ['https://a/1.jpg', 'https://a/2.jpg'], local: ['/x/1.png', 'https://a/1.jpg', '/x/2.png', '/x/3.png']);
      expect(p.mediaSources, ['https://a/1.jpg', 'https://a/2.jpg', '/x/1.png', '/x/2.png']);
      expect(XPost(id: '1', name: 'a', handle: 'a', text: 't').mediaUrls, isEmpty);
    });

    testWidgets('1, 2, 3 and 4 photos grow the card, across themes at 1.0x and 1.5x, with zero exceptions', (tester) async {
      await tester.runAsync(() async {
        final landscape = await _solid(const Color(0xFFE5484D), 1600, 900);
        final tall = await _solid(const Color(0xFF1D9BF0), 600, 1800);
        final wide = await _solid(const Color(0xFFF5B301), 3000, 600);
        final sq = await _solid(const Color(0xFF30A46C), 800, 800);
        final sets = <List<ui.Image>>[[landscape], [landscape, sq], [tall, sq, wide], [landscape, tall, sq, wide]];
        final post = _post();
        for (final theme in [null, ...TweetTheme.values]) {
          for (final scale in [1.0, 1.5]) {
            final st = TweetStyle(theme: theme, textScale: scale, showBookmarks: true, showQuotes: true);
            final base = XQuoteCardPainter(post, style: st);
            final baseR = await base.toPng();
            for (final imgs in sets) {
              final painter = XQuoteCardPainter(post, style: st, media: imgs);
              expect(painter.hasMedia, isTrue);
              final r = await painter.toPng();
              expect(r.width, kXQuoteExportWidth.round());
              expect(r.png.sublist(1, 4), [0x50, 0x4E, 0x47]);
              expect(r.height, greaterThan(baseR.height), reason: '${imgs.length} photos theme=$theme scale=$scale');
              expect(r.height, XQuoteCardPainter(post, style: st, media: imgs, width: kXQuoteExportWidth).height.round());
              expect(measureXQuoteSize(post, style: st, media: imgs).height, painter.height);
              expect(r.height - baseR.height, lessThan(kXQuoteExportWidth * 0.8));
              final codec = await ui.instantiateImageCodec(r.png);
              final img = (await codec.getNextFrame()).image;
              expect(img.height, r.height);
              img.dispose();
            }
            expect(XQuoteCardPainter(post, style: st.copyWith(showMedia: false), media: sets.last).height, base.height);
          }
        }
      });
    });

    testWidgets('1-photo height follows the clamped aspect; more than 4 photos draw 4', (tester) async {
      await tester.runAsync(() async {
        final post = _post();
        double h(ui.Image i) => XQuoteCardPainter(post, media: [i]).height;
        final tall = await _solid(Colors.blue, 300, 1500);
        final square = await _solid(Colors.blue, 800, 800);
        final w43 = await _solid(Colors.blue, 1200, 900);
        final w169 = await _solid(Colors.blue, 1600, 900);
        final pano = await _solid(Colors.blue, 4000, 500);
        expect(h(tall), h(square));
        expect(h(square), h(w43));
        expect(h(pano), h(w169));
        expect(h(w43), greaterThan(h(w169)));
        expect(h(tall), lessThan(XQuoteCardPainter(post).height + 1200 * 0.8));
        expect(XQuoteCardPainter(post, media: List.filled(6, square)).height, XQuoteCardPainter(post, media: List.filled(4, square)).height);
      });
    });

    testWidgets('photo pixels and edited traffic counts appear in the PNG', (tester) async {
      await tester.runAsync(() async {
        final red = await _solid(const Color(0xFFFF0000), 1600, 900);
        expect(_redCount(await _rawPixels(XQuoteCardPainter(_post(), media: [red]))), greaterThan(50000));
        expect(_redCount(await _rawPixels(XQuoteCardPainter(_post(), media: [red], style: const TweetStyle(showMedia: false)))), 0);
        final a = await XQuoteCardPainter(_post(), media: [red]).toPng();
        final edited = _post()..views = parseXMetricInput('3.5B')..likes = parseXMetricInput('1,250,000');
        final b = await XQuoteCardPainter(edited, media: [red]).toPng();
        expect(b.png.length, isNot(a.png.length));
        expect(formatXMetric(edited.views!), '3.5B');
        expect(formatXMetric(edited.likes!), '1.2M');
      });
    });
  });

  group('sheet panels', () {
    testWidgets('TweetMediaPanel toggle / add / clear / remove', (tester) async {
      var st = const TweetStyle();
      var media = <String>['/nope/1.png', 'https://example.invalid/a.jpg'];
      var adds = 0, clears = 0;
      int? removed;
      late StateSetter set;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (c, s) {
            set = s;
            return SingleChildScrollView(
              child: TweetMediaPanel(
                style: st,
                onChanged: (v) => set(() => st = v),
                media: media,
                onAdd: () => adds++,
                onClear: () => set(() {
                  clears++;
                  media = [];
                }),
                onRemove: (i) => removed = i,
              ),
            );
          }),
        ),
      ));
      expect(find.text('Show tweet photos'), findsOneWidget);
      expect(find.text('2 photos'), findsOneWidget);
      expect(find.byKey(const ValueKey('tw-media-thumb-1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tw-media')));
      await tester.pump();
      expect(st.showMedia, isFalse);
      await tester.tap(find.byKey(const ValueKey('tw-media-add')));
      await tester.tap(find.byKey(const ValueKey('tw-media-remove-1')));
      expect(adds, 1);
      expect(removed, 1);
      await tester.tap(find.byKey(const ValueKey('tw-media-clear')));
      await tester.pump();
      expect(clears, 1);
      expect(find.byKey(const ValueKey('tw-media-thumb-0')), findsNothing);
      expect(find.text('Add photo'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('tw-media-clear'))).onPressed, isNull);
    });

    testWidgets('traffic boxes are visible immediately and accept shorthand with a live preview', (tester) async {
      final counts = {for (final f in XCountField.values) f: TextEditingController()};
      var edits = 0;
      late StateSetter set;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (c, s) {
            set = s;
            return SingleChildScrollView(child: TweetMetricsPanel(style: const TweetStyle(), onChanged: (_) {}, counts: counts, onCountsChanged: () => set(() => edits++)));
          }),
        ),
      ));
      for (final f in XCountField.values) {
        expect(find.byKey(ValueKey('tw-count-${f.name}')), findsOneWidget, reason: f.name);
      }
      await tester.enterText(find.byKey(const ValueKey('tw-count-views')), '12.4k');
      await tester.pump();
      expect(parseXMetricInput(counts[XCountField.views]!.text), 12400);
      expect(find.text('= 12.4K'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('tw-count-likes')), '1,250,000');
      await tester.pump();
      expect(find.text('= 1.2M'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('tw-count-reposts')), 'k');
      await tester.pump();
      expect(find.text('not a number'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('tw-count-replies')), 'ab%c');
      await tester.pump();
      expect(counts[XCountField.replies]!.text, 'b'); // formatter drops everything except digits . , space and K/M/B
      expect(edits, greaterThanOrEqualTo(4));
    });

    testWidgets('XLinkScreen: fetched photos + attached phone photo + edited counts drive the card', (tester) async {
      late File f;
      late Directory dir;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('xsheet');
        f = File('${dir.path}/pick.png')..writeAsBytesSync(await _pngBytes(Colors.purple, 300, 200));
      });
      final out = '${dir.path}/card.png';
      await tester.binding.setSurfaceSize(const Size(900, 3000));
      await tester.pumpWidget(MaterialApp(
        home: XLinkScreen(
          outPath: () async => out,
          pickPhoto: () async => f.path,
          fetchPost: (u) async => _post(urls: ['https://example.invalid/never-loads.jpg']),
        ),
      ));
      await tester.enterText(find.byKey(const ValueKey('x-url')), 'https://x.com/jane/status/1234567890');
      await tester.tap(find.byKey(const ValueKey('x-fetch')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tester.pump();
      // v2.1.6: a tweet with photos opens in Photo Card (Blog style); switch to the floating Tweet Box for the inline photo grid
      expect(find.text('Photo Card (Blog style)'), findsOneWidget);
      await tester.tap(find.text('Tweet Box Overlay'));
      await tester.pump();
      expect(find.text('Show tweet photos'), findsOneWidget);
      expect(find.byKey(const ValueKey('tw-media-thumb-0')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('tw-media-add')));
      await tester.tap(find.byKey(const ValueKey('tw-media-add')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tester.pump();
      expect(find.byKey(const ValueKey('tw-media-thumb-1')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('tw-count-views')));
      await tester.enterText(find.byKey(const ValueKey('tw-count-views')), '3.5B');
      await tester.pump();
      expect(find.text('= 3.5B'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('x-insert')));
      for (var i = 0; i < 80 && !(File(out).existsSync() && File(out).lengthSync() > 5000); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('x-error')), findsNothing);
      await tester.runAsync(() async {
        final png = File(out);
        expect(png.existsSync(), isTrue);
        expect(png.lengthSync(), greaterThan(5000));
        final codec = await ui.instantiateImageCodec(png.readAsBytesSync());
        final img = (await codec.getNextFrame()).image;
        expect(img.height, greaterThan(XQuoteCardPainter(_post()).height.round()));
        img.dispose();
        dir.deleteSync(recursive: true);
      });
      await tester.binding.setSurfaceSize(null);
    });
  });
}
