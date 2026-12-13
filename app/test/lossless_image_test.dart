import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/post_importer.dart';
import 'package:chameleon_studio/src/ui/editor_screen.dart' show previewRenderSize;
import 'package:chameleon_studio/src/x_blog.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<Uint8List> _png(int w, int h) async {
  final rec = ui.PictureRecorder();
  final cv = Canvas(rec);
  cv.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF1D9BF0));
  cv.drawRect(Rect.fromLTWH(0, 0, w / 2, h / 2), Paint()..color = Colors.white);
  final img = await rec.endRecording().toImage(w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bd!.buffer.asUint8List();
}

/// A JPEG-looking blob (SOI marker + noise): downloadImage must write it back untouched, never decode / re-encode it.
Uint8List _fakeJpeg(int n) {
  final r = math.Random(7);
  return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.generate(n, (_) => r.nextInt(256))]);
}

void main() {
  group('live editor preview resolution', () {
    test('renders at stage px x devicePixelRatio, at least 1080 wide, never above 1440 x 2560', () {
      // AQUOS R7-like: 9:16 stage ~360 x 640 dp at dpr 3.5 -> 1260 x 2240 (not the old 720 cap)
      final a = previewRenderSize(360, 640, 3.5);
      expect(a.width, 1260);
      expect(a.height, 2240);
      // low-DPI screens are supersampled up to 1080 wide
      final b = previewRenderSize(300, 533, 1.0);
      expect(b.width, 1080);
      expect((b.height / b.width - 533 / 300).abs(), lessThan(0.01));
      // huge stages are capped and keep their aspect
      final c = previewRenderSize(500, 1000, 4.0);
      expect(c.width, lessThanOrEqualTo(FfiSession.maxPreviewW));
      expect(c.height, lessThanOrEqualTo(FfiSession.maxPreviewH));
      expect((c.height / c.width - 2).abs(), lessThan(0.01));
      expect(FfiSession.maxPreviewW, greaterThanOrEqualTo(1440));
    });
  });

  group('upgradeXMediaUrl', () {
    test('plain, extension and query forms become name=orig with the format kept', () {
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC.jpg'), 'https://pbs.twimg.com/media/ABC?format=jpg&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC'), 'https://pbs.twimg.com/media/ABC?format=jpg&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC?format=jpg&name=small'), 'https://pbs.twimg.com/media/ABC?format=jpg&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC?format=jpg&name=large'), 'https://pbs.twimg.com/media/ABC?format=jpg&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC.jpg:large'.replaceAll(':large', '')), 'https://pbs.twimg.com/media/ABC?format=jpg&name=orig');
    });

    test('PNG stays PNG (extension or format param), other params are preserved', () {
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC.png'), 'https://pbs.twimg.com/media/ABC?format=png&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC?format=png&name=medium'), 'https://pbs.twimg.com/media/ABC?format=png&name=orig');
      expect(upgradeXMediaUrl('https://pbs.twimg.com/media/ABC?format=png&name=orig'), 'https://pbs.twimg.com/media/ABC?format=png&name=orig');
      expect(upgradeXMediaUrl('http://pbs.twimg.com/media/ABC?format=jpg&name=360x360&x=1'), 'https://pbs.twimg.com/media/ABC?format=jpg&x=1&name=orig');
    });

    test('non-X and non-media URLs are left exactly as they are', () {
      for (final u in [
        'https://example.com/photo.jpg',
        'https://example.com/media/ABC.jpg',
        'https://pbs.twimg.com/profile_images/1/me_normal.jpg',
        'https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/a.jpg',
        'not a url at all %%',
        '',
      ]) {
        expect(upgradeXMediaUrl(u), u);
      }
    });
  });

  group('getFullResImage', () {
    test('asks for name=orig first and returns that when it is a 200', () async {
      final seen = <String>[];
      final c = MockClient((r) async {
        seen.add(r.url.toString());
        return http.Response.bytes([1, 2, 3], 200);
      });
      final r = await getFullResImage(c, 'https://pbs.twimg.com/media/ABC?format=jpg&name=small');
      expect(r!.bodyBytes, [1, 2, 3]);
      expect(seen, ['https://pbs.twimg.com/media/ABC?format=jpg&name=orig']);
    });

    test('falls back cleanly to the original URL on a non-200 or an exception', () async {
      for (final fail in [(http.Request r) async => http.Response('no', 404), (http.Request r) async => throw const SocketException('x'), (http.Request r) async => http.Response.bytes(<int>[], 200)]) {
        final seen = <String>[];
        final c = MockClient((r) async {
          seen.add(r.url.toString());
          if (r.url.queryParameters['name'] == 'orig') return fail(r);
          return http.Response.bytes([9, 9], 200);
        });
        final r = await getFullResImage(c, 'https://pbs.twimg.com/media/ABC.jpg');
        expect(r!.bodyBytes, [9, 9]);
        expect(seen.length, 2);
        expect(seen.last, 'https://pbs.twimg.com/media/ABC.jpg');
      }
      expect(await getFullResImage(MockClient((r) async => http.Response('x', 500)), 'https://pbs.twimg.com/media/ABC.jpg'), isNull);
      // a non-X URL is requested exactly once
      var n = 0;
      await getFullResImage(MockClient((r) async { n++; return http.Response('x', 404); }), 'https://example.com/a.jpg');
      expect(n, 1);
    });
  });

  group('raw byte lossless copies', () {
    test('downloadImage writes the exact downloaded bytes (no re-encode) and prefers name=orig', () async {
      final dir = Directory.systemTemp.createTempSync('lossless');
      addTearDown(() => dir.deleteSync(recursive: true));
      final jpeg = _fakeJpeg(5000);
      final urls = <String>[];
      final c = MockClient((r) async {
        urls.add(r.url.toString());
        return http.Response.bytes(r.url.queryParameters['name'] == 'orig' ? jpeg : _fakeJpeg(10), 200);
      });
      final out = await downloadImage('https://pbs.twimg.com/media/ABC?format=jpg&name=large', '${dir.path}/x.jpg', client: c);
      expect(out, isNotNull);
      expect(File(out!).readAsBytesSync(), jpeg);
      expect(urls.first, endsWith('name=orig'));
      // falls back when the original is unavailable
      final fb = MockClient((r) async => r.url.queryParameters['name'] == 'orig' ? http.Response('no', 404) : http.Response.bytes(jpeg, 200));
      final out2 = await downloadImage('https://pbs.twimg.com/media/ABC?format=jpg&name=large', '${dir.path}/y.jpg', client: fb);
      expect(File(out2!).readAsBytesSync(), jpeg);
    });

    test('persistLocalPhoto is a byte-for-byte copy', () async {
      final dir = Directory.systemTemp.createTempSync('lossless');
      addTearDown(() => dir.deleteSync(recursive: true));
      final bytes = _fakeJpeg(20000);
      final src = File('${dir.path}/pick.jpg')..writeAsBytesSync(bytes);
      final out = await persistLocalPhoto(src.path, '${dir.path}/kept.jpg');
      expect(File(out!).readAsBytesSync(), bytes);
      expect(await persistLocalPhoto(Uri.file(src.path).toString(), '${dir.path}/kept2.jpg'), isNotNull);
      expect(File('${dir.path}/kept2.jpg').readAsBytesSync(), bytes);
    });
  });

  group('tweet card quality', () {
    test('every photo and avatar is drawn with high-quality, anti-aliased sampling', () {
      final p = xQuoteImagePaint();
      expect(p.filterQuality, FilterQuality.high);
      expect(p.isAntiAlias, isTrue);
    });

    testWidgets('decoding keeps normal photos at native resolution; only > 4096 px is capped', (tester) async {
      await tester.runAsync(() async {
        final big = await _png(3200, 2400); // the old 1600 px cap would have halved this
        final huge = await _png(5000, 100);
        final tall = await _png(100, 4600);
        final c = MockClient((r) async => http.Response.bytes(r.url.path.contains('huge') ? huge : r.url.path.contains('tall') ? tall : big, 200));
        final imgs = await fetchTweetMediaImages(['https://h/big.png', 'https://h/huge.png', 'https://h/tall.png'], client: c);
        expect(imgs.length, 3);
        expect((imgs[0].width, imgs[0].height), (3200, 2400));
        expect(imgs[1].width, maxMediaDecodeEdge);
        expect(imgs[2].height, maxMediaDecodeEdge);
      });
    });

    testWidgets('the overlay PNG is lossless and at least 1600 px wide even for a default (1200) painter', (tester) async {
      await tester.runAsync(() async {
        final photo = await ui.instantiateImageCodec(await _png(2400, 1600)).then((c) => c.getNextFrame()).then((f) => f.image);
        final post = XPost(id: '1', name: 'Jane', handle: 'jane', text: 'Photo post', mediaUrls: const ['https://h/a.png']);
        final r = await XQuoteCardPainter(post, media: [photo]).toPng();
        expect(r.width, greaterThanOrEqualTo(1600));
        expect(r.width, kXQuoteExportWidth.round());
        expect(r.png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        final dec = (await (await ui.instantiateImageCodec(r.png)).getNextFrame()).image;
        expect((dec.width, dec.height), (r.width, r.height));
        dec.dispose();
        final dir = Directory.systemTemp.createTempSync('lossless');
        addTearDown(() => dir.deleteSync(recursive: true));
        final bar = await renderTweetBarPng(post, outPath: '${dir.path}/bar.png');
        expect(bar.width, greaterThanOrEqualTo(1600));
        expect(File(bar.path).readAsBytesSync().sublist(1, 4), [0x50, 0x4E, 0x47]);
      });
    });
  });
}
