#pragma once
#include <algorithm>
#include <atomic>
#include <map>
#include <mutex>
#include "layout/layout.hpp"
#include "render/bitmap.hpp"

namespace cc {
struct Image { int w = 0, h = 0; std::vector<uint8_t> px; };  // premultiplied RGBA
// High-quality scaled "over" blit (box when shrinking, bilinear when enlarging); out(x,y) <- img((x-ox)/sx, (y-oy)/sy).
void blitResampled(Bitmap& out, const Image& img, float ox, float oy, float sx, float sy);

class Renderer {
 public:
  explicit Renderer(size_t poolBuffers) : pool_(std::clamp<size_t>(poolBuffers, 2, 4)) {}
  void setAsset(const std::string& id, const std::string& path);
  // The caption overlay (card, text, video chrome) is cached and re-rasterized only when
  // the caption/style changes, never per video frame.
  std::shared_ptr<const Bitmap> overlay(const Json& doc, const std::string& today, float scale);
  void renderFull(const Json& doc, const std::string& today, float scale, Bitmap& out);
  bool renderPng(const Json& doc, const std::string& today, const std::string& path);
  uint64_t overlayRasterizations() const { return rasterizations_; }
  BitmapPool& pool() { return pool_; }
  std::mutex& mutex() { return m_; }
 private:
  void drawBackground(const Json& doc, Bitmap& out);
  std::shared_ptr<const Image> loadAsset(const std::string& id, int maxW, int maxH);
  BitmapPool pool_;
  std::map<std::string, std::string> assetPaths_;
  std::map<std::string, std::shared_ptr<const Image>> assetCache_;  // downsampled proxies
  uint64_t overlayKey_ = 0;
  std::shared_ptr<const Bitmap> overlay_;
  std::atomic<uint64_t> rasterizations_{0};
  std::mutex m_;
};

void drawQuoteImage(Bitmap& b, const Image& img, float x, float y, float w, float h, float radius, RGBA hairline, float stroke);
uint64_t overlayCacheKey(const Json& doc, const std::string& today, float scale);
}  // namespace cc
