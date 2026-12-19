#pragma once
#include <algorithm>
#include <atomic>
#include <list>
#include <map>
#include <mutex>
#include "layout/layout.hpp"
#include "render/bitmap.hpp"
#include "render/caption_motion.hpp"

namespace cc {
struct Image { int w = 0, h = 0; std::vector<uint8_t> px; };  // premultiplied RGBA
// High-quality scaled "over" blit (box when shrinking, bilinear when enlarging); out(x,y) <- img((x-ox)/sx, (y-oy)/sy).
void blitResampled(Bitmap& out, const Image& img, float ox, float oy, float sx, float sy);
// v2.2.1: the main background image rotated / mirrored by a bgTransform (new image, same premultiplied RGBA).
std::shared_ptr<const Image> transformImage(const Image& src, const BgTransform& t);

// Layer bits for split rendering. Drawing order is fixed: background, chrome under the caption,
// the caption card (shadow, fills, quote image, text), chrome over the caption. Compositing the
// layers in that order reproduces renderFull(); the editor drags the card layer on the GPU.
enum : unsigned {
  kLayerBackground = 1u, kLayerChromeUnder = 2u, kLayerCard = 4u, kLayerChromeOver = 8u,
  kLayerOverlay = kLayerChromeUnder | kLayerCard | kLayerChromeOver, kLayerAll = kLayerBackground | kLayerOverlay,
};

class Renderer {
 public:
  explicit Renderer(size_t poolBuffers) : pool_(std::clamp<size_t>(poolBuffers, 2, 4)) {}
  void setAsset(const std::string& id, const std::string& path);
  // The caption overlay (card, text, video chrome) is cached and re-rasterized only when
  // the caption/style changes, never per video frame.
  std::shared_ptr<const Bitmap> overlay(const Json& doc, const std::string& today, float scale);
  void renderFull(const Json& doc, const std::string& today, float scale, Bitmap& out);
  // Renders only the selected layers (kLayer* bits) into a fresh frame-sized transparent bitmap.
  void renderLayer(const Json& doc, const std::string& today, float scale, unsigned layers, Bitmap& out);
  // Exact pixel size for MP4 overlay frames: never truncates a 1 px rounding mismatch.
  void renderExact(const Json& doc, const std::string& today, int reqW, int reqH, Bitmap& out);
  // Same rasterizer as renderExact, writing only the clipped window (x,y,w,h) in output pixels.
  void renderExactRect(const Json& doc, const std::string& today, int reqW, int reqH, int x, int y, int cw, int ch, Bitmap& out);
  bool renderPng(const Json& doc, const std::string& today, const std::string& path);
  // Photo / background only (no caption card), used when slideshow captions are re-rastered per frame.
  bool renderBackgroundPng(const Json& doc, const std::string& today, const std::string& path);
  // v2.2.2: only the stickers whose ids are listed (all when ids is not an array), on a transparent frame at the PNG export scale.
  bool renderStickersPng(const Json& doc, const Json& ids, const std::string& path);
  // v2.2.3: branded intro / outro stinger card PNG (opaque, opts.width x opts.height).
  bool renderStingerPng(const Json& opts, const std::string& path);
  uint64_t overlayRasterizations() const { return rasterizations_; }
  BitmapPool& pool() { return pool_; }
  std::mutex& mutex() { return m_; }
 private:
  void drawBackground(const Json& doc, Bitmap& out);
  void drawMedia(const Json& doc, Bitmap& out);
  bool drawCompare(const Json& doc, Bitmap& out);
  void drawStickers(Bitmap& out, const Json& doc, float scale);
  void drawOverlay(Bitmap& out, const Json& doc, const std::string& today, float scale, unsigned layers);
  float losslessStillScale(const Json& doc);
  std::shared_ptr<const Image> loadAsset(const std::string& id, int maxW, int maxH);
  std::shared_ptr<const Image> transformedAsset(const std::shared_ptr<const Image>& img, const std::string& id, const BgTransform& t);
  BitmapPool pool_;
  std::map<std::string, std::string> assetPaths_;
  std::map<std::string, std::shared_ptr<const Image>> assetCache_;  // downsampled proxies
  uint64_t overlayKey_ = 0;
  std::shared_ptr<const Bitmap> overlay_;
  std::map<uint64_t, std::shared_ptr<const Bitmap>> overlayBank_;  // blink keeps 2 frames; typing keeps recent states
  std::list<uint64_t> overlayLru_;
  size_t overlayBankBytes_ = 0;
  std::atomic<uint64_t> rasterizations_{0};
  std::mutex m_;
};

void drawQuoteImage(Bitmap& b, const Image& img, float x, float y, float w, float h, float radius, RGBA hairline, float stroke);
// Wave 2 Phase C: blur / pixelate inside each normalized privacy box (pixels outside untouched) and the colour grade.
void applyPrivacyBoxes(Bitmap& out, const Json& boxes);
void applyGrade(Bitmap& out, const Grade& g);
uint64_t overlayCacheKey(const Json& doc, const std::string& today, float scale);
// Packed (pillVisible, typedCharCount, cursorVisible) for the current caption-motion clock.
uint64_t overlayAnimStateKey(const Json& doc);

struct OverlayDirtyRect { int x = 0, y = 0, w = 0, h = 0; };
// Dirty windows for a blink / typing state change, padded so AA edges and the caret stay inside.
// Returns 0 when the caller should upload the full frame.
int overlayDirtyRects(const Json& doc, uint64_t prevKey, double animMs, int reqW, int reqH, OverlayDirtyRect out[2]);
}  // namespace cc
