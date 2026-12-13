import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.1.8: the X / Tweet editor remembers every X edit setting across posts and app restarts.
const _p1 = 'https://pbs.twimg.com/media/one.jpg';
const _tweetUrl = 'https://x.com/jane/status/1234567890';

XPost _post({List<String> urls = const [_p1]}) => XPost(
      id: '1234567890', name: 'Jane Reporter', handle: 'jane', text: 'Rains return to Kampala.', verified: true, views: 1000, retweets: 7, likes: 50, replies: 3,
      mediaUrls: urls,
    );

late Directory dir;
File get prefsFile => File('${dir.path}/${XEditPrefsStore.fileName}');

const custom = TweetStyle(
  theme: TweetTheme.breakingRed, weight: TweetWeight.heavy, textScale: 1.3, tightLines: true, boldName: true, textShadow: true,
  borderWidth: 4, borderColor: 0xFFF5B301, accentStripe: true, accentColor: 0xFFE5484D, shadow: TweetShadow.heavy, radius: 18,
  padding: TweetPadding.spacious, badge: TweetBadge.gold,
  showMetrics: true, showViews: false, showReposts: true, showLikes: false, showReplies: true, showBookmarks: true, showQuotes: true, showShareIcon: false, showMedia: false,
);

Future<void> settleIo(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }
}

Future<void> openX(WidgetTester tester, {bool allowPhotoCard = true, List<String> photos = const [_p1]}) async {
  await tester.pumpWidget(MaterialApp(
    key: UniqueKey(),
    home: XLinkScreen(
      outPath: () async => '${dir.path}/q.png',
      allowPhotoCard: allowPhotoCard,
      fetchPost: (u) async => _post(urls: photos),
      photoOutPath: () async => '${dir.path}/main.img',
      downloadPhoto: (u, o) async => (File(o)..writeAsStringSync('img')).path,
    ),
  ));
  await settleIo(tester);
  await tester.enterText(find.byKey(const ValueKey('x-url')), _tweetUrl);
  await tester.tap(find.byKey(const ValueKey('x-fetch')));
  await settleIo(tester);
}

Future<void> closeX(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: SizedBox()));
  await settleIo(tester);
}

TweetStyle styleOf(WidgetTester tester) => tester.widget<TweetStylePanel>(find.byType(TweetStylePanel)).style;
bool darkOf(WidgetTester tester) => tester.widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>)).selected.first;
XCardMode modeOf(WidgetTester tester) => tester.widget<SegmentedButton<XCardMode>>(find.byKey(const ValueKey('x-mode'))).selected.first;
bool keepBarOf(WidgetTester tester) => tester.widget<SwitchListTile>(find.byKey(const ValueKey('x-keep-bar'))).value;

Future<void> tapKey(WidgetTester tester, String k) async {
  await tester.ensureVisible(find.byKey(ValueKey(k)));
  await tester.tap(find.byKey(ValueKey(k)));
  await tester.pump();
}

void main() {
  setUp(() {
    dir = Directory.systemTemp.createTempSync('cc_xprefs');
    XEditPrefsStore.debugDirectory = dir;
    XEditPrefsStore.cached = null;
  });
  tearDown(() {
    XEditPrefsStore.debugDirectory = null;
    XEditPrefsStore.cached = null;
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // ignore
    }
  });

  group('XEditPrefs storage', () {
    test('JSON round-trip keeps every TweetStyle field, Dark / Light, preferredMode and keepBar', () async {
      const p = XEditPrefs(style: custom, dark: false, preferredMode: XCardMode.tweetBox, keepBar: true);
      await XEditPrefsStore.save(p);
      expect(prefsFile.existsSync(), isTrue);
      XEditPrefsStore.cached = null; // simulate an app restart
      final back = await XEditPrefsStore.load();
      expect(back.sameAs(p), isTrue);
      expect(back.style.toJson(), custom.toJson());
      for (final k in custom.toJson().keys) {
        expect(back.style.toJson()[k], custom.toJson()[k], reason: k);
      }
      expect(back.dark, isFalse);
      expect(back.preferredMode, XCardMode.tweetBox);
      expect(back.keepBar, isTrue);
      // no per-tweet content is ever written
      final raw = jsonDecode(prefsFile.readAsStringSync()) as Map;
      expect(raw.keys.toSet(), {'version', 'style', 'dark', 'preferredMode', 'keepBar'});
      expect(dir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
    });

    test('missing file -> factory defaults', () async {
      final p = await XEditPrefsStore.load();
      expect(p.sameAs(XEditPrefs.defaults), isTrue);
      expect(p.style.isDefault, isTrue);
    });

    test('corrupt / wrong-shaped file -> factory defaults, never throws', () async {
      for (final bad in ['{not json', '[1,2,3]', '"str"', '']) {
        prefsFile.writeAsStringSync(bad);
        final p = await XEditPrefsStore.load();
        expect(p.sameAs(XEditPrefs.defaults), isTrue, reason: bad);
      }
      prefsFile.writeAsStringSync(jsonEncode({'style': 'x', 'dark': 'yes', 'preferredMode': 'nope', 'keepBar': 3}));
      final p = await XEditPrefsStore.load();
      expect(p.style.isDefault, isTrue);
      expect(p.dark, isTrue);
      expect(p.preferredMode, isNull);
      expect(p.keepBar, isFalse);
    });

    test('reset writes the factory defaults', () async {
      await XEditPrefsStore.save(const XEditPrefs(style: custom, keepBar: true));
      await XEditPrefsStore.reset();
      XEditPrefsStore.cached = null;
      expect((await XEditPrefsStore.load()).sameAs(XEditPrefs.defaults), isTrue);
    });
  });

  group('X / Tweet screen remembers settings', () {
    void bigScreen(WidgetTester tester) {
      tester.view.physicalSize = const Size(1000, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('changing theme / weight / scale / toggles / mode / keepBar is restored when a fresh screen opens', (tester) async {
      bigScreen(tester);
      await openX(tester);
      expect(modeOf(tester), XCardMode.photoCard);
      expect(keepBarOf(tester), isFalse);
      // Light switch
      await tester.ensureVisible(find.text('Light'));
      await tester.tap(find.text('Light'));
      await tester.pump();
      await tapKey(tester, 'x-keep-bar'); // style panel is hidden in Photo Card until the bar is kept
      // ignore: avoid_print
      await tapKey(tester, 'tw-bold-preset');
      await tapKey(tester, 'tw-Theme-Editorial Navy');
      await tapKey(tester, 'tw-Tweet text weight-Bold');
      // (tight lines already on from the Bold Tweet preset)
      await tapKey(tester, 'tw-Card shadow-Soft');
      await tapKey(tester, 'tw-Verified badge-Grey');
      await tapKey(tester, 'tw-metrics'); // traffic bar off
      await tapKey(tester, 'tw-metrics'); // on again
      await tapKey(tester, 'tw-metric-bookmarks');
      await tapKey(tester, 'tw-metric-share');
      final scale = tester.widget<Slider>(find.byKey(const ValueKey('tw-scale')));
      scale.onChanged!(1.2);
      await tester.pump();
      final want = styleOf(tester);
      expect(want.theme, TweetTheme.editorialNavy);
      expect(want.weight, TweetWeight.bold);
      expect(want.textScale, 1.2);
      expect(want.tightLines, isTrue);
      expect(want.showBookmarks, isTrue);
      expect(want.showShareIcon, isFalse);
      expect(darkOf(tester), isFalse);
      await settleIo(tester);
      await closeX(tester);

      // saved on disk, and nothing about the tweet itself
      final saved = XEditPrefs.fromJson(jsonDecode(prefsFile.readAsStringSync()));
      expect(saved.style.toJson(), want.toJson());
      expect(saved.dark, isFalse);
      expect(saved.keepBar, isTrue);
      expect(prefsFile.readAsStringSync(), isNot(contains('jane')));
      expect(prefsFile.readAsStringSync(), isNot(contains('Kampala')));

      // "app restart": forget the in-memory cache, open a brand new screen
      XEditPrefsStore.cached = null;
      await openX(tester);
      expect(keepBarOf(tester), isTrue);
      expect(darkOf(tester), isFalse);
      expect(styleOf(tester).toJson(), want.toJson());
      await closeX(tester);
    });

    testWidgets('mode choice (Tweet Box Overlay) is remembered for the next tweet with photos', (tester) async {
      bigScreen(tester);
      await openX(tester);
      await tester.tap(find.text('Tweet Box Overlay'));
      await tester.pump();
      await settleIo(tester);
      await closeX(tester);
      XEditPrefsStore.cached = null;
      await openX(tester);
      expect(modeOf(tester), XCardMode.tweetBox);
      expect(find.text('Show tweet photos'), findsOneWidget);
      await closeX(tester);
    });

    testWidgets('allowPhotoCard: false forces Tweet Box without clobbering the saved Photo Card preference', (tester) async {
      bigScreen(tester);
      await tester.runAsync(() => XEditPrefsStore.save(const XEditPrefs(style: custom, preferredMode: XCardMode.photoCard, keepBar: true)));
      XEditPrefsStore.cached = null;
      await openX(tester, allowPhotoCard: false);
      expect(find.byKey(const ValueKey('x-mode')), findsNothing);
      expect(find.text('Show tweet photos'), findsOneWidget); // Tweet Box
      await tapKey(tester, 'tw-tight');
      await settleIo(tester);
      await closeX(tester);
      XEditPrefsStore.cached = null;
      final saved = (await tester.runAsync(XEditPrefsStore.load))!;
      expect(saved.preferredMode, XCardMode.photoCard);
      expect(saved.keepBar, isTrue);
      expect(saved.style.tightLines, !custom.tightLines);
      await openX(tester);
      expect(modeOf(tester), XCardMode.photoCard);
      await closeX(tester);
    });

    testWidgets('a tweet without photos (forced Tweet Box) keeps the saved mode preference', (tester) async {
      bigScreen(tester);
      await tester.runAsync(() => XEditPrefsStore.save(const XEditPrefs(preferredMode: XCardMode.photoCard)));
      XEditPrefsStore.cached = null;
      await openX(tester, photos: const []);
      await tapKey(tester, 'tw-boldname');
      await settleIo(tester);
      await closeX(tester);
      XEditPrefsStore.cached = null;
      expect((await tester.runAsync(XEditPrefsStore.load))!.preferredMode, XCardMode.photoCard);
    });

    testWidgets('"Reset defaults" restores factory defaults and persists the reset', (tester) async {
      bigScreen(tester);
      await tester.runAsync(() => XEditPrefsStore.save(const XEditPrefs(style: custom, dark: false, preferredMode: XCardMode.tweetBox, keepBar: true)));
      XEditPrefsStore.cached = null;
      await openX(tester);
      expect(modeOf(tester), XCardMode.tweetBox);
      expect(styleOf(tester).toJson(), custom.toJson());
      await tester.tap(find.byKey(const ValueKey('x-reset-defaults')));
      await settleIo(tester);
      expect(modeOf(tester), XCardMode.photoCard);
      expect(keepBarOf(tester), isFalse);
      expect(darkOf(tester), isTrue);
      await closeX(tester);
      XEditPrefsStore.cached = null;
      expect((await tester.runAsync(XEditPrefsStore.load))!.sameAs(XEditPrefs.defaults), isTrue);
      await openX(tester);
      expect(modeOf(tester), XCardMode.photoCard);
      await tester.tap(find.text('Tweet Box Overlay'));
      await tester.pump();
      expect(styleOf(tester).isDefault, isTrue);
      await closeX(tester);
    });
  });
}
