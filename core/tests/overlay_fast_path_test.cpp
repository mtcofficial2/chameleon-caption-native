#include <gtest/gtest.h>
#include <chrono>
#include <cstring>
#include <string>
#include <thread>
#include <vector>
#include "chameleon_core.h"
#include "document/document.hpp"
#include "layout/layout.hpp"
#include "layout/layout.hpp"
#include "render/caption_motion.hpp"
#include "render/overlay_export.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

static Json videoDoc(bool blink, bool typing, bool highlight) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA";
  d["blocks"][1]["text"] = "Floods hit the city";
  if (blink) {
    d["overlay"]["cardMotion"] = "breakingNews";
    d["overlay"]["blinkSpeed"] = 1.0;
  }
  if (typing) {
    d["overlay"]["publisherTyping"] = "typing";
    d["overlay"]["typingSpeed"] = 1.0;
  }
  if (highlight) {
    d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0, 2})}, {"words", Json::array({"BREAKING", "UGANDA"})}, {"color", "#FFD60A"}};
  }
  return validateDesign(d).doc;
}

static void renderFull(Renderer& r, Json doc, double ms, int w, int h, Bitmap& out) {
  doc["_animMs"] = ms;
  r.renderExact(doc, "2026-12-12", w, h, out);
}

static void expectRectMatches(const Bitmap& full, const Bitmap& clip, int x, int y) {
  ASSERT_EQ(clip.w > 0, true);
  ASSERT_EQ(clip.h > 0, true);
  int mismatches = 0;
  for (int row = 0; row < clip.h; ++row) {
    const uint8_t* a = full.row(y + row) + x * 4;
    const uint8_t* b = clip.row(row);
    if (std::memcmp(a, b, static_cast<size_t>(clip.w) * 4) != 0) {
      for (int i = 0; i < clip.w * 4; ++i) if (a[i] != b[i]) ++mismatches;
    }
  }
  EXPECT_EQ(mismatches, 0) << "dirty rect (" << x << "," << y << " " << clip.w << "x" << clip.h << ") drifted from full-frame renderExact";
}

TEST(OverlayFastPath, DirtyRectsMatchFullFrameForBlinkAndTyping) {
  const int W = 1080, H = 1920;
  Renderer r(2);
  r.setAsset("__video_frame", "live");

  Json blink = videoDoc(true, false, false);
  Bitmap on, off, clip;
  renderFull(r, blink, 0, W, H, on);
  renderFull(r, blink, blinkPeriodMs(1.0) * 0.6, W, H, off);
  OverlayDirtyRect rects[2];
  const uint64_t onKey = overlayAnimStateKey([&] { Json d = blink; d["_animMs"] = 0; return d; }());
  int n = overlayDirtyRects(blink, onKey, blinkPeriodMs(1.0) * 0.6, W, H, rects);
  ASSERT_GE(n, 1);
  EXPECT_LT(rects[0].w * rects[0].h, W * H / 20);
  blink["_animMs"] = blinkPeriodMs(1.0) * 0.6;
  r.renderExactRect(blink, "2026-12-12", W, H, rects[0].x, rects[0].y, rects[0].w, rects[0].h, clip);
  expectRectMatches(off, clip, rects[0].x, rects[0].y);
  blink["_animMs"] = 0;
  n = overlayDirtyRects(blink, overlayAnimStateKey([&] { Json d = blink; d["_animMs"] = blinkPeriodMs(1.0) * 0.6; return d; }()), 0, W, H, rects);
  ASSERT_GE(n, 1);
  r.renderExactRect(blink, "2026-12-12", W, H, rects[0].x, rects[0].y, rects[0].w, rects[0].h, clip);
  expectRectMatches(on, clip, rects[0].x, rects[0].y);

  Json type = videoDoc(false, true, true);
  const double times[] = {0, 200, 400, 900, 1600};
  uint64_t prev = overlayAnimStateKey([&] { Json d = type; d["_animMs"] = 0; return d; }());
  for (double ms : times) {
    Bitmap full;
    renderFull(r, type, ms, W, H, full);
    n = overlayDirtyRects(type, prev, ms, W, H, rects);
    if (n == 0) {
      prev = overlayAnimStateKey([&] { Json d = type; d["_animMs"] = ms; return d; }());
      continue;
    }
    for (int i = 0; i < n; ++i) {
      type["_animMs"] = ms;
      r.renderExactRect(type, "2026-12-12", W, H, rects[i].x, rects[i].y, rects[i].w, rects[i].h, clip);
      expectRectMatches(full, clip, rects[i].x, rects[i].y);
      EXPECT_LT(rects[i].w * rects[i].h, W * H / 4);
    }
    prev = overlayAnimStateKey([&] { Json d = type; d["_animMs"] = ms; return d; }());
  }

  Json both = videoDoc(true, true, true);
  Bitmap bothFull;
  renderFull(r, both, 400, W, H, bothFull);
  const uint64_t bothPrev = overlayAnimStateKey([&] { Json d = both; d["_animMs"] = 0; return d; }());
  n = overlayDirtyRects(both, bothPrev, 400, W, H, rects);
  ASSERT_GE(n, 1);
  both["_animMs"] = 400;
  for (int i = 0; i < n; ++i) {
    r.renderExactRect(both, "2026-12-12", W, H, rects[i].x, rects[i].y, rects[i].w, rects[i].h, clip);
    expectRectMatches(bothFull, clip, rects[i].x, rects[i].y);
  }
}

TEST(OverlayFastPath, UnchangedStateKeySkipsWorkAndCacheBeatsFullFrame) {
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  ASSERT_NE(d, nullptr);
  ASSERT_EQ(cc_document_set(d, "/blocks/0/text", "\"BREAKING NEWS UGANDA\""), CC_OK);
  ASSERT_EQ(cc_document_set(d, "/overlay/cardMotion", "\"breakingNews\""), CC_OK);
  ASSERT_EQ(cc_document_set(d, "/overlay/publisherTyping", "\"typing\""), CC_OK);
  cc_renderer* r = cc_renderer_new(2);
  ASSERT_EQ(cc_renderer_set_asset(r, "__video_frame", "live"), CC_OK);

  OverlayExportCache cache;
  auto first = cache.prepare(r, d, 0, 1080, 1920, 7);
  EXPECT_EQ(first.kind, OverlayUpload::Full);
  EXPECT_EQ(first.full.size(), 1080u * 1920u * 4u);

  auto skip = cache.prepare(r, d, 40, 1080, 1920, 7);
  EXPECT_EQ(skip.kind, OverlayUpload::Skip);
  EXPECT_TRUE(skip.full.empty());
  EXPECT_TRUE(skip.patches.empty());
  EXPECT_EQ(cache.skipCount(), 1u);

  const double offMs = blinkPeriodMs(1.0) * 0.6;
  auto dirty = cache.prepare(r, d, offMs, 1080, 1920, 7);
  EXPECT_EQ(dirty.kind, OverlayUpload::Dirty);
  ASSERT_FALSE(dirty.patches.empty());
  EXPECT_LT(dirty.patches[0].w * dirty.patches[0].h, 1080 * 1920 / 10);

  auto skip2 = cache.prepare(r, d, offMs + 10, 1080, 1920, 7);
  EXPECT_EQ(skip2.kind, OverlayUpload::Skip);

  // Second blink loop hits the dirty-rect cache.
  cache.prepare(r, d, 0, 1080, 1920, 7);
  auto cached = cache.prepare(r, d, offMs, 1080, 1920, 7);
  EXPECT_EQ(cached.kind, OverlayUpload::Dirty);
  EXPECT_TRUE(cached.cacheHit);
  EXPECT_GT(cache.cacheHits(), 0u);

  Bitmap full;
  Json doc = videoDoc(true, true, false);
  Renderer rr(2);
  rr.setAsset("__video_frame", "live");
  auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < 4; ++i) renderFull(rr, doc, i * 80.0, 1080, 1920, full);
  const double fullMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();

  OverlayDirtyRect rects[2];
  Json live = doc; live["_animMs"] = 0;
  const uint64_t k0 = overlayAnimStateKey(live);
  live["_animMs"] = 400;
  const int n = overlayDirtyRects(doc, k0, 400, 1080, 1920, rects);
  ASSERT_GE(n, 1);
  Bitmap clip;
  t0 = std::chrono::steady_clock::now();
  doc["_animMs"] = 400;
  for (int i = 0; i < 4; ++i) rr.renderExactRect(doc, "2026-12-12", 1080, 1920, rects[0].x, rects[0].y, rects[0].w, rects[0].h, clip);
  const double clipMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  EXPECT_LT(clipMs, fullMs);

  OverlayExportCache warm;
  warm.prepare(r, d, 0, 1080, 1920, 3);
  warm.prepare(r, d, 400, 1080, 1920, 3);
  t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < 20; ++i) {
    warm.prepare(r, d, 0, 1080, 1920, 3);
    warm.prepare(r, d, 400, 1080, 1920, 3);
  }
  const double cacheMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  EXPECT_LT(cacheMs, fullMs);

  cc_renderer_free(r);
  cc_document_free(d);
}

TEST(OverlayFastPath, CApiRectMatchesExactOverlay) {
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  ASSERT_EQ(cc_document_set(d, "/overlay/cardMotion", "\"breakingNews\""), CC_OK);
  cc_renderer* r = cc_renderer_new(2);
  cc_renderer_set_asset(r, "__video_frame", "live");
  cc_document_set_anim_ms(d, 0);
  std::vector<uint8_t> full(270 * 480 * 4);
  uint32_t ow = 0, oh = 0;
  ASSERT_EQ(cc_render_exact_rgba(r, d, 270, 480, full.data(), 270 * 4, &ow, &oh), CC_OK);
  int32_t xywh[8] = {};
  const uint64_t prev = cc_overlay_anim_state_key(d, 0);
  const int n = cc_overlay_dirty_rects(d, prev, blinkPeriodMs(1.0) * 0.6, 270, 480, xywh);
  ASSERT_GE(n, 1);
  cc_document_set_anim_ms(d, blinkPeriodMs(1.0) * 0.6);
  std::vector<uint8_t> clip(static_cast<size_t>(xywh[2]) * xywh[3] * 4);
  ASSERT_EQ(cc_render_exact_rgba_rect(r, d, 270, 480, xywh[0], xywh[1], xywh[2], xywh[3], clip.data(), xywh[2] * 4), CC_OK);
  std::vector<uint8_t> fullOff(270 * 480 * 4);
  ASSERT_EQ(cc_render_exact_rgba(r, d, 270, 480, fullOff.data(), 270 * 4, &ow, &oh), CC_OK);
  int bad = 0;
  for (int y = 0; y < xywh[3]; ++y)
    for (int x = 0; x < xywh[2] * 4; ++x)
      if (clip[static_cast<size_t>(y) * xywh[2] * 4 + x] != fullOff[static_cast<size_t>(xywh[1] + y) * 270 * 4 + xywh[0] * 4 + x]) ++bad;
  EXPECT_EQ(bad, 0);
  cc_renderer_free(r);
  cc_document_free(d);
}

TEST(OverlayFastPath, DirtyRectMismatchAspectNoFullFrameFallback) {
  Json doc = videoDoc(true, false, false);
  doc["_animMs"] = 0;
  Renderer r(2);
  r.setAsset("__video_frame", "live");
  const int W = 1080, H = 1350;  // 4:5 request of a 9:16 canvas: native height != reqH
  OverlayDirtyRect rects[2];
  const uint64_t prev = overlayAnimStateKey(doc);
  const int n = overlayDirtyRects(doc, prev, blinkPeriodMs(1.0) * 0.6, W, H, rects);
  ASSERT_GE(n, 1);
  EXPECT_LT(rects[0].w * rects[0].h, W * H);
  doc["_animMs"] = blinkPeriodMs(1.0) * 0.6;
  Bitmap off, clip;
  r.renderExact(doc, "2026-12-12", W, H, off);
  r.renderExactRect(doc, "2026-12-12", W, H, rects[0].x, rects[0].y, rects[0].w, rects[0].h, clip);
  EXPECT_EQ(clip.w, rects[0].w);
  EXPECT_EQ(clip.h, rects[0].h);
  expectRectMatches(off, clip, rects[0].x, rects[0].y);
}

TEST(OverlayFastPath, LayoutCacheAndStateKeySkip) {
  resetLayoutCacheStats();
  Json doc = videoDoc(true, true, false);
  doc["_animMs"] = 0;
  const uint64_t misses0 = layoutCacheMisses();
  Layout a = cachedLayout(doc, defaultShaper(), 7, 1080, 1920);
  Layout b = cachedLayout(doc, defaultShaper(), 7, 1080, 1920);
  EXPECT_EQ(a.blocks.size(), b.blocks.size());
  EXPECT_EQ(layoutCacheMisses(), misses0 + 1);
  EXPECT_GE(layoutCacheHits(), 1u);

  OverlayDirtyRect rects[2];
  const uint64_t key = overlayAnimStateKey(doc);
  EXPECT_EQ(overlayDirtyRects(doc, key, 40, 1080, 1920, rects), 0);

  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  cc_renderer* r = cc_renderer_new(2);
  cc_renderer_set_asset(r, "__video_frame", "live");
  ASSERT_EQ(cc_preview_request(r, d, 270, 480), CC_OK);
  std::vector<uint8_t> buf(270 * 480 * 4);
  uint32_t w = 0, h = 0;
  uint64_t seq1 = 0, seq2 = 0;
  double ms = 0;
  for (int i = 0; i < 200 && cc_preview_copy(r, 0, buf.data(), buf.size(), &w, &h, &seq1, &ms) == 0; ++i)
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  ASSERT_GT(seq1, 0u);
  ASSERT_EQ(cc_preview_request(r, d, 270, 480), CC_OK);
  std::this_thread::sleep_for(std::chrono::milliseconds(80));
  EXPECT_EQ(cc_preview_copy(r, seq1, buf.data(), buf.size(), &w, &h, &seq2, &ms), 0);
  cc_renderer_free(r);
  cc_document_free(d);
}
