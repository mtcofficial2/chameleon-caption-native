#pragma once
#include <cstdint>
#include <map>
#include <string>
#include <vector>
#include "render/bitmap.hpp"
#include "render/caption_motion.hpp"
#include "render/renderer.hpp"

namespace cc {

struct OverlayDirtyRect {
  int x = 0, y = 0, w = 0, h = 0;
  bool empty() const { return w <= 0 || h <= 0; }
};

// v2.5.4: cache the static export overlay once, then dirty-rect update only the
// BREAKING pill and / or publisher typing strip. Pixel output matches renderExact.
class OverlayExportCache {
 public:
  // 0 = unchanged, 1 = full frame, 2 = dirty rects, <0 = error.
  int prepare(Renderer& renderer, const Json& doc, const std::string& today, int reqW, int reqH, double animMs);
  const Bitmap& frame() const { return frame_; }
  const std::vector<OverlayDirtyRect>& dirty() const { return dirty_; }
  const std::vector<uint8_t>& dirtyPixels(int i) const { return dirtyPx_.at(static_cast<size_t>(i)); }
  uint64_t stateKey() const { return lastKey_; }
  uint64_t rasterizations() const { return rasterizations_; }
  uint64_t dirtyUpdates() const { return dirtyUpdates_; }
  uint64_t skipped() const { return skipped_; }
  bool ready() const { return ready_; }
  int width() const { return frame_.w; }
  int height() const { return frame_.h; }

 private:
  void reset();
  void compose(Renderer& renderer, const Json& doc, const std::string& today, float scale, const OverlayAnimState& state, Bitmap& out);
  void applyState(Renderer& renderer, const Json& doc, const std::string& today, float scale, const OverlayAnimState& state, bool pillChanged, bool typeChanged);
  OverlayDirtyRect calibrate(Renderer& renderer, const Json& doc, const std::string& today, float scale, bool pill);
  static OverlayDirtyRect clampRect(OverlayDirtyRect r, int W, int H);
  static OverlayDirtyRect unionRect(OverlayDirtyRect a, OverlayDirtyRect b);
  static OverlayDirtyRect padRect(OverlayDirtyRect r, int pad, int W, int H);
  static OverlayDirtyRect diffBounds(const Bitmap& a, const Bitmap& b);
  static void copyRect(Bitmap& dst, const Bitmap& src, OverlayDirtyRect r);
  static void extractRect(std::vector<uint8_t>& out, const Bitmap& src, OverlayDirtyRect r);
  static void blitRect(Bitmap& dst, const std::vector<uint8_t>& packed, OverlayDirtyRect r);
  static uint64_t typingKey(const OverlayAnimState& s);

  bool ready_ = false;
  bool resample_ = false;
  int reqW_ = 0, reqH_ = 0;
  float scale_ = 1.f;
  uint64_t lastKey_ = ~0ull;
  OverlayAnimState lastState_{};
  Bitmap base_;
  Bitmap over_;
  Bitmap frame_;
  Bitmap native_;
  OverlayDirtyRect pillRect_{};
  OverlayDirtyRect pubRect_{};
  std::map<uint64_t, std::vector<uint8_t>> pillStrips_;
  std::map<uint64_t, std::vector<uint8_t>> typingStrips_;
  std::vector<OverlayDirtyRect> dirty_;
  std::vector<std::vector<uint8_t>> dirtyPx_;
  uint64_t rasterizations_ = 0;
  uint64_t dirtyUpdates_ = 0;
  uint64_t skipped_ = 0;
  CaptionMotion motion_{};
  int mastheadChars_ = 0;
};

}  // namespace cc
