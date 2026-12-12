#include <gtest/gtest.h>
#include <fstream>
#include <thread>
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(Render, PngExportOfTextCardIsTransparentOutsideCard) {
  Renderer r(2);
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  std::string path = tmpPath("card.png");
  ASSERT_TRUE(r.renderPng(d, "2026-12-12", path));
  std::ifstream f(path, std::ios::binary);
  char sig[8]; f.read(sig, 8);
  EXPECT_EQ(std::string(sig + 1, 3), "PNG");
  Bitmap b; r.renderFull(d, "2026-12-12", 1.0f, b);
  EXPECT_EQ(b.row(0)[3], 0);                    // rounded corner stays transparent
  EXPECT_EQ(b.row(b.h / 2)[b.w / 2 * 4 + 3], 255);  // card body opaque
}
TEST(Render, OverlayCachedAcrossTrimAndFrames) {
  Renderer r(2);
  Json v = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  r.overlay(v, "2026-12-12", 0.25f);
  for (int i = 0; i < 50; ++i) { v["video"]["trimStart"] = i * 0.1; r.overlay(v, "2026-12-12", 0.25f); }
  EXPECT_EQ(r.overlayRasterizations(), 1u);
  v["blocks"][1]["text"] = "Changed";
  r.overlay(v, "2026-12-12", 0.25f);
  EXPECT_EQ(r.overlayRasterizations(), 2u);
}
TEST(Render, PhotoGraphicFixedSize) {
  Renderer r(2);
  Json p = validateDesign(createDocument(Kind::PhotoGraphic, "2026-12-12")).doc;
  Bitmap b; r.renderFull(p, "2026-12-12", 0.5f, b);
  EXPECT_EQ(b.w, 540); EXPECT_EQ(b.h, 960);
  EXPECT_EQ(b.row(2)[3], 255);  // fallback background is opaque
}
TEST(Render, PoolBoundsBuffersInFlight) {
  BitmapPool pool(3);
  std::vector<std::thread> ts;
  for (int t = 0; t < 8; ++t) ts.emplace_back([&] { for (int i = 0; i < 20; ++i) { auto l = pool.acquire(64, 64); std::this_thread::yield(); } });
  for (auto& t : ts) t.join();
  EXPECT_LE(pool.peakInFlight(), 3u);
  EXPECT_LE(pool.allocated(), 3u);
}
TEST(Render, ParseColors) {
  auto c = parseColor("rgba(0,0,0,0.28)");
  EXPECT_NEAR(c.a, 0.28f, 1e-4);
  EXPECT_NEAR(parseColor("#0750ad").b, 0xad / 255.f, 1e-4);
  EXPECT_EQ(parseColor("transparent").a, 0);
}
