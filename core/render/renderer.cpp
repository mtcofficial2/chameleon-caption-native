#include "render/renderer.hpp"
#include <algorithm>
#include <cmath>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_WINDOWS_UTF8
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#include "stb_image.h"
#include "render/social_glyphs.hpp"
#include <cctype>
#include <cstdlib>
#include <vector>

namespace cc {
uint64_t overlayCacheKey(const Json& doc, const std::string& today, float scale) {
  Json k = doc;
  k.erase("updatedAt"); k.erase("name");
  // trim, timing, audio, segments and subtitles never re-rasterize the overlay
  if (k.contains("video")) for (auto f : {"trimStart", "trimEnd", "sourceDuration", "cardAnimation", "playbackSpeed", "clipVolume", "audioFadeInSec", "audioFadeOutSec",
                                          "bgAudioPath", "bgAudioName", "bgAudioVolume", "segments", "subtitlesEnabled", "subtitles", "subtitleStyle", "subtitleSize", "subtitleY"}) k["video"].erase(f);
  if (k["canvas"]["background"]["type"] == "image") k["canvas"]["background"].erase("assetId");
  return fnv1a(k.dump() + "|" + std::to_string(registeredFontCount()) + "|" + resolvedDate(doc.value("video", Json()), today) + "|" + std::to_string(scale));
}

void Renderer::setAsset(const std::string& id, const std::string& path) {
  std::lock_guard<std::mutex> l(m_);
  assetPaths_[id] = path;
  if (id.rfind("__", 0) != 0) overlay_.reset();  // a logo / quote file arrived: re-rasterize (video frames never do)
  for (auto it = assetCache_.begin(); it != assetCache_.end();) it = it->first.rfind(id + "@", 0) == 0 ? assetCache_.erase(it) : std::next(it);
}

std::shared_ptr<const Image> Renderer::loadAsset(const std::string& id, int maxW, int maxH) {
  std::string key = id + "@" + std::to_string(maxW) + "x" + std::to_string(maxH);
  if (auto it = assetCache_.find(key); it != assetCache_.end()) return it->second;
  auto p = assetPaths_.find(id);
  if (p == assetPaths_.end()) return nullptr;
  int w, h, n;
  unsigned char* data = stbi_load(p->second.c_str(), &w, &h, &n, 4);
  if (!data) return nullptr;
  // Downsample to a proxy no larger than the target (2x box steps keep memory low).
  auto img = std::make_shared<Image>();
  int step = 1;
  while (w / (step * 2) >= maxW && h / (step * 2) >= maxH) step *= 2;
  img->w = w / step; img->h = h / step;
  img->px.resize(static_cast<size_t>(img->w) * img->h * 4);
  for (int y = 0; y < img->h; ++y)
    for (int x = 0; x < img->w; ++x) {
      unsigned acc[4] = {0, 0, 0, 0};
      for (int j = 0; j < step; ++j) for (int i = 0; i < step; ++i) {
        const unsigned char* s = data + (static_cast<size_t>(y * step + j) * w + (x * step + i)) * 4;
        for (int k = 0; k < 4; ++k) acc[k] += s[k];
      }
      uint8_t* d = img->px.data() + (static_cast<size_t>(y) * img->w + x) * 4;
      unsigned a = acc[3] / (step * step);
      for (int k = 0; k < 3; ++k) d[k] = static_cast<uint8_t>(acc[k] / (step * step) * a / 255);
      d[3] = static_cast<uint8_t>(a);
    }
  stbi_image_free(data);
  if (assetCache_.size() >= 4) assetCache_.erase(assetCache_.begin());  // small bounded cache
  assetCache_[key] = img;
  return img;
}


// High-quality scaled blit of a premultiplied image: out(x, y) <- img((x - ox) / sx, (y - oy) / sy), "over" blended.
// Area-averaging (box) where it shrinks, bilinear where it enlarges; streamed row by row so a 4K photo costs
// one float row of memory. Pixels whose centre falls outside the image are left untouched (same as the old nearest blit).
namespace {
struct AxisTaps { int lo = 0, hi = -1; std::vector<int> start, count; std::vector<float> w; int maxTaps = 1; };
AxisTaps axisTaps(int src, int dstLen, float o, float sc) {
  AxisTaps t; t.start.assign(dstLen, 0); t.count.assign(dstLen, 0);
  std::vector<std::vector<float>> rows(dstLen);
  for (int d = 0; d < dstLen; ++d) {
    double c = (d + 0.5 - o) / sc;  // source position of the pixel centre
    if (c < 0 || c >= src) continue;
    std::vector<float>& ws = rows[d];
    int s0, s1;
    if (sc < 1) {  // shrinking: exact overlap of [a, b)
      double a = std::max<double>(0.0, (d - o) / sc), b = std::min<double>(src, (d + 1 - o) / sc);
      s0 = static_cast<int>(std::floor(a)); s1 = std::max(s0, std::min(src - 1, static_cast<int>(std::ceil(b)) - 1));
      for (int q = s0; q <= s1; ++q) ws.push_back(static_cast<float>(std::max(0.0, std::min<double>(b, q + 1) - std::max<double>(a, q))));
    } else {  // enlarging: tent
      double cc = c - 0.5;
      s0 = std::clamp(static_cast<int>(std::floor(cc)), 0, src - 1); s1 = std::min(src - 1, s0 + 1);
      float fr = static_cast<float>(std::clamp(cc - s0, 0.0, 1.0));
      ws.push_back(s1 == s0 ? 1.f : 1 - fr); if (s1 != s0) ws.push_back(fr);
    }
    float sum = 0; for (float x : ws) sum += x;
    if (sum <= 0) { ws.clear(); continue; }
    for (float& x : ws) x /= sum;
    t.start[d] = s0; t.count[d] = static_cast<int>(ws.size()); t.maxTaps = std::max(t.maxTaps, t.count[d]);
    if (t.hi < t.lo) t.lo = d;
    t.hi = d;
  }
  t.w.assign(static_cast<size_t>(dstLen) * t.maxTaps, 0.f);
  for (int d = 0; d < dstLen; ++d) for (int k = 0; k < t.count[d]; ++k) t.w[static_cast<size_t>(d) * t.maxTaps + k] = rows[d][k];
  return t;
}
}  // namespace

void blitResampled(Bitmap& out, const Image& img, float ox, float oy, float sx, float sy) {
  if (img.w <= 0 || img.h <= 0 || out.w <= 0 || out.h <= 0 || sx <= 0 || sy <= 0) return;
  AxisTaps tx = axisTaps(img.w, out.w, ox, sx), ty = axisTaps(img.h, out.h, oy, sy);
  if (tx.hi < tx.lo || ty.hi < ty.lo) return;
  std::vector<float> vrow(static_cast<size_t>(img.w) * 4);
  for (int y = ty.lo; y <= ty.hi; ++y) {
    int n = ty.count[y]; if (n == 0) continue;
    std::fill(vrow.begin(), vrow.end(), 0.f);
    for (int k = 0; k < n; ++k) {
      float wk = ty.w[static_cast<size_t>(y) * ty.maxTaps + k];
      const uint8_t* sr = img.px.data() + static_cast<size_t>(ty.start[y] + k) * img.w * 4;
      for (int i = 0; i < img.w * 4; ++i) vrow[i] += sr[i] * wk;
    }
    uint8_t* row = out.row(y);
    for (int x = tx.lo; x <= tx.hi; ++x) {
      int m = tx.count[x]; if (m == 0) continue;
      float acc[4] = {0, 0, 0, 0};
      for (int k = 0; k < m; ++k) {
        float wk = tx.w[static_cast<size_t>(x) * tx.maxTaps + k];
        const float* sp = vrow.data() + static_cast<size_t>(tx.start[x] + k) * 4;
        for (int c = 0; c < 4; ++c) acc[c] += sp[c] * wk;
      }
      float ia = 1.f - std::clamp(acc[3], 0.f, 255.f) / 255.f;
      for (int c = 0; c < 4; ++c) row[x * 4 + c] = static_cast<uint8_t>(std::clamp(acc[c] + row[x * 4 + c] * ia + 0.5f, 0.f, 255.f));
    }
  }
}

void Renderer::drawBackground(const Json& doc, Bitmap& out) {
  const Json& bg = doc["canvas"]["background"];
  std::string type = bg["type"];
  if (type == "transparent") return;
  if (type == "video") {  // live playback: the platform player draws the clip underneath this overlay
    auto live = assetPaths_.find("__video_frame");
    if (live != assetPaths_.end() && live->second == "live") return;
  }
  if (type == "solid") { fillRect(out, 0, 0, static_cast<float>(out.w), static_cast<float>(out.h), parseColor(bg["color"])); return; }
  fillRect(out, 0, 0, static_cast<float>(out.w), static_cast<float>(out.h), parseColor(bg["fallback"]));
  std::string assetId = type == "image" && bg["assetId"].is_string() ? bg["assetId"].get<std::string>() : type == "video" ? std::string("__video_frame") : std::string();
  if (!assetId.empty()) {
    auto img = loadAsset(assetId, out.w, out.h);
    if (img && img->w > 0) {
      bool cover = bg["fit"] == "cover";
      float s = cover ? std::max(out.w / float(img->w), out.h / float(img->h)) : std::min(out.w / float(img->w), out.h / float(img->h));
      float dw = img->w * s, dh = img->h * s;
      float ox = (out.w - dw) * bg["focus"]["x"].get<float>(), oy = (out.h - dh) * bg["focus"]["y"].get<float>();
      blitResampled(out, *img, ox, oy, s, s);
    }
  }
  if (type == "image" && bg.value("scrim", false)) verticalGradient(out, out.h * 0.45f, static_cast<float>(out.h), {0, 0, 0, 0}, {0, 0, 0, 0.55f});
}

static float luma(RGBA c) { return 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b; }

// Editorial tag pill: solid rounded pill, uppercase tracked Figtree 800, ink picked for contrast.
static void drawPill(Bitmap& b, TextShaper& sh, const BlockLayout& bl, float s) {
  if (!bl.hasPill) return;
  RGBA fill = parseColor(bl.pillColor);
  float x = (bl.x + bl.pillX) * s, y = (bl.y + bl.pillY) * s, w = bl.pillW * s, h = bl.pillH * s;
  fillRoundRect(b, x, y, w, h, h / 2, fill);
  RGBA ink = luma(fill) > 0.6f ? RGBA{0.07f, 0.07f, 0.08f, 1} : RGBA{1, 1, 1, 1};
  float size = bl.pillFont * s;
  auto run = sh.shape(bl.pillText, "figtree", 800, size, bl.pillTracking);
  float tw = run.width - bl.pillTracking * size;
  float px = x + (w - tw) / 2, base = y + h / 2 + size * 0.35f;
  for (size_t i = 0; i < run.codepoints.size(); ++i) {
    auto m = sh.rasterize(run.codepoints[i], "figtree", 800, size);
    if (m->w > 0 && px + m->left + m->w <= x + w + 1) blendMask(b, static_cast<int>(std::lround(px)) + m->left, static_cast<int>(std::lround(base)) - m->top, m->w, m->h, m->coverage.data(), ink);
    px += run.advances[i];
  }
}

static void drawText(Bitmap& b, TextShaper& sh, const BlockLayout& bl, float s) {
  RGBA ink = parseColor(bl.color);
  drawPill(b, sh, bl, s);
  const RGBA hl = parseColor(bl.hlColor);
  const bool marker = bl.hlStyle != "text";
  const RGBA hlInk = marker ? (luma(hl) > 0.55f ? RGBA{0.07f, 0.07f, 0.07f, 1} : RGBA{1, 1, 1, 1}) : hl;
  float size = bl.fontSize * s;
  float baseline = (bl.y + bl.padTop) * s + sh.ascent(bl.family, bl.weight, size) * 0.92f;
  for (auto& ln : bl.lines) {
    auto run = sh.shape(ln.text, bl.family, bl.weight, size, bl.tracking);
    float left = (bl.x + bl.padX) * s, avail = (bl.w - 2 * bl.padX) * s;
    float x = bl.align == "center" ? left + (avail - run.width) / 2 : bl.align == "right" ? left + avail - run.width : left;
    const bool marked = !ln.hl.empty() && ln.hl.size() == run.codepoints.size();
    if (marked && marker) {  // rounded marker rectangles behind each highlighted span (spaces at the span edges trimmed)
      std::vector<float> xs(run.codepoints.size() + 1, x);
      for (size_t i = 0; i < run.codepoints.size(); ++i) xs[i + 1] = xs[i] + run.advances[i];
      const float padH = size * 0.12f, top = baseline - size * 0.8f, hh = size * 1.0f;
      for (size_t i = 0; i < run.codepoints.size();) {
        if (!ln.hl[i]) { ++i; continue; }
        size_t j = i;
        while (j < run.codepoints.size() && ln.hl[j]) ++j;
        size_t a = i, e = j;
        while (a < e && run.codepoints[a] == ' ') ++a;
        while (e > a && run.codepoints[e - 1] == ' ') --e;
        if (e > a) fillRoundRect(b, xs[a] - padH, top, xs[e] - xs[a] - bl.tracking * size + 2 * padH, hh, size * 0.14f, hl);
        i = j;
      }
    }
    for (size_t i = 0; i < run.codepoints.size(); ++i) {
      auto m = sh.rasterize(run.codepoints[i], bl.family, bl.weight, size);
      RGBA c = marked && ln.hl[i] ? hlInk : ink;
      if (m->w > 0) blendMask(b, static_cast<int>(std::lround(x)) + m->left, static_cast<int>(std::lround(baseline)) - m->top, m->w, m->h, m->coverage.data(), c);
      x += run.advances[i];
    }
    baseline += bl.lineHeight * s;
  }
}

// Corner watermark: crisp, subtle semi-transparent Figtree 700 with a faint shadow for legibility.
static void drawWatermark(Bitmap& b, const Json& doc, TextShaper& sh, float scale) {
  Layout dims = computeLayout(doc, sh);
  WatermarkBox wb = watermarkBox(doc, dims.frameW, dims.frameH, sh);
  if (wb.w <= 0) return;
  float size = wb.size * scale;
  auto run = sh.shape(wb.text, "figtree", 700, size, 0.04f);
  float base = (wb.y + wb.h / 2) * scale + size * 0.35f;
  auto pass = [&](float ox, float oy, RGBA c) {
    float px = wb.x * scale;
    for (size_t i = 0; i < run.codepoints.size(); ++i) {
      auto m = sh.rasterize(run.codepoints[i], "figtree", 700, size);
      if (m->w > 0) blendMask(b, static_cast<int>(std::lround(px + ox)) + m->left, static_cast<int>(std::lround(base + oy)) - m->top, m->w, m->h, m->coverage.data(), c);
      px += run.advances[i];
    }
  };
  float d = std::max(1.f, size * 0.06f);
  pass(0, d, {0, 0, 0, wb.opacity * 0.45f});
  pass(0, 0, {1, 1, 1, wb.opacity});
}

// Separable resampling weights for one axis: area-averaging (box) when shrinking, bilinear when enlarging.
// Keeps small screenshot text crisp at 1080p without stretching or ringing.
namespace {
struct Taps { std::vector<int> start, count; std::vector<float> w; int maxTaps = 0; };
Taps resampleTaps(int src, int dst) {
  Taps t; t.start.resize(dst); t.count.resize(dst);
  const double f = static_cast<double>(src) / dst;
  std::vector<std::vector<float>> rows(dst);
  for (int d = 0; d < dst; ++d) {
    std::vector<float>& ws = rows[d];
    int s0, s1;
    if (f >= 1) {  // box: exact fractional overlap of [d*f, (d+1)*f)
      double a = d * f, b = (d + 1) * f;
      s0 = static_cast<int>(std::floor(a)); s1 = std::min(src - 1, static_cast<int>(std::ceil(b)) - 1);
      for (int s = s0; s <= s1; ++s) ws.push_back(static_cast<float>(std::min<double>(b, s + 1) - std::max<double>(a, s)));
    } else {  // tent
      double c = (d + 0.5) * f - 0.5;
      s0 = std::clamp(static_cast<int>(std::floor(c)), 0, src - 1); s1 = std::min(src - 1, s0 + 1);
      float fr = static_cast<float>(std::clamp(c - s0, 0.0, 1.0));
      ws.push_back(s1 == s0 ? 1.f : 1 - fr); if (s1 != s0) ws.push_back(fr);
    }
    float sum = 0; for (float x : ws) sum += x;
    for (float& x : ws) x /= sum > 0 ? sum : 1;
    t.start[d] = s0; t.count[d] = static_cast<int>(ws.size()); t.maxTaps = std::max(t.maxTaps, t.count[d]);
  }
  t.w.assign(static_cast<size_t>(dst) * t.maxTaps, 0.f);
  for (int d = 0; d < dst; ++d) for (int k = 0; k < t.count[d]; ++k) t.w[static_cast<size_t>(d) * t.maxTaps + k] = rows[d][k];
  return t;
}
}  // namespace

// The quote screenshot: aspect-fit into (x, y, w, h) device px (pixel-snapped), high-quality resampled,
// clipped to anti-aliased rounded corners, with a 1px hairline border so dark screenshots read as an intentional insert.
void drawQuoteImage(Bitmap& b, const Image& img, float x, float y, float w, float h, float radius, RGBA hairline, float stroke) {
  if (img.w <= 0 || img.h <= 0 || w < 2 || h < 2) return;
  // contain: never crop, never stretch (layout already matches the aspect; this guards stale aspects)
  float s = std::min(w / img.w, h / img.h);
  int dw = std::max(1, static_cast<int>(std::lround(img.w * s))), dh = std::max(1, static_cast<int>(std::lround(img.h * s)));
  int dx = static_cast<int>(std::lround(x + (w - dw) / 2)), dy = static_cast<int>(std::lround(y + (h - dh) / 2));
  Taps tx = resampleTaps(img.w, dw), ty = resampleTaps(img.h, dh);
  std::vector<float> mid(static_cast<size_t>(img.h) * dw * 4);  // horizontal pass
  for (int sy = 0; sy < img.h; ++sy) {
    const uint8_t* sr = img.px.data() + static_cast<size_t>(sy) * img.w * 4;
    float* mr = mid.data() + static_cast<size_t>(sy) * dw * 4;
    for (int i = 0; i < dw; ++i) {
      float acc[4] = {0, 0, 0, 0};
      const float* wt = tx.w.data() + static_cast<size_t>(i) * tx.maxTaps;
      for (int k = 0; k < tx.count[i]; ++k) { const uint8_t* p = sr + (tx.start[i] + k) * 4; for (int c = 0; c < 4; ++c) acc[c] += p[c] * wt[k]; }
      for (int c = 0; c < 4; ++c) mr[i * 4 + c] = acc[c];
    }
  }
  const float r = std::max(0.f, std::min({radius, dw / 2.f, dh / 2.f}));
  const float hx = dw / 2.f, hy = dh / 2.f;
  auto cov = [](float d) { return std::clamp(0.5f - d, 0.f, 1.f); };
  for (int j = 0; j < dh; ++j) {
    int py = dy + j;
    if (py < 0 || py >= b.h) continue;
    uint8_t* row = b.row(py);
    const float* wt = ty.w.data() + static_cast<size_t>(j) * ty.maxTaps;
    for (int i = 0; i < dw; ++i) {
      int px = dx + i;
      if (px < 0 || px >= b.w) continue;
      float c4[4] = {0, 0, 0, 0};
      for (int k = 0; k < ty.count[j]; ++k) { const float* m = mid.data() + (static_cast<size_t>(ty.start[j] + k) * dw + i) * 4; for (int c = 0; c < 4; ++c) c4[c] += m[c] * wt[k]; }
      // signed distance to the rounded rect (negative inside)
      float qx = std::abs(i + 0.5f - hx) - (hx - r), qy = std::abs(j + 0.5f - hy) - (hy - r);
      float d = std::sqrt(std::max(qx, 0.f) * std::max(qx, 0.f) + std::max(qy, 0.f) * std::max(qy, 0.f)) + std::min(std::max(qx, qy), 0.f) - r;
      float inside = cov(d);
      if (inside <= 0) continue;
      float ring = std::clamp(inside - cov(d + stroke), 0.f, 1.f) * hairline.a;  // inner hairline
      float a = std::clamp(c4[3], 0.f, 255.f) / 255.f;
      uint8_t* dpx = row + px * 4;
      float src[4];
      for (int c = 0; c < 3; ++c) {
        float ink = (c == 0 ? hairline.r : c == 1 ? hairline.g : hairline.b) * 255.f;
        src[c] = std::clamp(c4[c], 0.f, 255.f) * (1 - ring) + ink * ring;  // premultiplied
      }
      float sa = a * (1 - ring) + ring;
      for (int c = 0; c < 3; ++c) dpx[c] = static_cast<uint8_t>(std::clamp(std::lround(src[c] * inside + dpx[c] * (1 - sa * inside)), 0L, 255L));
      dpx[3] = static_cast<uint8_t>(std::clamp(std::lround(sa * inside * 255.f + dpx[3] * (1 - sa * inside)), 0L, 255L));
    }
  }
}

// Faithful port of src/lib/video/chrome.ts + settings.ts chromeLayout + icons.ts drawSocialBadge.
// layer 0 = "base" (shade + footer bug, under the caption), layer 1 = "header" (frame, brand, date, over the caption).
static void drawChrome(Bitmap& b, const Json& doc, const std::string& today, TextShaper& sh, const Image* logo, int layer) {
  const Json& v = doc["video"];
  const float W = static_cast<float>(b.w), H = static_cast<float>(b.h);
  const bool minimal = v["frame"] == "minimal";
  const RGBA white{1, 1, 1, 1}, accent{7 / 255.f, 80 / 255.f, 173 / 255.f, 1}, cream{247 / 255.f, 244 / 255.f, 238 / 255.f, 1};
  // chromeLayout()
  const float margin = std::round(W * (minimal ? 0.046f : 0.04f));
  const float chipH = std::round(W * 0.042f);
  struct Box { float x, y, w, h; };
  Box brandB = minimal ? Box{margin, margin, std::round(W * 0.4f), chipH} : Box{margin, margin + std::round(W * 0.012f), std::round(W * 0.48f), std::round(W * 0.11f)};
  float dateW = std::round(W * (minimal ? 0.3f : 0.155f));
  Box dateB = minimal ? Box{W - margin - dateW, margin, dateW, chipH} : Box{W - margin - dateW, margin + std::round(W * 0.02f), dateW, std::round(W * 0.2f)};
  float fInset = minimal ? std::round(margin * 0.55f) : margin;
  Box frameB{fInset, fInset, minimal ? W - std::round(margin * 1.1f) : W - margin * 2, minimal ? H - std::round(margin * 1.1f) : H - margin * 2};
  float fRadius = std::round(W * (minimal ? 0.02f : 0.028f)), fGap = std::round(W * (minimal ? 0.11f : 0.2f));
  float fStroke = minimal ? std::max(1.5f, W * 0.0018f) : std::round(W * 6 / 1080);
  float gradTop = std::round(H * (minimal ? 0.58f : 0.66f));
  float bugRight = margin, bugBottom = std::round(margin * (minimal ? 0.72f : 0.9f)), bugH = minimal ? chipH : std::round(W * 0.052f);

  auto measure = [&](const std::string& t, float size, int weight) { return sh.shape(t, "figtree", weight, size, 0).width; };
  // Canvas-style text: align 0 left / 1 center / 2 right, textBaseline "middle" at cy; optional soft shadow.
  auto text = [&](const std::string& t, float x, float cy, float size, int weight, RGBA ink, int align, float shadowA) {
    auto run = sh.shape(t, "figtree", weight, size, 0);
    float x0 = align == 1 ? x - run.width / 2 : align == 2 ? x - run.width : x;
    float base = cy + size * 0.35f;
    auto pass = [&](float ox, float oy, RGBA c) {
      float px = x0;
      for (size_t i = 0; i < run.codepoints.size(); ++i) {
        auto m = sh.rasterize(run.codepoints[i], "figtree", weight, size);
        if (m->w > 0) blendMask(b, static_cast<int>(std::lround(px + ox)) + m->left, static_cast<int>(std::lround(base + oy)) - m->top, m->w, m->h, m->coverage.data(), c);
        px += run.advances[i];
      }
    };
    if (shadowA > 0) {
      float d = std::max(1.f, size * 0.05f);
      for (auto [ox, oy] : {std::pair{-d, 0.f}, {d, 0.f}, {0.f, -d}, {0.f, d}, {0.f, d * 1.6f}}) pass(ox, oy, {0, 0, 0, shadowA * 0.32f});
    }
    pass(0, 0, ink);
    return run.width;
  };
  auto circle = [&](float cx, float cy, float r, RGBA c, float soft = 0.75f) { fillRoundRect(b, cx - r, cy - r, 2 * r, 2 * r, r, c, soft); };
  std::string brand = v.value("brandName", std::string());
  while (!brand.empty() && brand.back() == ' ') brand.pop_back();
  while (!brand.empty() && brand.front() == ' ') brand.erase(brand.begin());
  std::string letter(1, brand.empty() ? 'C' : static_cast<char>(std::toupper(static_cast<unsigned char>(brand[0]))));
  auto upper = [](std::string s) { for (auto& ch : s) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch))); return s; };
  // drawMonogram(): accent circle with a white letter, or the logo clipped to a white circle; soft shadow.
  auto monogram = [&](float x, float y, float s) {
    float r = s / 2, cx = x + r, cy = y + r;
    circle(cx, cy + s * 0.02f, r * 1.04f, {0, 0, 0, 0.32f}, std::max(1.f, s * 0.16f));
    if (logo && logo->w > 0) {
      circle(cx, cy, r, white);
      // Resample the logo once to the monogram size (area-averaged, no nearest-neighbour jaggies), then clip to the circle.
      int x0 = std::max(0, (int)std::floor(x)), y0 = std::max(0, (int)std::floor(y));
      int x1 = std::min(b.w, (int)std::ceil(x + s)), y1 = std::min(b.h, (int)std::ceil(y + s));
      if (x1 > x0 && y1 > y0) {
        Bitmap lg; lg.resize(x1 - x0, y1 - y0);
        blitResampled(lg, *logo, x - x0, y - y0, s / logo->w, s / logo->h);
        for (int yy = y0; yy < y1; ++yy) {
          uint8_t* row = b.row(yy);
          const uint8_t* lr = lg.row(yy - y0);
          for (int xx = x0; xx < x1; ++xx) {
            float dx = xx + .5f - cx, dy = yy + .5f - cy;
            float cov = std::clamp(r - std::sqrt(dx * dx + dy * dy) + 0.5f, 0.f, 1.f);
            if (cov <= 0) continue;
            const uint8_t* sp = lr + (xx - x0) * 4;
            float a = sp[3] / 255.f * cov;
            uint8_t* d = row + xx * 4;
            for (int c = 0; c < 4; ++c) d[c] = static_cast<uint8_t>(std::min(255.f, sp[c] * cov + d[c] * (1 - a)));
          }
        }
      }
    } else {
      circle(cx, cy, r, accent);
      text(letter, cx, cy + s * 0.02f, std::round(s * 0.48f), 700, white, 1, 0);
    }
  };
  auto pill = [&](float x, float y, float w, float h) {
    fillRoundRect(b, x, y, w, h, h / 2, {10 / 255.f, 14 / 255.f, 22 / 255.f, 0.5f});
    // 1px rgba(255,255,255,.28) stroke centred on the pill edge (chrome.ts drawPill)
    int x0 = (int)std::floor(x - 2), y0 = (int)std::floor(y - 2), mw = (int)std::ceil(w + 4), mh = (int)std::ceil(h + 4);
    std::vector<uint8_t> cov((size_t)mw * mh, 0);
    float r = h / 2;
    for (int j = 0; j < mh; ++j) for (int i = 0; i < mw; ++i) {
      float px = x0 + i + 0.5f, py = y0 + j + 0.5f;
      float qx = std::abs(px - (x + w / 2)) - (w / 2 - r), qy = std::abs(py - (y + h / 2)) - (h / 2 - r);
      float d = std::sqrt(std::max(qx, 0.f) * std::max(qx, 0.f) + std::max(qy, 0.f) * std::max(qy, 0.f)) + std::min(std::max(qx, qy), 0.f) - r;
      float k = std::clamp(1.f - std::abs(d), 0.f, 1.f);
      cov[(size_t)j * mw + i] = (uint8_t)std::lround(k * 255);
    }
    blendMask(b, x0, y0, mw, mh, cov.data(), {1, 1, 1, 0.28f});
  };

  if (layer == 0) {
    float strength = std::clamp(v.value("gradient", 0.f), 0.f, 100.f) / 100.f;
    if (strength > 0) verticalGradient(b, gradTop, H, {8 / 255.f, 10 / 255.f, 16 / 255.f, 0}, {8 / 255.f, 10 / 255.f, 16 / 255.f, 0.9f * strength});
    // paintFooter()
    if (!v.value("showBug", false)) return;
    std::vector<const social::Glyph*> icons;
    for (const auto& g : social::kGlyphs) if (v["socials"].value(g.id, false)) icons.push_back(&g);
    std::string name = v.value("footerText", std::string());
    bool showBrand = v.value("showBrand", false);
    if (name.empty() && icons.empty() && !showBrand) return;
    float y = H - bugBottom - bugH / 2, badge = bugH * 0.46f, cursor = W - bugRight, mark = bugH * 0.86f;
    if (showBrand) {
      cursor -= mark;
      monogram(cursor, y - mark / 2, mark);
      cursor -= badge * 0.45f;
      float lw = std::max(2.f, W * 0.0022f);
      fillRect(b, cursor - lw / 2, y - bugH * 0.28f, lw, bugH * 0.56f, {208 / 255.f, 18 / 255.f, 45 / 255.f, 1});
      cursor -= badge * 0.45f;
    }
    for (auto it = icons.rbegin(); it != icons.rend(); ++it) {
      cursor -= badge;
      float cx = cursor, r = badge;
      circle(cx, y + r * 0.08f, r * 1.05f, {0, 0, 0, 0.3f}, std::max(1.f, r * 0.35f));
      circle(cx, y, r, white);
      int gs = std::max(4, static_cast<int>(std::lround(r * 2 * 0.72f)));
      std::vector<uint8_t> cov(static_cast<size_t>(gs) * gs);
      for (int yy = 0; yy < gs; ++yy) for (int xx = 0; xx < gs; ++xx) {
        float sx = (xx + .5f) * social::kGlyphSize / gs - .5f, sy = (yy + .5f) * social::kGlyphSize / gs - .5f;
        int x0 = std::clamp((int)std::floor(sx), 0, social::kGlyphSize - 1), y0 = std::clamp((int)std::floor(sy), 0, social::kGlyphSize - 1);
        int x1 = std::min(x0 + 1, social::kGlyphSize - 1), y1 = std::min(y0 + 1, social::kGlyphSize - 1);
        float fx = std::clamp(sx - x0, 0.f, 1.f), fy = std::clamp(sy - y0, 0.f, 1.f);
        auto A = [&](int px, int py) { return (float)(*it)->alpha[py * social::kGlyphSize + px]; };
        cov[yy * gs + xx] = static_cast<uint8_t>((A(x0, y0) * (1 - fx) + A(x1, y0) * fx) * (1 - fy) + (A(x0, y1) * (1 - fx) + A(x1, y1) * fx) * fy);
      }
      blendMask(b, static_cast<int>(std::lround(cx - gs / 2.f)), static_cast<int>(std::lround(y - gs / 2.f)), gs, gs, cov.data(), {(*it)->r / 255.f, (*it)->g / 255.f, (*it)->b / 255.f, 1});
      cursor -= badge + badge * 0.28f;
    }
    if (!name.empty()) text(upper(name), cursor, y, std::round(bugH * 0.38f), 700, cream, 2, 0.55f);
    return;
  }

  // header layer: strokeFrame() — open at the bottom-left corner by "gap", 90% white, soft shadow.
  if (v.value("showFrame", false)) {
    Bitmap ring; ring.resize(b.w, b.h);
    float r = std::min({fRadius, frameB.w / 3, frameB.h / 3}), half = fStroke / 2;
    fillRoundRect(ring, frameB.x - half, frameB.y - half, frameB.w + fStroke, frameB.h + fStroke, r + half, {1, 1, 1, 1});
    float ix = frameB.x + half, iy = frameB.y + half, iw = frameB.w - fStroke, ih = frameB.h - fStroke, ir = std::max(0.f, r - half);
    for (int y = 0; y < ring.h; ++y) {
      uint8_t* row = ring.row(y);
      for (int x = 0; x < ring.w; ++x) {
        float px = x + .5f, py = y + .5f;
        float dx = std::max(std::max(ix + ir - px, px - (ix + iw - ir)), 0.f), dy = std::max(std::max(iy + ir - py, py - (iy + ih - ir)), 0.f);
        bool inX = px > ix && px < ix + iw, inY = py > iy && py < iy + ih;
        float inside = inX && inY ? std::clamp(ir - std::sqrt(dx * dx + dy * dy) + 0.5f, 0.f, 1.f) : 0.f;
        if (dx == 0 && dy == 0 && inX && inY) inside = 1;
        bool gapCut = px < frameB.x + fGap - half && py > frameB.y + frameB.h - fGap + half;  // the open corner
        float keep = gapCut ? 0.f : 1.f - inside;
        for (int k = 0; k < 4; ++k) row[x * 4 + k] = static_cast<uint8_t>(row[x * 4 + k] * keep);
      }
    }
    Bitmap shadow; shadow.resize(b.w, b.h);
    for (size_t i = 0; i < ring.px.size(); i += 4) {
      int y = static_cast<int>(i / 4) / b.w;
      if (y + 1 < b.h) shadow.px[i + 4 * b.w + 3] = static_cast<uint8_t>(ring.px[i + 3] * 0.4f);
    }
    composite(b, shadow);
    for (size_t i = 0; i < ring.px.size(); ++i) ring.px[i] = static_cast<uint8_t>(ring.px[i] * 0.9f);
    composite(b, ring);
  }
  if (v.value("showBrand", false)) {
    std::string label = brand.empty() ? std::string("Chameleon") : brand;
    if (minimal) {
      float x = brandB.x, y = brandB.y, h = brandB.h, size = std::round(h * 0.36f);
      float tw = measure(upper(label), size, 700);
      float chipW = std::min(brandB.w, std::ceil(h * 1.2f + tw));
      pill(x, y, chipW, h);
      monogram(x + h * 0.16f, y + h * 0.16f, h * 0.68f);
      text(upper(label), x + h * 0.95f, y + h / 2, size, 700, {244 / 255.f, 239 / 255.f, 230 / 255.f, 1}, 0, 0);
    } else {
      float s = brandB.h;
      monogram(brandB.x, brandB.y, s);
      text(label, brandB.x + s + s * 0.16f, brandB.y + s * 0.52f, std::round(s * 0.4f), 800, cream, 0, 0.55f);
    }
  }
  if (v.value("showDate", false)) {
    std::string d = resolvedDate(v, today);
    static const char* kMonths[12] = {"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"};
    if (d.size() == 10) {
      int mi = std::atoi(d.substr(5, 2).c_str());
      std::string day = d.substr(8, 2), year = d.substr(0, 4), month = mi >= 1 && mi <= 12 ? kMonths[mi - 1] : "";
      RGBA strip = parseColor(v.value("dateStrip", std::string("#0750ad"))), ink = parseColor(v.value("dateInk", std::string("#141820")));
      if (minimal) {
        float y = dateB.y, h = dateB.h, size = std::round(h * 0.36f), gap = std::round(h * 0.42f);
        float w1 = measure(day, size, 700), w2 = measure(month, size, 700), w3 = measure(year, size, 700);
        float total = w1 + w2 + w3 + gap * 2, chipW = std::min(dateB.w, std::ceil(total + h * 1.15f)), x = dateB.x + dateB.w - chipW;
        pill(x, y, chipW, h);
        float cur = x + (chipW - total) / 2;
        text(day, cur, y + h / 2, size, 700, cream, 0, 0); cur += w1 + gap;
        text(month, cur, y + h / 2, size, 700, accent, 0, 0); cur += w2 + gap;
        text(year, cur, y + h / 2, size, 700, cream, 0, 0);
      } else {
        float x = dateB.x, y = dateB.y, w = dateB.w, h = dateB.h, ring = std::max(6.f, w * 0.07f);
        // binder rings (drawn first; the card covers their lower half), soft shadows
        for (float cx : {x + w * 0.32f, x + w * 0.68f}) {
          circle(cx, y + ring * 0.15f + 2, ring * 1.1f, {0, 0, 0, 0.3f}, 5);
          float lw = std::max(2.f, ring * 0.28f);
          circle(cx, y + ring * 0.15f, ring + lw / 2, {183 / 255.f, 177 / 255.f, 166 / 255.f, 1});
          circle(cx, y + ring * 0.15f, ring - lw / 2, {244 / 255.f, 241 / 255.f, 234 / 255.f, 1});
        }
        float cy0 = y + ring * 0.7f, ch = h - ring * 0.7f, cr = std::round(w * 0.1f);
        fillRoundRect(b, x - 2, cy0 + 1, w + 4, ch + 3, cr, {0, 0, 0, 0.3f}, 8);
        fillRoundRect(b, x, cy0, w, ch, cr, {251 / 255.f, 250 / 255.f, 247 / 255.f, 1});
        fillRect(b, x, cy0, w, std::round(h * 0.16f), strip);
        float bodyTop = cy0 + h * 0.2f, bodyH = h - ring * 0.7f - h * 0.2f;
        text(day, x + w / 2, bodyTop + bodyH * 0.28f, std::round(bodyH * 0.38f), 800, ink, 1, 0);
        text(month, x + w / 2, bodyTop + bodyH * 0.58f, std::round(bodyH * 0.2f), 800, strip, 1, 0);
        text(year, x + w / 2, bodyTop + bodyH * 0.8f, std::round(bodyH * 0.16f), 700, ink, 1, 0);
      }
    }
  }
}

void Renderer::drawOverlay(Bitmap& out, const Json& doc, const std::string& today, float scale, unsigned layers) {
  TextShaper& sh = defaultShaper();
  Layout L = computeLayout(doc, sh);
  Bitmap* bmp = &out;
  std::shared_ptr<const Image> logo;
  if (doc.contains("video") && (layers & (kLayerChromeUnder | kLayerChromeOver))) {
    const Json& lid = doc["video"].value("logoAssetId", Json());
    if (lid.is_string()) logo = loadAsset(lid.get<std::string>(), 512, 512);
  }
  if (doc.contains("video") && (layers & kLayerChromeUnder)) drawChrome(*bmp, doc, today, sh, logo.get(), 0);
  if (layers & kLayerCard) {  // everything that moves with the caption: shadow, card fills, quote, text
    const Json& sh_ = doc["overlay"]["shadow"];
    if (sh_.is_object()) {
      RGBA c = parseColor(sh_["color"]);
      float blur = sh_["blur"].get<float>() * scale;
      fillRoundRect(*bmp, L.cardX * scale, (L.cardY + sh_["offsetY"].get<float>()) * scale, L.cardW * scale, L.cardH * scale, L.radius * scale, c, std::max(0.75f, blur / 2));
    }
    // Card: clip block fills to the rounded card.
    Bitmap card; card.resize(bmp->w, bmp->h);
    for (auto& b : L.blocks) if (b.insideCard) fillRect(card, b.x * scale, b.y * scale, b.w * scale, b.h * scale + 1, parseColor(b.fill));
    Bitmap mask; mask.resize(bmp->w, bmp->h);
    fillRoundRect(mask, L.cardX * scale, L.cardY * scale, L.cardW * scale, L.cardH * scale, L.radius * scale, {1, 1, 1, 1});
    for (size_t i = 0; i < card.px.size(); i += 4) { unsigned m = mask.px[i + 3]; for (int k = 0; k < 4; ++k) card.px[i + k] = static_cast<uint8_t>(card.px[i + k] * m / 255); }
    composite(*bmp, card);
    if (L.quote) {  // quote screenshot inside the headline card (preview, PNG and MP4 overlay alike; video or photo posts)
      const Json& qid = quoteSettings(doc).value("quoteAssetId", Json());
      for (auto& b : L.blocks) {
        if (!b.hasQuote || !qid.is_string()) continue;
        int tw = std::max(1, static_cast<int>(std::lround(b.quoteW * scale))), th = std::max(1, static_cast<int>(std::lround(b.quoteH * scale)));
        auto img = loadAsset(qid.get<std::string>(), tw, th);
        if (!img) continue;
        RGBA fill = parseColor(b.fill);
        bool lightCard = (0.2126f * fill.r + 0.7152f * fill.g + 0.0722f * fill.b) > 0.5f || fill.a < 0.5f;
        RGBA hair = lightCard ? RGBA{0, 0, 0, 0.08f} : RGBA{1, 1, 1, 0.12f};
        drawQuoteImage(*bmp, *img, (b.x + b.quoteX) * scale, (b.y + b.quoteY) * scale, b.quoteW * scale, b.quoteH * scale, b.quoteRadius * scale, hair, std::max(1.f, scale));
      }
    }
    for (auto& b : L.blocks) {
      if (!b.insideCard && b.fill != "transparent") fillRect(*bmp, b.x * scale, b.y * scale, b.w * scale, b.h * scale, parseColor(b.fill));
      drawText(*bmp, sh, b, scale);
    }
  }
  // chrome.ts paints the frame, brand and date over the caption
  if (doc.contains("video") && (layers & kLayerChromeOver)) drawChrome(*bmp, doc, today, sh, logo.get(), 1);
  if (layers & kLayerChromeOver) drawWatermark(*bmp, doc, sh, scale);  // stationary: never moves with the dragged card
}

std::shared_ptr<const Bitmap> Renderer::overlay(const Json& doc, const std::string& today, float scale) {
  uint64_t key = overlayCacheKey(doc, today, scale);
  if (overlay_ && key == overlayKey_) return overlay_;
  Layout L = computeLayout(doc, defaultShaper());
  auto bmp = std::make_shared<Bitmap>();
  bmp->resize(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  drawOverlay(*bmp, doc, today, scale, kLayerOverlay);
  overlay_ = bmp; overlayKey_ = key; ++rasterizations_;
  return overlay_;
}

void Renderer::renderLayer(const Json& doc, const std::string& today, float scale, unsigned layers, Bitmap& out) {
  Layout L = computeLayout(doc, defaultShaper());
  int w = std::max(1, static_cast<int>(std::lround(L.frameW * scale))), h = std::max(1, static_cast<int>(std::lround(L.frameH * scale)));
  if (out.w != w || out.h != h) out.resize(w, h); else std::fill(out.px.begin(), out.px.end(), 0);
  if (layers & kLayerBackground) drawBackground(doc, out);
  if (layers & kLayerOverlay) drawOverlay(out, doc, today, scale, layers & kLayerOverlay);
}

void Renderer::renderFull(const Json& doc, const std::string& today, float scale, Bitmap& out) {
  auto ov = overlay(doc, today, scale);
  if (out.w != ov->w || out.h != ov->h) out.resize(ov->w, ov->h); else std::fill(out.px.begin(), out.px.end(), 0);
  drawBackground(doc, out);
  composite(out, *ov);
}

bool Renderer::renderPng(const Json& doc, const std::string& today, const std::string& path) {
  float scale = doc["export"]["pixelRatio"].get<float>();
  if (doc["canvas"]["mode"] == "fixed") scale = 1;  // fixed graphics export at their pixel size
  Layout L = computeLayout(doc, defaultShaper());
  auto lease = pool_.acquire(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  renderFull(doc, today, scale, *lease);
  return writePng(*lease, path);
}
}  // namespace cc
