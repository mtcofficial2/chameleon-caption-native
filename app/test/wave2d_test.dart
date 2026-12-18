import 'dart:typed_data';
import 'dart:ui';

import 'package:chameleon_studio/src/wave2d.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('#11 speed presets', () {
    test('five natural-pitch presets, legacy 0.5x kept visible', () {
      expect(speedPresets, [0.75, 1.0, 1.25, 1.5, 2.0]);
      expect(speedPresetsFor(1.5), speedPresets);
      expect(speedPresetsFor(0.5).first, 0.5);
      expect(stretchedFrames(44100, 2.0), 22050);
      expect(stretchedFrames(44100, 0.75), 58800);
      expect(stretchedFrames(1000, 9), 500); // clamped to 2x
    });
  });

  group('#12 auto-duck', () {
    test('defaults off / medium, levels map to dB', () {
      expect(AutoDuck.of(null).enabled, isFalse);
      expect(AutoDuck.of(null).level, DuckLevel.medium);
      final d = AutoDuck.of({'autoDuck': true, 'duckDb': -18});
      expect(d.enabled, isTrue);
      expect(d.level, DuckLevel.strong);
      expect(d.duckGain, closeTo(0.1259, 1e-3));
      expect(AutoDuck.of({'duckDb': -7}).level, DuckLevel.medium);
      expect(AutoDuck.attackMs < AutoDuck.releaseMs, isTrue);
    });
  });

  group('#13 voiceover', () {
    test('alignment to the recording start and the clip speed', () {
      final v = Voiceover.of({'voiceoverPath': '/vo.wav', 'voiceoverStartMs': 3000, 'voiceoverDurationMs': 4000, 'voiceoverVolume': 5, 'originalVolume': 0.3});
      expect(v.hasTrack, isTrue);
      expect(v.volume, 2.0);
      expect(v.originalVolume, 0.3);
      expect(v.outputStartMs(1.5), 2000);
      expect(v.endTimelineMs(1.5), 9000);
      expect(v.coversTimeline(5000, 1.5), isTrue);
      expect(v.coversTimeline(9500, 1.5), isFalse);
      expect(v.toExport(2.0), {'path': '/vo.wav', 'startOutMs': 1500, 'durationMs': 4000, 'volume': 2.0, 'originalVolume': 0.3});
      expect(Voiceover.recorded('/a.wav', -5, 1200), {'voiceoverPath': '/a.wav', 'voiceoverStartMs': 0, 'voiceoverDurationMs': 1200});
      expect(Voiceover.cleared['voiceoverPath'], isNull);
      expect(Voiceover.cleared['voiceoverClips'], isEmpty);
    });
    test('clip list export keeps every take and the original-under gain', () {
      final a = VoiceoverClip.recorded('/a.wav', 0, 1000, id: 'a');
      final b = VoiceoverClip.recorded('/b.wav', 2000, 800, id: 'b', volume: 0.5);
      final track = VoiceoverTrack(clips: [a, b], originalVolume: 0.2);
      expect(track.coversTimeline(400, 1), isTrue);
      expect(track.coversTimeline(1500, 1), isFalse);
      final patch = track.toPatch();
      expect((patch['voiceoverClips'] as List), hasLength(2));
      expect(patch['voiceoverPath'], '/a.wav');
    });
    test('no path means no voiceover (older files)', () {
      final v = Voiceover.of({'voiceoverStartMs': 3000});
      expect(v.hasTrack, isFalse);
      expect(v.startMs, 0);
      expect(Voiceover.of(null).volume, 1.0);
    });
  });

  group('#14 cleanup', () {
    test('toggle + export args', () {
      expect(audioCleanupOf(null), isFalse);
      expect(audioCleanupOf({'audioCleanup': true}), isTrue);
      final plain = wave2dExportArgs({'video': <String, dynamic>{}}, 1);
      expect(plain['audioCleanup'], false);
      expect(plain['autoDuck'], false);
      expect(plain['duckDb'], -12);
      expect(plain.containsKey('voiceover'), isFalse);
      expect(plain.containsKey('waveform'), isFalse);
      expect(phaseDNeedsMix({'video': <String, dynamic>{}}), isFalse);
      final a = wave2dExportArgs({
        'video': {'audioCleanup': true, 'autoDuck': true, 'duckDb': -6, 'voiceoverPath': '/vo.wav', 'voiceoverStartMs': 1000, 'voiceoverDurationMs': 500},
        'waveform': {'enabled': true, 'style': 'mirror'},
      }, 2);
      expect(a['audioCleanup'], true);
      expect(a['duckDb'], -6);
      expect((a['voiceover'] as Map)['startOutMs'], 500);
      expect((a['waveform'] as Map)['style'], 'mirror');
      expect(phaseDNeedsMix({'video': {'audioCleanup': true}}), isTrue);
      expect(wave2dReelArgs({'waveform': {'enabled': true}}).containsKey('waveform'), isTrue);
      expect(wave2dReelArgs({}).isEmpty, isTrue);
    });
  });

  group('#15 waveform overlay', () {
    test('settings clamp + round trip', () {
      const d = WaveformSettings();
      expect(d.enabled, isFalse);
      final w = WaveformSettings.fromJson({'enabled': true, 'style': 'pill', 'color': '#FF0000', 'yPos': 5, 'height': 0.001});
      expect(w.style, WaveformStyle.pill);
      expect(w.color, '#ff0000');
      expect(w.yPos, 0.9);
      expect(w.height, 0.04);
      expect(WaveformSettings.fromJson(w.toJson()).toJson(), w.toJson());
      expect(WaveformSettings.fromJson({'style': 'x', 'color': 'red'}).style, WaveformStyle.bars);
      expect(w.copyWith(height: 0.12).height, 0.12);
      expect(w.argb, 0xFFFF0000);
    });
    test('layout: strip centred on yPos, bars inside the 84% span', () {
      const frame = Size(1080, 1920);
      const s = WaveformSettings(enabled: true, yPos: 0.5, height: 0.1);
      final strip = waveformStrip(frame, s);
      expect(strip.center.dy, closeTo(960, 1));
      expect(strip.height, closeTo(192, 1e-9));
      final levels = List<double>.filled(waveformBars, 1.0);
      final bars = waveformBarRects(frame, s, levels);
      expect(bars.length, waveformBars);
      expect(bars.first.left, greaterThanOrEqualTo(1080 * 0.08 - 1e-6));
      expect(bars.last.right, lessThanOrEqualTo(1080 * 0.92 + 1e-6));
      for (final b in bars) {
        expect(b.top, closeTo(strip.top, 1e-6)); // full bars reach the top of the strip
        expect(b.bottom, closeTo(strip.bottom, 1e-6));
      }
      final quiet = waveformBarRects(frame, s, List<double>.filled(waveformBars, 0));
      expect(quiet.first.height, closeTo(192 * waveformMinLevel, 1e-6));
      final mirror = waveformBarRects(frame, s.copyWith(style: WaveformStyle.mirror), [0.5]);
      expect(mirror.single.center.dy, closeTo(strip.center.dy, 1e-6));
      expect(waveformPill(frame, s), isNull);
      expect(waveformPill(frame, s.copyWith(style: WaveformStyle.pill))!.height, closeTo(strip.height, 1e-9));
      // strip never leaves the frame
      final low = waveformStrip(frame, const WaveformSettings(yPos: 0.9, height: 0.16));
      expect(low.bottom, lessThanOrEqualTo(1920 + 1e-9));
    });
    test('levels follow the envelope at the playhead; idle motion without one', () {
      final env = Float32List(3 * waveformBars);
      for (var i = 0; i < waveformBars; i++) {
        env[2 * waveformBars + i] = 0.8;
      }
      expect(levelsAt(env, 15, 0).every((v) => v == 0), isTrue);
      expect(levelsAt(env, 15, 140).first, closeTo(0.8, 1e-6));
      expect(levelsAt(env, 15, 99999).first, closeTo(0.8, 1e-6));
      final idle = levelsAt(null, 15, 1234);
      expect(idle.length, waveformBars);
      expect(idle.every((v) => v >= 0 && v <= 1), isTrue);
    });
  });
}
