#include <gtest/gtest.h>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>
#include "chameleon_core.h"
#include "document/document.hpp"
#include "render/caption_motion.hpp"
#include "render/overlay_export.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

static Json videoMotionDoc(bool blink, bool typing, bool highlight) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "CHAMELEON NEWS UGANDA";
  d["blocks"][1]["text"] = "Floods hit the city tonight";
  if (blink) {
    d["overlay"]["cardMotion"] = "breakingNews";
    d["overlay"]["blinkSpeed"] = 1.0;
  }
  if (typing) {
    d["overlay"]["publisherTyping"] = "typing";
    d["overlay"]["typingSpeed"] = 1.0;
  }
  if (highlight) {
    d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0, 2})}, {"words", Json::array({"CHAMELEON", "UGANDA"})}, {"color", "#FFD60A"}};
  }
  auto v = validateDesign(d);
  if (!v.ok) throw std::runtime_error(v.error);
  return v.doc;
}

static void renderExactFull(Renderer& r, Json doc, double ms, int w, int h, Bitmap& out) {
  doc["_animMs"] = ms;
  r.renderExact(doc, "2026-12-12", w, h, out);
}

static int maxAbsDiff(const Bitmap& a, const Bitmap& b) {
  if (a.w != b.w || a.h != b.h || a.px.size() != b.px.size()) return 255;
  int m = 0;
  for (size_t i = 0; i < a.px.size(); ++i) m = std::max(m, std::abs(int(a.px[i]) - int(b.px[i])));
  return m;
}

TEST(OverlayExport, DirtyRectsMatchFullRenderForBlinkAndTyping) {
  const int W = 540, H = 960;
  struct Case { bool blink, typing, highlight; const char* name; };
  const Case cases[] = {{true, false, false, "blink"}, {false, true, true, "typing"}, {true, true, true, "both"}};
  for (const auto& c : cases) {
    Json doc = videoMotionDoc(c.blink, c.typing, c.highlight);
    Renderer fullR(2), cacheR(2);
    fullR.setAsset("__video_frame", "live");
    cacheR.setAsset("__video_frame", "live");
    OverlayExportCache cache;
    const double samples[] = {0, 80, 200, 400, 530, 900, 1400, 1800, 2400, 3200};
    for (double ms : samples) {
      const int kind = cache.prepare(cacheR, doc, "2026-12-12", W, H, ms);
      ASSERT_GE(kind, 0) << c.name << " @" << ms;
      Bitmap full;
      renderExactFull(fullR, doc, ms, W, H, full);
      ASSERT_EQ(cache.frame().w, full.w) << c.name;
      ASSERT_EQ(cache.frame().h, full.h) << c.name;
      EXPECT_EQ(maxAbsDiff(cache.frame(), full), 0) << c.name << " @" << ms << " kind=" << kind;
    }
  }
}

TEST(OverlayExport, UnchangedStateKeyReturnsImmediatelyWithoutRerender) {
  Json doc = videoMotionDoc(true, true, true);
  Renderer r(2);
  r.setAsset("__video_frame", "live");
  OverlayExportCache cache;
  ASSERT_EQ(cache.prepare(r, doc, "2026-12-12", 540, 960, 0), 1);
  const uint64_t rasters = cache.rasterizations();
  const uint64_t dirty = cache.dirtyUpdates();
  EXPECT_EQ(cache.prepare(r, doc, "2026-12-12", 540, 960, 10), 0);
  EXPECT_EQ(cache.prepare(r, doc, "2026-12-12", 540, 960, 20), 0);
  EXPECT_EQ(cache.rasterizations(), rasters);
  EXPECT_EQ(cache.dirtyUpdates(), dirty);
  EXPECT_GE(cache.skipped(), 2u);
}

TEST(OverlayExport, DirtyRectUpdateIsFasterThanFullFrameRender) {
  Json doc = videoMotionDoc(true, true, true);
  Renderer fullR(2), cacheR(2);
  fullR.setAsset("__video_frame", "live");
  cacheR.setAsset("__video_frame", "live");
  OverlayExportCache cache;
  const int W = 1080, H = 1920;
  ASSERT_EQ(cache.prepare(cacheR, doc, "2026-12-12", W, H, 0), 1);

  auto timeFull = [&](double ms) {
    Bitmap out;
    auto t0 = std::chrono::steady_clock::now();
    renderExactFull(fullR, doc, ms, W, H, out);
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  };
  auto timeDirty = [&](double ms) {
    auto t0 = std::chrono::steady_clock::now();
    cache.prepare(cacheR, doc, "2026-12-12", W, H, ms);
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  };

  const double blinkOff = blinkPeriodMs(1.0) * 0.6;
  cache.prepare(cacheR, doc, "2026-12-12", W, H, blinkOff);
  cache.prepare(cacheR, doc, "2026-12-12", W, H, 0);
  cache.prepare(cacheR, doc, "2026-12-12", W, H, blinkOff);  // seed the blink strip cache
  cache.prepare(cacheR, doc, "2026-12-12", W, H, 0);
  const double fullMs = timeFull(blinkOff);
  const double blinkMs = timeDirty(blinkOff);
  EXPECT_LT(blinkMs, fullMs) << "dirty blink " << blinkMs << " ms vs full " << fullMs << " ms";
  EXPECT_LT(blinkMs, std::max(2.0, fullMs * 0.35)) << "dirty blink should be dramatically faster";

  const double cycle = (21.0 / typingCharsPerSec(1.0)) * 1000.0 + 1200.0 + 280.0;
  const double loopMs = cycle + 200.0;
  for (int i = 0; i < 80; ++i) cache.prepare(cacheR, doc, "2026-12-12", W, H, i * 40.0);
  cache.prepare(cacheR, doc, "2026-12-12", W, H, 0);
  cache.prepare(cacheR, doc, "2026-12-12", W, H, loopMs);  // miss: fill the strip cache
  cache.prepare(cacheR, doc, "2026-12-12", W, H, 0);
  const double loopFull = timeFull(loopMs);
  const double loopDirty = timeDirty(loopMs);  // hit: blit the cached strip
  EXPECT_LT(loopDirty, loopFull) << "cached typing " << loopDirty << " vs full " << loopFull;
  EXPECT_LT(loopDirty, std::max(2.0, loopFull * 0.35)) << "cached typing strip should be dramatically faster";
}

TEST(OverlayExport, CApiPrepareSkipsUnchangedAndExposesDirtyRects) {
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  ASSERT_EQ(cc_document_set(d, "/overlay/cardMotion", "\"breakingNews\""), CC_OK);
  cc_renderer* r = cc_renderer_new(2);
  ASSERT_EQ(cc_renderer_set_asset(r, "__video_frame", "live"), CC_OK);
  cc_overlay_export* e = cc_overlay_export_new(r, d);
  ASSERT_NE(e, nullptr);
  EXPECT_EQ(cc_overlay_export_prepare(e, 0, 540, 960), 1);
  uint32_t w = 0, h = 0;
  ASSERT_NE(cc_overlay_export_full_rgba(e, &w, &h), nullptr);
  EXPECT_EQ(w, 540u);
  EXPECT_EQ(h, 960u);
  EXPECT_EQ(cc_overlay_export_prepare(e, 40, 540, 960), 0);
  const int kind = cc_overlay_export_prepare(e, 400, 540, 960);
  EXPECT_EQ(kind, 2);
  EXPECT_GE(cc_overlay_export_dirty_count(e), 1);
  int x = 0, y = 0, dw = 0, dh = 0;
  EXPECT_EQ(cc_overlay_export_dirty_rect(e, 0, &x, &y, &dw, &dh), 1);
  EXPECT_GT(dw, 0);
  EXPECT_GT(dh, 0);
  EXPECT_LT(dw * dh, 540 * 960);
  EXPECT_NE(cc_overlay_export_dirty_rgba(e, 0), nullptr);
  cc_overlay_export_free(e);
  cc_renderer_free(r);
  cc_document_free(d);
}
