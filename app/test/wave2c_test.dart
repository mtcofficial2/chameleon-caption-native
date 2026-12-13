import 'dart:convert';

import 'package:chameleon_studio/src/wave2c.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('#6 blur fill', () {
    test('defaults off, only behind a contained clip, radius clamped', () {
      expect(BlurFill.of(null).enabled, isFalse);
      final b = BlurFill.of({'blurBg': true, 'blurRadius': 4});
      expect(b.radius, 1.0);
      expect(b.activeFor('contain'), isTrue);
      expect(b.activeFor('cover'), isFalse);
      expect(BlurFill.of({'blurBg': true, 'blurRadius': 0.2}).sigma(1000), closeTo((0.015 + 0.012) * 500, 1e-9));
      expect(BlurFill.of({'blurBg': true, 'blurRadius': 0.9}).sigma(1000), greaterThan(BlurFill.of({'blurBg': true, 'blurRadius': 0.2}).sigma(1000)));
    });
  });

  group('#7 colour grade', () {
    test('identity matrix for Normal', () {
      final m = const ColorGrade().matrix();
      expect(m, [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0].map((e) => closeTo(e.toDouble(), 1e-9)).toList());
      expect(const ColorGrade().isIdentity, isTrue);
    });
    test('matrix equals the brightness -> contrast -> saturation -> warmth chain (C++ gradePixel)', () {
      const g = ColorGrade(brightness: 0.1, contrast: 1.3, saturation: 0.7, warmth: 0.25);
      List<double> chain(double r, double gg, double b) {
        var x = [r, gg, b].map((c) => (c + 0.1 - 0.5) * 1.3 + 0.5).toList();
        final l = 0.2126 * x[0] + 0.7152 * x[1] + 0.0722 * x[2];
        x = x.map((c) => l + (c - l) * 0.7).toList();
        x[0] += 0.25 * gradeWarmthShift;
        x[2] -= 0.25 * gradeWarmthShift;
        return x.map((c) => c.clamp(0.0, 1.0)).toList();
      }
      for (final px in [
        [0.2, 0.4, 0.6],
        [0.9, 0.1, 0.5],
        [0.5, 0.5, 0.5],
      ]) {
        final a = g.apply(px[0], px[1], px[2]), b = chain(px[0], px[1], px[2]);
        for (var i = 0; i < 3; i++) {
          expect(a[i], closeTo(b[i], 1e-9));
        }
      }
      expect(g.matrix()[4].abs(), greaterThan(1)); // offsets are in 0..255 for ColorFilter.matrix
    });
    test('presets and clamping mirror readGrade', () {
      final bw = ColorGrade.fromPreset(GradePreset.bw);
      final o = bw.apply(0.2, 0.6, 0.9);
      expect(o[0], closeTo(o[1], 1e-9));
      expect(o[1], closeTo(o[2], 1e-9));
      final c = ColorGrade.fromJson({'preset': 'warm', 'brightness': 3, 'contrast': 0, 'saturation': -2, 'warmth': 9, 'vignette': 7});
      expect([c.preset, c.brightness, c.contrast, c.saturation, c.warmth, c.vignette], ['warm', 0.5, 0.5, 0.0, 0.5, 1.0]);
      expect(ColorGrade.fromJson({'preset': 'cinematic'}).toJson(), ColorGrade.fromPreset(GradePreset.cinematic).toJson());
      expect(ColorGrade.fromJson({'preset': 'nope'}).preset, 'none');
      expect(GradePreset.values.map((p) => p.label), ['Normal', 'Crisp', 'Cinematic', 'B&W', 'Warm']);
    });
    test('vignette: centre untouched, corners darkest', () {
      const g = ColorGrade(vignette: 1);
      expect(g.vignetteAt(0.5, 0.5), 0);
      expect(g.vignetteAt(0, 0), closeTo(0.85, 1e-9));
      expect(g.vignetteAt(0.8, 0.5), lessThan(g.vignetteAt(1, 1)));
      expect(const ColorGrade(vignette: 0.5).colorIsIdentity, isTrue);
    });
  });

  group('#8 Ken Burns', () {
    test('zoom in / out endpoints and eased midpoint', () {
      expect(kenBurnsAt(MotionStyle.zoomIn, 0).$1, closeTo(1.0, 1e-9));
      expect(kenBurnsAt(MotionStyle.zoomIn, 1).$1, closeTo(1.14, 1e-9));
      expect(kenBurnsAt(MotionStyle.zoomIn, 0.5).$1, closeTo(1.07, 1e-9));
      expect(kenBurnsAt(MotionStyle.zoomOut, 0).$1, closeTo(1.14, 1e-9));
      expect(kenBurnsAt(MotionStyle.zoomOut, 1).$1, closeTo(1.0, 1e-9));
      expect(kenBurnsAt(MotionStyle.still, 0.3), (1.0, 0.0, 0.0));
      expect(kenBurnsAt(MotionStyle.zoomIn, 0.1).$1 - 1, lessThan(0.014)); // eased start
    });
    test('pans travel across and never reveal an edge', () {
      expect(kenBurnsAt(MotionStyle.panLeft, 0).$2, closeTo(0.06, 1e-9));
      expect(kenBurnsAt(MotionStyle.panLeft, 1).$2, closeTo(-0.06, 1e-9));
      expect(kenBurnsAt(MotionStyle.panRight, 1).$2, closeTo(0.06, 1e-9));
      for (final s in MotionStyle.values) {
        for (var i = 0; i <= 20; i++) {
          expect(kenBurnsCovers(s, i / 20), isTrue, reason: s.id);
        }
      }
    });
    test('motion settings validate durations', () {
      expect(MotionSettings.fromJson({'style': 'panRight', 'durationSec': 15}).frames, 450);
      expect(MotionSettings.fromJson({'style': 'x', 'durationSec': 7}).toJson(), {'style': 'zoomInOut', 'durationSec': 7});
      expect(MotionSettings.fromJson({'style': 'x', 'durationSec': 2}).toJson(), {'style': 'zoomInOut', 'durationSec': 8});
      expect(motionDurations, [5, 8, 12, 15, 30, 60]);
    });
  });

  group('#9 transitions & freeze frames', () {
    test('dip to black and crossfade weights', () {
      expect(dipFactor(0, 3000, 400, first: true, last: false), 1);
      expect(dipFactor(2900, 3000, 400, first: true, last: false), closeTo(0.5, 1e-9));
      expect(dipFactor(3000, 3000, 400, first: true, last: false), 0);
      expect(dipFactor(100, 3000, 400, first: false, last: true), closeTo(0.5, 1e-9));
      expect(dipFactor(3000, 3000, 400, first: false, last: true), 1);
      expect(crossfadePrev(0, 400, first: false), 1);
      expect(crossfadePrev(200, 400, first: false), closeTo(0.5, 1e-9));
      expect(crossfadePrev(500, 400, first: false), 0);
      expect(crossfadePrev(0, 400, first: true), 0);
      expect(clampTransitionMs(50), 200);
      expect(clampTransitionMs(5000), 800);
      expect(clampTransitionMs(null), 400);
      expect(ClipTransition.fromId('dipToBlack'), ClipTransition.dipToBlack);
    });
    test('freeze CRUD, sorting and clamping', () {
      var l = addFreezeAt(const [], 4000, id: 'b');
      l = addFreezeAt(l, 1000, durationMs: 99999, callout: 'LOOK CLOSELY', id: 'a');
      expect(l.map((f) => f.id), ['a', 'b']);
      expect(l.first.durationMs, freezeMsMax);
      l = addFreezeAt(l, 1050, id: 'c'); // replaces the one within 100 ms
      expect(l.map((f) => f.id), ['c', 'b']);
      l = updateFreeze(l, l.first.copyWith(durationMs: 10, callout: 'HERE'));
      expect(l.first.durationMs, freezeMsMin);
      expect(l.first.callout, 'HERE');
      l = removeFreeze(l, 'c');
      expect(l.single.id, 'b');
      final parsed = freezeFramesOf({
        'freezeFrames': [
          {'id': 'z', 'atMs': 9000.4, 'callout': 'x' * 80},
          {'atMs': 10},
          {'bad': true},
        ]
      });
      expect(parsed.map((f) => f.atMs), [10, 9000]);
      expect(parsed.last.callout.length, maxCallout);
      expect(parsed.last.durationMs, freezeMsDefault);
    });
    test('timeline math with freezes held', () {
      final l = [const FreezeFrame(id: 'a', atMs: 2000, durationMs: 2500), const FreezeFrame(id: 'b', atMs: 6000, durationMs: 1000)];
      expect(totalFreezeMs(l), 3500);
      expect(outputMsWithFreezes(l, 10000, 1), 13500);
      expect(outputMsWithFreezes(l, 10000, 2), 8500);
      expect(timelineAtOutput(l, 1000, 1), (1000.0, null));
      final (t, f) = timelineAtOutput(l, 3000, 1);
      expect(t, 2000);
      expect(f?.id, 'a');
      expect(timelineAtOutput(l, 5000, 1).$1, 2500);
      expect(timelineAtOutput(l, 8600, 1).$2?.id, 'b');
      expect(timelineAtOutput(l, 13500, 1).$1, 10000);
    });
  });

  group('#10 privacy boxes', () {
    test('clamping keeps boxes inside the frame', () {
      final b = PrivacyBox.clamped(id: 'a', x: 0.95, y: -1, w: 0.01, h: 2, strength: 5);
      expect([b.x, b.y, b.w, b.h, b.strength], [0.95, 0.0, 0.05, 0.9, 1.0]);
      final m = b.moved(0.5, 0.5);
      expect(m.x + m.w, lessThanOrEqualTo(1.0 + 1e-9));
      expect(m.y + m.h, lessThanOrEqualTo(1.0 + 1e-9));
      final r = PrivacyBox.clamped(id: 'r', x: 0.5, y: 0.5, w: 0.2, h: 0.2).resized(1, 1);
      expect(r.x, 0.5);
      expect(r.w, 0.5);
      expect(PrivacyBox.clamped(id: 's').resized(-1, -1).w, privacyMin);
    });
    test('CRUD and JSON round trip', () {
      var l = addPrivacyBox(const [], PrivacyStyle.blur, id: 'a');
      l = addPrivacyBox(l, PrivacyStyle.pixelate, id: 'b');
      expect(l.map((b) => b.style), [PrivacyStyle.blur, PrivacyStyle.pixelate]);
      l = replacePrivacyBox(l, l.first.copyWith(style: PrivacyStyle.pixelate, strength: 0.1));
      expect(l.first.style, PrivacyStyle.pixelate);
      expect(l.first.strength, 0.2);
      final doc = jsonDecode(jsonEncode({'privacyBoxes': [for (final b in l) b.toJson()]})) as Map<String, dynamic>;
      expect(privacyBoxesOf(doc).map((b) => b.toJson()), l.map((b) => b.toJson()));
      l = removePrivacyBox(l, 'a');
      expect(l.single.id, 'b');
      var many = <PrivacyBox>[];
      for (var i = 0; i < 12; i++) {
        many = addPrivacyBox(many, PrivacyStyle.blur, id: 'p$i');
      }
      expect(many.length, maxPrivacyBoxes);
      expect(PrivacyBox.clamped(id: 'x', strength: 1).cellPx(1080, 1920), 65);
      expect(PrivacyBox.clamped(id: 'x', strength: 0.2).blurPx(100, 100), 2);
    });
  });

  test('export args carry Phase C settings only when set', () {
    final plain = wave2cExportArgs({'video': <String, dynamic>{}});
    expect(plain.containsKey('grade'), isFalse);
    expect(plain.containsKey('privacyBoxes'), isFalse);
    expect(plain['transition'], 'none');
    expect(plain['blurBg'], false);
    final a = wave2cExportArgs({
      'grade': {'preset': 'bw'},
      'privacyBoxes': [
        {'id': 'a', 'style': 'pixelate'}
      ],
      'video': {
        'blurBg': true,
        'transition': 'crossfade',
        'transitionMs': 600,
        'freezeFrames': [
          {'id': 'f', 'atMs': 1000}
        ]
      },
    });
    expect((a['grade'] as Map)['saturation'], 0.0);
    expect((a['privacyBoxes'] as List).length, 1);
    expect(a['transitionMs'], 600);
    expect((a['freezeFrames'] as List).length, 1);
  });
}
