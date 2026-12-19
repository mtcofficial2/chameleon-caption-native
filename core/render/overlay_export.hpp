#pragma once
#include <cstdint>
#include <list>
#include <unordered_map>
#include <vector>
#include "chameleon_core.h"

namespace cc {

struct OverlayPatch {
  int x = 0, y = 0, w = 0, h = 0;
  std::vector<uint8_t> rgba;
};

struct OverlayUpload {
  enum Kind { Skip, Full, Dirty } kind = Skip;
  uint64_t stateKey = 0;
  int width = 0, height = 0;
  std::vector<uint8_t> full;
  std::vector<OverlayPatch> patches;
  uint64_t rasterNs = 0;
  bool cacheHit = false;
};

// CPU-side export updater: discrete blink/typing keys, dirty-rect raster, and a bounded RGBA cache.
class OverlayExportCache {
 public:
  OverlayUpload prepare(cc_renderer* renderer, cc_document* doc, double animMs, int reqW, int reqH, unsigned texId);
  void reset();
  uint64_t lastKey() const { return lastKey_; }
  bool initialized() const { return initialized_; }
  size_t cacheEntries() const { return cache_.size(); }
  size_t cacheBytes() const { return cacheBytes_; }
  uint64_t skipCount() const { return skips_; }
  uint64_t rasterCount() const { return rasters_; }
  uint64_t cacheHits() const { return hits_; }

 private:
  struct Entry { std::vector<uint8_t> rgba; };
  bool initialized_ = false;
  unsigned texId_ = 0;
  int width_ = 0, height_ = 0;
  uint64_t lastKey_ = ~0ull;
  std::unordered_map<uint64_t, Entry> cache_;
  std::list<uint64_t> lru_;
  size_t cacheBytes_ = 0;
  uint64_t skips_ = 0, rasters_ = 0, hits_ = 0;
  static constexpr size_t kMaxEntries = 128;
  static constexpr size_t kMaxBytes = 15u * 1024u * 1024u;

  void remember(uint64_t key, std::vector<uint8_t> rgba);
  const std::vector<uint8_t>* lookup(uint64_t key);
  static uint64_t patchKey(uint64_t state, int x, int y, int w, int h, int reqW, int reqH);
};

}  // namespace cc
