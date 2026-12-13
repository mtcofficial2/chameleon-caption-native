import 'dart:typed_data';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/phase3.dart';
import 'package:chameleon_studio/src/ui/fonts.dart';
import 'package:chameleon_studio/src/wave2b.dart';
import 'package:flutter_test/flutter_test.dart';

class _PrefEngine extends UnavailableEngine {
  final prefs = <String, Object?>{};
  final registered = <(String, int)>[];
  @override
  void setPref(String key, Object? value) => prefs[key] = value;
  @override
  Object? getPref(String key) => prefs[key];
  @override
  bool registerFont(String token, int weight, Uint8List bytes) {
    registered.add((token, weight));
    return true;
  }
}

Uint8List fakeTtf() => Uint8List.fromList([0, 1, 0, 0, ...List.filled(60, 7)]);

void main() {
  group('#1 word-by-word highlight', () {
    test('interpolates by character length', () {
      final w = interpolateWords('Hi  everyone\nnow', 1000, 2300);
      expect(w, const [SubtitleWord('Hi', 1000, 1200), SubtitleWord('everyone', 1200, 2000), SubtitleWord('now', 2000, 2300)]);
      expect(interpolateWords('   ', 0, 100), isEmpty);
    });
    test('whisper words kept while they match the text, else interpolated', () {
      const real = SubtitleCue(0, 1000, 'Hello world', [SubtitleWord('Hello', 0, 300), SubtitleWord('world', 600, 1000)]);
      expect(wordsOf(real), real.words);
      const edited = SubtitleCue(0, 1000, 'Hello big world', [SubtitleWord('Hello', 0, 300), SubtitleWord('world', 600, 1000)]);
      expect(wordsOf(edited).map((w) => w.text), ['Hello', 'big', 'world']);
      expect(wordsOf(const SubtitleCue(0, 900, 'abc abc abc')).map((w) => w.endMs), [300, 600, 900]);
    });
    test('active word lookup holds through gaps', () {
      const ws = [SubtitleWord('a', 100, 200), SubtitleWord('b', 400, 500)];
      expect(activeWordIndex(ws, 50), -1);
      expect(activeWordIndex(ws, 150), 0);
      expect(activeWordIndex(ws, 300), 0);
      expect(activeWordIndex(ws, 450), 1);
      expect(activeWordIndex(ws, 9999), 1);
      expect(WordHighlight.fromId('pop'), WordHighlight.pop);
      expect(WordHighlight.fromId('x'), WordHighlight.off);
    });
    test('cue JSON round trip keeps words; old cues stay word-less', () {
      const c = SubtitleCue(0, 1000, 'Hi there', [SubtitleWord('Hi', 0, 400), SubtitleWord('there', 400, 1000)]);
      expect(SubtitleCue.fromJson(c.toJson()), c);
      expect(const SubtitleCue(0, 1, 'x').toJson().containsKey('words'), isFalse);
      expect(parseWhisperCues('[{"startMs":0,"endMs":900,"text":"Yo dude","words":[{"text":"Yo","startMs":0,"endMs":300},{"text":"dude","startMs":300,"endMs":900}]}]').single.words.length, 2);
    });
  });

  group('#2 ticker', () {
    test('settings serialization + defaults', () {
      const d = TickerSettings();
      expect(d.enabled, isFalse);
      expect(d.label, 'BREAKING');
      expect(d.bgColor, '#d92d20');
      final t = TickerSettings.fromJson({'enabled': true, 'items': 'Roads closed • Schools shut • ', 'speed': 'fast', 'bgColor': '#0750AD', 'textColor': 'bad'});
      expect(t.items, ['Roads closed', 'Schools shut']);
      expect(t.speed, 'fast');
      expect(t.bgColor, '#0750ad');
      expect(t.textColor, '#ffffff');
      expect(TickerSettings.fromJson(t.toJson()), t);
      expect(t.visible, isTrue);
      expect(t.copyWith(enabled: false).visible, isFalse);
      expect(tickerItemsText(parseTickerItems('A • B')), 'A • B');
    });
    test('scroll offset loops seamlessly', () {
      expect(tickerSpeedPx('normal', 1000), closeTo(140, 1e-9));
      expect(tickerSpeedPx('slow', 1000) < tickerSpeedPx('fast', 1000), isTrue);
      expect(tickerOffset(0, 140, 500), 0);
      expect(tickerOffset(2, 140, 500), closeTo(280, 1e-9));
      expect(tickerOffset(5, 140, 500), closeTo(200, 1e-9));
      expect(tickerOffset(3, 140, 0), 0);
      expect(tickerOffset(-1, 140, 500), closeTo(360, 1e-9));
    });
  });

  group('#3 lower thirds', () {
    test('slide progress in and out', () {
      const lt = LowerThird(id: 'a', startMs: 1000, endMs: 5000);
      expect(lowerThirdProgress(lt, 999), 0);
      expect(lowerThirdProgress(lt, 1000), 0);
      expect(lowerThirdProgress(lt, 1175), closeTo(0.875, 1e-9));
      expect(lowerThirdProgress(lt, 3000), 1);
      expect(lowerThirdProgress(lt, 4825), closeTo(0.875, 1e-9));
      expect(lowerThirdProgress(lt, 5000), 0);
      const short = LowerThird(id: 'b', startMs: 0, endMs: 400);
      expect(lowerThirdProgress(short, 200), 1);
    });
    test('CRUD keeps ids unique, order and minimum length', () {
      var l = addLowerThird(const [], 3000);
      l = addLowerThird(l, 1000);
      expect(l.map((x) => x.startMs), [1000, 3000]);
      expect(l.map((x) => x.id).toSet().length, 2);
      expect(l.first.endMs, 1000 + lowerThirdDefaultMs);
      final upd = updateLowerThird(l, l.first.copyWith(name: 'Jane', startMs: 8000, endMs: 8100, position: 'right'));
      expect(upd.last.name, 'Jane');
      expect(upd.last.endMs, 8500);
      expect(upd.last.right, isTrue);
      final rm = removeLowerThird(upd, upd.first.id);
      expect(rm.length, 1);
      expect(lowerThirdsOf({'lowerThirds': [for (final x in upd) x.toJson()]}), upd);
    });
    test('export args carry ticker, speakers and highlight', () {
      final a = wave2bExportArgs({
        'wordHighlight': 'color',
        'ticker': {'enabled': true, 'items': ['A']},
        'lowerThirds': [const LowerThird(id: 'x', startMs: 0, endMs: 900).toJson()],
      });
      expect(a['wordHighlight'], 'color');
      expect(a['wordHighlightColor'], defaultHighlightColor);
      expect((a['ticker'] as Map)['items'], ['A']);
      expect((a['lowerThirds'] as List).length, 1);
      expect(wave2bExportArgs({}).containsKey('ticker'), isFalse);
    });
  });

  group('#4 custom fonts', () {
    test('slug + unique token', () {
      expect(fontSlug('My Brand Font-Bold.TTF'), 'my-brand-font-bold');
      expect(fontSlug('***'), 'font');
      expect(customFontToken('Brand', const []), 'custom:brand');
      expect(customFontToken('Brand', const ['custom:brand', 'custom:brand-2']), 'custom:brand-3');
      expect(isCustomFontToken('custom:brand'), isTrue);
      expect(isCustomFontToken('custom:Brand X'), isFalse);
      expect(looksLikeFont(fakeTtf()), isTrue);
      expect(looksLikeFont('OTTO'.codeUnits + List.filled(10, 0)), isTrue);
      expect(looksLikeFont(Uint8List.fromList(List.filled(20, 1))), isFalse);
    });
    test('registry registers, persists, lists in picker and deletes', () async {
      final e = _PrefEngine();
      final reg = CustomFontRegistry(e, readBytes: (p) async => p.endsWith('gone.ttf') ? null : fakeTtf());
      expect(reg.add('Junk', '/x/junk.bin', Uint8List.fromList(List.filled(20, 1))), isNull);
      final f = reg.add('Brand Sans', '/fonts/a.ttf', fakeTtf())!;
      expect(f.token, 'custom:brand-sans');
      expect(e.registered, [('custom:brand-sans', 400), ('custom:brand-sans', 700)]);
      expect((e.prefs[CustomFontRegistry.prefKey] as List).length, 1);
      expect(customFonts.value.single.token, 'custom:brand-sans');
      expect(fontChoices().last.token, 'custom:brand-sans');
      expect(fontChoices().length, allFonts.length + 1);
      reg.add('Brand Sans', '/fonts/gone.ttf', fakeTtf());
      expect(reg.load().map((x) => x.token), ['custom:brand-sans', 'custom:brand-sans-2']);
      e.registered.clear();
      expect(await reg.registerAll(), 1); // the missing file is skipped (falls back to sans)
      expect(e.registered.first.$1, 'custom:brand-sans');
      reg.remove('custom:brand-sans');
      reg.remove('custom:brand-sans-2');
      expect(customFonts.value, isEmpty);
      expect(fontChoices().length, allFonts.length);
    });
  });

  group('#5 .srt export & find/replace', () {
    test('export -> parse round trip', () {
      const cues = [SubtitleCue(0, 1500, 'Hello Kampala'), SubtitleCue(61001, 3723456, 'Two\nlines')];
      final srt = toSrt(cues);
      expect(srt, contains('00:00:00,000 --> 00:00:01,500'));
      expect(srt, contains('00:01:01,001 --> 01:02:03,456'));
      expect(parseSrt(srt), cues);
      expect(srtFileName('Storm / Update!'), 'Storm-Update.srt');
      expect(srtFileName('!!!'), 'subtitles.srt');
    });
    test('bulk replace across cues updates text and words', () {
      const cues = [
        SubtitleCue(0, 1000, 'jon spoke to Jon', [SubtitleWord('jon', 0, 200), SubtitleWord('spoke', 200, 500), SubtitleWord('to', 500, 600), SubtitleWord('Jon', 600, 1000)]),
        SubtitleCue(1000, 2000, 'nothing here'),
        SubtitleCue(2000, 3000, 'JON again'),
      ];
      final r = findReplaceCues(cues, 'jon', 'John', caseInsensitive: true);
      expect(r.matches, 3);
      expect(r.cuesChanged, 2);
      expect(r.summary, 'Replaced 3 matches across 2 cues');
      expect(r.cues[0].text, 'John spoke to John');
      expect(r.cues[0].words.map((w) => w.text), ['John', 'spoke', 'to', 'John']);
      expect(r.cues[0].words.last.startMs, 600);
      expect(r.cues[1], cues[1]);
      expect(r.cues[2].text, 'John again');
      final cs = findReplaceCues(cues, 'jon', 'John');
      expect(cs.matches, 1);
      final multi = findReplaceCues(cues, 'spoke to', 'met');
      expect(multi.cues[0].words.map((w) => w.text), ['jon', 'met', 'Jon']);
      expect(multi.cues[0].words.first.startMs, 0);
      expect(multi.cues[0].words.last.endMs, 1000);
      expect(findReplaceCues(cues, '', 'x').matches, 0);
      expect(findReplaceCues(cues, 'zzz', 'x').summary, 'No matches found');
      expect(findReplaceCues(const [SubtitleCue(0, 1, r'a$b')], r'$', r'$1').cues.single.text, r'a$1b');
    });
  });
}
