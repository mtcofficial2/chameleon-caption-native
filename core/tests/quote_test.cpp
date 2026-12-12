#include <gtest/gtest.h>
#include <cstdlib>
#include <fstream>
#include <vector>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

namespace {
std::vector<uint8_t> slurpFile(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }

class Quote : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurpFile(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  // A synthetic 1024x320 dark-mode post: black, a white avatar disc and white "text" bars.
  static std::string syntheticQuote() {
    Bitmap q; q.resize(1024, 320);
    fillRect(q, 0, 0, 1024, 320, {0, 0, 0, 1});
    fillRoundRect(q, 24, 24, 80, 80, 40, {0.9f, 0.9f, 0.9f, 1});
    for (int i = 0; i < 3; ++i) fillRect(q, 128, 130.f + i * 44, 840, 22, {1, 1, 1, 1});
    std::string p = tmpPath("quote_synthetic.png");
    writePng(q, p);
    return p;
  }
  static Json videoDoc(const std::string& headline, bool quote, double scale = 1.0) {
    Json d = createDocument(Kind::Video, "2026-12-12");
    d["canvas"]["height"] = 1350; d["canvas"]["aspectRatio"] = "4/5";
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = headline;
    if (quote) { d["video"]["quoteAssetId"] = "ast_quote_1"; d["video"]["quoteAspect"] = 1024.0 / 320.0; d["video"]["quoteScale"] = scale; }
    auto v = validateDesign(d);
    EXPECT_TRUE(v.ok) << v.error;
    return v.doc;
  }
  static const BlockLayout& headline(const Layout& L) {
    for (auto& b : L.blocks) if (b.role == "headline") return b;
    throw std::runtime_error("no headline");
  }
};
}  // namespace

TEST_F(Quote, DocumentKeepsQuoteFieldsAndRejectsBadOnes) {
  Json d = videoDoc("", true, 0.8);
  EXPECT_EQ(d["video"]["quoteAssetId"], "ast_quote_1");
  EXPECT_NEAR(d["video"]["quoteAspect"].get<double>(), 3.2, 1e-9);
  EXPECT_NEAR(d["video"]["quoteScale"].get<double>(), 0.8, 1e-9);
  Json bad = d; bad["video"]["quoteAspect"] = nullptr; bad["video"]["quoteScale"] = 5;
  auto v = validateDesign(bad);
  ASSERT_TRUE(v.ok);
  EXPECT_TRUE(v.doc["video"]["quoteAssetId"].is_null());  // no aspect, no quote
  EXPECT_EQ(v.doc["video"]["quoteScale"], 1);
  Json old = d; old["video"].erase("quoteAssetId"); old["video"].erase("quoteAspect"); old["video"].erase("quoteScale");
  auto o = validateDesign(old);  // designs saved before quotes existed still open
  ASSERT_TRUE(o.ok);
  EXPECT_TRUE(o.doc["video"]["quoteAssetId"].is_null());
  // templates are a look: they never carry the quote, applying one keeps the project's quote
  Json t = makeTemplate(d, "Look");
  EXPECT_TRUE(t["document"]["video"]["quoteAssetId"].is_null());
  Json applied = applyTemplate(d, t);
  EXPECT_EQ(applied["video"]["quoteAssetId"], "ast_quote_1");
  // round trip through the .chameleon.json file
  auto parsed = parseDesignFile(designFile(d).dump());
  ASSERT_TRUE(parsed.ok) << parsed.error;
  EXPECT_EQ(parsed.doc["video"]["quoteAssetId"], "ast_quote_1");
}

TEST_F(Quote, WideQuoteAloneFillsInnerCardWithBalancedPadding) {
  Json d = videoDoc("", true);
  Layout L = computeLayout(d, defaultShaper());
  const auto& h = headline(L);
  ASSERT_TRUE(h.hasQuote);
  EXPECT_TRUE(h.lines.empty());                       // no placeholder text in quote-only mode
  EXPECT_NEAR(h.quoteW, h.w - 2 * h.padX, 1.0);       // 100% of the inner width
  EXPECT_NEAR(h.quoteW / h.quoteH, 3.2, 0.03);        // aspect kept, no stretch
  EXPECT_NEAR(h.quoteY, h.h - h.quoteY - h.quoteH, 0.5);  // equal top / bottom padding
  EXPECT_NEAR(h.quoteY, h.padX, 0.5);                 // same as the side margin
  float top = static_cast<float>(headerBottom(L.frameW, L.frameH, "newsroom"));
  EXPECT_GE(L.cardY, top);                             // clear of the date badge
  EXPECT_LE(L.cardY + L.cardH, L.frameH - std::round(L.frameW * 0.11f));  // clear of the footer bug
  EXPECT_TRUE(layoutToJson(L)["blocks"][1].contains("quote"));

  Renderer r(2);
  r.setAsset("ast_quote_1", syntheticQuote());
  Bitmap b; r.renderFull(d, "2026-12-12", 1.0f, b);
  int qx = static_cast<int>(h.x + h.quoteX), qy = static_cast<int>(h.y + h.quoteY);
  auto px = [&](int x, int y) { return b.row(y) + x * 4; };
  EXPECT_LT(px(qx + 20, qy + static_cast<int>(h.quoteH) - 20)[0], 20);   // black screenshot body
  EXPECT_GT(px(qx + static_cast<int>(h.quoteW * 0.5f), qy + static_cast<int>(h.quoteH * 141.f / 320.f))[0], 100);  // text bars
  EXPECT_GT(px(qx - 10, qy + 40)[0], 245);              // white card padding beside it
  EXPECT_GT(px(qx + 1, qy + 1)[0], 200);                // anti-aliased rounded corner shows the card
  // corner pixel is lighter than the straight edge midway (rounded, not square)
  EXPECT_GT(px(qx, qy)[0], px(qx + 40, qy + 40)[0]);
}

TEST_F(Quote, QuoteWithHeadlineStacksTextThenImage) {
  Json d = videoDoc("Minister responds to the viral post", true, 0.8);
  Layout L = computeLayout(d, defaultShaper());
  const auto& h = headline(L);
  ASSERT_TRUE(h.hasQuote);
  ASSERT_FALSE(h.lines.empty());
  float textBottom = h.padTop + h.lineHeight * h.lines.size();
  EXPECT_GT(h.quoteY, textBottom + 20);                 // clean vertical gap
  EXPECT_NEAR(h.quoteW, std::round((h.w - 2 * h.padX) * 0.8f), 1.0);
  EXPECT_NEAR(h.quoteX + h.quoteW / 2, h.w / 2, 1.0);   // centred
  EXPECT_GE(L.cardY, static_cast<float>(headerBottom(L.frameW, L.frameH, "newsroom")));
  EXPECT_LE(L.cardY + L.cardH, L.frameH - std::round(L.frameW * 0.11f));
}

TEST_F(Quote, TextOnlyCardsAreUnchanged) {
  Json plain = videoDoc("Rains return to Kampala", false);
  Json scaled = plain; scaled["video"]["quoteScale"] = 0.7;  // a scale without a quote changes nothing
  Layout a = computeLayout(plain, defaultShaper()), b = computeLayout(validateDesign(scaled).doc, defaultShaper());
  EXPECT_EQ(layoutToJson(a), layoutToJson(b));
  EXPECT_FALSE(a.quote);
  for (auto& bl : a.blocks) EXPECT_FALSE(bl.hasQuote);
  Json empty = videoDoc("", false);
  Layout e = computeLayout(empty, defaultShaper());
  EXPECT_EQ(headline(e).lines.at(0).text.substr(0, 4), "Your");  // placeholder still shows without a quote
  Renderer r(2);
  Bitmap x, y;
  r.renderFull(plain, "2026-12-12", 0.5f, x);
  Renderer r2(2);
  r2.setAsset("ast_quote_1", syntheticQuote());       // a registered but unused quote never paints
  r2.renderFull(plain, "2026-12-12", 0.5f, y);
  EXPECT_EQ(x.px, y.px);
}

TEST_F(Quote, MinimalFrameAndOverlayInvalidation) {
  Json d = videoDoc("", true);
  d["video"]["frame"] = "minimal";
  d = validateDesign(d).doc;
  Layout L = computeLayout(d, defaultShaper());
  EXPECT_GE(L.cardY, static_cast<float>(headerBottom(L.frameW, L.frameH, "minimal")));
  Renderer r(2);
  r.overlay(d, "2026-12-12", 0.5f);
  r.setAsset("ast_quote_1", syntheticQuote());          // file arrives after the first preview
  r.overlay(d, "2026-12-12", 0.5f);
  EXPECT_EQ(r.overlayRasterizations(), 2u);
}

// Renders a real 1080x1350 Newsroom video card for visual review when CC_QUOTE_PREVIEW_OUT is set.
TEST_F(Quote, PreviewPng) {
  const char* out = std::getenv("CC_QUOTE_PREVIEW_OUT");
  const char* sample = std::getenv("CC_QUOTE_SAMPLE");
  const char* frame = std::getenv("CC_QUOTE_FRAME");
  const char* head = std::getenv("CC_QUOTE_HEADLINE");
  Json d = videoDoc(head ? head : "", true);
  d["video"]["captionY"] = 0.66;
  if (sample) {  // real aspect of the sample
    int w = 0, h = 0;
    std::ifstream f(sample, std::ios::binary); std::vector<uint8_t> hd(24); f.read(reinterpret_cast<char*>(hd.data()), 24);
    w = (hd[16] << 24) | (hd[17] << 16) | (hd[18] << 8) | hd[19]; h = (hd[20] << 24) | (hd[21] << 16) | (hd[22] << 8) | hd[23];
    if (w > 0 && h > 0) d["video"]["quoteAspect"] = static_cast<double>(w) / h;
  }
  d = validateDesign(d).doc;
  Renderer r(2);
  r.setAsset("ast_quote_1", sample ? sample : syntheticQuote());
  if (frame) r.setAsset("__video_frame", frame);
  std::string path = out ? out : tmpPath("quote_preview.png");
  Json png = d; png["export"]["pixelRatio"] = 1;
  ASSERT_TRUE(r.renderPng(png, "2026-12-12", path));
}

// Regression (AQUOS R7, Dec 12): the Flutter sheet used to write quoteAspect then quoteAssetId as two set() calls.
// Each set() re-validates, so the pair is wiped one by one; the app now writes the whole /video object at once.
TEST(QuoteEdit, PairMustBeWrittenInOneSet) {
  Json base = createDocument(Kind::Video, "2026-12-12");
  base["video"].erase("quoteAssetId"); base["video"].erase("quoteAspect");  // a design saved before quotes existed
  auto v0 = validateDesign(base); ASSERT_TRUE(v0.ok) << v0.error;
  EditableDocument split(v0.doc);
  split.beginGroup(); split.set("/video/quoteAspect", 1.8); split.set("/video/quoteAssetId", "ast_quote_1"); split.endGroup();
  EXPECT_TRUE(split.json()["video"]["quoteAssetId"].is_null());

  EditableDocument atomic(v0.doc);
  Json vid = atomic.json()["video"]; vid["quoteAssetId"] = "ast_quote_1"; vid["quoteAspect"] = 1080.0 / 2400.0;
  atomic.set("/video", vid);
  EXPECT_EQ(atomic.json()["video"]["quoteAssetId"], "ast_quote_1");
  EXPECT_NEAR(atomic.json()["video"]["quoteAspect"].get<double>(), 0.45, 1e-9);
  ASSERT_TRUE(atomic.undo());
  EXPECT_TRUE(atomic.json()["video"]["quoteAssetId"].is_null());
  ASSERT_TRUE(atomic.redo());
  EXPECT_EQ(atomic.json()["video"]["quoteAssetId"], "ast_quote_1");
}


// Quality: backgrounds and logos are resampled (box when shrinking, bilinear when enlarging), never nearest-neighbour.
TEST(QuoteEdit, BlitResampledAveragesInsteadOfDroppingPixels) {
  Image chk; chk.w = 64; chk.h = 64; chk.px.resize(64 * 64 * 4);
  for (int y = 0; y < 64; ++y) for (int x = 0; x < 64; ++x) {
    uint8_t v = ((x + y) & 1) ? 255 : 0; uint8_t* p = chk.px.data() + (y * 64 + x) * 4; p[0] = p[1] = p[2] = v; p[3] = 255;
  }
  Bitmap small; small.resize(16, 16);
  blitResampled(small, chk, 0, 0, 0.25f, 0.25f);  // 4:1 shrink of a 1px checkerboard -> flat mid grey (nearest gives 0 or 255)
  for (int y = 0; y < 16; ++y) for (int x = 0; x < 16; ++x) { EXPECT_NEAR(small.row(y)[x * 4], 127.5, 2.0); EXPECT_EQ(small.row(y)[x * 4 + 3], 255); }
  Image ramp; ramp.w = 2; ramp.h = 1; ramp.px = {0, 0, 0, 255, 255, 255, 255, 255};
  Bitmap big; big.resize(8, 1);
  blitResampled(big, ramp, 0, 0, 4.f, 1.f);  // enlarge: smooth ramp, not two hard blocks
  int distinct = 0; for (int x = 1; x < 8; ++x) distinct += big.row(0)[x * 4] != big.row(0)[(x - 1) * 4];
  EXPECT_GE(distinct, 4);
  Bitmap off; off.resize(8, 8);
  blitResampled(off, ramp, 100, 100, 1, 1);  // fully outside: untouched
  for (auto v : off.px) EXPECT_EQ(v, 0);
}
