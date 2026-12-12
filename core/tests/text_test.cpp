#include <gtest/gtest.h>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <thread>
#include <vector>
#include "chameleon_core.h"
#include "layout/shaper.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

static std::vector<uint8_t> slurp(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }

class Fonts : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 700, "Roboto-700.ttf"}, {"sans", 600, "Roboto-600.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}};
    for (auto& f : fs) { auto b = slurp(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
};

TEST_F(Fonts, RealGlyphsAreAntiAliasedAndCached) {
  EXPECT_EQ(cc_text_backend(), 2);
  auto a = defaultShaper().rasterize('A', "sans", 700, 48);
  ASSERT_GT(a->w, 10); ASSERT_GT(a->h, 20);
  int partial = 0, full = 0;
  for (uint8_t c : a->coverage) { if (c > 0 && c < 255) ++partial; if (c == 255) ++full; }
  EXPECT_GT(partial, 10);  // anti-aliased edges
  EXPECT_GT(full, 10);
  EXPECT_EQ(defaultShaper().rasterize('A', "sans", 700, 48).get(), a.get());  // cache hit
  auto run = defaultShaper().shape("Hello", "serif", 700, 40, 0);
  EXPECT_GT(run.width, 60); EXPECT_LT(run.width, 160);
}

TEST_F(Fonts, TextCardPngHasLegibleTextAndPreviewIsFast) {
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  Renderer r(2);
  Bitmap b; r.renderFull(d, "2026-12-12", 1.0f, b);
  // the headline band is white; count dark ink pixels inside it
  Layout L = computeLayout(d, defaultShaper());
  auto& h = L.blocks[1];
  int ink = 0, mid = 0;
  for (int y = int(h.y); y < int(h.y + h.h); ++y) for (int x = 0; x < b.w; ++x) { uint8_t* p = b.row(y) + x * 4; if (p[0] < 80) ++ink; else if (p[0] < 200) ++mid; }
  EXPECT_GT(ink, 1500); EXPECT_GT(mid, 300);
  ASSERT_TRUE(r.renderPng(d, "2026-12-12", tmpPath("card_text.png")));
  cc_document* doc = cc_document_from_json(kWebCaptionCard);
  cc_renderer* rr = cc_renderer_new(2);
  std::vector<uint8_t> buf(720 * 1280 * 4);
  uint32_t w = 0, hh = 0; uint64_t seq = 0; double ms = 0;
  auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < 20; ++i) { cc_document_set(doc, "/blocks/1/text", ("\"Typing " + std::to_string(i) + "\"").c_str()); cc_preview_request(rr, doc, 720, 1280); }
  while (!cc_preview_copy(rr, 0, buf.data(), buf.size(), &w, &hh, &seq, &ms)) std::this_thread::sleep_for(std::chrono::milliseconds(1));
  double total = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  std::printf("[preview] %ux%u render %.2f ms, 20 coalesced requests -> first frame in %.2f ms\n", w, hh, ms, total);
  EXPECT_EQ(w, 720u);
  EXPECT_LT(ms, 100.0);
  cc_renderer_free(rr); cc_document_free(doc);
}
