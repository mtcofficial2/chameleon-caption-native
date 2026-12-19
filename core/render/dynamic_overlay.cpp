#include "render/dynamic_overlay.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "layout/shaper.hpp"
#include "render/bitmap.hpp"

namespace cc {
namespace {

void putPx(uint8_t* dst, int w, int h, int x, int y, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
  if (x < 0 || y < 0 || x >= w || y >= h) return;
  uint8_t* p = dst + (static_cast<size_t>(y) * w + x) * 4;
  const int ia = 255 - a;
  p[0] = static_cast<uint8_t>((r * a + p[0] * ia) / 255);
  p[1] = static_cast<uint8_t>((g * a + p[1] * ia) / 255);
  p[2] = static_cast<uint8_t>((b * a + p[2] * ia) / 255);
  p[3] = static_cast<uint8_t>(a + p[3] * ia / 255);
}

void fillRect(uint8_t* dst, int w, int h, int x0, int y0, int x1, int y1, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
  x0 = std::max(0, x0);
  y0 = std::max(0, y0);
  x1 = std::min(w, x1);
  y1 = std::min(h, y1);
  for (int y = y0; y < y1; ++y)
    for (int x = x0; x < x1; ++x) putPx(dst, w, h, x, y, r, g, b, a);
}

void fillRound(uint8_t* dst, int w, int h, float l, float t, float r, float b, float rad, uint8_t cr, uint8_t cg, uint8_t cb,
               uint8_t ca) {
  const int x0 = static_cast<int>(std::floor(l)), y0 = static_cast<int>(std::floor(t));
  const int x1 = static_cast<int>(std::ceil(r)), y1 = static_cast<int>(std::ceil(b));
  rad = std::max(0.5f, rad);
  for (int y = y0; y < y1; ++y) {
    for (int x = x0; x < x1; ++x) {
      const float px = x + 0.5f, py = y + 0.5f;
      float dx = 0, dy = 0;
      if (px < l + rad) dx = l + rad - px;
      else if (px > r - rad) dx = px - (r - rad);
      if (py < t + rad) dy = t + rad - py;
      else if (py > b - rad) dy = py - (b - rad);
      if (dx * dx + dy * dy <= rad * rad + 0.5f) putPx(dst, w, h, x, y, cr, cg, cb, ca);
    }
  }
}

void blitGlyph(uint8_t* dst, int dw, int dh, const GlyphMask& m, int x, int y, uint8_t r, uint8_t g, uint8_t b) {
  for (int row = 0; row < m.h; ++row) {
    for (int col = 0; col < m.w; ++col) {
      const uint8_t a = m.coverage[static_cast<size_t>(row) * m.w + col];
      if (a) putPx(dst, dw, dh, x + col, y + row, r, g, b, a);
    }
  }
}

double measureText(const std::string& text, float size) {
  auto run = defaultShaper().shape(text, "sans", 700, size, 0);
  return run.width;
}

void drawText(uint8_t* dst, int dw, int dh, const std::string& text, float x, float baseline, float size, uint8_t r,
              uint8_t g, uint8_t b) {
  auto& sh = defaultShaper();
  auto run = sh.shape(text, "sans", 700, size, 0);
  float pen = x;
  for (size_t i = 0; i < run.codepoints.size(); ++i) {
    auto mask = sh.rasterize(run.codepoints[i], "sans", 700, size);
    if (mask) blitGlyph(dst, dw, dh, *mask, static_cast<int>(std::lround(pen + mask->left)),
                        static_cast<int>(std::lround(baseline + mask->top)), r, g, b);
    pen += i < run.advances.size() ? run.advances[i] : size * 0.5f;
  }
}

}  // namespace

double tickerSpeedPx(const std::string& speed, int w) {
  const double k = speed == "slow" ? 0.08 : speed == "fast" ? 0.22 : 0.14;
  return w * k;
}

double tickerOffset(double seconds, double speedPx, double loopPx) {
  if (loopPx <= 0) return 0;
  double o = std::fmod(seconds * speedPx, loopPx);
  if (o < 0) o += loopPx;
  return o;
}

double tickerLoopPx(double textWidthPx, int barH) { return textWidthPx + barH * kTickerGap; }

void tickerUv(double offsetPx, double loopPx, int viewW, float& u0, float& u1) {
  if (loopPx <= 1 || viewW <= 0) {
    u0 = 0;
    u1 = 1;
    return;
  }
  u0 = static_cast<float>(offsetPx / loopPx);
  u1 = static_cast<float>((offsetPx + viewW) / loopPx);
}

int waveformStripH(double heightFrac, int frameH) { return std::max(8, static_cast<int>(frameH * heightFrac)); }

int waveformStripTop(double yPos, double heightFrac, int frameH) {
  const int sh = waveformStripH(heightFrac, frameH);
  return std::clamp(static_cast<int>(frameH * yPos - sh / 2.0), 0, std::max(0, frameH - sh));
}

std::vector<WaveRect> waveformBars(const float* levels, int bands, int frame, int w, int stripH, const std::string& style) {
  std::vector<WaveRect> out;
  if (bands <= 0 || w <= 0 || stripH <= 0) return out;
  const float span = static_cast<float>(w * kWaveSpan);
  const float x0 = (w - span) / 2.f;
  const float slot = span / bands;
  const float bw = slot * 0.62f;
  const int base = (levels && frame >= 0) ? frame * bands : -1;
  out.resize(static_cast<size_t>(bands));
  for (int i = 0; i < bands; ++i) {
    const float v = std::max(kWaveMinLevel, (base >= 0 ? levels[base + i] : 0.f));
    const float left = x0 + i * slot + (slot - bw) / 2.f;
    WaveRect r;
    r.l = left;
    r.r = left + bw;
    if (style == "mirror" || style == "pill") {
      const float hh = style == "pill" ? v * stripH * 0.35f : v * stripH / 2.f;
      r.t = stripH / 2.f - hh;
      r.b = stripH / 2.f + hh;
    } else {
      r.t = stripH * (1.f - v);
      r.b = static_cast<float>(stripH);
    }
    out[static_cast<size_t>(i)] = r;
  }
  return out;
}

void rasterWaveform(const float* levels, int bands, int frame, int w, int stripH, const std::string& style, uint32_t argb,
                    uint8_t* dst) {
  if (!dst || w <= 0 || stripH <= 0) return;
  std::fill(dst, dst + static_cast<size_t>(w) * stripH * 4, 0);
  const uint8_t cr = static_cast<uint8_t>((argb >> 16) & 255);
  const uint8_t cg = static_cast<uint8_t>((argb >> 8) & 255);
  const uint8_t cb = static_cast<uint8_t>(argb & 255);
  const uint8_t ca = static_cast<uint8_t>((argb >> 24) & 255);
  if (style == "pill") {
    const float span = static_cast<float>(w * kWaveSpan);
    const float x0 = (w - span) / 2.f;
    const float slot = span / std::max(1, bands);
    fillRound(dst, w, stripH, x0 - slot, 0, x0 + span + slot, static_cast<float>(stripH), stripH / 2.f, 0, 0, 0, 115);
  }
  for (const auto& r : waveformBars(levels, bands, frame, w, stripH, style)) {
    fillRound(dst, w, stripH, r.l, r.t, r.r, r.b, (r.r - r.l) / 2.f, cr, cg, cb, ca ? ca : 255);
  }
}

int tickerBarH(int frameH) { return std::max(8, static_cast<int>(frameH * kTickerH)); }

int tickerLoopWidth(const std::string& text, int barH) {
  const float fs = barH * 0.5f;
  const double textW = text.empty() ? 0.0 : measureText(text, fs);
  return std::max(2, static_cast<int>(std::ceil(tickerLoopPx(textW, barH))));
}

void rasterTickerLoop(const std::string& text, int barH, uint32_t bg, uint32_t fg, uint8_t* dst, int dstW,
                      double* loopPxOut) {
  if (!dst || dstW <= 0 || barH <= 0) return;
  const uint8_t br = static_cast<uint8_t>((bg >> 16) & 255), bgc = static_cast<uint8_t>((bg >> 8) & 255),
                bb = static_cast<uint8_t>(bg & 255);
  const uint8_t fr = static_cast<uint8_t>((fg >> 16) & 255), fgc = static_cast<uint8_t>((fg >> 8) & 255),
                fb = static_cast<uint8_t>(fg & 255);
  for (int i = 0; i < dstW * barH; ++i) {
    dst[i * 4] = br;
    dst[i * 4 + 1] = bgc;
    dst[i * 4 + 2] = bb;
    dst[i * 4 + 3] = 255;
  }
  const float fs = barH * 0.5f;
  const double textW = text.empty() ? 0.0 : measureText(text, fs);
  const double loop = tickerLoopPx(textW, barH);
  if (loopPxOut) *loopPxOut = loop;
  if (!text.empty() && loop > 1) {
    const float baseline = barH / 2.f + fs * 0.35f;
    // One copy at x=0 plus a second copy so REPEAT wrap stays seamless at the loop join.
    drawText(dst, dstW, barH, text, 0.f, baseline, fs, fr, fgc, fb);
    drawText(dst, dstW, barH, text, static_cast<float>(loop), baseline, fs, fr, fgc, fb);
  }
}

int tickerLabelWidth(const std::string& label, int barH) {
  if (label.empty() || barH <= 0) return 0;
  const float lfs = barH * 0.5f * 0.92f;
  return std::max(1, static_cast<int>(std::ceil(measureText(label, lfs) + barH * 0.9 + barH * 0.25)));
}

void rasterTickerLabel(const std::string& label, int barH, uint32_t bg, uint32_t fg, uint8_t* dst, int dstW) {
  if (!dst || dstW <= 0 || barH <= 0 || label.empty()) return;
  const uint8_t br = static_cast<uint8_t>((bg >> 16) & 255), bgc = static_cast<uint8_t>((bg >> 8) & 255),
                bb = static_cast<uint8_t>(bg & 255);
  const uint8_t fr = static_cast<uint8_t>((fg >> 16) & 255), fgc = static_cast<uint8_t>((fg >> 8) & 255),
                fb = static_cast<uint8_t>(fg & 255);
  for (int i = 0; i < dstW * barH; ++i) {
    dst[i * 4] = br;
    dst[i * 4 + 1] = bgc;
    dst[i * 4 + 2] = bb;
    dst[i * 4 + 3] = 255;
  }
  const float lfs = barH * 0.5f * 0.92f;
  const float lw = static_cast<float>(measureText(label, lfs) + barH * 0.9);
  fillRect(dst, dstW, barH, 0, 0, static_cast<int>(lw), barH, fr, fgc, fb, 255);
  drawText(dst, dstW, barH, label, barH * 0.45f, barH / 2.f + lfs * 0.35f, lfs, br, bgc, bb);
}

void rasterTickerStrip(const std::string& text, const std::string& label, int w, int barH, uint32_t bg, uint32_t fg,
                       uint8_t* dst, double* loopPxOut) {
  rasterTickerLoop(text, barH, bg, fg, dst, w, loopPxOut);
  if (!label.empty()) {
    const int lw = std::min(w, tickerLabelWidth(label, barH));
    std::vector<uint8_t> badge(static_cast<size_t>(lw) * barH * 4);
    rasterTickerLabel(label, barH, bg, fg, badge.data(), lw);
    for (int y = 0; y < barH; ++y)
      std::memcpy(dst + static_cast<size_t>(y) * w * 4, badge.data() + static_cast<size_t>(y) * lw * 4,
                  static_cast<size_t>(lw) * 4);
  }
}

void subtitleDirtyRect(int w, int h, double subY, double subSize, int* x, int* y, int* dw, int* dh) {
  const int band = std::max(24, static_cast<int>(h * 0.18 * std::max(0.5, subSize)));
  const int top = std::clamp(static_cast<int>((h - band) * subY), 0, std::max(0, h - band));
  if (x) *x = 0;
  if (y) *y = top;
  if (dw) *dw = w;
  if (dh) *dh = std::min(band, h - top);
}

}  // namespace cc
