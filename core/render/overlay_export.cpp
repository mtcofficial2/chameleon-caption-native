#include "render/overlay_export.hpp"
#include "layout/layout.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace cc {
namespace {

int mastheadCharsOf(const Json& doc) {
  Layout L = computeLayout(doc, defaultShaper());
  for (auto& b : L.blocks) if (b.role == "masthead") {
    int n = 0;
    for (auto& ln : b.lines) n += static_cast<int>(decodeUtf8(ln.text).size());
    return n;
  }
  return 0;
}

OverlayDirtyRect layoutPillRect(const Layout& L, float scale, int W, int H) {
  for (auto& b : L.blocks) if (b.hasPill) {
    const int pad = std::max(6, static_cast<int>(std::ceil(b.pillFont * scale)));
    const int x = static_cast<int>(std::floor((b.x + b.pillX) * scale)) - pad;
    const int y = static_cast<int>(std::floor((b.y + b.pillY) * scale)) - pad;
    const int w = static_cast<int>(std::ceil(b.pillW * scale)) + pad * 2;
    const int h = static_cast<int>(std::ceil(b.pillH * scale)) + pad * 2;
    const int x0 = std::max(0, x), y0 = std::max(0, y);
    const int x1 = std::min(W, x + w), y1 = std::min(H, y + h);
    return {x0, y0, std::max(0, x1 - x0), std::max(0, y1 - y0)};
  }
  return {};
}

OverlayDirtyRect layoutPubRect(const Layout& L, float scale, int W, int H) {
  for (auto& b : L.blocks) if (b.role == "masthead") {
    const int pad = std::max(8, static_cast<int>(std::ceil(b.fontSize * scale)));
    const int x = static_cast<int>(std::floor(b.x * scale)) - pad;
    const int y = static_cast<int>(std::floor(b.y * scale)) - pad;
    const int w = static_cast<int>(std::ceil(b.w * scale)) + pad * 2;
    const int h = static_cast<int>(std::ceil(b.h * scale)) + pad * 2;
    const int x0 = std::max(0, x), y0 = std::max(0, y);
    const int x1 = std::min(W, x + w), y1 = std::min(H, y + h);
    return {x0, y0, std::max(0, x1 - x0), std::max(0, y1 - y0)};
  }
  return {};
}

}  // namespace

void OverlayExportCache::reset() {
  ready_ = false;
  resample_ = false;
  lastKey_ = ~0ull;
  lastState_ = {};
  pillRect_ = {};
  pubRect_ = {};
  pillStrips_.clear();
  typingStrips_.clear();
  dirty_.clear();
  dirtyPx_.clear();
}

OverlayDirtyRect OverlayExportCache::clampRect(OverlayDirtyRect r, int W, int H) {
  const int x0 = std::max(0, r.x), y0 = std::max(0, r.y);
  const int x1 = std::min(W, r.x + r.w), y1 = std::min(H, r.y + r.h);
  return {x0, y0, std::max(0, x1 - x0), std::max(0, y1 - y0)};
}

OverlayDirtyRect OverlayExportCache::unionRect(OverlayDirtyRect a, OverlayDirtyRect b) {
  if (a.empty()) return b;
  if (b.empty()) return a;
  const int x0 = std::min(a.x, b.x), y0 = std::min(a.y, b.y);
  const int x1 = std::max(a.x + a.w, b.x + b.w), y1 = std::max(a.y + a.h, b.y + b.h);
  return {x0, y0, x1 - x0, y1 - y0};
}

OverlayDirtyRect OverlayExportCache::padRect(OverlayDirtyRect r, int pad, int W, int H) {
  if (r.empty()) return r;
  return clampRect({r.x - pad, r.y - pad, r.w + pad * 2, r.h + pad * 2}, W, H);
}

OverlayDirtyRect OverlayExportCache::diffBounds(const Bitmap& a, const Bitmap& b) {
  if (a.w != b.w || a.h != b.h) return {0, 0, a.w, a.h};
  int minx = a.w, miny = a.h, maxx = -1, maxy = -1;
  for (int y = 0; y < a.h; ++y) {
    const uint8_t* pa = a.row(y);
    const uint8_t* pb = b.row(y);
    for (int x = 0; x < a.w; ++x) {
      if (std::memcmp(pa + x * 4, pb + x * 4, 4) != 0) {
        minx = std::min(minx, x); miny = std::min(miny, y);
        maxx = std::max(maxx, x); maxy = std::max(maxy, y);
      }
    }
  }
  if (maxx < 0) return {};
  return {minx, miny, maxx - minx + 1, maxy - miny + 1};
}

void OverlayExportCache::copyRect(Bitmap& dst, const Bitmap& src, OverlayDirtyRect r) {
  r = clampRect(r, dst.w, dst.h);
  if (r.empty() || src.w != dst.w || src.h != dst.h) return;
  for (int y = 0; y < r.h; ++y) {
    std::memcpy(dst.row(r.y + y) + r.x * 4, src.row(r.y + y) + r.x * 4, static_cast<size_t>(r.w) * 4);
  }
}

void OverlayExportCache::extractRect(std::vector<uint8_t>& out, const Bitmap& src, OverlayDirtyRect r) {
  r = clampRect(r, src.w, src.h);
  out.resize(static_cast<size_t>(std::max(0, r.w)) * std::max(0, r.h) * 4);
  for (int y = 0; y < r.h; ++y) {
    std::memcpy(out.data() + static_cast<size_t>(y) * r.w * 4, src.row(r.y + y) + r.x * 4, static_cast<size_t>(r.w) * 4);
  }
}

void OverlayExportCache::blitRect(Bitmap& dst, const std::vector<uint8_t>& packed, OverlayDirtyRect r) {
  r = clampRect(r, dst.w, dst.h);
  if (r.empty() || packed.size() < static_cast<size_t>(r.w) * r.h * 4) return;
  for (int y = 0; y < r.h; ++y) {
    std::memcpy(dst.row(r.y + y) + r.x * 4, packed.data() + static_cast<size_t>(y) * r.w * 4, static_cast<size_t>(r.w) * 4);
  }
}

uint64_t OverlayExportCache::typingKey(const OverlayAnimState& s) {
  return (static_cast<uint64_t>(std::max(0, s.typedCharCount)) << 1) | (s.cursorVisible ? 1ull : 0ull);
}

void OverlayExportCache::compose(Renderer& renderer, const Json& doc, const std::string& today, float, const OverlayAnimState& state, Bitmap& out) {
  // Force the discrete blink / typing state, but keep the same overlay-then-composite order as renderExact.
  Renderer::OverlayPaintOpts opt;
  renderer.renderMotionExact(doc, today, reqW_, reqH_, out, opt, &state);
  ++rasterizations_;
}

OverlayDirtyRect OverlayExportCache::calibrate(Renderer& renderer, const Json& doc, const std::string& today, float scale, bool pill) {
  OverlayAnimState a = lastState_;
  OverlayAnimState b = lastState_;
  if (pill) {
    a.pillVisible = true;
    b.pillVisible = false;
  } else {
    a.typedCharCount = mastheadChars_;
    a.cursorVisible = true;
    b.typedCharCount = 0;
    b.cursorVisible = false;
  }
  Bitmap fa, fb;
  compose(renderer, doc, today, scale, a, fa);
  compose(renderer, doc, today, scale, b, fb);
  Layout L = computeLayout(doc, defaultShaper());
  OverlayDirtyRect layout = pill ? layoutPillRect(L, scale, fa.w, fa.h) : layoutPubRect(L, scale, fa.w, fa.h);
  return unionRect(padRect(diffBounds(fa, fb), 4, fa.w, fa.h), layout);
}

void OverlayExportCache::applyState(Renderer& renderer, const Json& doc, const std::string& today, float scale, const OverlayAnimState& state, bool pillChanged, bool typeChanged) {
  dirty_.clear();
  dirtyPx_.clear();
  const bool overlap = !pillRect_.empty() && !pubRect_.empty() &&
                       pillRect_.x < pubRect_.x + pubRect_.w && pubRect_.x < pillRect_.x + pillRect_.w &&
                       pillRect_.y < pubRect_.y + pubRect_.h && pubRect_.y < pillRect_.y + pillRect_.h;
  const bool refreshType = (typeChanged || (pillChanged && overlap)) && !pubRect_.empty();
  const uint64_t stateKey = packOverlayAnimState(state);
  const uint64_t pillKey = overlap ? stateKey : (state.pillVisible ? 1ull : 0ull);
  const uint64_t typeKey = overlap ? stateKey : typingKey(state);
  auto pillIt = pillStrips_.find(pillKey);
  auto typeIt = typingStrips_.find(typeKey);
  const bool pillHit = !pillChanged || pillRect_.empty() || pillIt != pillStrips_.end();
  const bool typeHit = !refreshType || typeIt != typingStrips_.end();

  if ((!pillChanged || pillHit) && (!refreshType || typeHit)) {
    if (pillChanged && !pillRect_.empty()) {
      blitRect(frame_, pillIt->second, pillRect_);
      dirty_.push_back(pillRect_);
      dirtyPx_.push_back(pillIt->second);
    }
    if (refreshType) {
      blitRect(frame_, typeIt->second, pubRect_);
      dirty_.push_back(pubRect_);
      dirtyPx_.push_back(typeIt->second);
    }
    return;
  }

  // Cache miss: render the full overlay with the same pipeline as renderExact, then keep only the dirty strips.
  compose(renderer, doc, today, scale, state, native_);
  if (pillChanged && !pillRect_.empty() && pillIt == pillStrips_.end()) {
    std::vector<uint8_t> packed;
    extractRect(packed, native_, pillRect_);
    pillIt = pillStrips_.emplace(pillKey, std::move(packed)).first;
    ++dirtyUpdates_;
  }
  if (refreshType && typeIt == typingStrips_.end()) {
    std::vector<uint8_t> packed;
    extractRect(packed, native_, pubRect_);
    typeIt = typingStrips_.emplace(typeKey, std::move(packed)).first;
    ++dirtyUpdates_;
  }
  if (pillChanged && !pillRect_.empty()) {
    blitRect(frame_, pillIt->second, pillRect_);
    dirty_.push_back(pillRect_);
    dirtyPx_.push_back(pillIt->second);
  }
  if (refreshType) {
    blitRect(frame_, typeIt->second, pubRect_);
    dirty_.push_back(pubRect_);
    dirtyPx_.push_back(typeIt->second);
  }
}

int OverlayExportCache::prepare(Renderer& renderer, const Json& doc0, const std::string& today, int reqW, int reqH, double animMs) {
  if (reqW <= 0 || reqH <= 0) return -1;
  Json doc = doc0;
  doc["_animMs"] = std::max(0.0, animMs);
  motion_ = captionMotionOf(doc);
  mastheadChars_ = motion_.typing ? mastheadCharsOf(doc) : 0;
  const OverlayAnimState state = overlayAnimStateOf(motion_, animTimeMs(doc), motion_.typing ? mastheadChars_ : 0);
  const uint64_t key = packOverlayAnimState(state);

  Layout L = computeLayout(doc, defaultShaper());
  const float scale = static_cast<float>(reqW) / std::max(1.f, L.frameW);
  const int natW = std::max(1, static_cast<int>(std::lround(L.frameW * scale)));
  const int natH = std::max(1, static_cast<int>(std::lround(L.frameH * scale)));

  if (!ready_ || reqW_ != reqW || reqH_ != reqH) {
    reset();
    reqW_ = reqW;
    reqH_ = reqH;
    scale_ = scale;
    resample_ = natW != reqW || natH != reqH;
    lastState_ = state;
    if (motion_.card == CardMotion::BreakingNews) pillRect_ = calibrate(renderer, doc, today, scale, true);
    if (motion_.typing) pubRect_ = calibrate(renderer, doc, today, scale, false);
    compose(renderer, doc, today, scale, state, frame_);
    lastKey_ = key;
    lastState_ = state;
    ready_ = true;
    dirty_.clear();
    dirtyPx_.clear();
    return 1;
  }

  if (key == lastKey_) {
    ++skipped_;
    dirty_.clear();
    dirtyPx_.clear();
    return 0;
  }

  if (resample_ || (pillRect_.empty() && motion_.card == CardMotion::BreakingNews) || (pubRect_.empty() && motion_.typing)) {
    compose(renderer, doc, today, scale, state, frame_);
    lastKey_ = key;
    lastState_ = state;
    dirty_.clear();
    dirtyPx_.clear();
    return 1;
  }

  const bool pillChanged = state.pillVisible != lastState_.pillVisible;
  const bool typeChanged = state.typedCharCount != lastState_.typedCharCount || state.cursorVisible != lastState_.cursorVisible;
  applyState(renderer, doc, today, scale, state, pillChanged, typeChanged);
  lastKey_ = key;
  lastState_ = state;
  if (dirty_.empty()) {
    compose(renderer, doc, today, scale, state, frame_);
    return 1;
  }
  return 2;
}

}  // namespace cc
