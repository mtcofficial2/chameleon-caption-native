import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/phase2.dart';
import 'package:chameleon_studio/src/post_importer.dart';
import 'package:chameleon_studio/src/x_quote.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const blogHtml = '''<!doctype html><html><head><meta charset="utf-8">
<title>Kampala floods: council opens new channels | Daily Monitor</title>
<meta property="og:title" content="Kampala floods: council opens three new drainage channels &amp; more">
<meta property="og:site_name" content="Daily Monitor">
<meta property="og:image" content="/uploads/floods.jpg">
<meta property="og:description" content="The city council says the works finish in May.">
<meta name="author" content="Jane Doe">
</head><body><h1>Ignored H1</h1></body></html>''';

const jsonLdHtml = '''<html><head><title>Fallback &#8211; TechCrunch</title>
<script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"WebSite","name":"TechCrunch"},
{"@type":"NewsArticle","headline":"Startup raises &#x24;20M for solar mini-grids","author":{"@type":"Person","name":"Ada Lovelace"},
"publisher":{"@type":"Organization","name":"TechCrunch"},"image":["https://img.tc.com/a.jpg"]}]}</script></head><body></body></html>''';

void main() {
  group('shared text', () {
    test('extracts the first URL and keeps the prepended title', () {
      final s = parseSharedText('Breaking: Storm closes highway https://example.com/post?id=1.');
      expect(s.url, 'https://example.com/post?id=1');
      expect(s.sharedTitle, 'Breaking: Storm closes highway');
      expect(parseSharedText('https://bbc.com/news/1').sharedTitle, '');
      expect(parseSharedText('no link here').url, isNull);
      expect(parseSharedText('www.monitor.co.ug/news').url, 'https://www.monitor.co.ug/news');
      expect(parseSharedText('Check out this post: Great read https://medium.com/@a/b').sharedTitle, 'Great read');
    });
    test('clean domains strip www / m / amp', () {
      expect(cleanDomain('https://www.bbc.com/news'), 'bbc.com');
      expect(cleanDomain('https://m.monitor.co.ug/x'), 'monitor.co.ug');
      expect(cleanDomain('https://amp.techcrunch.com/x'), 'techcrunch.com');
      expect(cleanDomain('https://jane.substack.com/p/x'), 'jane.substack.com');
    });
    test('share routing sends links to the import sheet', () {
      expect(routeShared({'type': 'link', 'text': 'https://x.com/a'}, hasOpenProject: false), ShareRoute.link);
      expect(routeShared({'type': 'link', 'text': '  '}, hasOpenProject: true), ShareRoute.ignore);
      expect(routeShared({'type': 'image', 'path': '/a.png'}, hasOpenProject: false), ShareRoute.photoPost);
    });
  });

  group('html parsing', () {
    test('OpenGraph blog: title, site, author, relative image, excerpt, entities', () {
      final md = parsePostHtml(blogHtml, finalUrl: 'https://www.monitor.co.ug/news/floods-123');
      expect(md.title, 'Kampala floods: council opens three new drainage channels & more');
      expect(md.siteName, 'Daily Monitor');
      expect(md.author, 'Jane Doe');
      expect(md.imageUrl, 'https://www.monitor.co.ug/uploads/floods.jpg');
      expect(md.excerpt, startsWith('The city council'));
      expect(md.sourceDomain, 'monitor.co.ug');
      expect(md.creditLine(), 'Source: Daily Monitor • Jane Doe');
      expect(md.creditLine(prefix: 'Via', withAuthor: false), 'Via: Daily Monitor');
    });
    test('JSON-LD NewsArticle in @graph', () {
      final md = parsePostHtml(jsonLdHtml, finalUrl: 'https://techcrunch.com/2026/12/13/solar/');
      expect(md.title, r'Startup raises $20M for solar mini-grids');
      expect(md.siteName, 'TechCrunch');
      expect(md.author, 'Ada Lovelace');
      expect(md.imageUrl, 'https://img.tc.com/a.jpg');
    });
    test('BlogPosting + Twitter card + title suffix stripping + no image', () {
      const html = '''<html><head><title>My trip to Jinja &mdash; Wanderlust Blog</title>
<meta name="twitter:site" content="@wanderlust"><script type="application/ld+json">{"@type":"BlogPosting","author":"https://x.com/u"}</script></head></html>''';
      final md = parsePostHtml(html, finalUrl: 'https://wanderlust.blog/jinja');
      expect(md.title, 'My trip to Jinja');
      expect(md.siteName, 'wanderlust');
      expect(md.author, '');
      expect(md.imageUrl, isNull);
      final tw = parsePostHtml('<meta name="twitter:title" content="Tweet&#39;s title"><meta name="twitter:image" content="//cdn.x.com/i.png">', finalUrl: 'https://site.com/a');
      expect(tw.title, "Tweet's title");
      expect(tw.imageUrl, 'https://cdn.x.com/i.png');
      expect(tw.creditLine(), 'Source: site.com');
    });
    test('entity decoding', () {
      expect(decodeEntities('A &amp; B &quot;q&quot; it&#39;s &#x2019; &mdash; &hellip;'), "A & B \"q\" it's ’ — …");
      expect(decodeEntities('&unknown; &#0;'), '&unknown; &#0;');
    });
    test('prefix switching and credit formatting', () {
      expect(switchCreditPrefix('Source: BBC News', 'Credit'), 'Credit: BBC News');
      expect(switchCreditPrefix('BBC', 'Via'), 'Via: BBC');
      expect(creditPrefixOf('via: Reddit'), 'Via');
      expect(creditPrefixOf('Reddit'), 'Source');
      expect(formatCredit('BBC News', author: 'BBC News'), 'Source: BBC News');
      expect(formatCredit('Medium', author: 'https://medium.com/@x'), 'Source: Medium');
      expect(formatCredit('Substack', author: 'A Very Long Author Name That Goes On And On Forever'), 'Source: Substack');
      expect(formatCredit('Medium', author: 'Sam Lee', prefix: 'From'), 'From: Medium • Sam Lee');
      expect(creditJson(text: 'Via: X', prefix: 'Bogus')['prefix'], 'Source');
    });
  });

  group('network import (mock client)', () {
    test('follows redirects, decodes latin-1 and parses', () async {
      final c = MockClient((r) async {
        if (r.url.path == '/short') return http.Response('', 301, headers: {'location': 'https://www.example.com/post'});
        return http.Response.bytes(latin1.encode('<title>Caf\u00e9 opens | Example</title><meta property="og:site_name" content="Example News">'), 200, headers: {'content-type': 'text/html; charset=iso-8859-1'});
      });
      final md = await importPost('Shared title https://ex.co/short', client: c);
      expect(md.error, isNull);
      expect(md.title, 'Caf\u00e9 opens');
      expect(md.creditLine(), 'Source: Example News');
      expect(md.sourceUrl, 'https://ex.co/short');
    });
    test('403 still gives domain credit + shared title', () async {
      final c = MockClient((r) async => http.Response('blocked', 403));
      final md = await importPost('Big story today https://www.techcrunch.com/a', client: c);
      expect(md.title, 'Big story today');
      expect(md.creditLine(), 'Source: techcrunch.com');
      expect(md.error, contains('403'));
    });
    test('offline still gives domain credit', () async {
      final c = MockClient((r) async => throw const SocketException('offline'));
      final md = await importPost('https://bbc.com/news/1', client: c);
      expect(md.creditLine(), 'Source: bbc.com');
      expect(md.error, isNotNull);
    });
    test('oEmbed (YouTube) fills title, provider and thumbnail', () async {
      final c = MockClient((r) async {
        if (r.url.host == 'www.youtube.com' && r.url.path == '/oembed') {
          return http.Response(jsonEncode({'title': 'Live: Budget speech', 'provider_name': 'YouTube', 'author_name': 'NTV Uganda', 'thumbnail_url': 'https://i.ytimg.com/vi/a/hq.jpg'}), 200);
        }
        return http.Response('<html></html>', 429);
      });
      final md = await importPost('https://youtu.be/abc', client: c);
      expect(md.title, 'Live: Budget speech');
      expect(md.creditLine(), 'Source: YouTube • NTV Uganda');
      expect(md.imageUrl, 'https://i.ytimg.com/vi/a/hq.jpg');
    });
    test('image download validates bytes and never throws', () async {
      final dir = Directory.systemTemp.createTempSync('pi');
      final png = [0x89, 0x50, 0x4E, 0x47, ...List.filled(100, 0)];
      final ok = await downloadImage('https://a/i.png', '${dir.path}/a.png', client: MockClient((r) async => http.Response.bytes(png, 200)));
      expect(ok, isNotNull);
      final bad = await downloadImage('https://a/i.png', '${dir.path}/b.png', client: MockClient((r) async => http.Response('<html>', 200)));
      expect(bad, isNull);
      final err = await downloadImage('https://a/i.png', '${dir.path}/c.png', client: MockClient((r) async => throw const SocketException('x')));
      expect(err, isNull);
    });
  });

  group('bold tweet style', () {
    test('defaults are the v2.0 look and json round-trips', () {
      const d = TweetStyle();
      expect(d.isDefault, isTrue);
      expect(d.theme, isNull);
      expect(TweetStyle.fromJson(null).isDefault, isTrue);
      expect(TweetStyle.fromJson({'weight': 'nope', 'textScale': 9}).textScale, TweetStyle.maxScale);
      final b = TweetStyle.bold;
      expect(b.weight, TweetWeight.heavy);
      expect(b.theme, TweetTheme.boldBlack);
      expect(b.accentStripe, isTrue);
      expect(b.borderWidth, greaterThan(0));
      expect(TweetStyle.fromJson(b.toJson()).toJson(), b.toJson());
      expect(b.copyWith(borderWidth: 20).borderWidth, TweetStyle.maxBorder);
      expect(b.copyWith(theme: null).theme, isNull);
    });
    test('painter: default identical to dark/light, bold is bigger + heavier', () {
      final post = XPost(id: '1', name: 'Chameleon', handle: 'chameleon', text: 'Breaking: the bridge opens next week, officials say.', verified: true);
      final plain = XQuoteCardPainter(post, dark: true);
      expect(plain.theme, TweetTheme.dark);
      expect(XQuoteCardPainter(post, dark: false).theme, TweetTheme.classic);
      final bold = XQuoteCardPainter(post, style: TweetStyle.bold);
      expect(bold.bodyWeight.value, greaterThanOrEqualTo(800));
      expect(bold.height, greaterThan(plain.height));
      expect(XQuoteCardPainter(post, style: const TweetStyle(theme: TweetTheme.breakingRed)).ink.computeLuminance(), greaterThan(0.9));
    });
  });

  group('real core: credit field', () {
    final lib = Platform.environment['CHAMELEON_CORE_LIB'];
    test('credit round-trips through the C++ validator and old docs have none', () {
      final e = ChameleonEngine.open();
      final s = e.newDocument(DesignKind.photoGraphic);
      expect(s.document.containsKey('credit'), isFalse);
      expect(s.set('/credit', creditJson(text: 'Source: Daily Monitor', url: 'https://monitor.co.ug/a')), isTrue);
      expect(s.document['credit']['text'], 'Source: Daily Monitor');
      expect(s.document['credit']['show'], isTrue);
      expect((s.layout()['blocks'] as List).any((b) => b['role'] == 'credit'), isFalse);
      s.set('/credit/url', 'javascript:x');
      expect(s.document['credit']['url'], '');
      s.dispose();
    }, skip: lib == null ? 'CHAMELEON_CORE_LIB not set' : false);
  });
}
