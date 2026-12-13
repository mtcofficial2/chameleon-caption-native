import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/x_blog.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_project_store.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// v2.2.4: a new project from a tweet with a video / GIF pulls the best MP4 automatically and uses the tweet card as the headliner.
class _FakeClient extends http.BaseClient {
  _FakeClient(this.body);
  final String body;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(Stream.value(utf8.encode(body)), 200, headers: {'content-type': 'application/json'});
}

Map<String, Object?> _fx({bool video = true}) => {
      'tweet': {
        'id': '123456',
        'text': 'Clip text',
        'author': {'name': 'Jane', 'screen_name': 'jane', 'avatar_url': null},
        'created_timestamp': 1765600000,
        'likes': 10,
        if (video)
          'media': {
            'videos': [
              {
                'type': 'video',
                'url': 'https://video.twimg.com/a/pl/master.m3u8',
                'thumbnail_url': 'https://pbs.twimg.com/thumb.jpg',
                'duration': 12.5,
                'variants': [
                  {'content_type': 'application/x-mpegURL', 'url': 'https://video.twimg.com/a/pl/master.m3u8'},
                  {'content_type': 'video/mp4', 'bitrate': 832000, 'url': 'https://video.twimg.com/a/vid/640x360/low.mp4'},
                  {'content_type': 'video/mp4', 'bitrate': 2176000, 'url': 'https://video.twimg.com/a/vid/1280x720/high.mp4'},
                ],
              }
            ],
          },
      }
    };

Future<void> _settle(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }
}

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tvauto');
    XEditPrefsStore.debugDirectory = Directory('${tmp.path}/prefs')..createSync();
  });

  Future<XLinkResult?> run(WidgetTester tester, {required bool video, bool allowVideo = true, bool failDownload = false, List<String>? downloads}) async {
    XLinkResult? got;
    final p = await fetchXPost('https://x.com/jane/status/123456', client: _FakeClient(jsonEncode(_fx(video: video))));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async => got = await Navigator.of(ctx).push<XLinkResult>(MaterialPageRoute(
                builder: (_) => XLinkScreen(
                  outPath: () async => '${tmp.path}/card.png',
                  photoOutPath: () async => '${tmp.path}/photo',
                  initialUrl: 'https://x.com/jane/status/123456',
                  fetchPost: (_) async => p,
                  allowVideo: allowVideo,
                  downloadVideo: (u, o) async {
                    downloads?.add(u);
                    if (failDownload) return null;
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
    final insert = find.byKey(const ValueKey('x-insert'));
    tester.widget<FilledButton>(insert).onPressed!();
    await tester.pump();
    await _settle(tester, 20);
    return got;
  }

  testWidgets('Insert on a tweet with a video auto-downloads the best MP4 and returns the tweet card as the headliner', (tester) async {
    final dl = <String>[];
    final got = await run(tester, video: true, downloads: dl);
    expect(got, isNotNull);
    expect(dl.single, endsWith('high.mp4'));
    expect(got!.video!['path'], '${tmp.path}/tv.mp4');
    expect(got.quote, isNotNull);
    expect(File(got.quote!.path).existsSync(), isTrue);
    expect(got.clearHeadline, isTrue);
    expect(got.title, isEmpty);
    expect(got.tweet!.localVideoPath, '${tmp.path}/tv.mp4');
  });

  testWidgets('a failed video download falls back to the normal insert (no video)', (tester) async {
    final got = await run(tester, video: true, failDownload: true);
    expect(got, isNotNull);
    expect(got!.video, isNull);
    expect(got.quote, isNotNull);
  });

  testWidgets('inside an open project (allowVideo false) Insert never pulls the video', (tester) async {
    final dl = <String>[];
    final got = await run(tester, video: true, allowVideo: false, downloads: dl);
    expect(dl, isEmpty);
    expect(got?.video, isNull);
  });

  testWidgets('a tweet without a video behaves as before', (tester) async {
    final dl = <String>[];
    final got = await run(tester, video: false, downloads: dl);
    expect(dl, isEmpty);
    expect(got, isNotNull);
    expect(got!.video, isNull);
  });

  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  test('auto video result opens a VIDEO project whose headliner is the tweet frame between the publisher bands', () {
    final engine = ChameleonEngine.open();
    engine.openStore('${tmp.path}/t.db');
    final state = AppState(engine, xTweets: XProjectStore(directory: Directory('${tmp.path}/x')..createSync()));
    final p = XPost(id: '7', name: 'Jane', handle: 'jane', text: 'Clip text', videoUrl: 'https://v/1.mp4');
    state.startFromTweetVideo(XLinkResult(
      mode: XCardMode.tweetBox,
      video: {'path': '/clips/t.mp4', 'poster': '/clips/p.png', 'duration': 4.0},
      quote: (path: '${tmp.path}/card.png', width: 1200, height: 480),
      clearHeadline: true,
      credit: xCreditJson(p),
      tweet: XTweetSnapshot.fromPost(p, mode: XCardMode.tweetBox, localVideoPath: '/clips/t.mp4'),
    ));
    final ss = state.session!;
    expect(ss.document['kind'], 'video');
    expect(state.sharedForEditor!['path'], '/clips/t.mp4');
    final v = ss.document['video'] as Map;
    expect(v['quoteAssetId'], isNotNull);
    final hi = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
    expect((ss.document['blocks'] as List)[hi]['text'], '');
    final layout = ss.layout();
    Map<String, dynamic>? blk(String role) {
      for (final b in layout['blocks'] as List) {
        if (b['role'] == role) return Map<String, dynamic>.from(b as Map);
      }
      return null;
    }
    final h = blk('headline')!;
    expect(h['frameOnly'], isTrue);
    final q = Map<String, dynamic>.from(h['quote'] as Map);
    final card = Map<String, dynamic>.from(layout['card'] as Map);
    expect((q['x'] as num).toDouble(), closeTo((card['x'] as num).toDouble(), 0.5));
    expect((q['width'] as num).toDouble(), closeTo((card['width'] as num).toDouble(), 1));
    final mast = blk('masthead'), foot = blk('footer'), credit = blk('credit');
    expect(mast, isNotNull);
    expect(foot, isNotNull);
    expect(credit, isNotNull);
    expect((h['y'] as num).toDouble(), closeTo((mast!['y'] as num).toDouble() + (mast['height'] as num).toDouble(), 0.5));
    expect((credit!['y'] as num).toDouble(), closeTo((q['y'] as num).toDouble() + (q['height'] as num).toDouble(), 0.5));
  }, skip: skip);
}
