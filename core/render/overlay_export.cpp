#include "render/overlay_export.hpp"
#include <chrono>
#include <cstring>

namespace cc {

uint64_t OverlayExportCache::patchKey(uint64_t state, int x, int y, int w, int h, int reqW, int reqH) {
  uint64_t k = state;
  k = k * 1315423911ull + static_cast<uint64_t>(x + 1);
  k = k * 1315423911ull + static_cast<uint64_t>(y + 1);
  k = k * 1315423911ull + static_cast<uint64_t>(w + 1);
  k = k * 1315423911ull + static_cast<uint64_t>(h + 1);
  k = k * 1315423911ull + static_cast<uint64_t>(reqW);
  k = k * 1315423911ull + static_cast<uint64_t>(reqH);
  return k;
}

void OverlayExportCache::reset() {
  initialized_ = false;
  texId_ = 0;
  width_ = height_ = 0;
  lastKey_ = ~0ull;
  cache_.clear();
  lru_.clear();
  cacheBytes_ = 0;
}

const std::vector<uint8_t>* OverlayExportCache::lookup(uint64_t key) {
  auto it = cache_.find(key);
  if (it == cache_.end()) return nullptr;
  lru_.remove(key);
  lru_.push_front(key);
  ++hits_;
  return &it->second.rgba;
}

void OverlayExportCache::remember(uint64_t key, std::vector<uint8_t> rgba) {
  if (auto it = cache_.find(key); it != cache_.end()) {
    cacheBytes_ -= it->second.rgba.size();
    it->second.rgba = std::move(rgba);
    cacheBytes_ += it->second.rgba.size();
    lru_.remove(key);
    lru_.push_front(key);
  } else {
    cacheBytes_ += rgba.size();
    cache_.emplace(key, Entry{std::move(rgba)});
    lru_.push_front(key);
  }
  while ((!lru_.empty()) && (cache_.size() > kMaxEntries || cacheBytes_ > kMaxBytes)) {
    const uint64_t drop = lru_.back();
    lru_.pop_back();
    auto it = cache_.find(drop);
    if (it == cache_.end()) continue;
    cacheBytes_ -= it->second.rgba.size();
    cache_.erase(it);
  }
}

OverlayUpload OverlayExportCache::prepare(cc_renderer* renderer, cc_document* doc, double animMs, int reqW, int reqH, unsigned texId) {
  OverlayUpload up;
  up.width = reqW;
  up.height = reqH;
  if (!renderer || !doc || reqW <= 0 || reqH <= 0) return up;
  cc_document_set_anim_ms(doc, animMs);
  const uint64_t key = cc_overlay_anim_state_key(doc, animMs);
  up.stateKey = key;
  if (initialized_ && texId_ == texId && width_ == reqW && height_ == reqH && key == lastKey_) {
    up.kind = OverlayUpload::Skip;
    ++skips_;
    return up;
  }
  const auto t0 = std::chrono::steady_clock::now();
  if (!initialized_ || texId_ != texId || width_ != reqW || height_ != reqH) {
    up.full.resize(static_cast<size_t>(reqW) * reqH * 4);
    uint32_t ow = 0, oh = 0;
    if (cc_render_exact_rgba(renderer, doc, static_cast<uint32_t>(reqW), static_cast<uint32_t>(reqH), up.full.data(), static_cast<uint32_t>(reqW) * 4, &ow, &oh) != CC_OK) {
      up.kind = OverlayUpload::Skip;
      return up;
    }
    up.kind = OverlayUpload::Full;
    initialized_ = true;
    texId_ = texId;
    width_ = reqW;
    height_ = reqH;
    lastKey_ = key;
    ++rasters_;
    up.rasterNs = static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - t0).count());
    return up;
  }

  int32_t xywh[8] = {};
  const int n = cc_overlay_dirty_rects(doc, lastKey_, animMs, static_cast<uint32_t>(reqW), static_cast<uint32_t>(reqH), xywh);
  if (n <= 0) {
    up.kind = OverlayUpload::Skip;
    lastKey_ = key;
    ++skips_;
    return up;
  }
  bool anyMiss = false;
  for (int i = 0; i < n; ++i) {
    OverlayPatch p;
    p.x = xywh[i * 4]; p.y = xywh[i * 4 + 1]; p.w = xywh[i * 4 + 2]; p.h = xywh[i * 4 + 3];
    if (p.w <= 0 || p.h <= 0) continue;
    const uint64_t ck = patchKey(key, p.x, p.y, p.w, p.h, reqW, reqH);
    if (const auto* hit = lookup(ck)) {
      p.rgba = *hit;
      up.cacheHit = true;
    } else {
      anyMiss = true;
      p.rgba.resize(static_cast<size_t>(p.w) * p.h * 4);
      if (cc_render_exact_rgba_rect(renderer, doc, static_cast<uint32_t>(reqW), static_cast<uint32_t>(reqH),
                                    static_cast<uint32_t>(p.x), static_cast<uint32_t>(p.y),
                                    static_cast<uint32_t>(p.w), static_cast<uint32_t>(p.h),
                                    p.rgba.data(), static_cast<uint32_t>(p.w) * 4) != CC_OK) {
        up.kind = OverlayUpload::Skip;
        return up;
      }
      remember(ck, p.rgba);
    }
    up.patches.push_back(std::move(p));
  }
  up.kind = up.patches.empty() ? OverlayUpload::Skip : OverlayUpload::Dirty;
  lastKey_ = key;
  if (anyMiss) ++rasters_;
  up.rasterNs = static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - t0).count());
  return up;
}

}  // namespace cc
