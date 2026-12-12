#include "render/renderer.hpp"
#include <algorithm>
#include <cmath>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_WINDOWS_UTF8
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#include "stb_image.h"

namespace cc {
uint64_t overlayCacheKey(const Json& doc, const std::string& today, float scale) {
  Json k = doc;
  k.erase("updatedAt"); k.erase("name");
  if (k.contains("video")) for (auto f : {"trimStart", "trimEnd", "sourceDuration"}) k["video"].erase(f);  // trim never re-rasterizes
  if (k["canvas"]["background"]["type"] == "image") k["canvas"]["background"].erase("assetId");
  return fnv1a(k.dump() + "|" + std::to_string(registeredFontCount()) + "|" + resolvedDate(doc.value("video", Json()), today) + "|" + std::to_string(scale));
}

void Renderer::setAsset(const std::string& id, const std::string& path) {
  std::lock_guard<std::mutex> l(m_);
  assetPaths_[id] = path;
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
      for (int y = 0; y < out.h; ++y) {
        int sy = static_cast<int>((y - oy) / s);
        if (sy < 0 || sy >= img->h) continue;
        uint8_t* row = out.row(y);
        for (int x = 0; x < out.w; ++x) {
          int sx = static_cast<int>((x - ox) / s);
          if (sx < 0 || sx >= img->w) continue;
          const uint8_t* sp = img->px.data() + (static_cast<size_t>(sy) * img->w + sx) * 4;
          int ia = 255 - sp[3];
          for (int k = 0; k < 4; ++k) row[x * 4 + k] = static_cast<uint8_t>(sp[k] + row[x * 4 + k] * ia / 255);
        }
      }
    }
  }
  if (type == "image" && bg.value("scrim", false)) verticalGradient(out, out.h * 0.45f, static_cast<float>(out.h), {0, 0, 0, 0}, {0, 0, 0, 0.55f});
}

static void drawText(Bitmap& b, TextShaper& sh, const BlockLayout& bl, float s) {
  RGBA ink = parseColor(bl.color);
  float size = bl.fontSize * s;
  float baseline = (bl.y + bl.padTop) * s + sh.ascent(bl.family, bl.weight, size) * 0.92f;
  for (auto& ln : bl.lines) {
    auto run = sh.shape(ln.text, bl.family, bl.weight, size, bl.tracking);
    float left = (bl.x + bl.padX) * s, avail = (bl.w - 2 * bl.padX) * s;
    float x = bl.align == "center" ? left + (avail - run.width) / 2 : bl.align == "right" ? left + avail - run.width : left;
    for (size_t i = 0; i < run.codepoints.size(); ++i) {
      auto m = sh.rasterize(run.codepoints[i], bl.family, bl.weight, size);
      if (m->w > 0) blendMask(b, static_cast<int>(std::lround(x)) + m->left, static_cast<int>(std::lround(baseline)) - m->top, m->w, m->h, m->coverage.data(), ink);
      x += run.advances[i];
    }
    baseline += bl.lineHeight * s;
  }
}

static void drawChrome(Bitmap& b, const Json& doc, const std::string& today, TextShaper& sh) {
  const Json& v = doc["video"];
  float W = static_cast<float>(b.w), H = static_cast<float>(b.h);
  bool minimal = v["frame"] == "minimal";
  float g = v["gradient"].get<float>() / 100.f;
  verticalGradient(b, H * (minimal ? 0.58f : 0.66f), H, {0, 0, 0, 0}, {0, 0, 0, 0.85f * g});
  float margin = std::round(W * (minimal ? 0.046f : 0.04f));
  RGBA white{1, 1, 1, 1};
  if (v["showFrame"].get<bool>()) {
    float stroke = minimal ? std::max(1.5f, W * 0.0018f) : std::round(W * 6 / 1080);
    float fx = minimal ? std::round(margin * 0.55f) : margin, fw = W - 2 * fx, fh = H - 2 * fx, r = std::round(W * (minimal ? 0.02f : 0.028f));
    Bitmap ring; ring.resize(b.w, b.h);
    fillRoundRect(ring, fx, fx, fw, fh, r, {1, 1, 1, 0.92f});
    // punch the inside to leave only the stroke
    for (int y = 0; y < ring.h; ++y) for (int x = 0; x < ring.w; ++x) {
      float dx = std::max(std::abs(x + .5f - W / 2) - (fw / 2 - stroke - r), 0.f), dy = std::max(std::abs(y + .5f - H / 2) - (fh / 2 - stroke - r), 0.f);
      if (std::sqrt(dx * dx + dy * dy) < r - 0.5f) std::fill_n(ring.row(y) + x * 4, 4, uint8_t{0});
    }
    composite(b, ring);
  }
  auto label = [&](const std::string& t, float x, float y, float h, RGBA fill, RGBA ink, float wmax) {
    float size = h * 0.5f;
    auto run = sh.shape(t, "figtree", 700, size, 0.02f);
    float w = std::min(wmax, run.width + h * 0.6f);
    fillRoundRect(b, x, y, w, h, h * 0.18f, fill);
    float px = x + h * 0.3f, base = y + h * 0.5f + size * 0.35f;
    for (size_t i = 0; i < run.codepoints.size(); ++i) {
      auto m = sh.rasterize(run.codepoints[i], "figtree", 700, size);
      if (m->w > 0) blendMask(b, static_cast<int>(px) + m->left, static_cast<int>(base) - m->top, m->w, m->h, m->coverage.data(), ink);
      px += run.advances[i];
    }
  };
  if (v["showBrand"].get<bool>()) label(v["brandName"], margin, margin + std::round(W * 0.012f), std::round(W * (minimal ? 0.042f : 0.11f)), parseColor(v["dateStrip"]), white, W * 0.48f);
  if (v["showDate"].get<bool>()) {
    std::string d = resolvedDate(v, today);
    float dw = std::round(W * (minimal ? 0.3f : 0.155f)), dh = std::round(W * (minimal ? 0.042f : 0.2f));
    float dx = W - margin - dw, dy = margin + (minimal ? 0 : std::round(W * 0.02f));
    fillRoundRect(b, dx, dy, dw, dh, W * 0.012f, white);
    fillRect(b, dx, dy, dw, std::round(dh * 0.22f), parseColor(v["dateStrip"]));
    label(d.size() >= 10 ? d.substr(8, 2) + "/" + d.substr(5, 2) : d, dx, dy + dh * 0.35f, dh * 0.4f, {0, 0, 0, 0}, parseColor(v["dateInk"]), dw);
  }
  if (v["showBug"].get<bool>()) {
    float bh = std::round(W * (minimal ? 0.042f : 0.052f)), x = W - margin;
    int n = 0;
    for (auto id : kSocials) if (v["socials"].value(id, false)) ++n;
    x -= n * (bh * 1.15f);
    for (auto id : kSocials) if (v["socials"].value(id, false)) { fillRoundRect(b, x, H - margin - bh, bh, bh, bh / 2, {1, 1, 1, 0.9f}); x += bh * 1.15f; }
    if (!v["footerText"].get<std::string>().empty()) label(v["footerText"], margin, H - margin - bh, bh, {0, 0, 0, 0.35f}, white, W * 0.4f);
  }
}

std::shared_ptr<const Bitmap> Renderer::overlay(const Json& doc, const std::string& today, float scale) {
  uint64_t key = overlayCacheKey(doc, today, scale);
  if (overlay_ && key == overlayKey_) return overlay_;
  TextShaper& sh = defaultShaper();
  Layout L = computeLayout(doc, sh);
  auto bmp = std::make_shared<Bitmap>();
  bmp->resize(std::max(1, static_cast<int>(std::lround(L.frameW * scale))), std::max(1, static_cast<int>(std::lround(L.frameH * scale))));
  if (doc.contains("video")) drawChrome(*bmp, doc, today, sh);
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
  for (auto& b : L.blocks) {
    if (!b.insideCard && b.fill != "transparent") fillRect(*bmp, b.x * scale, b.y * scale, b.w * scale, b.h * scale, parseColor(b.fill));
    drawText(*bmp, sh, b, scale);
  }
  overlay_ = bmp; overlayKey_ = key; ++rasterizations_;
  return overlay_;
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
