import 'dart:convert';
import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'engine/bindings.dart';
import 'engine/engine.dart';

/// Auto-colour picker: extracts up to [count] clean, harmonious dominant colours from RGBA pixels.
/// Washed-out greys and near-black / near-white pixels are skipped; similar hues are merged;
/// every swatch is nudged to a saturation / lightness that reads well as an accent or badge strip.
List<String> extractPalette(Uint8List rgba, int width, int height, {int count = 5}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) return const [];
  try {
    final b = CoreBindings(openCoreLibrary());
    final src = malloc<Uint8>(rgba.length);
    try {
      src.asTypedList(rgba.length).setAll(0, rgba);
      final json = b.extractPaletteJson(src, width, height, count);
      if (json != nullptr) {
        final s = json.toDartString();
        b.stringFree(json);
        return (jsonDecode(s) as List).cast<String>();
      }
    } finally {
      malloc.free(src);
    }
  } on Object {
    // Host tests without the native library keep the Dart sampler.
  }
  // 1) histogram of quantised HSL (12 hue bins x 3 lightness bands), weighted by saturation
  final bins = <int, _Bin>{};
  final step = math.max(1, (math.sqrt(width * height / 6000)).floor());
  for (var y = 0; y < height; y += step) {
    for (var x = 0; x < width; x += step) {
      final i = (y * width + x) * 4;
      if (rgba[i + 3] < 128) continue;
      final hsl = _rgbToHsl(rgba[i], rgba[i + 1], rgba[i + 2]);
      final s = hsl[1], l = hsl[2];
      if (s < 0.22 || l < 0.12 || l > 0.9) continue; // muddy grey, black, white
      final hb = (hsl[0] * 24).floor() % 24;
      final lb = l < 0.38 ? 0 : (l < 0.62 ? 1 : 2);
      final key = hb * 3 + lb;
      final b = bins.putIfAbsent(key, _Bin.new);
      final w = 0.4 + s;
      b.w += w;
      b.r += rgba[i] * w;
      b.g += rgba[i + 1] * w;
      b.b += rgba[i + 2] * w;
    }
  }
  final ranked = bins.values.toList()..sort((a, b) => b.w.compareTo(a.w));
  final picked = <List<double>>[];
  for (final b in ranked) {
    final hsl = _rgbToHsl((b.r / b.w).round(), (b.g / b.w).round(), (b.b / b.w).round());
    // keep swatches distinct: skip hues within 22 degrees of an existing pick with similar lightness
    final dup = picked.any((p) {
      final dh = (p[0] - hsl[0]).abs();
      final hueD = math.min(dh, 1 - dh) * 360;
      return hueD < 22 && (p[2] - hsl[2]).abs() < 0.25;
    });
    if (dup) continue;
    picked.add(hsl);
    if (picked.length >= count) break;
  }
  return [
    for (final p in picked) _hex(_hslToRgb(p[0], p[1].clamp(0.45, 0.9).toDouble(), p[2].clamp(0.28, 0.58).toDouble())),
  ];
}

class _Bin {
  double w = 0, r = 0, g = 0, b = 0;
}

List<double> _rgbToHsl(int r8, int g8, int b8) {
  final r = r8 / 255, g = g8 / 255, b = b8 / 255;
  final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
  final l = (mx + mn) / 2;
  if (mx == mn) return [0, 0, l];
  final d = mx - mn;
  final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
  double h;
  if (mx == r) {
    h = (g - b) / d + (g < b ? 6 : 0);
  } else if (mx == g) {
    h = (b - r) / d + 2;
  } else {
    h = (r - g) / d + 4;
  }
  return [h / 6, s, l];
}

List<int> _hslToRgb(double h, double s, double l) {
  double hue(double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1 / 6) return p + (q - p) * 6 * t;
    if (t < 1 / 2) return q;
    if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
    return p;
  }

  final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  final p = 2 * l - q;
  return [(hue(p, q, h + 1 / 3) * 255).round(), (hue(p, q, h) * 255).round(), (hue(p, q, h - 1 / 3) * 255).round()];
}

String _hex(List<int> c) => '#${c.map((v) => v.clamp(0, 255).toRadixString(16).padLeft(2, '0')).join()}';
