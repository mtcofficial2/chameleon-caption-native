#include "render/renderer.hpp"
#include "render/caption_motion.hpp"
#include <algorithm>
#include <cmath>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_WINDOWS_UTF8
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#include "stb_image.h"
#include "render/social_glyphs.hpp"
#include <cctype>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <vector>

namespace cc {
uint64_t overlayAnimStateKey(const Json& doc);
uint64_t overlayCacheKey(const Json& doc, const std::string& today, float scale) {
  Json k = doc;
  k.erase("updatedAt"); k.erase("name"); k.erase("overlays"); k.erase("compare"); k.erase("grade"); k.erase("privacyBoxes"); k.erase("motion"); k.erase("bgTransform");  // stickers + before/after are drawn outside the cached overlay
  // trim, timing, audio, segments and subtitles never re-rasterize the overlay
  if (k.contains("video")) for (auto f : {"trimStart", "trimEnd", "sourceDuration", "cardAnimation", "playbackSpeed", "clipVolume", "audioFadeInSec", "audioFadeOutSec",
                                          "bgAudioPath", "bgAudioName", "bgAudioVolume", "segments", "subtitlesEnabled", "subtitles", "subtitleStyle", "subtitleSize", "subtitleY", "blurBg", "blurRadius", "transition", "transitionMs", "freezeFrames"}) k["video"].erase(f);
  if (k["canvas"]["background"]["type"] == "image") k["canvas"]["background"].erase("assetId");
  const bool liveClock = k.contains("_animMs");
  k.erase("_animMs");
  if (captionMotionActive(doc)) {
    k["_animState"] = overlayAnimStateKey(doc);  // discrete blink / typing states, not every 33 ms
    k["_typingLive"] = liveClock;
  }
  return fnv1a(k.dump() + "|" + std::to_string(registeredFontCount()) + "|" + resolvedDate(doc.value("video", Json()), today) + "|" + std::to_string(scale));
}

void Renderer::setAsset(const std::string& id, const std::string& path) {
  std::lock_guard<std::mutex> l(m_);
  assetPaths_[id] = path;
  if (id.rfind("__", 0) != 0) { overlay_.reset(); overlayBank_.clear(); overlayLru_.clear(); overlayBankBytes_ = 0; }  // a logo / quote file arrived: re-rasterize (video frames never do)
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
  if (assetCache_.size() >= 8) assetCache_.erase(assetCache_.begin());  // small bounded cache
  assetCache_[key] = img;
  return img;
}


// High-quality scaled blit of a premultiplied image: out(x, y) <- img((x - ox) / sx, (y - oy) / sy), "over" blended.
// Area-averaging (box) where it shrinks, bilinear where it enlarges; streamed row by row so a 4K photo costs
// one float row of memory. Pixels whose centre falls outside the image are left untouched (same as the old nearest blit).
namespace {
// Catmull-Rom cubic kernel (a = -0.5): interpolating, C1-continuous, support 2.
float catmullRom(float x) {
  x = std::fabs(x);
  if (x < 1.f) return 1.5f * x * x * x - 2.5f * x * x + 1.f;
  if (x < 2.f) return -0.5f * x * x * x + 2.5f * x * x - 4.f * x + 2.f;
  return 0.f;
}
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
    } else {  // enlarging: Catmull-Rom bicubic (sharper than a bilinear tent, no blur); out-of-range taps are dropped + renormalised
      double cc = c - 0.5;
      int base = static_cast<int>(std::floor(cc));
      s0 = std::clamp(base - 1, 0, src - 1); s1 = std::clamp(base + 2, 0, src - 1);
      for (int q = s0; q <= s1; ++q) ws.push_back(catmullRom(static_cast<float>(cc - q)));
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
  AxisTaps tx = axisTaps(img.w, out.logicalW(), ox, sx), ty = axisTaps(img.h, out.logicalH(), oy, sy);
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
    if (y < out.originY || y >= out.originY + out.h) continue;
    for (int x = tx.lo; x <= tx.hi; ++x) {
      if (x < out.originX || x >= out.originX + out.w) continue;
      int m = tx.count[x]; if (m == 0) continue;
      float acc[4] = {0, 0, 0, 0};
      for (int k = 0; k < m; ++k) {
        float wk = tx.w[static_cast<size_t>(x) * tx.maxTaps + k];
        const float* sp = vrow.data() + static_cast<size_t>(tx.start[x] + k) * 4;
        for (int c = 0; c < 4; ++c) acc[c] += sp[c] * wk;
      }
      acc[3] = std::clamp(acc[3], 0.f, 255.f);
      for (int c = 0; c < 3; ++c) acc[c] = std::clamp(acc[c], 0.f, acc[3]);  // cubic overshoot must not break premultiplied invariants
      float ia = 1.f - acc[3] / 255.f;
      uint8_t* row = out.at(x, y);
      for (int c = 0; c < 4; ++c) row[c] = static_cast<uint8_t>(std::clamp(acc[c] + row[c] * ia + 0.5f, 0.f, 255.f));
    }
  }
}

// ---------- Wave 2 helpers ----------
static float luma(RGBA c);
namespace {
float drawRun(Bitmap& b, TextShaper& sh, const std::string& t, const std::string& family, int weight, float size, float tracking, float x, float base, RGBA ink) {
  auto run = sh.shape(t, family, weight, size, tracking);
  float px = x;
  for (size_t i = 0; i < run.codepoints.size(); ++i) {
    auto m = sh.rasterize(run.codepoints[i], family, weight, size);
    if (m->w > 0) blendMask(b, static_cast<int>(std::lround(px)) + m->left, static_cast<int>(std::lround(base)) - m->top, m->w, m->h, m->coverage.data(), ink);
    px += run.advances[i];
  }
  return run.width;
}
// Anti-aliased thick line segment (distance field coverage).
void strokeLine(Bitmap& b, float x0, float y0, float x1, float y1, float width, RGBA c) {
  float hw = width / 2;
  int bx0 = static_cast<int>(std::floor(std::min(x0, x1) - hw - 1)), by0 = static_cast<int>(std::floor(std::min(y0, y1) - hw - 1));
  int bx1 = static_cast<int>(std::ceil(std::max(x0, x1) + hw + 1)), by1 = static_cast<int>(std::ceil(std::max(y0, y1) + hw + 1));
  int mw = bx1 - bx0, mh = by1 - by0;
  if (mw <= 0 || mh <= 0) return;
  std::vector<uint8_t> cov(static_cast<size_t>(mw) * mh, 0);
  float dx = x1 - x0, dy = y1 - y0, len2 = std::max(1e-6f, dx * dx + dy * dy);
  for (int j = 0; j < mh; ++j) for (int i = 0; i < mw; ++i) {
    float px = bx0 + i + .5f, py = by0 + j + .5f;
    float t = std::clamp(((px - x0) * dx + (py - y0) * dy) / len2, 0.f, 1.f);
    float ex = px - (x0 + t * dx), ey = py - (y0 + t * dy);
    float d = std::sqrt(ex * ex + ey * ey);
    cov[static_cast<size_t>(j) * mw + i] = static_cast<uint8_t>(std::lround(std::clamp(hw - d + 0.5f, 0.f, 1.f) * 255));
  }
  blendMask(b, bx0, by0, mw, mh, cov.data(), c);
}
// Composites src centred at (cx, cy), rotated by deg, with opacity (bilinear, premultiplied "over").
void compositeRotated(Bitmap& dst, const Bitmap& src, float cx, float cy, float deg, float opacity) {
  if (src.w <= 0 || src.h <= 0) return;
  float a = deg * 3.14159265f / 180.f, ca = std::cos(a), sa = std::sin(a);
  float hw = src.w / 2.f, hh = src.h / 2.f;
  float ex = std::abs(ca) * hw + std::abs(sa) * hh, ey = std::abs(sa) * hw + std::abs(ca) * hh;
  int x0 = std::max(dst.originX, static_cast<int>(std::floor(cx - ex - 1))), x1 = std::min(dst.originX + dst.w, static_cast<int>(std::ceil(cx + ex + 1)));
  int y0 = std::max(dst.originY, static_cast<int>(std::floor(cy - ey - 1))), y1 = std::min(dst.originY + dst.h, static_cast<int>(std::ceil(cy + ey + 1)));
  auto at = [&](int x, int y, int c) -> float { if (x < 0 || y < 0 || x >= src.w || y >= src.h) return 0.f; return src.px[(static_cast<size_t>(y) * src.w + x) * 4 + c]; };
  for (int y = y0; y < y1; ++y) {
    for (int x = x0; x < x1; ++x) {
      float px = x + .5f - cx, py = y + .5f - cy;
      float sx = ca * px + sa * py + hw - .5f, sy = -sa * px + ca * py + hh - .5f;  // inverse rotation
      if (sx < -1 || sy < -1 || sx > src.w || sy > src.h) continue;
      int ix = static_cast<int>(std::floor(sx)), iy = static_cast<int>(std::floor(sy));
      float fx = sx - ix, fy = sy - iy, v[4];
      for (int c = 0; c < 4; ++c)
        v[c] = ((at(ix, iy, c) * (1 - fx) + at(ix + 1, iy, c) * fx) * (1 - fy) + (at(ix, iy + 1, c) * (1 - fx) + at(ix + 1, iy + 1, c) * fx) * fy) * opacity;
      float ia = 1.f - std::clamp(v[3], 0.f, 255.f) / 255.f;
      uint8_t* row = dst.at(x, y);
      for (int c = 0; c < 4; ++c) row[c] = static_cast<uint8_t>(std::clamp(v[c] + row[c] * ia + 0.5f, 0.f, 255.f));
    }
  }
}
// Cover/contain-fit an image into a pixel rect (clipped to it).
void drawImageInRect(Bitmap& out, const Image& img, int rx, int ry, int rw, int rh, bool cover, float fx, float fy) {
  if (rw <= 0 || rh <= 0 || img.w <= 0) return;
  Bitmap tmp; tmp.resize(rw, rh);
  float s = cover ? std::max(rw / float(img.w), rh / float(img.h)) : std::min(rw / float(img.w), rh / float(img.h));
  blitResampled(tmp, img, (rw - img.w * s) * fx, (rh - img.h * s) * fy, s, s);
  composite(out, tmp, rx, ry);
}
std::string shortDate(const std::string& iso) {
  static const char* m[] = {"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"};
  if (iso.size() < 10) return iso;
  int mo = std::atoi(iso.substr(5, 2).c_str());
  if (mo < 1 || mo > 12) return iso;
  return iso.substr(8, 2) + " " + m[mo - 1] + " " + iso.substr(0, 4);
}
std::string accentOf(const Json& doc) {
  for (auto& b : doc["blocks"]) if (b["role"] == "masthead" && b["fill"].is_string() && b["fill"] != "transparent") return b["fill"].get<std::string>();
  return "#0750ad";
}
std::string blockText(const Json& doc, const char* role) {
  for (auto& b : doc["blocks"]) if (b["role"] == role && b["text"].is_string()) return b["text"].get<std::string>();
  return std::string();
}
}  // namespace

// Before / After (photo posts): two photos split side-by-side or top-bottom, white divider, dark pill labels.
bool Renderer::drawCompare(const Json& doc, Bitmap& out) {
  if (doc.value("kind", std::string()) != "photo-graphic" || !doc.contains("compare")) return false;
  const Json& c = doc["compare"];
  const Json& bg = doc["canvas"]["background"];
  if (!c.value("enabled", false) || !c["secondAssetId"].is_string() || !bg["assetId"].is_string()) return false;
  auto a = loadAsset(bg["assetId"].get<std::string>(), out.w, out.h);
  auto b = loadAsset(c["secondAssetId"].get<std::string>(), out.w, out.h);
  if (!a || !b) return false;
  const bool side = c.value("orientation", std::string("sideBySide")) != "topBottom";
  const float split = std::clamp(c.value("splitPos", 0.5f), 0.2f, 0.8f);
  const float frameW = doc["canvas"]["width"].get<float>(), k = out.w / std::max(1.f, frameW);
  int cut = static_cast<int>(std::lround((side ? out.w : out.h) * split));
  fillRect(out, 0, 0, static_cast<float>(out.w), static_cast<float>(out.h), parseColor(bg["fallback"]));
  if (side) { drawImageInRect(out, *a, 0, 0, cut, out.h, true, 0.5f, 0.5f); drawImageInRect(out, *b, cut, 0, out.w - cut, out.h, true, 0.5f, 0.5f); }
  else { drawImageInRect(out, *a, 0, 0, out.w, cut, true, 0.5f, 0.5f); drawImageInRect(out, *b, 0, cut, out.w, out.h - cut, true, 0.5f, 0.5f); }
  float dw = c.value("dividerWidth", 4.f) * k;
  if (dw > 0) {
    if (side) fillRect(out, cut - dw / 2, 0, dw, static_cast<float>(out.h), {1, 1, 1, 1});
    else fillRect(out, 0, cut - dw / 2, static_cast<float>(out.w), dw, {1, 1, 1, 1});
  }
  if (c.value("showLabels", true)) {
    TextShaper& sh = defaultShaper();
    float m = std::round(frameW * 0.04f) * k, h = std::round(frameW * 0.05f) * k, size = std::round(h * 0.42f);
    auto label = [&](std::string t, float x, float y) {
      for (auto& ch : t) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
      if (t.find_first_not_of(' ') == std::string::npos) return;
      float tw = sh.shape(t, "figtree", 800, size, 0.08f).width - 0.08f * size;
      fillRoundRect(out, x, y, tw + h * 0.9f, h, h / 2, {0.04f, 0.05f, 0.07f, 0.78f});
      drawRun(out, sh, t, "figtree", 800, size, 0.08f, x + h * 0.45f, y + h / 2 + size * 0.35f, {1, 1, 1, 1});
    };
    label(c.value("labelA", std::string("BEFORE")), m, m);
    if (side) label(c.value("labelB", std::string("AFTER")), cut + m, m);
    else label(c.value("labelB", std::string("AFTER")), m, cut + m);
  }
  if (bg.value("scrim", false)) verticalGradient(out, out.h * 0.45f, static_cast<float>(out.h), {0, 0, 0, 0}, {0, 0, 0, 0.55f});
  return true;
}

// Sticker & badge overlays: drawn on top of everything, outside the cached caption overlay (cheap to move).
void Renderer::drawStickers(Bitmap& out, const Json& doc, float scale) {
  if (!doc.contains("overlays") || !doc["overlays"].is_array() || doc["overlays"].empty()) return;
  TextShaper& sh = defaultShaper();
  const float W = doc["canvas"]["width"].get<float>();
  const float H = out.h / std::max(1e-3f, scale);
  for (auto& st : stickerBoxes(doc, W, H, sh)) {
    int tw = std::max(1, static_cast<int>(std::ceil(st.w * scale))) + 2, th = std::max(1, static_cast<int>(std::ceil(st.h * scale))) + 2;
    if (tw > 8192 || th > 8192) continue;
    Bitmap tmp; tmp.resize(tw, th);
    if (st.kind == "image") {
      auto img = loadAsset(st.assetId, tw, th);
      if (!img || img->w <= 0) continue;
      blitResampled(tmp, *img, 1, 1, (tw - 2) / float(img->w), (th - 2) / float(img->h));
    } else {
      float h = th - 2.f, w = tw - 2.f, size = st.font * scale, pad = h * 0.45f;
      RGBA fill{0.9f, 0.28f, 0.3f, 1}, ink{1, 1, 1, 1};
      if (st.badgeType == "breaking") fill = {0.84f, 0.15f, 0.24f, 1};
      else if (st.badgeType == "exclusive") { fill = {0.07f, 0.075f, 0.09f, 1}; ink = {0.96f, 0.77f, 0.09f, 1}; }
      else if (st.badgeType == "verified") fill = {0.11f, 0.61f, 0.94f, 1};
      else if (st.badgeType == "source") fill = {0.07f, 0.075f, 0.09f, 0.82f};
      else if (st.badgeType == "swipe") { fill = {1, 1, 1, 1}; ink = {0.07f, 0.075f, 0.09f, 1}; }
      fillRoundRect(tmp, 1, 1, w, h, h / 2, fill);
      float x = 1 + pad, cyy = 1 + h / 2;
      float icon = st.icon * scale;
      if (st.badgeType == "live") { fillRoundRect(tmp, x, cyy - h * 0.12f, h * 0.24f, h * 0.24f, h * 0.12f, {1, 1, 1, 1}); x += icon; }
      if (st.badgeType == "verified") {
        float r = h * 0.26f, ccx = x + r;
        fillRoundRect(tmp, ccx - r, cyy - r, 2 * r, 2 * r, r, {1, 1, 1, 1});
        float lw = std::max(1.f, r * 0.32f);
        strokeLine(tmp, ccx - r * 0.5f, cyy, ccx - r * 0.1f, cyy + r * 0.4f, lw, fill);
        strokeLine(tmp, ccx - r * 0.1f, cyy + r * 0.4f, ccx + r * 0.55f, cyy - r * 0.4f, lw, fill);
        x += icon;
      }
      float textW = drawRun(tmp, sh, st.text, "figtree", 800, size, 0.08f, x, cyy + size * 0.35f, ink) - 0.08f * size;
      if (st.badgeType == "swipe") {
        float ax = x + textW + h * 0.18f, al = h * 0.36f, lw = std::max(1.f, h * 0.07f);
        strokeLine(tmp, ax, cyy, ax + al, cyy, lw, ink);
        strokeLine(tmp, ax + al * 0.55f, cyy - al * 0.4f, ax + al, cyy, lw, ink);
        strokeLine(tmp, ax + al * 0.55f, cyy + al * 0.4f, ax + al, cyy, lw, ink);
      }
    }
    compositeRotated(out, tmp, st.cx * scale, st.cy * scale, st.rotation, st.opacity);
  }
}

void applyPrivacyBoxes(Bitmap& out, const Json& boxes) {
  if (!boxes.is_array() || out.w <= 0 || out.h <= 0) return;
  for (auto& bx : boxes) {
    int x0 = std::clamp(static_cast<int>(std::lround(bx.value("x", 0.0) * out.w)), 0, out.w), y0 = std::clamp(static_cast<int>(std::lround(bx.value("y", 0.0) * out.h)), 0, out.h);
    int x1 = std::clamp(static_cast<int>(std::lround((bx.value("x", 0.0) + bx.value("w", 0.0)) * out.w)), 0, out.w);
    int y1 = std::clamp(static_cast<int>(std::lround((bx.value("y", 0.0) + bx.value("h", 0.0)) * out.h)), 0, out.h);
    int bw = x1 - x0, bh = y1 - y0;
    if (bw < 2 || bh < 2) continue;
    double strength = bx.value("strength", kPrivacyStrengthDefault);
    if (bx.value("style", std::string("blur")) == "solid") {
      // v2.2.2: opaque redaction bar in the box colour
      std::string hex = hexColorOr(bx.contains("color") ? bx["color"] : Json(), "#000000");
      auto hv = [&](size_t i) { return static_cast<uint8_t>(std::stoi(hex.substr(i, 2), nullptr, 16)); };
      uint8_t c[4] = {hv(1), hv(3), hv(5), 255};
      for (int y = y0; y < y1; ++y) { uint8_t* p = out.row(y) + x0 * 4; for (int x = x0; x < x1; ++x, p += 4) for (int k = 0; k < 4; ++k) p[k] = c[k]; }
    } else if (bx.value("style", std::string("blur")) == "pixelate") {
      int cell = privacyCellPx(strength, out.w, out.h);
      for (int cy = y0; cy < y1; cy += cell) for (int cx = x0; cx < x1; cx += cell) {
        int ex = std::min(cx + cell, x1), ey = std::min(cy + cell, y1);
        uint64_t s[4] = {0, 0, 0, 0}; uint64_t n = 0;
        for (int y = cy; y < ey; ++y) { uint8_t* p = out.row(y) + cx * 4; for (int x = cx; x < ex; ++x, p += 4) { for (int c = 0; c < 4; ++c) s[c] += p[c]; ++n; } }
        uint8_t avg[4]; for (int c = 0; c < 4; ++c) avg[c] = static_cast<uint8_t>((s[c] + n / 2) / n);
        for (int y = cy; y < ey; ++y) { uint8_t* p = out.row(y) + cx * 4; for (int x = cx; x < ex; ++x, p += 4) for (int c = 0; c < 4; ++c) p[c] = avg[c]; }
      }
    } else {
      // three separable box passes (~Gaussian), sampling clamped to the box so nothing outside is read or written
      int r = std::max(1, privacyBlurRadiusPx(strength, out.w, out.h) / 2);
      std::vector<float> buf(static_cast<size_t>(bw) * bh * 4), tmp(buf.size());
      for (int y = 0; y < bh; ++y) { const uint8_t* p = out.row(y0 + y) + x0 * 4; for (int i = 0; i < bw * 4; ++i) buf[static_cast<size_t>(y) * bw * 4 + i] = p[i]; }
      auto pass = [&](bool horiz) {
        int len = horiz ? bw : bh, lines = horiz ? bh : bw;
        for (int l = 0; l < lines; ++l) {
          auto idx = [&](int i) { int c = std::clamp(i, 0, len - 1); return horiz ? (static_cast<size_t>(l) * bw + c) * 4 : (static_cast<size_t>(c) * bw + l) * 4; };
          float acc[4] = {0, 0, 0, 0};
          for (int i = -r; i <= r; ++i) { size_t k = idx(i); for (int c = 0; c < 4; ++c) acc[c] += buf[k + c]; }
          float inv = 1.0f / (2 * r + 1);
          for (int i = 0; i < len; ++i) {
            size_t k = idx(i); for (int c = 0; c < 4; ++c) tmp[k + c] = acc[c] * inv;
            size_t a = idx(i + r + 1), d = idx(i - r); for (int c = 0; c < 4; ++c) acc[c] += buf[a + c] - buf[d + c];
          }
        }
        std::swap(buf, tmp);
      };
      for (int it = 0; it < 3; ++it) { pass(true); pass(false); }
      for (int y = 0; y < bh; ++y) { uint8_t* p = out.row(y0 + y) + x0 * 4; for (int i = 0; i < bw * 4; ++i) p[i] = static_cast<uint8_t>(std::clamp(buf[static_cast<size_t>(y) * bw * 4 + i] + 0.5f, 0.0f, 255.0f)); }
    }
  }
}

void applyGrade(Bitmap& out, const Grade& g) {
  if (gradeIsIdentity(g) || out.w <= 0 || out.h <= 0) return;
  for (int y = 0; y < out.h; ++y) {
    uint8_t* p = out.row(y);
    float v = (y + 0.5f) / out.h;
    for (int x = 0; x < out.w; ++x, p += 4) {
      if (p[3] == 0) continue;
      float a = p[3] / 255.0f;
      float r = p[0] / 255.0f / a, gg = p[1] / 255.0f / a, b = p[2] / 255.0f / a;
      gradePixel(g, (x + 0.5f) / out.w, v, r, gg, b);
      p[0] = static_cast<uint8_t>(std::lround(std::clamp(r, 0.0f, 1.0f) * a * 255)); p[1] = static_cast<uint8_t>(std::lround(std::clamp(gg, 0.0f, 1.0f) * a * 255));
      p[2] = static_cast<uint8_t>(std::lround(std::clamp(b, 0.0f, 1.0f) * a * 255));
    }
  }
}

void Renderer::drawBackground(const Json& doc, Bitmap& out) {
  drawMedia(doc, out);
  // Wave 2 Phase C: privacy boxes + colour grade on the photo (video frames are graded / blurred on the GPU by VideoExporter.kt)
  if (doc["canvas"]["background"]["type"] != "image") return;
  if (doc.contains("privacyBoxes")) applyPrivacyBoxes(out, doc["privacyBoxes"]);
  applyGrade(out, gradeOf(doc));
}

std::shared_ptr<const Image> transformImage(const Image& src, const BgTransform& t) {
  auto out = std::make_shared<Image>();
  const bool swap = t.rotation == 90 || t.rotation == 270;
  out->w = swap ? src.h : src.w; out->h = swap ? src.w : src.h;
  out->px.resize(static_cast<size_t>(out->w) * out->h * 4);
  for (int y = 0; y < out->h; ++y)
    for (int x = 0; x < out->w; ++x) {
      int sx, sy; bgTransformSource(t, src.w, src.h, x, y, sx, sy);
      std::memcpy(out->px.data() + (static_cast<size_t>(y) * out->w + x) * 4, src.px.data() + (static_cast<size_t>(sy) * src.w + sx) * 4, 4);
    }
  return out;
}

std::shared_ptr<const Image> Renderer::transformedAsset(const std::shared_ptr<const Image>& img, const std::string& id, const BgTransform& t) {
  std::string key = id + "@xf" + std::to_string(t.rotation) + (t.flipH ? "h" : "") + (t.flipV ? "v" : "") + "|" + std::to_string(img->w) + "x" + std::to_string(img->h) +
                    "|" + std::to_string(reinterpret_cast<uintptr_t>(img.get()));
  if (auto it = assetCache_.find(key); it != assetCache_.end()) return it->second;
  auto out = transformImage(*img, t);
  if (assetCache_.size() >= 8) assetCache_.erase(assetCache_.begin());
  assetCache_[key] = out;
  return out;
}

void Renderer::drawMedia(const Json& doc, Bitmap& out) {
  const Json& bg = doc["canvas"]["background"];
  std::string type = bg["type"];
  if (type == "transparent") return;
  if (type == "video") {  // live playback: the platform player draws the clip underneath this overlay
    auto live = assetPaths_.find("__video_frame");
    if (live != assetPaths_.end() && live->second == "live") return;
  }
  if (type == "solid") { fillRect(out, 0, 0, static_cast<float>(out.w), static_cast<float>(out.h), parseColor(bg["color"])); return; }
  if (type == "image" && drawCompare(doc, out)) return;
  const bool splitMedia = type == "image" && cardStyle(doc) == "splitScreen";
  fillRect(out, 0, 0, static_cast<float>(out.w), static_cast<float>(out.h), parseColor(bg["fallback"]));
  std::string assetId = type == "image" && bg["assetId"].is_string() ? bg["assetId"].get<std::string>() : type == "video" ? std::string("__video_frame") : std::string();
  if (!assetId.empty()) {
    auto img = loadAsset(assetId, out.w, out.h);
    if (img && img->w > 0) {
      const BgTransform t = bgTransformOf(doc);  // v2.2.1: rotate 90 / flip H / flip V of the main photo or video frame
      if (!bgTransformIsIdentity(t)) img = transformedAsset(img, assetId, t);
      bool cover = bg["fit"] == "cover";
      if (splitMedia) {  // Split-Screen: the photo stays crisp in the upper zone, the brand panel fills the rest
        drawImageInRect(out, *img, 0, 0, out.w, static_cast<int>(std::lround(out.h * kSplitPanelTop)), cover, bg["focus"]["x"].get<float>(), bg["focus"]["y"].get<float>());
        return;
      }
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
static void drawPill(Bitmap& b, TextShaper& sh, const BlockLayout& bl, float s, float opacity = 1.f) {
  if (!bl.hasPill || opacity <= 0.f) return;
  RGBA fill = parseColor(bl.pillColor);
  fill.a *= opacity;
  float x = (bl.x + bl.pillX) * s, y = (bl.y + bl.pillY) * s, w = bl.pillW * s, h = bl.pillH * s;
  fillRoundRect(b, x, y, w, h, h / 2, fill);
  RGBA ink = luma(parseColor(bl.pillColor)) > 0.6f ? RGBA{0.07f, 0.07f, 0.08f, 1} : RGBA{1, 1, 1, 1};
  ink.a *= opacity;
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

struct DrawMotion {
  const CaptionMotion* motion = nullptr;
  double ms = 0;
  std::vector<std::string> words;
  bool typingLive = false;  // false on stills: paint the full publisher line
};

static void drawText(Bitmap& b, TextShaper& sh, const BlockLayout& bl, float s, DrawMotion* dm = nullptr) {
  RGBA ink = parseColor(bl.color);
  float pillOpacity = 1.f;
  if (dm && dm->motion && dm->motion->card == CardMotion::BreakingNews) pillOpacity = sampleBreakingBlink(*dm->motion, dm->ms).opacity;
  drawPill(b, sh, bl, s, pillOpacity);
  const RGBA hl = parseColor(bl.hlColor);
  const bool marker = bl.hlStyle != "text";
  const RGBA hlInk = marker ? (luma(hl) > 0.55f ? RGBA{0.07f, 0.07f, 0.07f, 1} : RGBA{1, 1, 1, 1}) : hl;
  float size = bl.fontSize * s;
  float baseline = (bl.y + bl.padTop) * s + sh.ascent(bl.family, bl.weight, size) * 0.92f;
  const bool pubHl = dm && dm->motion && dm->motion->highlight.active() && bl.role == "masthead";
  const bool typing = dm && dm->motion && dm->motion->typing && dm->typingLive && bl.role == "masthead";
  int wordBase = -1;
  int totalCp = 0;
  if (typing) for (auto& ln : bl.lines) totalCp += static_cast<int>(decodeUtf8(ln.text).size());
  const TypingSample ts = typing ? sampleTyping(*dm->motion, dm->ms, totalCp) : TypingSample{totalCp, false, true};
  int seenCp = 0;
  bool cursorDrawn = false;
  auto drawCaret = [&](float cx, float baseY) {
    if (!typing || !ts.cursor || cursorDrawn) return;
    float cw = std::max(1.6f, size * 0.08f);
    fillRect(b, cx, baseY - size * 0.82f, cw, size * 1.02f, ink.a > 0.2f ? ink : RGBA{1, 1, 1, 1});
    cursorDrawn = true;
  };
  for (auto& ln : bl.lines) {
    auto run = sh.shape(ln.text, bl.family, bl.weight, size, bl.tracking);
    float left = (bl.x + bl.padX) * s, avail = (bl.w - 2 * bl.padX) * s;
    float x = bl.align == "center" ? left + (avail - run.width) / 2 : bl.align == "right" ? left + avail - run.width : left;
    const bool marked = !ln.hl.empty() && ln.hl.size() == run.codepoints.size();
    auto wordIx = pubHl ? lineWordIndices(ln.text, wordBase) : std::vector<int>{};
    if (typing && !cursorDrawn && seenCp == ts.visible) drawCaret(x, baseline);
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
      RGBA c = marked && ln.hl[i] ? hlInk : ink;
      if (pubHl && i < wordIx.size() && wordIx[i] >= 0) {
        const int wi = wordIx[i];
        const std::string word = wi < static_cast<int>(dm->words.size()) ? dm->words[static_cast<size_t>(wi)] : std::string();
        if (wordHighlighted(dm->motion->highlight, wi, word)) c = highlightInk(dm->motion->highlight);
      }
      const bool show = !typing || seenCp < ts.visible;
      if (typing && !cursorDrawn && seenCp == ts.visible) drawCaret(x, baseline);
      if (show) {
        auto m = sh.rasterize(run.codepoints[i], bl.family, bl.weight, size);
        int dx = static_cast<int>(std::lround(x)) + m->left;
        int dy = static_cast<int>(std::lround(baseline)) - m->top;
        if (m->w > 0) blendMask(b, dx, dy, m->w, m->h, m->coverage.data(), c);
      }
      x += run.advances[i];
      ++seenCp;
    }
    if (typing && !cursorDrawn && seenCp == ts.visible) drawCaret(x, baseline);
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
    } else {  // enlarging: Catmull-Rom bicubic
      double c = (d + 0.5) * f - 0.5;
      int base = static_cast<int>(std::floor(c));
      s0 = std::clamp(base - 1, 0, src - 1); s1 = std::clamp(base + 2, 0, src - 1);
      for (int s = s0; s <= s1; ++s) ws.push_back(catmullRom(static_cast<float>(c - s)));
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
    if (py < b.originY || py >= b.originY + b.h) continue;
    const float* wt = ty.w.data() + static_cast<size_t>(j) * ty.maxTaps;
    for (int i = 0; i < dw; ++i) {
      int px = dx + i;
      if (px < b.originX || px >= b.originX + b.w) continue;
      float c4[4] = {0, 0, 0, 0};
      for (int k = 0; k < ty.count[j]; ++k) { const float* m = mid.data() + (static_cast<size_t>(ty.start[j] + k) * dw + i) * 4; for (int c = 0; c < 4; ++c) c4[c] += m[c] * wt[k]; }
      c4[3] = std::clamp(c4[3], 0.f, 255.f);
      for (int c = 0; c < 3; ++c) c4[c] = std::clamp(c4[c], 0.f, c4[3]);
      // signed distance to the rounded rect (negative inside)
      float qx = std::abs(i + 0.5f - hx) - (hx - r), qy = std::abs(j + 0.5f - hy) - (hy - r);
      float d = std::sqrt(std::max(qx, 0.f) * std::max(qx, 0.f) + std::max(qy, 0.f) * std::max(qy, 0.f)) + std::min(std::max(qx, qy), 0.f) - r;
      float inside = cov(d);
      if (inside <= 0) continue;
      float ring = std::clamp(inside - cov(d + stroke), 0.f, 1.f) * hairline.a;  // inner hairline
      float a = std::clamp(c4[3], 0.f, 255.f) / 255.f;
      uint8_t* dpx = b.at(px, py);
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
  const float W = static_cast<float>(b.logicalW()), H = static_cast<float>(b.logicalH());
  const std::string styleId = v.value("frame", std::string("newsroom"));
  const bool minimal = styleId != "newsroom";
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
      int x0 = std::max(b.originX, (int)std::floor(x)), y0 = std::max(b.originY, (int)std::floor(y));
      int x1 = std::min(b.originX + b.w, (int)std::ceil(x + s)), y1 = std::min(b.originY + b.h, (int)std::ceil(y + s));
      if (x1 > x0 && y1 > y0) {
        Bitmap lg; lg.resize(x1 - x0, y1 - y0);
        blitResampled(lg, *logo, x - x0, y - y0, s / logo->w, s / logo->h);
        for (int yy = y0; yy < y1; ++yy) {
          const uint8_t* lr = lg.row(yy - y0);
          for (int xx = x0; xx < x1; ++xx) {
            float dx = xx + .5f - cx, dy = yy + .5f - cy;
            float cov = std::clamp(r - std::sqrt(dx * dx + dy * dy) + 0.5f, 0.f, 1.f);
            if (cov <= 0) continue;
            const uint8_t* sp = lr + (xx - x0) * 4;
            float a = sp[3] / 255.f * cov;
            uint8_t* d = b.at(xx, yy);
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
  if (v.value("showFrame", false) && (styleId == "newsroom" || styleId == "minimal")) {
    Bitmap ring; ring.matchClip(b);
    float r = std::min({fRadius, frameB.w / 3, frameB.h / 3}), half = fStroke / 2;
    fillRoundRect(ring, frameB.x - half, frameB.y - half, frameB.w + fStroke, frameB.h + fStroke, r + half, {1, 1, 1, 1});
    float ix = frameB.x + half, iy = frameB.y + half, iw = frameB.w - fStroke, ih = frameB.h - fStroke, ir = std::max(0.f, r - half);
    for (int y = ring.originY; y < ring.originY + ring.h; ++y) {
      for (int x = ring.originX; x < ring.originX + ring.w; ++x) {
        float px = x + .5f, py = y + .5f;
        float dx = std::max(std::max(ix + ir - px, px - (ix + iw - ir)), 0.f), dy = std::max(std::max(iy + ir - py, py - (iy + ih - ir)), 0.f);
        bool inX = px > ix && px < ix + iw, inY = py > iy && py < iy + ih;
        float inside = inX && inY ? std::clamp(ir - std::sqrt(dx * dx + dy * dy) + 0.5f, 0.f, 1.f) : 0.f;
        if (dx == 0 && dy == 0 && inX && inY) inside = 1;
        bool gapCut = px < frameB.x + fGap - half && py > frameB.y + frameB.h - fGap + half;  // the open corner
        float keep = gapCut ? 0.f : 1.f - inside;
        uint8_t* p = ring.at(x, y);
        for (int k = 0; k < 4; ++k) p[k] = static_cast<uint8_t>(p[k] * keep);
      }
    }
    Bitmap shadow; shadow.matchClip(b);
    for (int y = ring.originY; y < ring.originY + ring.h; ++y) {
      if (y + 1 >= b.logicalH()) continue;
      if (!shadow.covers(ring.originX, y + 1)) continue;
      for (int x = ring.originX; x < ring.originX + ring.w; ++x) {
        if (!shadow.covers(x, y + 1)) continue;
        shadow.at(x, y + 1)[3] = static_cast<uint8_t>(ring.at(x, y)[3] * 0.4f);
      }
    }
    composite(b, shadow);
    for (size_t i = 0; i < ring.px.size(); ++i) ring.px[i] = static_cast<uint8_t>(ring.px[i] * 0.9f);
    composite(b, ring);
  }
  if (styleId == "magazine") return;  // the magazine masthead bar carries the brand and date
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

// Static (non-dragged) decorations of the Wave 2 card styles, drawn under the caption.
static void drawStyleUnder(Bitmap& b, const Json& doc, const std::string& style, const std::string& today, TextShaper& sh, float s) {
  if (doc["canvas"]["mode"] != "fixed") return;
  const float W = static_cast<float>(b.logicalW()), H = static_cast<float>(b.logicalH()), FW = W / s;
  const RGBA accent = parseColor(accentOf(doc));
  const bool video = doc.contains("video");
  if (style == "fullBleed") verticalGradient(b, H * 0.45f, H, {0.02f, 0.02f, 0.03f, 0}, {0.02f, 0.02f, 0.03f, 0.92f});
  else if (style == "splitScreen") {
    float top = std::round(H * kSplitPanelTop);
    fillRect(b, 0, top, W, H - top, accent);
    fillRect(b, 0, top, W, std::max(1.f, 3 * s), {1, 1, 1, 0.22f});
  } else if (style == "magazine") {
    float bar = magazineBarH(FW, H / s) * s, strip = magazineStripH(FW) * s;
    fillRect(b, 0, 0, W, bar, {0.043f, 0.047f, 0.06f, 0.94f});
    fillRect(b, 0, bar - std::max(2.f, 4 * s), W, std::max(2.f, 4 * s), accent);
    float size = std::round(bar * 0.36f), m = std::round(FW * 0.05f) * s;
    std::string brand = blockText(doc, "masthead");
    for (auto& ch : brand) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    drawRun(b, sh, brand, "figtree", 800, size, 0.06f, m, bar * 0.5f + size * 0.35f, {1, 1, 1, 1});
    std::string date = shortDate(video ? resolvedDate(doc["video"], today) : today);
    float dsz = std::round(size * 0.6f), dw = sh.shape(date, "figtree", 700, dsz, 0.08f).width;
    drawRun(b, sh, date, "figtree", 700, dsz, 0.08f, W - m - dw, bar * 0.5f + dsz * 0.35f, accent.a > 0 ? RGBA{1, 1, 1, 0.8f} : accent);
    fillRect(b, 0, H - strip, W, strip, {0.043f, 0.047f, 0.06f, 0.85f});
    if (!video) {
      std::string foot = blockText(doc, "footer");
      float fs = std::round(strip * 0.3f), fw = sh.shape(foot, "figtree", 700, fs, 0.04f).width;
      drawRun(b, sh, foot, "figtree", 700, fs, 0.04f, (W - fw) / 2, H - strip / 2 + fs * 0.35f, {1, 1, 1, 0.9f});
    }
  }
}

static bool styledCard(const std::string& style, bool video) {
  return style == "fullBleed" || style == "splitScreen" || style == "pullQuote" || style == "magazine" || (style == "minimal" && !video);
}

void Renderer::drawOverlay(Bitmap& out, const Json& doc, const std::string& today, float scale, unsigned layers) {
  TextShaper& sh = defaultShaper();
  Layout L = cachedLayout(doc, sh, 0, out.logicalW(), out.logicalH());
  Bitmap* bmp = &out;
  const CaptionMotion motion = captionMotionOf(doc);
  const double ms = animTimeMs(doc);
  const bool typingLive = doc.contains("_animMs") && doc["_animMs"].is_number();
  DrawMotion dm{&motion, ms, publisherWords(blockText(doc, "masthead")), typingLive};
  std::shared_ptr<const Image> logo;
  if (doc.contains("video") && (layers & (kLayerChromeUnder | kLayerChromeOver))) {
    const Json& lid = doc["video"].value("logoAssetId", Json());
    if (lid.is_string()) logo = loadAsset(lid.get<std::string>(), 512, 512);
  }
  const std::string style = cardStyle(doc);
  const bool styled = styledCard(style, doc.contains("video"));
  if (layers & kLayerChromeUnder) drawStyleUnder(*bmp, doc, style, today, sh, scale);
  if (doc.contains("video") && (layers & kLayerChromeUnder)) drawChrome(*bmp, doc, today, sh, logo.get(), 0);
  if (layers & kLayerCard) {  // everything that moves with the caption: shadow, card fills, quote, text
    const Json& sh_ = doc["overlay"]["shadow"];
    if (sh_.is_object() && (!styled || style == "pullQuote" || style == "minimal")) {
      RGBA c = parseColor(sh_["color"]);
      float blur = sh_["blur"].get<float>() * scale;
      fillRoundRect(*bmp, L.cardX * scale, (L.cardY + sh_["offsetY"].get<float>()) * scale, L.cardW * scale, L.cardH * scale, L.radius * scale, c, std::max(0.75f, blur / 2));
    }
    // Card: clip block fills to the rounded card.
    const RGBA accent = parseColor(accentOf(doc));
    std::string headFill = "#ffffff";
    for (auto& b : L.blocks) if (b.role == "headline") headFill = b.fill;
    Bitmap card; card.matchClip(*bmp);
    if (!styled) {
      // One card: opaque bands, each overlapping the next by a pixel, so the blue publisher bar and the white
      // headline box (and the footer band under it) touch with no photo seam from antialiased edges.
      for (auto& b : L.blocks) if (b.insideCard && b.fill != "transparent" && b.role != "credit") {
        const int x = static_cast<int>(std::lround(b.x * scale));
        const int y = static_cast<int>(std::lround(b.y * scale));
        const int w = std::max(1, static_cast<int>(std::lround(b.w * scale)));
        const int h = std::max(1, static_cast<int>(std::lround(b.h * scale))) + 1;
        RGBA fillC = parseColor(b.fill);
        fillRectSolid(card, x, y, w, h, fillC);
      }
    }
    else if (style == "pullQuote" || style == "minimal") fillRect(card, L.cardX * scale, L.cardY * scale, L.cardW * scale, L.cardH * scale + 1, parseColor(headFill));
    Bitmap mask; mask.matchClip(*bmp);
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
    if (styled && style == "pullQuote") {  // thin accent rules + oversized quotation mark
      float t = std::max(2.f, L.frameW * 0.004f) * scale, rw = L.cardW * 0.6f * scale, rx = (L.cardX + L.cardW * 0.2f) * scale;
      float inset = std::round(L.cardW * 0.035f) * scale;
      fillRect(*bmp, rx, L.cardY * scale + inset, rw, t, accent);
      fillRect(*bmp, rx, (L.cardY + L.cardH) * scale - inset - t, rw, t, accent);
      for (auto& b : L.blocks) if (b.role == "headline") {
        float size = b.fontSize * 2.4f * scale, qw = sh.shape("\xE2\x80\x9C", b.family, b.weight, size, 0).width;
        drawRun(*bmp, sh, "\xE2\x80\x9C", b.family, b.weight, size, 0, (L.cardX + L.cardW / 2) * scale - qw / 2, (b.y + b.padTop + b.fontSize * 0.5f) * scale, accent);
      }
    }
    for (auto& b0 : L.blocks) {
      if (!styled) {
        if (b0.role == "credit") continue;  // v2.2.5: source/credit row is not painted
        if (!b0.insideCard && b0.fill != "transparent") fillRect(*bmp, b0.x * scale, b0.y * scale, b0.w * scale, b0.h * scale, parseColor(b0.fill));
        drawText(*bmp, sh, b0, scale, &dm);
        continue;
      }
      BlockLayout b = b0;
      if (b.role == "credit") continue;  // v2.2.5: source/credit row is not painted
      if (!b.insideCard) { if (b.fill != "transparent") fillRect(*bmp, b.x * scale, b.y * scale, b.w * scale, b.h * scale, parseColor(b.fill)); drawText(*bmp, sh, b, scale, &dm); continue; }
      float maxW = 0; for (auto& ln : b.lines) maxW = std::max(maxW, ln.width);
      if (style == "pullQuote" || style == "minimal") {
        if (b.role == "masthead") b.color = accentOf(doc);
        else if (b.role == "footer") { b.color = "#6b7280"; if (style == "pullQuote" && !b.lines.empty()) b.lines[0].text = "\xE2\x80\x94 " + b.lines[0].text; }
      } else {
        b.color = b.role == "headline" ? "#ffffff" : b.role == "masthead" ? "#ffffff" : "rgba(255,255,255,0.85)";
        if (style == "fullBleed" && b.role == "masthead" && !b.lines.empty()) {  // crisp editorial badge
          b.align = "left";
          float pad = b.fontSize * 0.45f;
          fillRoundRect(*bmp, (b.x + b.padX - pad) * scale, (b.y + b.padTop * 0.5f) * scale, (maxW + 2 * pad) * scale, (b.h - b.padTop * 0.5f - b.padTop * 0.3f) * scale, b.fontSize * 0.3f * scale, accent);
        }
        if (style == "fullBleed" && b.role == "headline")
          fillRect(*bmp, (b.x + b.padX * 0.35f) * scale, (b.y + b.padTop * 0.6f) * scale, std::max(6.f, L.frameW * 0.009f) * scale, (b.h - b.padTop * 0.9f) * scale, accent);
        if (style == "splitScreen" && b.role == "masthead") {
          fillRect(*bmp, (b.x + b.padX) * scale, (b.y + b.h - 1) * scale, (b.w - 2 * b.padX) * scale, std::max(1.f, 2 * scale), {1, 1, 1, 0.25f});
          std::string date = shortDate(doc.contains("video") ? resolvedDate(doc["video"], today) : today);
          float ds = b.fontSize * 0.6f * scale, dw = sh.shape(date, "figtree", 700, ds, 0.06f).width;
          drawRun(*bmp, sh, date, "figtree", 700, ds, 0.06f, (b.x + b.w - b.padX) * scale - dw, (b.y + b.padTop) * scale + sh.ascent(b.family, b.weight, b.fontSize * scale) * 0.92f, {1, 1, 1, 0.75f});
          b.align = "left";
        }
        if (style == "magazine" && b.role == "headline") {
          BlockLayout shadow = b; shadow.color = "rgba(0,0,0,0.55)";
          float d = std::max(2.f, b.fontSize * 0.06f); shadow.x += d * 0.5f; shadow.y += d;
          drawText(*bmp, sh, shadow, scale, &dm);
          float uy = b.y + b.padTop + b.lineHeight * static_cast<float>(b.lines.size()) + b.fontSize * 0.1f;
          float uw = std::min(b.w - 2 * b.padX, L.cardW * 0.35f), ux = b.align == "center" ? b.x + (b.w - uw) / 2 : b.align == "right" ? b.x + b.w - b.padX - uw : b.x + b.padX;
          fillRect(*bmp, ux * scale, uy * scale, uw * scale, std::max(3.f, b.fontSize * 0.08f) * scale, accent);
        }
      }
      b.hasPill = b0.hasPill;
      drawText(*bmp, sh, b, scale, &dm);
    }
  }
  // chrome.ts paints the frame, brand and date over the caption
  if (doc.contains("video") && (layers & kLayerChromeOver)) drawChrome(*bmp, doc, today, sh, logo.get(), 1);
  if (layers & kLayerChromeOver) drawWatermark(*bmp, doc, sh, scale);  // stationary: never moves with the dragged card
}

int mastheadTypedChars(const Json& doc) {
  Layout L = cachedLayout(doc, defaultShaper(), 0, 0, 0);
  for (auto& b : L.blocks) if (b.role == "masthead") {
    int n = 0;
    for (auto& ln : b.lines) n += static_cast<int>(decodeUtf8(ln.text).size());
    return n;
  }
  return static_cast<int>(decodeUtf8(blockText(doc, "masthead")).size());
}

uint64_t overlayAnimStateKey(const Json& doc) {
  const CaptionMotion m = captionMotionOf(doc);
  if (!m.active()) return 0;
  const int chars = m.typing ? mastheadTypedChars(doc) : 0;
  return packOverlayAnimState(overlayAnimStateOf(m, animTimeMs(doc), chars));
}

std::shared_ptr<const Bitmap> Renderer::overlay(const Json& doc0, const std::string& today, float scale) {
  Json doc = doc0;
  uint64_t key = overlayCacheKey(doc, today, scale);
  if (auto hit = overlayBank_.find(key); hit != overlayBank_.end()) {
    overlay_ = hit->second;
    overlayKey_ = key;
    overlayLru_.remove(key);
    overlayLru_.push_front(key);
    return overlay_;
  }
  if (overlay_ && key == overlayKey_) return overlay_;
  Layout L = cachedLayout(doc, defaultShaper(), 0, 0, 0);
  auto bmp = std::make_shared<Bitmap>();
  bmp->resize(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  drawOverlay(*bmp, doc, today, scale, kLayerOverlay);
  overlay_ = bmp; overlayKey_ = key; ++rasterizations_;
  overlayBank_[key] = bmp;
  overlayLru_.remove(key);
  overlayLru_.push_front(key);
  overlayBankBytes_ += bmp->px.size();
  constexpr size_t kOverlayBankMax = 64;
  constexpr size_t kOverlayBankBytes = 48u * 1024u * 1024u;
  while ((!overlayLru_.empty()) && (overlayBank_.size() > kOverlayBankMax || overlayBankBytes_ > kOverlayBankBytes)) {
    const uint64_t drop = overlayLru_.back();
    overlayLru_.pop_back();
    auto it = overlayBank_.find(drop);
    if (it == overlayBank_.end()) continue;
    overlayBankBytes_ -= it->second ? it->second->px.size() : 0;
    overlayBank_.erase(it);
  }
  return overlay_;
}

void Renderer::renderLayer(const Json& doc, const std::string& today, float scale, unsigned layers, Bitmap& out) {
  Layout L = computeLayout(doc, defaultShaper());
  int w = std::max(1, static_cast<int>(std::lround(L.frameW * scale))), h = std::max(1, static_cast<int>(std::lround(L.frameH * scale)));
  if (out.w != w || out.h != h) out.resize(w, h); else std::fill(out.px.begin(), out.px.end(), 0);
  if (layers & kLayerBackground) drawBackground(doc, out);
  if (layers & kLayerOverlay) drawOverlay(out, doc, today, scale, layers & kLayerOverlay);
  if (layers & kLayerChromeOver) drawStickers(out, doc, scale);
}

void Renderer::renderFull(const Json& doc, const std::string& today, float scale, Bitmap& out) {
  auto ov = overlay(doc, today, scale);
  if (out.w != ov->w || out.h != ov->h) out.resize(ov->w, ov->h); else std::fill(out.px.begin(), out.px.end(), 0);
  drawBackground(doc, out);
  composite(out, *ov);
  drawStickers(out, doc, scale);
}

void Renderer::renderExact(const Json& doc, const std::string& today, int reqW, int reqH, Bitmap& out) {
  reqW = std::max(1, reqW); reqH = std::max(1, reqH);
  Layout L = cachedLayout(doc, defaultShaper(), 0, reqW, reqH);
  float scale = static_cast<float>(reqW) / std::max(1.f, L.frameW);
  Bitmap tmp;
  renderFull(doc, today, scale, tmp);
  out.resize(reqW, reqH);
  if (tmp.w == reqW && tmp.h == reqH) { out.px = tmp.px; return; }
  std::fill(out.px.begin(), out.px.end(), 0);
  Image img; img.w = tmp.w; img.h = tmp.h; img.px = tmp.px;
  blitResampled(out, img, 0.f, 0.f, static_cast<float>(reqW) / std::max(1, tmp.w), static_cast<float>(reqH) / std::max(1, tmp.h));
}

void Renderer::renderExactRect(const Json& doc, const std::string& today, int reqW, int reqH, int x, int y, int cw, int ch, Bitmap& out) {
  reqW = std::max(1, reqW); reqH = std::max(1, reqH);
  x = std::clamp(x, 0, reqW); y = std::clamp(y, 0, reqH);
  cw = std::clamp(cw, 0, reqW - x); ch = std::clamp(ch, 0, reqH - y);
  out.resize(std::max(1, cw), std::max(1, ch));
  if (cw <= 0 || ch <= 0) return;
  Layout L = cachedLayout(doc, defaultShaper(), 0, reqW, reqH);
  float scale = static_cast<float>(reqW) / std::max(1.f, L.frameW);
  const int natW = std::max(1, static_cast<int>(std::lround(L.frameW * scale)));
  const int natH = std::max(1, static_cast<int>(std::lround(L.frameH * scale)));
  auto rasterClip = [&](int frameW, int frameH, int rx, int ry, int rw, int rh, float sc, Bitmap& clip) {
    const int pad = 2;
    const int hx = std::max(0, rx - pad), hy = std::max(0, ry - pad);
    const int hx1 = std::min(frameW, rx + rw + pad), hy1 = std::min(frameH, ry + rh + pad);
    clip.resizeClip(frameW, frameH, hx, hy, hx1 - hx, hy1 - hy);
    drawBackground(doc, clip);
    drawOverlay(clip, doc, today, sc, kLayerOverlay);
    drawStickers(clip, doc, scale);
  };
  if (natW == reqW && natH == reqH) {
    Bitmap clip;
    rasterClip(reqW, reqH, x, y, cw, ch, scale, clip);
    for (int row = 0; row < ch; ++row)
      std::memcpy(out.row(row), clip.at(x, y + row), static_cast<size_t>(cw) * 4);
    ++rasterizations_;
    return;
  }
  // Aspect mismatch: raster only the mapped native dirty window (plus resample halo), never a full reqW x reqH frame.
  const float sx = static_cast<float>(reqW) / std::max(1, natW);
  const float sy = static_cast<float>(reqH) / std::max(1, natH);
  const int halo = std::max(8, static_cast<int>(std::ceil(std::max(natW / std::max(1.f, static_cast<float>(reqW)), natH / std::max(1.f, static_cast<float>(reqH))))) + 4);
  const int nx0 = std::clamp(static_cast<int>(std::floor(x / sx)) - halo, 0, natW);
  const int ny0 = std::clamp(static_cast<int>(std::floor(y / sy)) - halo, 0, natH);
  const int nx1 = std::clamp(static_cast<int>(std::ceil((x + cw) / sx)) + halo, 0, natW);
  const int ny1 = std::clamp(static_cast<int>(std::ceil((y + ch) / sy)) + halo, 0, natH);
  Bitmap nativeClip;
  rasterClip(natW, natH, nx0, ny0, std::max(1, nx1 - nx0), std::max(1, ny1 - ny0), scale, nativeClip);
  Image img;
  img.w = natW;
  img.h = natH;
  img.px.assign(static_cast<size_t>(natW) * natH * 4, 0);
  for (int row = 0; row < nativeClip.h; ++row) {
    std::memcpy(img.px.data() + (static_cast<size_t>(nativeClip.originY + row) * natW + nativeClip.originX) * 4,
                nativeClip.row(row), static_cast<size_t>(nativeClip.w) * 4);
  }
  Bitmap resampled;
  resampled.resizeClip(reqW, reqH, x, y, cw, ch);
  blitResampled(resampled, img, 0.f, 0.f, sx, sy);
  for (int row = 0; row < ch; ++row)
    std::memcpy(out.row(row), resampled.row(row), static_cast<size_t>(cw) * 4);
  ++rasterizations_;
}

int overlayDirtyRects(const Json& doc, uint64_t prevKey, double animMs, int reqW, int reqH, OverlayDirtyRect out[2]) {
  if (!out || reqW <= 0 || reqH <= 0) return 0;
  Json live = doc;
  if (animMs >= 0) live["_animMs"] = animMs;
  const uint64_t nextKey = overlayAnimStateKey(live);
  if (nextKey == prevKey) return 0;
  const CaptionMotion m = captionMotionOf(live);
  if (!m.active()) return 0;
  Layout L = cachedLayout(live, defaultShaper(), 0, reqW, reqH);
  const float sx = static_cast<float>(reqW) / std::max(1.f, L.frameW);
  const float sy = static_cast<float>(reqH) / std::max(1.f, L.frameH);
  const bool prevPill = (prevKey & 1ull) != 0;
  const bool nextPill = (nextKey & 1ull) != 0;
  const bool prevCursor = (prevKey & 2ull) != 0;
  const bool nextCursor = (nextKey & 2ull) != 0;
  const int prevChars = static_cast<int>(prevKey >> 2);
  const int nextChars = static_cast<int>(nextKey >> 2);
  const bool pillChanged = m.card == CardMotion::BreakingNews && prevPill != nextPill;
  const bool typeChanged = m.typing && (prevChars != nextChars || prevCursor != nextCursor);
  auto padClamp = [&](float fx, float fy, float fw, float fh) {
    OverlayDirtyRect r;
    const int pad = 12;
    int x0 = static_cast<int>(std::floor(fx * sx)) - pad;
    int y0 = static_cast<int>(std::floor(fy * sy)) - pad;
    int x1 = static_cast<int>(std::ceil((fx + fw) * sx)) + pad;
    int y1 = static_cast<int>(std::ceil((fy + fh) * sy)) + pad;
    x0 = std::clamp(x0, 0, reqW); y0 = std::clamp(y0, 0, reqH);
    x1 = std::clamp(x1, 0, reqW); y1 = std::clamp(y1, 0, reqH);
    r.x = x0; r.y = y0; r.w = std::max(0, x1 - x0); r.h = std::max(0, y1 - y0);
    return r;
  };
  OverlayDirtyRect pill{}, bar{};
  bool havePill = false, haveBar = false;
  for (auto& b : L.blocks) {
    if (b.role == "headline" && b.hasPill) {
      pill = padClamp(b.x + b.pillX, b.y + b.pillY, b.pillW, b.pillH);
      havePill = pill.w > 0 && pill.h > 0;
    }
    if (b.role == "masthead") {
      bar = padClamp(b.x, b.y, b.w, b.h);
      haveBar = bar.w > 0 && bar.h > 0;
    }
  }
  auto overlaps = [](const OverlayDirtyRect& a, const OverlayDirtyRect& b) {
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
  };
  auto unite = [](const OverlayDirtyRect& a, const OverlayDirtyRect& b) {
    OverlayDirtyRect u;
    const int x0 = std::min(a.x, b.x), y0 = std::min(a.y, b.y);
    const int x1 = std::max(a.x + a.w, b.x + b.w), y1 = std::max(a.y + a.h, b.y + b.h);
    u.x = x0; u.y = y0; u.w = x1 - x0; u.h = y1 - y0;
    return u;
  };
  int n = 0;
  if (pillChanged && havePill) out[n++] = pill;
  if (typeChanged && haveBar) out[n++] = bar;
  if (n == 2 && overlaps(out[0], out[1])) { out[0] = unite(out[0], out[1]); n = 1; }
  if (n == 0) {
    out[0] = OverlayDirtyRect{0, 0, reqW, reqH};
    return 1;
  }
  return n;
}

// Still PNG scale for a fixed-size canvas. Videos (and designs without a photo) export at the canvas pixel size. A photo post
// renders at up to 2x so a high-resolution source keeps its native sharpness instead of being area-averaged down to 1080 px.
float Renderer::losslessStillScale(const Json& doc) {
  if (doc.value("kind", std::string()) == "video") return 1.f;
  const Json& bg = doc["canvas"]["background"];
  if (bg.value("type", std::string()) != "image" || !bg["assetId"].is_string()) return 1.f;
  auto p = assetPaths_.find(bg["assetId"].get<std::string>());
  if (p == assetPaths_.end()) return 1.f;
  int w = 0, h = 0, n = 0;
  if (!stbi_info(p->second.c_str(), &w, &h, &n) || w <= 0 || h <= 0) return 1.f;
  const float cw = doc["canvas"].value("width", 1080.f), ch = doc["canvas"].contains("height") && doc["canvas"]["height"].is_number() ? doc["canvas"]["height"].get<float>() : cw * 16 / 9;
  const float k = std::max(cw / w, ch / h);  // image px -> canvas px at ratio 1 (cover fit)
  return std::clamp(1.f / std::max(k, 1e-3f), 1.f, 2.f);
}

bool Renderer::renderPng(const Json& doc, const std::string& today, const std::string& path) {
  float scale = doc["export"]["pixelRatio"].get<float>();
  if (doc["canvas"]["mode"] == "fixed") scale = losslessStillScale(doc);  // fixed graphics: canvas pixels, raised so a high-res photo is never downscaled
  Layout L = computeLayout(doc, defaultShaper());
  auto lease = pool_.acquire(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  renderFull(doc, today, scale, *lease);
  return writePng(*lease, path);
}

bool Renderer::renderBackgroundPng(const Json& doc, const std::string& today, const std::string& path) {
  float scale = doc["export"]["pixelRatio"].get<float>();
  if (doc["canvas"]["mode"] == "fixed") scale = losslessStillScale(doc);
  Layout L = computeLayout(doc, defaultShaper());
  auto lease = pool_.acquire(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  renderLayer(doc, today, scale, kLayerBackground, *lease);
  return writePng(*lease, path);
}

bool Renderer::renderStickersPng(const Json& doc0, const Json& ids, const std::string& path) {
  Json doc = doc0;
  if (ids.is_array() && doc.contains("overlays") && doc["overlays"].is_array()) {
    Json keep = Json::array();
    for (auto& o : doc["overlays"]) for (auto& id : ids) if (o.contains("id") && o["id"] == id) { keep.push_back(o); break; }
    doc["overlays"] = keep;
  }
  float scale = doc["export"]["pixelRatio"].get<float>();
  if (doc["canvas"]["mode"] == "fixed") scale = losslessStillScale(doc);
  Layout L = computeLayout(doc, defaultShaper());
  auto lease = pool_.acquire(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  std::fill(lease->px.begin(), lease->px.end(), 0);
  drawStickers(*lease, doc, scale);
  return writePng(*lease, path);
}

// v2.2.3 Wave 3D: branded intro / outro stinger card (full frame, opaque): dark-to-accent gradient, optional logo, brand title,
// accent rule and a "Follow @handle" line. Opts: width, height, kind ("intro" | "outro"), title, subtitle, accent, logoPath.
bool Renderer::renderStingerPng(const Json& o, const std::string& path) {
  auto inum = [&](const char* k, int d) { return o.contains(k) && o[k].is_number() ? static_cast<int>(o[k].get<double>()) : d; };
  int W = std::clamp(inum("width", 1080), 64, 4096), H = std::clamp(inum("height", 1920), 64, 4096);
  W -= W % 2; H -= H % 2;
  std::string title = o.value("title", std::string("Chameleon")), sub = o.value("subtitle", std::string());
  RGBA accent = parseColor(o.value("accent", std::string("#0750ad")));
  if (accent.a <= 0) accent = parseColor("#0750ad");
  Bitmap b; b.resize(W, H);
  RGBA top{11 / 255.f, 13 / 255.f, 18 / 255.f, 1};
  for (int y = 0; y < H; ++y) {
    float t = static_cast<float>(y) / std::max(1, H - 1) * 0.55f;
    RGBA c{top.r + (accent.r - top.r) * t, top.g + (accent.g - top.g) * t, top.b + (accent.b - top.b) * t, 1};
    fillRect(b, 0, static_cast<float>(y), static_cast<float>(W), 1, c);
  }
  TextShaper& sh = defaultShaper();
  float cy = H * 0.46f;
  std::string logo = o.value("logoPath", std::string());
  if (!logo.empty()) {
    setAsset("__stinger_logo", logo);
    float box = std::round(std::min(W, H) * 0.24f);
    if (auto img = loadAsset("__stinger_logo", static_cast<int>(box), static_cast<int>(box)); img && img->w > 0 && img->h > 0) {
      float s = std::min(box / img->w, box / img->h), w = img->w * s, h = img->h * s;
      blitResampled(b, *img, std::round((W - w) / 2), std::round(cy - box * 0.62f - h), s, s);
      cy += box * 0.25f;
    }
    assetPaths_.erase("__stinger_logo");
  }
  float size = std::round(W * 0.085f), maxW = W * 0.86f;
  while (size > 18 && sh.shape(title, "figtree", 800, size, 0.02f).width > maxW) size -= 2;
  float tw = sh.shape(title, "figtree", 800, size, 0.02f).width;
  drawRun(b, sh, title, "figtree", 800, size, 0.02f, std::round((W - tw) / 2), std::round(cy + size * 0.35f), {1, 1, 1, 1});
  float ruleW = std::round(W * 0.18f), ruleH = std::max(4.f, std::round(W * 0.008f));
  fillRoundRect(b, std::round((W - ruleW) / 2), std::round(cy + size * 0.85f), ruleW, ruleH, ruleH / 2, accent);
  if (!sub.empty()) {
    float ss = std::round(W * 0.045f);
    while (ss > 14 && sh.shape(sub, "figtree", 700, ss, 0.02f).width > maxW) ss -= 2;
    float sw = sh.shape(sub, "figtree", 700, ss, 0.02f).width;
    drawRun(b, sh, sub, "figtree", 700, ss, 0.02f, std::round((W - sw) / 2), std::round(cy + size * 0.85f + ruleH + ss * 1.6f), {1, 1, 1, 0.86f});
  }
  return writePng(b, path);
}
}  // namespace cc
