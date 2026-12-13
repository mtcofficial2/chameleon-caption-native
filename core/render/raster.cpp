#include "render/bitmap.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBIW_WINDOWS_UTF8
#include "stb_image_write.h"

namespace cc {
RGBA parseColor(const std::string& s) {
  RGBA c;
  if (s.empty() || s == "transparent") return c;
  if (s[0] == '#') {
    std::string h = s.substr(1);
    if (h.size() == 3) h = std::string{h[0], h[0], h[1], h[1], h[2], h[2]};
    if (h.size() != 6) return c;
    unsigned v = static_cast<unsigned>(std::strtoul(h.c_str(), nullptr, 16));
    return {((v >> 16) & 255) / 255.f, ((v >> 8) & 255) / 255.f, (v & 255) / 255.f, 1.f};
  }
  float r = 0, g = 0, b = 0, a = 1;
  if (std::sscanf(s.c_str(), "rgba(%f,%f,%f,%f)", &r, &g, &b, &a) >= 3 || std::sscanf(s.c_str(), "rgba(%f, %f, %f, %f)", &r, &g, &b, &a) >= 3 ||
      std::sscanf(s.c_str(), "rgb(%f,%f,%f)", &r, &g, &b) == 3)
    return {r / 255.f, g / 255.f, b / 255.f, a};
  return c;
}

BitmapPool::Lease BitmapPool::acquire(int w, int h) {
  std::unique_lock<std::mutex> l(m_);
  cv_.wait(l, [&] { return inFlight_ < capacity_; });
  std::unique_ptr<Bitmap> b;
  if (!free_.empty()) { b = std::move(free_.back()); free_.pop_back(); }
  else { b = std::make_unique<Bitmap>(); ++allocated_; }
  ++inFlight_;
  peak_ = std::max(peak_, inFlight_);
  l.unlock();
  if (b->w != w || b->h != h) b->resize(w, h); else std::fill(b->px.begin(), b->px.end(), 0);
  return Lease(b.release(), Deleter{this});
}
void BitmapPool::release(Bitmap* b) {
  { std::lock_guard<std::mutex> l(m_); free_.emplace_back(b); --inFlight_; }
  cv_.notify_one();
}

static inline void over(uint8_t* p, RGBA c, float cov) {
  float a = c.a * cov;
  if (a <= 0) return;
  float ia = 1 - a;
  p[0] = static_cast<uint8_t>(std::lround(c.r * a * 255 + p[0] * ia));
  p[1] = static_cast<uint8_t>(std::lround(c.g * a * 255 + p[1] * ia));
  p[2] = static_cast<uint8_t>(std::lround(c.b * a * 255 + p[2] * ia));
  p[3] = static_cast<uint8_t>(std::lround(a * 255 + p[3] * ia));
}

void fillRoundRect(Bitmap& b, float x, float y, float w, float h, float r, RGBA c, float soft) {
  if (c.a <= 0 || w <= 0 || h <= 0) return;
  r = std::min(r, std::min(w, h) / 2);
  int x0 = std::max(0, static_cast<int>(std::floor(x - soft))), x1 = std::min(b.w, static_cast<int>(std::ceil(x + w + soft)));
  int y0 = std::max(0, static_cast<int>(std::floor(y - soft))), y1 = std::min(b.h, static_cast<int>(std::ceil(y + h + soft)));
  float cx = x + w / 2, cy = y + h / 2, hw = w / 2 - r, hh = h / 2 - r;
  for (int py = y0; py < y1; ++py) {
    uint8_t* row = b.row(py);
    for (int px = x0; px < x1; ++px) {
      float qx = std::abs(px + 0.5f - cx) - hw, qy = std::abs(py + 0.5f - cy) - hh;
      float ox = std::max(qx, 0.f), oy = std::max(qy, 0.f);
      float d = std::sqrt(ox * ox + oy * oy) + std::min(std::max(qx, qy), 0.f) - r;  // signed distance
      float cov = std::clamp(0.5f - d / (2 * soft), 0.f, 1.f);
      if (cov > 0) over(row + px * 4, c, cov);
    }
  }
}

void fillRect(Bitmap& b, float x, float y, float w, float h, RGBA c) { fillRoundRect(b, x, y, w, h, 0, c, 0.5f); }

void fillRectSolid(Bitmap& b, int x, int y, int w, int h, RGBA c) {
  if (c.a <= 0 || w <= 0 || h <= 0) return;
  const int x0 = std::max(0, x), y0 = std::max(0, y);
  const int x1 = std::min(b.w, x + w), y1 = std::min(b.h, y + h);
  const float a = c.a;
  const uint8_t pr = static_cast<uint8_t>(std::lround(c.r * a * 255));
  const uint8_t pg = static_cast<uint8_t>(std::lround(c.g * a * 255));
  const uint8_t pb = static_cast<uint8_t>(std::lround(c.b * a * 255));
  const uint8_t pa = static_cast<uint8_t>(std::lround(a * 255));
  for (int py = y0; py < y1; ++py) {
    uint8_t* row = b.row(py);
    for (int px = x0; px < x1; ++px) {
      uint8_t* p = row + px * 4;
      p[0] = pr; p[1] = pg; p[2] = pb; p[3] = pa;
    }
  }
}

void blendMask(Bitmap& b, int x, int y, int mw, int mh, const uint8_t* cov, RGBA c) {
  for (int j = 0; j < mh; ++j) {
    int py = y + j;
    if (py < 0 || py >= b.h) continue;
    uint8_t* row = b.row(py);
    for (int i = 0; i < mw; ++i) {
      int px = x + i;
      if (px < 0 || px >= b.w) continue;
      uint8_t m = cov[static_cast<size_t>(j) * mw + i];
      if (m) over(row + px * 4, c, m / 255.f);
    }
  }
}

void composite(Bitmap& dst, const Bitmap& src, int dx, int dy) {
  for (int y = 0; y < src.h; ++y) {
    int py = y + dy;
    if (py < 0 || py >= dst.h) continue;
    const uint8_t* s = src.px.data() + static_cast<size_t>(y) * src.w * 4;
    uint8_t* d = dst.row(py);
    for (int x = 0; x < src.w; ++x) {
      int px = x + dx;
      if (px < 0 || px >= dst.w) continue;
      const uint8_t* sp = s + x * 4;
      if (!sp[3]) continue;
      uint8_t* dp = d + px * 4;
      int ia = 255 - sp[3];
      for (int k = 0; k < 4; ++k) dp[k] = static_cast<uint8_t>(sp[k] + (dp[k] * ia + 127) / 255);
    }
  }
}

void verticalGradient(Bitmap& b, float y0, float y1, RGBA top, RGBA bottom) {
  int a = std::max(0, static_cast<int>(y0)), z = std::min(b.h, static_cast<int>(y1));
  for (int y = a; y < z; ++y) {
    float t = (y - y0) / std::max(1.f, y1 - y0);
    RGBA c{top.r + (bottom.r - top.r) * t, top.g + (bottom.g - top.g) * t, top.b + (bottom.b - top.b) * t, top.a + (bottom.a - top.a) * t};
    uint8_t* row = b.row(y);
    for (int x = 0; x < b.w; ++x) over(row + x * 4, c, 1.f);
  }
}

bool writePng(const Bitmap& b, const std::string& path) {
  std::vector<uint8_t> straight(b.px.size());
  for (size_t i = 0; i < b.px.size(); i += 4) {
    uint8_t a = b.px[i + 3];
    for (int k = 0; k < 3; ++k) straight[i + k] = a ? static_cast<uint8_t>(std::min(255, (b.px[i + k] * 255 + a / 2) / a)) : 0;
    straight[i + 3] = a;
  }
  return stbi_write_png(path.c_str(), b.w, b.h, 4, straight.data(), b.w * 4) != 0;
}
}  // namespace cc
