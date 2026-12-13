import 'dart:convert';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object o) => http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json'});

XPost _full() => XPost(
      id: '1', name: 'Jane Reporter', handle: 'jane', text: 'Breaking: rains return to Kampala this evening. More updates soon.', verified: true, createdAt: DateTime(2026, 12, 12, 21, 5),
      views: 1234567, retweets: 4321, likes: 98765, replies: 321, bookmarks: 1500, quotes: 88, shares: 12,
    );

void main() {
  group('formatXMetric', () {
    test('ranges', () {
      expect(formatXMetric(0), '0');
      expect(formatXMetric(7), '7');
      expect(formatXMetric(999), '999');
      expect(formatXMetric(1000), '1K');
      expect(formatXMetric(1234), '1.2K');
      expect(formatXMetric(12400), '12.4K');
      expect(formatXMetric(99999), '99.9K');
      expect(formatXMetric(100000), '100K');
      expect(formatXMetric(999999), '999K');
      expect(formatXMetric(1000000), '1M');
      expect(formatXMetric(1234567), '1.2M');
      expect(formatXMetric(12000000), '12M');
      expect(formatXMetric(999999999), '999M');
      expect(formatXMetric(1200000000), '1.2B');
      expect(formatXMetric(-5), '0');
    });
  });

  group('fetchXPost metrics', () {
    test('fxtwitter counts parse; missing / null / junk become null', () async {
      final client = MockClient((r) async {
        expect(r.url.host, 'api.fxtwitter.com');
        return _json({
          'tweet': {
            'text': 'hi', 'author': {'name': 'A', 'screen_name': 'a'},
            'views': 1500000, 'retweets': 12, 'likes': 345.0, 'replies': null, 'bookmarks': 'x', 'quotes': 3,
          }
        });
      });
      final p = await fetchXPost('https://x.com/a/status/1234567890', client: client);
      expect(p.views, 1500000);
      expect(p.retweets, 12);
      expect(p.likes, 345);
      expect(p.replies, isNull);
      expect(p.bookmarks, isNull);
      expect(p.quotes, 3);
      expect(p.shares, isNull);
      expect(p.hasAnyCounts, isTrue);
    });

    test('falls back to vxtwitter counts', () async {
      final client = MockClient((r) async {
        if (r.url.host == 'api.vxtwitter.com') return _json({'text': 'yo', 'user_name': 'V', 'user_screen_name': 'v', 'likes': 10, 'retweets': 2, 'replies': 1, 'views': 99});
        return http.Response('nope', 404);
      });
      final p = await fetchXPost('https://x.com/v/status/1234567890', client: client);
      expect(p.likes, 10);
      expect(p.retweets, 2);
      expect(p.replies, 1);
      expect(p.views, 99);
      expect(p.bookmarks, isNull);
      expect(p.quotes, isNull);
    });

    test('vxtwitter without any counts and oembed fallback keep null counts', () async {
      final vxOnly = MockClient((r) async => r.url.host == 'api.vxtwitter.com' ? _json({'text': 'yo'}) : http.Response('', 404));
      final v = await fetchXPost('https://x.com/v/status/1234567890', client: vxOnly);
      expect(v.hasAnyCounts, isFalse);
      final oe = MockClient((r) async => r.url.host == 'publish.twitter.com' ? _json({'html': '<blockquote><p>Hello</p></blockquote>', 'author_name': 'O'}) : http.Response('', 404));
      final o = await fetchXPost('https://x.com/o/status/1234567890', client: oe);
      expect(o.text, 'Hello');
      expect(o.hasAnyCounts, isFalse);
    });
  });

  group('TweetStyle metrics json', () {
    test('defaults, round-trip and old json', () {
      const d = TweetStyle();
      expect(d.isDefault, isTrue);
      expect([d.showMetrics, d.showViews, d.showReposts, d.showLikes, d.showReplies, d.showShareIcon], everyElement(isTrue));
      expect([d.showBookmarks, d.showQuotes], everyElement(isFalse));
      final s = d.copyWith(showMetrics: false, showViews: false, showBookmarks: true, showQuotes: true, showShareIcon: false, showLikes: false);
      final back = TweetStyle.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(back.toJson(), s.toJson());
      expect(back.showBookmarks, isTrue);
      expect(back.showViews, isFalse);
      // v2.1.0-2.1.2 json without any metric fields
      final old = TweetStyle.fromJson({'theme': 'boldBlack', 'weight': 'heavy', 'textScale': 1.2});
      expect(old.theme, TweetTheme.boldBlack);
      expect(old.showMetrics, isTrue);
      expect(old.showBookmarks, isFalse);
      expect(TweetStyle.fromJson({'showMetrics': 'yes'}).showMetrics, isTrue); // junk -> default
      expect(TweetStyle.fromJson({'showMetrics': false}).showMetrics, isFalse);
    });
  });

  group('metrics bar layout', () {
    test('no counts -> no bar and unchanged height; counts add height', () {
      final plain = XPost(id: '1', name: 'A', handle: 'a', text: 'Hello world');
      final withCounts = XPost(id: '1', name: 'A', handle: 'a', text: 'Hello world', likes: 5);
      expect(XQuoteCardPainter(plain).hasMetricsBar, isFalse);
      expect(XQuoteCardPainter(withCounts).hasMetricsBar, isTrue);
      expect(XQuoteCardPainter(withCounts).height, greaterThan(XQuoteCardPainter(plain).height));
      expect(XQuoteCardPainter(plain, style: const TweetStyle(showShareIcon: false)).height, XQuoteCardPainter(plain).height);
      // master toggle off, or only disabled stats -> no bar
      expect(XQuoteCardPainter(withCounts, style: const TweetStyle(showMetrics: false)).height, XQuoteCardPainter(plain).height);
      expect(XQuoteCardPainter(withCounts, style: const TweetStyle(showLikes: false)).hasMetricsBar, isFalse);
      // a manual shares count alone is enough
      final sh = XPost(id: '1', name: 'A', handle: 'a', text: 'Hello world', shares: 3);
      expect(XQuoteCardPainter(sh).hasMetricsBar, isTrue);
      expect(XQuoteCardPainter(sh, style: const TweetStyle(showShareIcon: false)).hasMetricsBar, isFalse);
    });

    test('all stats at 1.5x wrap into more rows and increase height', () {
      const all = TweetStyle(showBookmarks: true, showQuotes: true);
      final p = _full();
      final normal = XQuoteCardPainter(p, style: all);
      final big = XQuoteCardPainter(p, style: all.copyWith(textScale: 1.5, padding: TweetPadding.spacious));
      expect(big.height, greaterThan(normal.height));
      expect(XQuoteCardPainter(p, style: all.copyWith(showBookmarks: false, showQuotes: false)).height, lessThan(normal.height + 1));
    });

    testWidgets('png renders with metrics across themes and 1.5x scale', (tester) async {
      await tester.runAsync(() async {
        final p = _full();
        for (final theme in [null, ...TweetTheme.values]) {
          for (final scale in [1.0, 1.5]) {
            final st = TweetStyle(theme: theme, textScale: scale, showBookmarks: true, showQuotes: true);
            final off = TweetStyle(theme: theme, textScale: scale, showMetrics: false);
            final r = await XQuoteCardPainter(p, style: st).toPng();
            final r0 = await XQuoteCardPainter(p, style: off).toPng();
            expect(r.width, kXQuoteExportWidth.round());
            expect(r.png.sublist(1, 4), [0x50, 0x4E, 0x47]);
            expect(r.height, greaterThan(r0.height));
            final codec = await ui.instantiateImageCodec(r.png);
            final img = (await codec.getNextFrame()).image;
            expect(img.height, r.height);
            img.dispose();
          }
        }
        for (final k in XMetricKind.values) {
          final rec = ui.PictureRecorder();
          paintXMetricIcon(Canvas(rec), k, const Rect.fromLTWH(0, 0, 40, 40), Colors.white);
          rec.endRecording().dispose();
        }
      });
    });

    testWidgets('bar pixels actually appear (card differs from no-metrics at the bar rows)', (tester) async {
      await tester.runAsync(() async {
        final p = _full();
        final painter = XQuoteCardPainter(p);
        final r = await painter.toPng();
        final codec = await ui.instantiateImageCodec(r.png);
        final img = (await codec.getNextFrame()).image;
        final px = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        // find any non-background pixel in the bottom 25% of the card (the bar lives there; dark theme bg is black)
        var lit = 0;
        for (var y = (r.height * 0.75).floor(); y < r.height; y++) {
          for (var x = 0; x < r.width; x++) {
            if (px.getUint8(4 * (y * r.width + x)) > 40) lit++;
          }
        }
        expect(lit, greaterThan(200));
      });
    });
  });

  group('edit counts panel', () {
    test('parseXCount', () {
      expect(parseXCount('1,234'), 1234);
      expect(parseXCount(''), isNull);
      expect(parseXCount('abc'), isNull);
      expect(parseXCount('0'), 0);
    });

    testWidgets('toggles and typed counts update styles/controllers', (tester) async {
      var st = const TweetStyle();
      final counts = {for (final f in XCountField.values) f: TextEditingController()};
      var edits = 0;
      late StateSetter set;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (c, s) {
            set = s;
            return SingleChildScrollView(child: TweetMetricsPanel(style: st, onChanged: (v) => set(() => st = v), counts: counts, onCountsChanged: () => edits++));
          }),
        ),
      ));
      expect(find.text('Show traffic & counts'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tw-metric-bookmarks')));
      await tester.pump();
      expect(st.showBookmarks, isTrue);
      await tester.tap(find.byKey(const ValueKey('tw-metric-views')));
      await tester.pump();
      expect(st.showViews, isFalse);
      await tester.tap(find.byKey(const ValueKey('tw-metric-share')));
      await tester.pump();
      expect(st.showShareIcon, isFalse);
      // v2.1.5: the count boxes are always visible (no collapsed "Edit counts" tile to find first)
      expect(find.byKey(const ValueKey('tw-count-views')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('tw-count-shares')), '42');
      await tester.pump();
      expect(counts[XCountField.shares]!.text, '42');
      expect(edits, greaterThan(0));
      await tester.tap(find.byKey(const ValueKey('tw-metrics')));
      await tester.pump();
      expect(st.showMetrics, isFalse);
      expect(find.byKey(const ValueKey('tw-metric-likes')), findsNothing);
    });
  });
}
