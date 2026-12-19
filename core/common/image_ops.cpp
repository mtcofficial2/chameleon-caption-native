#include "common/image_ops.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <unordered_map>

namespace cc {
namespace {

struct Hsl {
  double h = 0, s = 0, l = 0;
};

Hsl rgbToHsl(int r8, int g8, int b8) {
  const double r = r8 / 255.0, g = g8 / 255.0, b = b8 / 255.0;
  const double mx = std::max(r, std::max(g, b)), mn = std::min(r, std::min(g, b));
  Hsl o;
  o.l = (mx + mn) / 2.0;
  if (mx == mn) return o;
  const double d = mx - mn;
  o.s = o.l > 0.5 ? d / (2.0 - mx - mn) : d / (mx + mn);
  if (mx == r) o.h = (g - b) / d + (g < b ? 6.0 : 0.0);
  else if (mx == g) o.h = (b - r) / d + 2.0;
  else o.h = (r - g) / d + 4.0;
  o.h /= 6.0;
  return o;
}

void hslToRgb(double h, double s, double l, int& r, int& g, int& b) {
  auto hue = [](double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
    return p;
  };
  if (s <= 0) {
    r = g = b = static_cast<int>(std::lround(l * 255.0));
    return;
  }
  const double q = l < 0.5 ? l * (1.0 + s) : l + s - l * s;
  const double p = 2.0 * l - q;
  r = static_cast<int>(std::lround(hue(p, q, h + 1.0 / 3.0) * 255.0));
  g = static_cast<int>(std::lround(hue(p, q, h) * 255.0));
  b = static_cast<int>(std::lround(hue(p, q, h - 1.0 / 3.0) * 255.0));
}

std::string hexOf(int r, int g, int b) {
  char buf[8];
  std::snprintf(buf, sizeof(buf), "#%02x%02x%02x", std::clamp(r, 0, 255), std::clamp(g, 0, 255), std::clamp(b, 0, 255));
  return buf;
}

struct Bin {
  double w = 0, r = 0, g = 0, b = 0;
};

}  // namespace

bool cropRgba(const uint8_t* src, int srcW, int srcH, int x, int y, int w, int h, uint8_t* dst) {
  if (!src || !dst || srcW <= 0 || srcH <= 0 || w <= 0 || h <= 0) return false;
  if (x < 0 || y < 0 || x + w > srcW || y + h > srcH) return false;
  for (int row = 0; row < h; ++row) {
    const uint8_t* s = src + (static_cast<size_t>(y + row) * srcW + x) * 4;
    uint8_t* d = dst + static_cast<size_t>(row) * w * 4;
    std::copy(s, s + static_cast<size_t>(w) * 4, d);
  }
  return true;
}

std::vector<std::string> extractPalette(const uint8_t* rgba, int width, int height, int count) {
  std::vector<std::string> out;
  if (!rgba || width <= 0 || height <= 0 || count <= 0) return out;
  const int step = std::max(1, static_cast<int>(std::floor(std::sqrt(width * height / 6000.0))));
  std::unordered_map<int, Bin> bins;
  for (int y = 0; y < height; y += step) {
    for (int x = 0; x < width; x += step) {
      const uint8_t* p = rgba + (static_cast<size_t>(y) * width + x) * 4;
      if (p[3] < 128) continue;
      const Hsl hsl = rgbToHsl(p[0], p[1], p[2]);
      if (hsl.s < 0.22 || hsl.l < 0.12 || hsl.l > 0.9) continue;
      const int hb = static_cast<int>(hsl.h * 24.0) % 24;
      const int lb = hsl.l < 0.38 ? 0 : (hsl.l < 0.62 ? 1 : 2);
      Bin& b = bins[hb * 3 + lb];
      const double w = 0.4 + hsl.s;
      b.w += w;
      b.r += p[0] * w;
      b.g += p[1] * w;
      b.b += p[2] * w;
    }
  }
  std::vector<std::pair<int, Bin>> ranked(bins.begin(), bins.end());
  std::sort(ranked.begin(), ranked.end(), [](const auto& a, const auto& b) { return a.second.w > b.second.w; });
  std::vector<Hsl> picked;
  for (const auto& e : ranked) {
    const Bin& b = e.second;
    if (b.w <= 0) continue;
    const Hsl hsl = rgbToHsl(static_cast<int>(std::lround(b.r / b.w)), static_cast<int>(std::lround(b.g / b.w)),
                             static_cast<int>(std::lround(b.b / b.w)));
    const bool dup = std::any_of(picked.begin(), picked.end(), [&](const Hsl& p) {
      const double dh = std::abs(p.h - hsl.h);
      const double hueD = std::min(dh, 1.0 - dh) * 360.0;
      return hueD < 22.0 && std::abs(p.l - hsl.l) < 0.25;
    });
    if (dup) continue;
    picked.push_back(hsl);
    int r = 0, g = 0, bl = 0;
    hslToRgb(hsl.h, std::clamp(hsl.s, 0.45, 0.9), std::clamp(hsl.l, 0.28, 0.58), r, g, bl);
    out.push_back(hexOf(r, g, bl));
    if (static_cast<int>(out.size()) >= count) break;
  }
  return out;
}

}  // namespace cc
