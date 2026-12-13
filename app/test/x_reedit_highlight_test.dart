import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/editor_screen.dart';
import 'package:chameleon_studio/src/ui/quote_edit.dart';
import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/x_blog.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_highlight.dart';
import 'package:chameleon_studio/src/x_project_store.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.1.10: **Edit Tweet** re-entry (no link re-paste, survives restarts) + quick `==highlight==` for tweet text.
const _url = 'https://x.com/jane/status/1234567890';
const _text = 'Rains return to Kampala this evening. Stay safe on the roads tonight.';

XPost _post({String text = _text, List<String> local = const [], List<String> urls = const []}) => XPost(
      id: '1234567890', name: 'Jane Reporter', handle: 'jane', text: text, verified: true, views: 1234567, retweets: 4321, likes: 98765, replies: 321,
      bookmarks: 1500, quotes: 88, shares: 12, mediaUrls: urls, localMediaPaths: local, createdAt: DateTime(2026, 12, 13, 9, 30),
    );

TextEditingValue _v(String t, int a, [int? b]) => TextEditingValue(text: t, selection: TextSelection(baseOffset: a, extentOffset: b ?? a));

Future<Uint8List> _pngBytes() async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 40, 30), Paint()..color = Colors.teal);
  final img = await rec.endRecording().toImage(40, 30);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }
}

/// Counts pixels in [bytes] (rawRgba) within a few levels of [c], and which rows have any.
({int count, Set<int> rows}) _countColor(ByteData bytes, int w, int h, int c) {
  final r = (c >> 16) & 0xFF, g = (c >> 8) & 0xFF, b = c & 0xFF;
  var n = 0;
  final rows = <int>{};
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      if ((bytes.getUint8(o) - r).abs() < 6 && (bytes.getUint8(o + 1) - g).abs() < 6 && (bytes.getUint8(o + 2) - b).abs() < 6 && bytes.getUint8(o + 3) > 250) {
        n++;
        rows.add(y);
      }
    }
  }
  return (count: n, rows: rows);
}

Future<({int count, Set<int> rows, int w, int h})> _paintAndCount(XQuoteCardPainter p, int color) async {
  final h = p.height;
  final rec = ui.PictureRecorder();
  p.paint(Canvas(rec, Rect.fromLTWH(0, 0, p.width, h)));
  final img = await rec.endRecording().toImage(p.width.round(), h.round());
  final bd = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final r = _countColor(bd, img.width, img.height, color);
  final out = (count: r.count, rows: r.rows, w: img.width, h: img.height);
  img.dispose();
  return out;
}

void main() {
  late Directory tmp;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('xreedit');
    XEditPrefsStore.debugDirectory = Directory('${tmp.path}/prefs')..createSync();
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  group('toggleHighlight(TextEditingValue)', () {
    test('wraps the selected range', () {
      final r = toggleHighlight(_v('Rains return to Kampala', 6, 12));
      expect(r.text, 'Rains ==return== to Kampala');
      expect(r.selection.textInside(r.text), '==return==');
    });
    test('toggles / unwraps an already highlighted range (selection with or without the markers)', () {
      final on = toggleHighlight(_v('Rains return to Kampala', 6, 12));
      expect(toggleHighlight(on).text, 'Rains return to Kampala'); // selection covers the markers
      expect(toggleHighlight(_v('Rains ==return== to Kampala', 8, 14)).text, 'Rains return to Kampala'); // selection is the inner word
      expect(toggleHighlight(_v('Rains ==return== to Kampala', 9)).text, 'Rains return to Kampala'); // collapsed cursor inside the word
    });
    test('collapsed cursor wraps the word under / next to it', () {
      expect(toggleHighlight(_v('Rains return to Kampala', 8)).text, 'Rains ==return== to Kampala');
      expect(toggleHighlight(_v('Rains return', 12)).text, 'Rains ==return=='); // cursor at the end of a word
      expect(toggleHighlight(_v('Rains return', 5)).text, '==Rains== return'); // cursor right after the first word
    });
    test('spaces around a selection stay outside the markers; multi-word and multi-line work', () {
      expect(toggleHighlight(_v('a big story here', 1, 11)).text, 'a ==big story== here');
      expect(toggleHighlight(_v('one\ntwo', 0, 7)).text, '==one\ntwo==');
    });
    test('empty field / no word under the cursor inserts ==highlight== with the word selected', () {
      final e = toggleHighlight(_v('', 0));
      expect(e.text, '==highlight==');
      expect(e.selection.textInside(e.text), 'highlight');
      final m = toggleHighlight(_v('a  b', 2));
      expect(m.text, 'a ==highlight== b');
      expect(m.selection.textInside(m.text), 'highlight');
      // an invalid selection (field never focused) behaves like a cursor at the end
      expect(toggleHighlight(const TextEditingValue(text: 'hello')).text, '==hello==');
    });
    test('isHighlighted reflects the selection', () {
      expect(isHighlighted(_v('Rains ==return== now', 9)), isTrue);
      expect(isHighlighted(_v('Rains return now', 9)), isFalse);
    });
  });

  group('tweet highlight parsing + rendering', () {
    test('parseTweetHighlights strips markers and keeps unmatched == as text (same rule as the headline)', () {
      expect(parseTweetHighlights('a ==b c== d'), [const TweetTextPart('a ', false), const TweetTextPart('b c', true), const TweetTextPart(' d', false)]);
      expect(stripTweetHighlights('==one== and ==two=='), 'one and two');
      expect(stripTweetHighlights('x == y'), 'x == y');
      expect(stripTweetHighlights('half ==open'), 'half ==open');
      expect(stripTweetHighlights('===='), '');
      expect(stripTweetHighlights('plain'), 'plain');
      expect(stripTweetHighlights(''), '');
    });

    testWidgets('XQuoteCardPainter draws the marker pill (default yellow) behind highlighted words and no literal ==', (tester) async {
      await tester.runAsync(() async {
        final plain = XQuoteCardPainter(_post(text: _text));
        final marked = XQuoteCardPainter(_post(text: 'Rains return to ==Kampala this evening==. Stay safe on the roads tonight.'));
        final none = await _paintAndCount(plain, 0xFACC15);
        final some = await _paintAndCount(marked, 0xFACC15);
        expect(none.count, 0);
        expect(some.count, greaterThan(2000));
        // the markers are removed from the laid out text: same visible text => same card height as the unmarked card
        expect(marked.height, plain.height);
      });
    });

    testWidgets('highlight wraps across lines (one pill per line) and follows the highlight colour', (tester) async {
      await tester.runAsync(() async {
        const long = 'Authorities say ==heavy rain is expected across the whole Kampala metropolitan area for the next several hours so please stay indoors and keep away from flooded roads== tonight.';
        const red = TweetStyle(highlightColor: 0xFFE5484D);
        final p = XQuoteCardPainter(_post(text: long), style: red);
        final r = await _paintAndCount(p, 0xE5484D);
        expect(r.count, greaterThan(5000));
        // several separate text lines carry the marker: there are gaps between the row bands
        var bands = 0;
        final rows = r.rows.toList()..sort();
        for (var i = 0; i < rows.length; i++) {
          if (i == 0 || rows[i] != rows[i - 1] + 1) bands++;
        }
        expect(bands, greaterThanOrEqualTo(3));
        expect((await _paintAndCount(XQuoteCardPainter(_post(text: long)), 0xE5484D)).count, 0); // default colour is not red
        // the picture is still a valid PNG at the export width
        final png = await p.toPng();
        expect(png.width, kXQuoteExportWidth.round());
      });
    });

    test('highlightColor is part of TweetStyle JSON and XEditPrefs', () {
      const s = TweetStyle(highlightColor: 0xFF22C55E);
      expect(TweetStyle.fromJson(jsonDecode(jsonEncode(s.toJson()))).highlightColor, 0xFF22C55E);
      expect(const TweetStyle().highlightColor, 0xFFFACC15);
      expect(TweetStyle.fromJson({'weight': 'bold'}).highlightColor, 0xFFFACC15); // older saves
      expect(const TweetStyle().copyWith(highlightColor: 0xFFE5484D).isDefault, isFalse);
      final prefs = XEditPrefs(style: s, dark: false);
      expect(XEditPrefs.fromJson(jsonDecode(jsonEncode(prefs.toJson()))).style.highlightColor, 0xFF22C55E);
    });
  });

  group('XProjectStore: per-project tweet state', () {
    XTweetSnapshot snap({String text = _text, String? quote = 'ast_quote_1', List<String> media = const []}) => XTweetSnapshot.fromPost(
          _post(text: text, urls: [for (final m in media) if (m.startsWith('http')) m], local: [for (final m in media) if (!m.startsWith('http')) m]),
          url: _url,
          media: media,
          style: const TweetStyle(theme: TweetTheme.breakingRed, highlightColor: 0xFFE5484D, showBookmarks: true, showQuotes: true, showViews: false, showMedia: false),
          dark: false,
          mode: XCardMode.tweetBox,
          keepBar: true,
          quoteAssetId: quote,
        );

    test('save -> load round-trips every field, and a fresh store instance (app restart) reads it back', () {
      final d = Directory('${tmp.path}/round')..createSync();
      final a = XProjectStore(directory: d);
      expect(a.load('proj_1'), isNull);
      final saved = a.save('proj_1', snap(media: ['https://pbs.twimg.com/media/one.jpg']));
      expect(saved.updatedAtMs, isNotNull);
      final b = XProjectStore(directory: d); // restart
      final t = b.load('proj_1')!;
      expect(t.url, _url);
      expect(t.name, 'Jane Reporter');
      expect(t.handle, 'jane');
      expect(t.verified, isTrue);
      expect(t.text, _text);
      expect(t.counts, {'views': 1234567, 'replies': 321, 'reposts': 4321, 'likes': 98765, 'bookmarks': 1500, 'quotes': 88, 'shares': 12});
      expect(t.media, ['https://pbs.twimg.com/media/one.jpg']);
      expect(t.style.theme, TweetTheme.breakingRed);
      expect(t.style.highlightColor, 0xFFE5484D);
      expect(t.style.showViews, isFalse);
      expect(t.style.showMedia, isFalse);
      expect(t.dark, isFalse);
      expect(t.mode, XCardMode.tweetBox);
      expect(t.keepBar, isTrue);
      expect(t.quoteAssetId, 'ast_quote_1');
      expect(t.createdAtMs, DateTime(2026, 12, 13, 9, 30).millisecondsSinceEpoch);
      final p = t.toPost();
      expect((p.views, p.replies, p.retweets, p.likes, p.bookmarks, p.quotes, p.shares), (1234567, 321, 4321, 98765, 1500, 88, 12));
      expect(p.mediaUrls, ['https://pbs.twimg.com/media/one.jpg']);
      expect(File('${d.path}/proj_1.json').existsSync(), isTrue);
      expect(d.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty); // atomic write leaves no temp file
    });

    test('update in place, per-project isolation, copy (duplicate), delete, clear', () {
      final d = Directory('${tmp.path}/ops')..createSync();
      final s = XProjectStore(directory: d);
      s.save('a', snap());
      s.save('b', snap(text: 'other'));
      s.save('a', snap(text: 'edited ==text=='));
      expect(XProjectStore(directory: d).load('a')!.text, 'edited ==text==');
      expect(XProjectStore(directory: d).load('b')!.text, 'other');
      s.copy('a', 'c');
      expect(XProjectStore(directory: d).load('c')!.text, 'edited ==text==');
      s.save('c', snap(text: 'copy changed'));
      expect(XProjectStore(directory: d).load('a')!.text, 'edited ==text=='); // the copy is independent
      s.delete('a');
      expect(XProjectStore(directory: d).has('a'), isFalse);
      expect(File('${d.path}/a.json').existsSync(), isFalse);
      expect(s.has('b'), isTrue);
      s.clear();
      expect(XProjectStore(directory: d).has('b'), isFalse);
    });

    test('corrupt / unknown files never throw; ids are file-safe; a store with no folder keeps the session in memory', () {
      final d = Directory('${tmp.path}/bad')..createSync();
      File('${d.path}/x.json').writeAsStringSync('{not json');
      File('${d.path}/y.json').writeAsStringSync('[1,2]');
      final s = XProjectStore(directory: d);
      expect(s.load('x'), isNull);
      expect(s.load('y'), isNull);
      expect(s.load('missing'), isNull);
      s.save('../evil/id', snap());
      expect(d.parent.listSync().any((e) => e.path.endsWith('evil')), isFalse);
      expect(s.has('../evil/id'), isTrue);
      final mem = XProjectStore();
      mem.save('m', snap());
      expect(mem.load('m')!.text, _text);
    });

    test('attached phone photos are copied into the store so they survive the picker cache being cleared', () {
      final d = Directory('${tmp.path}/photos')..createSync();
      final pick = File('${tmp.path}/picked_cache.jpg')..writeAsBytesSync([1, 2, 3]);
      final s = XProjectStore(directory: d);
      final saved = s.save('p', XTweetSnapshot.fromPost(_post(local: [pick.path]), url: _url, media: [pick.path], mainSource: pick.path));
      expect(saved.media.single, isNot(pick.path));
      expect(saved.media.single, startsWith(d.path));
      expect(saved.mainSource, saved.media.single);
      pick.deleteSync(); // cache cleared
      final back = XProjectStore(directory: d).load('p')!;
      expect(File(back.media.single).readAsBytesSync(), [1, 2, 3]);
    });
  });

  // ---- Tweet editor in Edit Tweet mode (no link, saved state pre-filled)
  group('Edit Tweet in the tweet editor', () {
    Future<XLinkResult?> openEdit(WidgetTester tester, XTweetSnapshot initial, {bool allowPhotoCard = true, bool focusText = false, required Future<void> Function() act}) async {
      tester.view.physicalSize = const Size(1000, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      XLinkResult? result;
      var done = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: TextButton(
          key: const ValueKey('open'),
          onPressed: () async {
            result = await Navigator.of(c).push<XLinkResult>(MaterialPageRoute(
              builder: (_) => XLinkScreen(
                outPath: () async => '${tmp.path}/edit_${DateTime.now().microsecondsSinceEpoch}.png',
                photoOutPath: () async => '${tmp.path}/main_${DateTime.now().microsecondsSinceEpoch}.img',
                downloadPhoto: (u, o) async => (File(o)..writeAsStringSync('dl:$u')).path,
                loadAvatar: (u) async => null,
                allowPhotoCard: allowPhotoCard,
                initial: initial,
                focusText: focusText,
                fetchPost: (u) async => throw StateError('Edit Tweet must never need the network'),
              ),
            ));
            done = true;
          },
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await _settle(tester);
      await act();
      for (var i = 0; i < 80 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      return result;
    }

    XTweetSnapshot initial({XCardMode mode = XCardMode.tweetBox, bool keepBar = false, String text = _text}) => XTweetSnapshot.fromPost(
          _post(text: text), url: _url, mode: mode, keepBar: keepBar, headlineIsTweet: mode == XCardMode.photoCard && !keepBar, style: const TweetStyle(showViews: false),
        );

    TextEditingController textCtl(WidgetTester tester) => tester.widget<TextField>(find.byKey(const ValueKey('x-text'))).controller!;

    testWidgets('opens pre-filled from the saved tweet: text, author, counts, style; no link paste or fetch needed', (tester) async {
      final r = await openEdit(tester, initial(), act: () async {
        expect(find.text('Edit tweet'), findsOneWidget);
        expect(find.text('Save changes'), findsOneWidget);
        expect(textCtl(tester).text, _text);
        expect(find.widgetWithText(TextField, 'Jane Reporter'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'jane'), findsOneWidget);
        expect(find.byKey(const ValueKey('tw-count-likes')), findsOneWidget);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('tw-count-likes'))).controller!.text, '98765');
        expect(tester.widget<TextField>(find.byKey(const ValueKey('tw-count-views'))).controller!.text, '1234567');
        expect(tester.widget<TweetStylePanel>(find.byType(TweetStylePanel)).style.showViews, isFalse);
        expect(find.byKey(const ValueKey('x-highlight')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r, isNotNull);
      expect(r!.mode, XCardMode.tweetBox);
      expect(r.tweet!.text, _text);
      expect(r.tweet!.url, _url);
      expect(r.tweet!.counts['likes'], 98765);
      expect(r.tweet!.style.showViews, isFalse);
      expect(File(r.quote!.path).existsSync(), isTrue);
      expect(r.quote!.width, kXQuoteExportWidth.round()); // crisp 2160 px
    });

    testWidgets('Highlight wraps the selected words, a second tap unwraps; the saved tweet keeps the ==markers==', (tester) async {
      final r = await openEdit(tester, initial(), act: () async {
        final c = textCtl(tester);
        c.selection = const TextSelection(baseOffset: 6, extentOffset: 12); // "return"
        await tester.ensureVisible(find.byKey(const ValueKey('x-highlight')));
        await tester.tap(find.byKey(const ValueKey('x-highlight')));
        await tester.pump();
        expect(c.text, startsWith('Rains ==return== to'));
        expect(find.byKey(const ValueKey('x-text-preview')), findsOneWidget);
        expect(find.text('Remove highlight'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('x-highlight')));
        await tester.pump();
        expect(c.text, _text);
        expect(find.byKey(const ValueKey('x-text-preview')), findsNothing);
        // highlight again: a collapsed cursor on a word wraps that word
        c.selection = const TextSelection.collapsed(offset: 18); // inside "Kampala"
        await tester.tap(find.byKey(const ValueKey('x-highlight')));
        await tester.pump();
        expect(c.text, contains('==Kampala=='));
        // pick the red highlight colour
        await tester.ensureVisible(find.byKey(const ValueKey('x-hl-color-1')));
        await tester.tap(find.byKey(const ValueKey('x-hl-color-1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r!.tweet!.text, contains('==Kampala=='));
      expect(r.tweet!.style.highlightColor, 0xFFE5484D);
      expect(XEditPrefsStore.cached!.style.highlightColor, 0xFFE5484D); // remembered for the next tweet
    });

    testWidgets('Highlight on an empty field inserts ==highlight== selected', (tester) async {
      await openEdit(tester, initial(text: ''), act: () async {
        final c = textCtl(tester);
        expect(c.text, '');
        await tester.ensureVisible(find.byKey(const ValueKey('x-highlight')));
        await tester.tap(find.byKey(const ValueKey('x-highlight')));
        await tester.pump();
        expect(c.text, '==highlight==');
        expect(c.selection.textInside(c.text), 'highlight');
        await tester.pageBack();
        await tester.pumpAndSettle();
      });
    });

    testWidgets('Photo Card tweet (headline is the tweet): saves as Photo Card with the highlighted text as the new headline', (tester) async {
      final r = await openEdit(tester, initial(mode: XCardMode.photoCard), act: () async {
        expect(tester.widget<SegmentedButton<XCardMode>>(find.byKey(const ValueKey('x-mode'))).selected.first, XCardMode.photoCard);
        final c = textCtl(tester);
        c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await tester.ensureVisible(find.byKey(const ValueKey('x-highlight')));
        await tester.tap(find.byKey(const ValueKey('x-highlight')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('x-insert')));
        await tester.pump();
      });
      expect(r!.mode, XCardMode.photoCard);
      expect(r.quote, isNull);
      expect(r.imagePath, isNull); // no new main photo: the project's own photo is untouched
      expect(r.title, startsWith('==Rains== return'));
      expect(r.tweet!.headlineIsTweet, isTrue);
    });
  });

  // ---- AppState: save on create, edit in place, duplicate / delete (real C++ core)
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  AppState newState(Directory storeDir) {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    final dir = Directory.systemTemp.createTempSync('cc_xr');
    engine.openStore('${dir.path}/t.db');
    return AppState(engine, xTweets: XProjectStore(directory: storeDir));
  }

  Future<XLinkResult> boxResult(String text, {String name = 'box', TweetStyle style = const TweetStyle()}) async {
    final p = _post(text: text);
    final r = await XQuoteCardPainter(p, style: style).toPng();
    final path = '${tmp.path}/${name}_${DateTime.now().microsecondsSinceEpoch}.png';
    File(path).writeAsBytesSync(r.png);
    return XLinkResult(
      mode: XCardMode.tweetBox,
      quote: (path: path, width: r.width, height: r.height),
      credit: xCreditJson(p),
      post: p,
      tweet: XTweetSnapshot.fromPost(p, url: _url, style: style, mode: XCardMode.tweetBox),
    );
  }

  group('projects keep their tweet (real core)', () {
    test('creating a Tweet Box project saves the tweet; Edit replaces the card IN PLACE (same project, size/position kept, photo + headline untouched)', () async {
      final store = Directory('${tmp.path}/st1')..createSync();
      final state = newState(store);
      final first = await boxResult(_text, name: 'first');
      state.startFromPostImport(title: '', credit: first.credit, quote: first.quote, clearHeadline: true, tweet: first.tweet);
      final ss = state.session!;
      final id = ss.document['id'] as String;
      final snap = state.xTweets.load(id)!;
      expect(snap.text, _text);
      expect(snap.quoteAssetId, QuoteEdit.quoteId(ss.document));
      expect(snap.mode, XCardMode.tweetBox);
      expect(XProjectStore(directory: store).load(id)!.text, _text); // survives a restart
      // the user resizes the tweet card and types a headline; later edits must keep them
      expect(QuoteEdit.setScale(ss, 0.7), isTrue);
      final hi = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
      expect(ss.set('/blocks/$hi/text', 'My own headline'), isTrue);
      final projectsBefore = state.engine.listDesigns().length;
      final oldQuote = QuoteEdit.quoteId(ss.document);

      final edited = await boxResult('Rains return to ==Kampala== this evening.', name: 'second', style: const TweetStyle(highlightColor: 0xFFE5484D));
      expect(state.applyTweetEdit(ss, edited), isNull);

      expect(state.session, same(ss));
      expect(state.engine.listDesigns().length, projectsBefore); // updated in place, never a duplicate project
      expect(ss.document['id'], id);
      final newQuote = QuoteEdit.quoteId(ss.document);
      expect(newQuote, isNotNull);
      expect(newQuote, isNot(oldQuote)); // the tweet overlay was replaced
      expect(QuoteEdit.quoteScale(ss.document), closeTo(0.7, 1e-9)); // size/position preserved
      expect((ss.document['blocks'] as List)[hi]['text'], 'My own headline'); // headline untouched
      final after = XProjectStore(directory: store).load(id)!;
      expect(after.text, 'Rains return to ==Kampala== this evening.');
      expect(after.quoteAssetId, newQuote);
      expect(after.style.highlightColor, 0xFFE5484D);
      // edit again: as many times as you like
      final again = await boxResult('Third ==edit==', name: 'third');
      expect(state.applyTweetEdit(ss, again), isNull);
      expect(XProjectStore(directory: store).load(id)!.text, 'Third ==edit==');
      expect(state.engine.listDesigns().length, projectsBefore);
      // one undo step reverts the last edit's card
      expect(ss.canUndo, isTrue);
      ss.undo();
      expect(QuoteEdit.quoteId(ss.document), newQuote);
    }, skip: skip);

    test('Photo Card (no bar): the highlighted tweet text becomes the headline in place, the photo is kept, the card highlight colour follows', () async {
      final store = Directory('${tmp.path}/st2')..createSync();
      final state = newState(store);
      final img = File('${tmp.path}/main_photo.img')..writeAsBytesSync(await _pngBytes());
      final p = _post(text: _text);
      final t = XTweetSnapshot.fromPost(p, url: _url, mode: XCardMode.photoCard, mainSource: 'https://pbs.twimg.com/media/one.jpg', imagePath: img.path, headlineIsTweet: true);
      state.startFromPostImport(title: _text, credit: xCreditJson(p), imagePath: img.path, tweet: t);
      final ss = state.session!;
      final id = ss.document['id'] as String;
      final bg = ss.document['canvas']['background']['assetId'];
      expect(bg, isNotNull);
      expect(QuoteEdit.quoteId(ss.document), isNull);
      expect(state.xTweets.load(id)!.headlineIsTweet, isTrue);

      final edited = XPost(id: p.id, name: p.name, handle: p.handle, text: 'Rains ==return== to Kampala', verified: true);
      final r = XLinkResult(
        mode: XCardMode.photoCard,
        title: 'Rains ==return== to Kampala',
        credit: xCreditJson(edited),
        post: edited,
        tweet: XTweetSnapshot.fromPost(edited, url: _url, mode: XCardMode.photoCard, mainSource: t.mainSource, imagePath: img.path, headlineIsTweet: true, style: const TweetStyle(highlightColor: 0xFF22C55E)),
      );
      final before = state.engine.listDesigns().length;
      expect(state.applyTweetEdit(ss, r), isNull);
      expect(state.engine.listDesigns().length, before);
      final head = (ss.document['blocks'] as List).firstWhere((b) => b['role'] == 'headline');
      expect(head['text'], 'Rains ==return== to Kampala');
      expect(ss.document['canvas']['background']['assetId'], bg); // photo untouched
      expect(QuoteEdit.settings(ss.document)!['highlightColor'], '#22c55e');
      expect(state.xTweets.load(id)!.text, 'Rains ==return== to Kampala');
    }, skip: skip);

    test('switching a Photo Card to Tweet Box clears the headline (text not shown twice) and removing the box brings the headline back', () async {
      final store = Directory('${tmp.path}/st3')..createSync();
      final state = newState(store);
      final img = File('${tmp.path}/main_photo3.img')..writeAsBytesSync(await _pngBytes());
      final p = _post();
      state.startFromPostImport(
          title: _text, credit: xCreditJson(p), imagePath: img.path,
          tweet: XTweetSnapshot.fromPost(p, url: _url, mode: XCardMode.photoCard, mainSource: 'm', imagePath: img.path, headlineIsTweet: true));
      final ss = state.session!;
      final id = ss.document['id'] as String;
      final hi = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
      final box = await boxResult(_text, name: 'switch');
      expect(state.applyTweetEdit(ss, box), isNull);
      expect((ss.document['blocks'] as List)[hi]['text'], '');
      expect(QuoteEdit.quoteId(ss.document), isNotNull);
      expect(state.xTweets.load(id)!.mode, XCardMode.tweetBox);
      final back = XLinkResult(mode: XCardMode.photoCard, title: _text, credit: xCreditJson(p), post: p, tweet: XTweetSnapshot.fromPost(p, url: _url, mode: XCardMode.photoCard, headlineIsTweet: true));
      expect(state.applyTweetEdit(ss, back), isNull);
      expect(QuoteEdit.quoteId(ss.document), isNull);
      expect((ss.document['blocks'] as List)[hi]['text'], _text);
    }, skip: skip);

    test('Duplicate copies the saved tweet, Delete removes it, a manually rewritten credit is kept', () async {
      final store = Directory('${tmp.path}/st4')..createSync();
      final state = newState(store);
      final first = await boxResult(_text, name: 'dup');
      state.startFromPostImport(title: '', credit: first.credit, quote: first.quote, clearHeadline: true, tweet: first.tweet);
      final id = state.session!.document['id'] as String;
      state.saveCurrent();
      final copyId = state.duplicateDesign(id)!;
      expect(copyId, isNot(id));
      expect(XProjectStore(directory: store).load(copyId)!.text, _text);
      state.deleteDesign(copyId);
      expect(XProjectStore(directory: store).has(copyId), isFalse);
      expect(XProjectStore(directory: store).has(id), isTrue);
      // user rewrites the credit by hand; a later tweet edit does not clobber it
      state.session!.set('/credit', {'text': 'Via: my desk', 'url': '', 'show': true, 'prefix': 'Via'});
      final again = await boxResult('again', name: 'credit');
      expect(state.applyTweetEdit(state.session!, again), isNull);
      expect(state.session!.document['credit']['text'], 'Via: my desk');
      state.deleteDesign(id);
      expect(XProjectStore(directory: store).has(id), isFalse);
    }, skip: skip);
  });

  // ---- the editor screen itself
  group('Editor: Edit Tweet button', () {
    testWidgets('a tweet project shows Edit Tweet in the toolbar + menu; tapping it opens the pre-filled editor (no link), Highlight wraps text, Save updates the project in place', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final store = Directory('${tmp.path}/st5')..createSync();
      final state = newState(store);
      final first = await tester.runAsync(() => boxResult(_text, name: 'editor'));
      state.startFromPostImport(title: '', credit: first!.credit, quote: first.quote, clearHeadline: true, tweet: first.tweet);
      final ss = state.session!;
      final id = ss.document['id'] as String;
      final designs = state.engine.listDesigns().length;
      final oldQuote = QuoteEdit.quoteId(ss.document);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EditorScreen(
            state: state,
            tweetOutPath: () async => '${tmp.path}/editor_out_${DateTime.now().microsecondsSinceEpoch}.png',
            tweetLoadAvatar: (u) async => null,
          ),
        ),
      ));
      await _settle(tester);
      expect(find.byKey(const ValueKey('edit-tweet')), findsOneWidget);
      expect(find.byKey(const ValueKey('edit-tweet-highlight')), findsOneWidget);
      // also in the ... menu
      await tester.tap(find.byKey(const ValueKey('editor-more')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('menu-edit-tweet')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5)); // dismiss
      await _settle(tester);

      await tester.tap(find.byKey(const ValueKey('edit-tweet')));
      await _settle(tester);
      await _settle(tester);
      expect(find.text('Edit tweet'), findsOneWidget);
      final c = tester.widget<TextField>(find.byKey(const ValueKey('x-text'))).controller!;
      expect(c.text, _text); // pre-filled with the saved tweet
      c.selection = const TextSelection(baseOffset: 6, extentOffset: 12);
      await tester.ensureVisible(find.byKey(const ValueKey('x-highlight')));
      await tester.tap(find.byKey(const ValueKey('x-highlight')));
      await tester.pump();
      expect(c.text, contains('==return=='));
      await tester.tap(find.byKey(const ValueKey('x-insert')));
      await tester.pump();
      for (var i = 0; i < 80 && state.xTweets.load(id)!.text == _text; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await _settle(tester);
      expect(state.xTweets.load(id)!.text, contains('==return=='));
      expect(state.engine.listDesigns().length, designs); // no duplicate project
      expect(state.session!.document['id'], id);
      expect(QuoteEdit.quoteId(state.session!.document), isNot(oldQuote));
      expect(XProjectStore(directory: store).load(id)!.text, contains('==return=='));
      // the button is still there for another round
      expect(find.byKey(const ValueKey('edit-tweet')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }, skip: skip != null);

    testWidgets('a project that is not a tweet shows no Edit Tweet button', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final state = newState(Directory('${tmp.path}/st6')..createSync());
      state.startDesign(DesignKind.captionCard);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: EditorScreen(state: state))));
      await _settle(tester);
      expect(find.byKey(const ValueKey('edit-tweet')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }, skip: skip != null);
  });
}
