#pragma once
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace cc {
// Premultiplied RGBA8 bitmap.
// w/h are the stored buffer size. When frameW/frameH are set, the buffer is a clip window
// whose (0,0) sits at (originX, originY) in the full frame; drawing still uses full-frame coords.
struct Bitmap {
  int w = 0, h = 0;
  int originX = 0, originY = 0;
  int frameW = 0, frameH = 0;
  std::vector<uint8_t> px;
  void resize(int W, int H) {
    w = W; h = H; originX = originY = 0; frameW = frameH = 0;
    px.assign(static_cast<size_t>(W) * H * 4, 0);
  }
  void resizeClip(int fullW, int fullH, int x, int y, int cw, int ch) {
    frameW = fullW; frameH = fullH; originX = x; originY = y; w = cw; h = ch;
    px.assign(static_cast<size_t>(cw) * ch * 4, 0);
  }
  void matchClip(const Bitmap& src) {
    if (src.frameW > 0) resizeClip(src.frameW, src.frameH, src.originX, src.originY, src.w, src.h);
    else resize(src.w, src.h);
  }
  int logicalW() const { return frameW > 0 ? frameW : w; }
  int logicalH() const { return frameH > 0 ? frameH : h; }
  bool clipped() const { return frameW > 0; }
  size_t bytes() const { return px.capacity(); }
  uint8_t* row(int y) { return px.data() + static_cast<size_t>(y) * w * 4; }
  const uint8_t* row(int y) const { return px.data() + static_cast<size_t>(y) * w * 4; }
  uint8_t* at(int lx, int ly) {
    return px.data() + (static_cast<size_t>(ly - originY) * w + (lx - originX)) * 4;
  }
  const uint8_t* at(int lx, int ly) const {
    return px.data() + (static_cast<size_t>(ly - originY) * w + (lx - originX)) * 4;
  }
  bool covers(int lx, int ly) const {
    const int x = lx - originX, y = ly - originY;
    return x >= 0 && y >= 0 && x < w && y < h;
  }
};

struct RGBA { float r = 0, g = 0, b = 0, a = 0; };
RGBA parseColor(const std::string& css);  // #rgb, #rrggbb, rgba(), transparent

// Fixed-capacity pool of reusable bitmaps. acquire() blocks when every buffer is in flight,
// which bounds peak memory of render/decode/encode pipelines (2..4 frames).
class BitmapPool {
 public:
  explicit BitmapPool(size_t capacity) : capacity_(capacity < 1 ? 1 : capacity) {}
  struct Deleter { BitmapPool* pool; void operator()(Bitmap* b) const { pool->release(b); } };
  using Lease = std::unique_ptr<Bitmap, Deleter>;
  Lease acquire(int w, int h);
  size_t capacity() const { return capacity_; }
  size_t inFlight() const { std::lock_guard<std::mutex> l(m_); return inFlight_; }
  size_t allocated() const { std::lock_guard<std::mutex> l(m_); return allocated_; }
  size_t peakInFlight() const { std::lock_guard<std::mutex> l(m_); return peak_; }
 private:
  void release(Bitmap* b);
  size_t capacity_, inFlight_ = 0, allocated_ = 0, peak_ = 0;
  std::vector<std::unique_ptr<Bitmap>> free_;
  mutable std::mutex m_;
  std::condition_variable cv_;
};

// Raster ops (all premultiplied, anti-aliased).
void fillRoundRect(Bitmap& b, float x, float y, float w, float h, float r, RGBA c, float soft = 0.75f);
void fillRect(Bitmap& b, float x, float y, float w, float h, RGBA c);
// Fully opaque rectangle (no antialiased fringe) so adjacent card bands meet with no seam.
void fillRectSolid(Bitmap& b, int x, int y, int w, int h, RGBA c);
void blendMask(Bitmap& b, int x, int y, int mw, int mh, const uint8_t* cov, RGBA c);
void composite(Bitmap& dst, const Bitmap& src, int dx = 0, int dy = 0);
void verticalGradient(Bitmap& b, float y0, float y1, RGBA top, RGBA bottom);
bool writePng(const Bitmap& b, const std::string& path);
}  // namespace cc
