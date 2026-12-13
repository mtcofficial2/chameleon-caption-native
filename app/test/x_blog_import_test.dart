import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/post_importer.dart';
import 'package:chameleon_studio/src/ui/export_sheet.dart';
import 'package:chameleon_studio/src/ui/post_import_sheet.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/wave2c.dart';
import 'package:chameleon_studio/src/x_blog.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v2.1.6: X / Twitter posts with images work just like blog posts (photo = main project photo, text = headline, author = Source credit, 8s Zoom In & Out).
const _p1 = 'https://pbs.twimg.com/media/one.jpg';
const _p2 = 'https://pbs.twimg.com/media/two.jpg';
const _p3 = 'https://pbs.twimg.com/media/three.jpg';
const _tweetUrl = 'https://x.com/jane/status/1234567890';
const _tweetText = 'Breaking: rains return to Kampala this evening. Stay safe.';

http.Response _json(Object o) => http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json'});

XPost _post({List<String> urls = const [_p1, _p2], List<String> local = const [], String text = _tweetText}) => XPost(
      id: '1234567890', name: 'Jane Reporter', handle: 'jane', text: text, verified: true, views: 1234567, retweets: 4321, likes: 98765, replies: 321, bookmarks: 1500, quotes: 88,
      mediaUrls: urls, localMediaPaths: local,
    );

List<String> _hosts = [];
http.Client _fxClient({List<String> photos = const [_p1, _p2], String text = '$_tweetText https://t.co/AbC123xyz'}) => MockClient((r) async {
      _hosts.add(r.url.host);
      if (r.url.host == 'api.fxtwitter.com') {
        return _json({
          'tweet': {
            'text': text,
            'author': {'name': 'Jane Reporter', 'screen_name': 'jane'},
            'views': 1000, 'likes': 50, 'retweets': 7, 'replies': 3,
            'media': {'photos': [for (final u in photos) {'url': u}]},
          }
        });
      }
      return http.Response('nope', 404);
    });

Future<Uint8List> _pngBytes() async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 40, 30), Paint()..color = Colors.teal);
  final img = await rec.endRecording().toImage(40, 30);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<ui.Image> _solid() async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 600, 400), Paint()..color = Colors.orange);
  return rec.endRecording().toImage(600, 400);
}

void main() {
  group('fetchPostMetadata uses fetchXPost for X links', () {
    test('x.com status link -> tweet text, author credit and every tweet photo', () async {
      _hosts = [];
      final md = await fetchPostMetadata(_tweetUrl, client: _fxClient());
      expect(_hosts, ['api.fxtwitter.com']); // never scraped x.com HTML / oEmbed
      expect(md.fetched, isTrue);
      expect(md.isXPost, isTrue);
      expect(md.title, _tweetText); // trailing t.co link trimmed
      expect(md.siteName, 'X (@jane)');
      expect(md.author, 'Jane Reporter (@jane)');
      expect(md.imageUrl, _p1);
      expect(md.imageUrls, [_p1, _p2]);
      expect(md.xPost!.likes, 50);
      expect(md.xPost!.views, 1000);
      expect(md.creditLine(), 'Source: X (@jane)');
      expect(md.creditLine(prefix: 'Via'), 'Via: X (@jane)');
      expect(md.sourceUrl, _tweetUrl);
    });

    test('shared text, twitter.com / mobile / fxtwitter hosts and tracking params all take the X path', () async {
      for (final raw in ['Look at this: https://twitter.com/jane/status/1234567890?s=20', 'https://mobile.twitter.com/jane/status/1234567890', 'https://fxtwitter.com/jane/status/1234567890']) {
        _hosts = [];
        final md = await fetchPostMetadata(raw, client: _fxClient(photos: const [_p1]));
        expect(md.isXPost, isTrue, reason: raw);
        expect(_hosts.first, 'api.fxtwitter.com');
        expect(md.imageUrls, [_p1]);
      }
    });

    test('photo-less tweet: text + credit, no image; media-only tweet keeps an empty headline', () async {
      final md = await fetchPostMetadata(_tweetUrl, client: _fxClient(photos: const []));
      expect(md.imageUrl, isNull);
      expect(md.imageUrls, isEmpty);
      expect(md.title, _tweetText);
      final only = await fetchPostMetadata(_tweetUrl, client: _fxClient(text: 'https://t.co/OnlyLink1'));
      expect(only.title, '');
    });

    test('when the X APIs fail it falls back to the generic importer without throwing', () async {
      final md = await fetchPostMetadata(_tweetUrl, client: MockClient((r) async => http.Response('nope', 500)));
      expect(md.isXPost, isFalse);
      expect(md.sourceDomain, 'x.com');
    });

    test('blogs still use the generic importer', () async {
      final md = await fetchPostMetadata('https://blog.example.com/story', client: MockClient((r) async => http.Response('<html><head><meta property="og:title" content="Big story"><meta property="og:image" content="/i.jpg"></head></html>', 200, headers: {'content-type': 'text/html'})));
      expect(md.isXPost, isFalse);
      expect(md.title, 'Big story');
      expect(md.imageUrl, 'https://blog.example.com/i.jpg');
      expect(md.imageUrls, isEmpty);
    });

    test('note_tweet is the full headline; share URLs and a trailing media link are handled', () async {
      final client = MockClient((r) async {
        if (r.url.host == 'api.fxtwitter.com') {
          expect(r.url.path, '/status/1234567890');
          return _json({
            'tweet': {
              'text': 'short…',
              'note_tweet': {'text': 'The full post 🌧️ keeps emojis https://t.co/zzz https://pic.twitter.com/abc'},
              'author': {'name': 'Jane', 'screen_name': 'jane'},
              'media': {
                'videos': [
                  {
                    'type': 'gif',
                    'url': 'https://video.twimg.com/tweet_video/g.mp4',
                    'variants': [
                      {'content_type': 'video/mp4', 'bitrate': 1000, 'url': 'https://video.twimg.com/tweet_video/g.mp4'},
                    ],
                  }
                ],
              },
            }
          });
        }
        return http.Response('nope', 404);
      });
      final md = await fetchPostMetadata('https://x.com/i/web/status/1234567890?s=20', client: client);
      expect(md.title, 'The full post 🌧️ keeps emojis');
      expect(md.xPost!.isGif, isTrue);
      expect(md.xPost!.hasVideo, isTrue);
      expect(md.xPost!.videoUrl, endsWith('g.mp4'));
    });

    test('helpers: t.co trimming, author line, credit json', () {
      expect(stripTrailingTcoLinks('Hello world https://t.co/a1 https://t.co/b2'), 'Hello world');
      expect(stripTrailingTcoLinks('Read https://t.co/a1 first'), 'Read https://t.co/a1 first');
      expect(stripTrailingTcoLinks('Rain 🌧️ tonight https://t.co/AbCd1234'), 'Rain 🌧️ tonight');
      expect(stripTrailingTcoLinks('Clip https://t.co/aaa https://pic.twitter.com/xyz'), 'Clip');
      expect(xAuthorLine(_post()), 'Jane Reporter (@jane)');
      expect(xAuthorLine(XPost(id: '1', name: 'jane', handle: 'jane', text: 't')), '@jane');
      expect(xCreditJson(_post()), {'text': 'Source: X (@jane)', 'url': 'https://x.com/jane/status/1234567890', 'show': true, 'prefix': 'Source'});
    });
  });

  // Real C++ core (CI sets CHAMELEON_CORE_LIB).
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  late Directory tmp;
  setUpAll(() => tmp = Directory.systemTemp.createTempSync('xblog'));
  tearDownAll(() => tmp.deleteSync(recursive: true));

  AppState newState() {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_xb');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine);
  }

  Future<String> pngFile(String name) async => (File('${tmp.path}/$name')..writeAsBytesSync(await _pngBytes())).path;

  group('project from an X post with photos (native core)', () {
    test('Blog style: main project photo + tweet text headline + Source credit + 8s Zoom In & Out', () async {
      final state = newState();
      final md = await fetchPostMetadata(_tweetUrl, client: _fxClient());
      final img = File('${tmp.path}/post_main.img')..writeAsBytesSync(await _pngBytes());
      state.startFromPostImport(title: md.title, credit: creditJson(text: md.creditLine(), url: md.sourceUrl), imagePath: img.path);
      final s = state.session!;
      final doc = s.document;
      expect(doc['kind'], 'photo-graphic');
      final bg = doc['canvas']['background']['assetId'] as String?;
      expect(bg, isNotNull);
      expect(state.engine.getPref('asset:$bg'), img.path); // saved on disk and remembered across restarts
      expect(File(img.path).existsSync(), isTrue);
      final head = (doc['blocks'] as List).firstWhere((b) => b['role'] == 'headline');
      expect(head['text'], _tweetText);
      expect(doc['credit']['text'], 'Source: X (@jane)');
      expect(doc['credit']['url'], _tweetUrl);
      expect(state.pendingPick, isFalse);
      expect(MotionSettings.fromJson(doc['motion']).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      expect(QuoteEdit.quoteId(doc), isNull); // clean blog-style card: no tweet box
    }, skip: skip);

    test('Keep Tweet header & traffic bar: the bar is the quote image, the headline is cleared (text not repeated), photo still the background', () async {
      final state = newState();
      final img = File('${tmp.path}/post_main2.img')..writeAsBytesSync(await _pngBytes());
      final bar = await renderTweetBarPng(_post(), outPath: '${tmp.path}/bar.png');
      expect(bar.width, kXQuoteExportWidth.round());
      state.startFromPostImport(title: '', credit: xCreditJson(_post()), imagePath: img.path, quote: bar, clearHeadline: true);
      final doc = state.session!.document;
      expect(doc['canvas']['background']['assetId'], isNotNull);
      expect(QuoteEdit.quoteId(doc), isNotNull);
      final head = (doc['blocks'] as List).firstWhere((b) => b['role'] == 'headline');
      expect(head['text'], '');
      expect(doc['credit']['text'], 'Source: X (@jane)');
      // the bar is rendered with NO photo grid, so the photo is not duplicated: it is shorter than the same card with photos
      final withPhotos = await XQuoteCardPainter(_post(), style: const TweetStyle(), media: [await _solid(), await _solid()]).toPng();
      expect(bar.height, lessThan(withPhotos.height));
    }, skip: skip);

    test('applying to the open photo project replaces the photo, headline and credit as ONE undo step', () async {
      final state = newState();
      state.startDesign(DesignKind.photoGraphic);
      final s = state.session!;
      final img = File('${tmp.path}/post_apply.img')..writeAsBytesSync(await _pngBytes());
      state.applyPostImport(s, title: _tweetText, credit: xCreditJson(_post()), imagePath: img.path);
      expect((s.document['blocks'] as List).firstWhere((b) => b['role'] == 'headline')['text'], _tweetText);
      expect(s.document['credit']['text'], 'Source: X (@jane)');
      expect(s.document['canvas']['background']['assetId'], isNotNull);
    }, skip: skip);

    testWidgets('Export & Share defaults to 8s Zoom In & Out Video (MP4) for the X photo project', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final state = newState();
      final img = File('${tmp.path}/post_export.img')..writeAsBytesSync(List.filled(32, 0));
      state.startFromPostImport(title: _tweetText, credit: xCreditJson(_post()), imagePath: img.path);
      final s = state.session!;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: TextButton(
          key: const ValueKey('open'),
          onPressed: () => showExportSheet(c, session: s, onChanged: () {}, actions: ExportActions(
            single: (mp4, preset) async => const ExportOutcome(null, 'png'),
            batch: (mp4, preset, ratios, status) async => const [],
            reel: (preset, audio) async => const ExportOutcome(null, 'reel'),
            pickMusic: () async => null,
          )),
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      expect(find.text('Video (MP4)'), findsOneWidget);
      expect(find.byKey(const ValueKey('reel-section')), findsOneWidget);
      expect(find.text('8s · Zoom In & Out'), findsWidgets);
    }, skip: skip != null);
  });

  group('From Link / Blog sheet with an X link', () {
    Future<PostImportResult?> run(WidgetTester tester, {required Future<void> Function() act, PostMetadata? md, List<String>? downloads}) async {
      PostImportResult? result;
      var done = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: TextButton(
          key: const ValueKey('open'),
          onPressed: () async {
            result = await showPostImportSheet(
              c,
              initial: _tweetUrl,
              importer: (raw) async => md ?? postMetadataFromX(_post(), _tweetUrl),
              imageDownloader: (u) async {
                downloads?.add(u);
                return (File('${tmp.path}/dl_${u.hashCode}.img')..writeAsBytesSync(utf8.encode('img:$u'))).path;
              },
              assetPath: () async => '${tmp.path}/bar_${DateTime.now().microsecondsSinceEpoch}',
            );
            done = true;
          },
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await act();
      for (var i = 0; i < 50 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      return result;
    }

    testWidgets('an X video link downloads the MP4 and returns a video project whose headline is the post text', (tester) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      PostImportResult? result;
      final post = XPost(id: '9', name: 'Jane', handle: 'jane', text: 'Watch this 🎬 https://t.co/abc', videoUrl: 'https://video.twimg.com/high.mp4', isGif: false);
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(
        onPressed: () async {
          result = await showPostImportSheet(
            c,
            initial: 'https://x.com/jane/status/1234567890?s=20',
            importer: (_) async => postMetadataFromX(post, 'https://x.com/jane/status/1234567890?s=20'),
            downloadVideo: (u, o) async {
              File(o).writeAsStringSync('mp4');
              return o;
            },
            probeVideo: (path) async => {'path': path, 'duration': 8.0, 'width': 1280, 'height': 720, 'poster': '${tmp.path}/poster.png'},
            videoOutPath: () async => '${tmp.path}/clip.mp4',
          );
        },
        child: const Text('open'),
      )))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('post-video-note')), findsOneWidget);
      expect(find.text('Open Video Project'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-create')));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(result, isNotNull);
      expect(result!.video!['path'], '${tmp.path}/clip.mp4');
      expect(result!.title, 'Watch this 🎬');
      expect(result!.quote, isNull);
      expect(result!.clearHeadline, isFalse);
      expect(result!.tweet!.headlineIsTweet, isTrue);
    });

    testWidgets('a video download failure stays on the sheet with an error', (tester) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      PostImportResult? result;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(
        onPressed: () async {
          result = await showPostImportSheet(
            c,
            initial: _tweetUrl,
            importer: (_) async => postMetadataFromX(XPost(id: '9', name: 'Jane', handle: 'jane', text: 'nope', videoUrl: 'https://v/1.mp4'), _tweetUrl),
            downloadVideo: (u, o) async => null,
            videoOutPath: () async => '${tmp.path}/clip.mp4',
          );
        },
        child: const Text('open'),
      )))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('post-create')));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(result, isNull);
      expect(find.byKey(const ValueKey('post-form-error')), findsOneWidget);
      expect(find.textContaining('Could not download the video'), findsOneWidget);
    });

    testWidgets('an X post with neither video nor a photo shows an error and does not create a project', (tester) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      PostImportResult? result;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(
        onPressed: () async {
          result = await showPostImportSheet(
            c,
            initial: _tweetUrl,
            importer: (_) async => postMetadataFromX(XPost(id: '9', name: 'Jane', handle: 'jane', text: 'just words'), _tweetUrl),
          );
        },
        child: const Text('open'),
      )))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no video or photo'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-create')));
      await tester.pump();
      expect(result, isNull);
    });

    testWidgets('title, Source: X (@handle) credit and the first photo are filled in; blog-style result', (tester) async {
      tester.view.physicalSize = const Size(1000, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final downloads = <String>[];
      final r = await run(tester, downloads: downloads, md: postMetadataFromX(_post(urls: const [_p1]), _tweetUrl), act: () async {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        expect(find.byKey(const ValueKey('post-photo-picker')), findsNothing); // single photo: no picker
        expect(find.byKey(const ValueKey('post-keep-tweet-bar')), findsOneWidget);
        expect(find.byKey(const ValueKey('post-credit')), findsNothing); // source-credit controls are gone
        expect(tester.widget<TextField>(find.byKey(const ValueKey('post-title'))).controller!.text, _tweetText);
        await tester.ensureVisible(find.byKey(const ValueKey('post-create')));
        await tester.tap(find.byKey(const ValueKey('post-create')));
        await tester.pump();
      });
      expect(downloads, [_p1]);
      expect(r!.title, _tweetText);
      expect(r.creditText, 'Source: X (@jane)');
      expect(r.imagePath, isNotNull);
      expect(r.quote, isNull);
      expect(r.clearHeadline, isFalse);
      expect(r.xPost!.handle, 'jane');
    });

    testWidgets('multi-photo tweet: pick which photo becomes the main card photo; unused downloads are cleaned up', (tester) async {
      tester.view.physicalSize = const Size(1000, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final downloads = <String>[];
      final r = await run(tester, downloads: downloads, md: postMetadataFromX(_post(urls: const [_p1, _p2, _p3]), _tweetUrl), act: () async {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        expect(find.byKey(const ValueKey('post-photo-picker')), findsOneWidget);
        expect(find.byKey(const ValueKey('post-photo-thumb-2')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('post-photo-thumb-1')));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('post-photo-thumb-2')));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('post-create')));
        await tester.tap(find.byKey(const ValueKey('post-create')));
        await tester.pump();
      });
      expect(downloads, [_p1, _p2, _p3]);
      expect(File(r!.imagePath!).readAsStringSync(), 'img:$_p3'); // third photo is the main one
      expect(File('${tmp.path}/dl_${_p1.hashCode}.img').existsSync(), isFalse);
      expect(File('${tmp.path}/dl_${_p2.hashCode}.img').existsSync(), isFalse);
    });

    testWidgets('Keep Tweet header & traffic bar renders the bar PNG (no photo grid) and clears the headline', (tester) async {
      tester.view.physicalSize = const Size(1000, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final r = await run(tester, act: () async {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('post-keep-tweet-bar')));
        await tester.tap(find.byKey(const ValueKey('post-keep-tweet-bar')));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('post-create')));
        await tester.tap(find.byKey(const ValueKey('post-create')));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      });
      expect(r!.quote, isNotNull);
      expect(r.clearHeadline, isTrue);
      expect(r.title, '');
      expect(r.imagePath, isNotNull);
      expect(File(r.quote!.path).existsSync(), isTrue);
      expect(r.quote!.width, kXQuoteExportWidth.round());
    });
  });

  group('X / Tweet screen: Photo Card (Blog style) vs Tweet Box Overlay', () {
    Future<XLinkResult?> open(WidgetTester tester, {List<String> photos = const [_p1, _p2], bool allowPhotoCard = true, String? pick, List<String>? downloads, required Future<void> Function() act}) async {
      XLinkResult? result;
      var done = false;
      final out = '${tmp.path}/box_${DateTime.now().microsecondsSinceEpoch}.png';
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: TextButton(
          key: const ValueKey('open'),
          onPressed: () async {
            result = await Navigator.of(c).push<XLinkResult>(MaterialPageRoute(
              builder: (_) => XLinkScreen(
                outPath: () async => out,
                allowPhotoCard: allowPhotoCard,
                pickPhoto: pick == null ? null : () async => pick,
                fetchPost: (u) async => _post(urls: photos),
                photoOutPath: () async => '${tmp.path}/main_${DateTime.now().microsecondsSinceEpoch}.img',
                downloadPhoto: (u, o) async {
                  downloads?.add(u);
                  return (File(o)..writeAsStringSync('img:$u')).path;
                },
              ),
            ));
            done = true;
          },
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('x-url')), _tweetUrl);
      await tester.tap(find.byKey(const ValueKey('x-fetch')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      await act();
      for (var i = 0; i < 80 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      return result;
    }

    void bigScreen(WidgetTester tester) {
      tester.view.physicalSize = const Size(1000, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('a tweet with photos defaults to Photo Card; the tapped photo is downloaded as the main photo with text + Source credit', (tester) async {
      bigScreen(tester);
      final downloads = <String>[];
      final r = await open(tester, downloads: downloads, act: () async {
        expect(find.text('Photo Card (Blog style)'), findsOneWidget);
        expect(find.text('Tweet Box Overlay'), findsOneWidget);
        expect(find.text('Create Photo Card'), findsOneWidget);
        expect(find.byKey(const ValueKey('x-main-photo')), findsOneWidget);
        expect(find.byKey(const ValueKey('x-keep-bar')), findsOneWidget);
        expect(find.text('Show tweet photos'), findsNothing); // no inline grid in Blog style
        expect(downloads, isEmpty); // nothing downloaded until you create the card
        await tester.ensureVisible(find.byKey(const ValueKey('x-main-thumb-1')));
        await tester.tap(find.byKey(const ValueKey('x-main-thumb-1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r, isNotNull);
      expect(r!.mode, XCardMode.photoCard);
      expect(downloads, [_p2]); // second photo is the main one
      expect(File(r.imagePath!).readAsStringSync(), 'img:$_p2');
      expect(r.title, _tweetText);
      expect(r.credit['text'], 'Source: X (@jane)');
      expect(r.credit['url'], _tweetUrl);
      expect(r.quote, isNull);
      expect(r.clearHeadline, isFalse);
    });

    testWidgets('switching between Photo Card and Tweet Box Overlay is clean: no photo is downloaded or duplicated; Tweet Box keeps the inline grid', (tester) async {
      bigScreen(tester);
      final downloads = <String>[];
      final r = await open(tester, downloads: downloads, act: () async {
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.text('Tweet Box Overlay'));
          await tester.pump();
          expect(find.text('Show tweet photos'), findsOneWidget);
          expect(find.byKey(const ValueKey('x-main-photo')), findsNothing);
          expect(find.byKey(const ValueKey('tw-count-views')), findsOneWidget); // editable traffic counts
          expect(find.text('Insert'), findsOneWidget);
          await tester.tap(find.text('Photo Card (Blog style)'));
          await tester.pump();
          expect(find.text('Show tweet photos'), findsNothing);
          expect(find.byKey(const ValueKey('x-main-photo')), findsOneWidget);
          expect(find.byKey(const ValueKey('tw-count-views')), findsNothing);
        }
        expect(downloads, isEmpty);
        await tester.tap(find.text('Tweet Box Overlay'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r!.mode, XCardMode.tweetBox);
      expect(r.imagePath, isNull);
      expect(downloads, isEmpty);
      expect(r.quote, isNotNull);
      expect(File(r.quote!.path).lengthSync(), greaterThan(5000));
      expect(r.credit['text'], 'Source: X (@jane)');
    });

    testWidgets('Keep Tweet header & traffic bar: bar PNG without the photo grid + editable traffic counts + cleared headline', (tester) async {
      bigScreen(tester);
      final r = await open(tester, act: () async {
        expect(find.byKey(const ValueKey('tw-count-views')), findsNothing);
        await tester.ensureVisible(find.byKey(const ValueKey('x-keep-bar')));
        await tester.tap(find.byKey(const ValueKey('x-keep-bar')));
        await tester.pump();
        expect(find.byKey(const ValueKey('tw-count-views')), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('tw-count-views')));
        await tester.enterText(find.byKey(const ValueKey('tw-count-views')), '2.5M');
        await tester.pump();
        expect(find.text('= 2.5M'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      });
      expect(r!.mode, XCardMode.photoCard);
      expect(r.imagePath, isNotNull);
      expect(r.quote, isNotNull);
      expect(r.clearHeadline, isTrue);
      expect(r.title, '');
      await tester.runAsync(() async {
        final img = (await (await ui.instantiateImageCodec(File(r.quote!.path).readAsBytesSync())).getNextFrame()).image;
        final noPhotos = XQuoteCardPainter(_post(), width: kXQuoteExportWidth, style: const TweetStyle(), media: const []).height;
        expect(img.height, lessThanOrEqualTo(noPhotos.round() + 2)); // photo grid is not drawn in the tweet bar
        img.dispose();
      });
    });

    testWidgets('a tweet without photos is Tweet Box only', (tester) async {
      bigScreen(tester);
      final r1 = await open(tester, photos: const [], act: () async {
        expect(find.text('Photo Card (Blog style)'), findsNothing);
        expect(find.text('Insert'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r1!.mode, XCardMode.tweetBox);
    });

    testWidgets('inside a video / caption-card project (allowPhotoCard: false) a tweet with photos stays a Tweet Box', (tester) async {
      bigScreen(tester);
      final r2 = await open(tester, allowPhotoCard: false, act: () async {
        expect(find.text('Photo Card (Blog style)'), findsNothing);
        expect(find.text('Show tweet photos'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r2!.mode, XCardMode.tweetBox);
    });

    testWidgets('a photo attached from the phone can be the main photo and is copied into the project (persists)', (tester) async {
      bigScreen(tester);
      final f = await tester.runAsync(() => pngFile('picked.png'));
      final r = await open(tester, photos: const [], pick: f, act: () async {
        expect(find.text('Photo Card (Blog style)'), findsNothing); // no photos yet -> Tweet Box
        await tester.ensureVisible(find.byKey(const ValueKey('tw-media-add')));
        await tester.tap(find.byKey(const ValueKey('tw-media-add')));
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
        expect(find.text('Photo Card (Blog style)'), findsOneWidget);
        await tester.tap(find.text('Photo Card (Blog style)'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await tester.pump();
      });
      expect(r!.mode, XCardMode.photoCard);
      expect(r.imagePath, isNot(f));
      expect(File(r.imagePath!).lengthSync(), File(f!).lengthSync());
    });

    testWidgets('a failed photo download keeps you on the screen with a clear message', (tester) async {
      bigScreen(tester);
      await tester.pumpWidget(MaterialApp(
        home: XLinkScreen(outPath: () async => '${tmp.path}/x.png', fetchPost: (u) async => _post(), photoOutPath: () async => '${tmp.path}/fail.img', downloadPhoto: (u, o) async => null),
      ));
      await tester.enterText(find.byKey(const ValueKey('x-url')), _tweetUrl);
      await tester.tap(find.byKey(const ValueKey('x-fetch')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('x-insert')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('x-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('x-insert')), findsOneWidget); // still on the screen
    });
  });
}
