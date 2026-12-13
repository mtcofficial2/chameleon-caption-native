#include <gtest/gtest.h>
#include <fstream>
#include <vector>
#include "chameleon_core.h"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "stb_image.h"
#include "test_util.hpp"
using namespace cc;

// v2.2.3/v2.2.4 Wave 3D: the tweet frame is the headline (no white card / padding around it, publisher kept), branded intro / outro stingers.
namespace {
std::vector<uint8_t> slurp(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
class Wave3D : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurp(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  // A dark tweet card (1000x400) and a saturated green photo.
  static std::string tweetPng() {
    Bitmap q; q.resize(1000, 400);
    fillRect(q, 0, 0, 1000, 400, {0.05f, 0.05f, 0.06f, 1});
    std::string p = tmpPath("w3d_tweet.png"); writePng(q, p); return p;
  }
  static std::string greenPng() {
    Bitmap g; g.resize(540, 960);
    fillRect(g, 0, 0, 540, 960, {0.1f, 0.7f, 0.2f, 1});
    std::string p = tmpPath("w3d_green.png"); writePng(g, p); return p;
  }
  static Json photoDoc(const std::string& headline, bool quote, Json frameOnly = Json()) {
    Json d = createDocument(Kind::PhotoGraphic, "2026-12-13");
    d["canvas"]["background"]["assetId"] = "ast_bg";
    d["canvas"]["background"]["scrim"] = false;
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = headline;
    d["credit"] = Json{{"text", "Source: X / @someone"}};
    if (quote) { d["card"] = Json{{"quoteAssetId", "ast_tweet"}, {"quoteAspect", 2.5}}; if (frameOnly.is_boolean()) d["card"]["quoteFrameOnly"] = frameOnly; }
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static const BlockLayout* headline(const Layout& L) { for (auto& b : L.blocks) if (b.role == "headline") return &b; return nullptr; }
  static bool whiteish(const uint8_t* p) { return p[0] > 235 && p[1] > 235 && p[2] > 235; }
};
}  // namespace

static const BlockLayout* role(const Layout& L, const char* r) { for (auto& b : L.blocks) if (b.role == r) return &b; return nullptr; }

// v2.2.4: the tweet frame is the headline. It fills the headline block edge to edge, and the publisher elements (masthead band,
// credit row, footer band) stay exactly where a normal headline card puts them.
TEST_F(Wave3D, TweetFrameTakesTheHeadlineSlotAndKeepsPublisherElements) {
  Json tw = photoDoc("", true);
  EXPECT_TRUE(quoteFrameOnly(tw));
  Layout T = computeLayout(tw, defaultShaper());
  EXPECT_TRUE(T.frameOnly);
  Layout N = computeLayout(photoDoc("Rains return to Kampala", false), defaultShaper());
  const auto *th = headline(T), *nh = headline(N);
  ASSERT_TRUE(th); ASSERT_TRUE(nh);
  for (const char* r : {"masthead", "credit", "footer"}) {
    const auto *tb = role(T, r), *nb = role(N, r);
    ASSERT_TRUE(tb) << r << " missing on the tweet-only card";
    ASSERT_TRUE(nb) << r;
    EXPECT_EQ(tb->fill, nb->fill) << r;
    if (std::string(r) != "credit") EXPECT_NEAR(tb->h, nb->h, 0.5) << r;  // the credit row keeps the quote card's own spacing
    EXPECT_NEAR(tb->x, nb->x, 0.5) << r;
    EXPECT_EQ(tb->lines.size(), nb->lines.size()) << r;
  }
  // order: masthead, headline (= tweet frame), credit, footer
  std::vector<std::string> order; for (auto& b : T.blocks) if (b.insideCard) order.push_back(b.role);
  EXPECT_EQ(order, (std::vector<std::string>{"masthead", "headline", "credit", "footer"}));
  const auto* mast = role(T, "masthead"); const auto* cr = role(T, "credit");
  // the frame fills the headline slot: full card width, flush under the masthead and flush above the credit row
  EXPECT_EQ(th->fill, "transparent");
  EXPECT_NEAR(th->x + th->quoteX, T.cardX, 0.5);
  EXPECT_NEAR(th->quoteW, T.cardW, 1.0);
  EXPECT_NEAR(th->quoteY, 0, 0.5);
  EXPECT_NEAR(th->h, th->quoteH, 0.5);
  EXPECT_NEAR(th->y, mast->y + mast->h, 0.5);
  EXPECT_NEAR(cr->y, th->y + th->quoteH, 0.5);
  EXPECT_TRUE(layoutToJson(T)["blocks"][1].value("frameOnly", false));
}

TEST_F(Wave3D, TweetOnlyRenderKeepsPublisherPixelsAndHasZeroWhiteAroundTheFrame) {
  Json d = photoDoc("", true);
  Renderer r(2);
  r.setAsset("ast_tweet", tweetPng()); r.setAsset("ast_bg", greenPng());
  Bitmap b; r.renderFull(d, "2026-12-13", 1.0f, b);
  Layout L = computeLayout(d, defaultShaper());
  const auto* h = headline(L); ASSERT_TRUE(h);
  const auto* mast = role(L, "masthead"); const auto* foot = role(L, "footer");
  ASSERT_TRUE(mast); ASSERT_TRUE(foot);
  int x0 = static_cast<int>(h->x + h->quoteX), y0 = static_cast<int>(h->y + h->quoteY), x1 = x0 + static_cast<int>(h->quoteW), y1 = y0 + static_cast<int>(h->quoteH);
  auto px = [&](int x, int y) { return b.row(std::clamp(y, 0, b.h - 1)) + std::clamp(x, 0, b.w - 1) * 4; };
  auto isBlue = [&](const uint8_t* p) { return p[2] > 120 && p[0] < 80 && p[1] < 120; };
  // publisher masthead band right above the frame, footer band below the credit row
  EXPECT_TRUE(isBlue(px(x0 + 6, static_cast<int>(mast->y + mast->h / 2)))) << "masthead band";
  EXPECT_TRUE(isBlue(px(x0 + 6, static_cast<int>(foot->y + foot->h / 2)))) << "footer band";
  // just above the frame (inside the masthead) and just below it (credit row): no white padding strip, no photo gap
  for (int k = 1; k <= 3; ++k) {
    EXPECT_TRUE(isBlue(px((x0 + x1) / 2, y0 - k))) << "above " << k;
  }
  const auto* cr = role(L, "credit"); ASSERT_TRUE(cr);
  int creditInk = 0;
  for (int y = static_cast<int>(cr->y); y < static_cast<int>(cr->y + cr->h); ++y)
    for (int x = x0; x < x1; ++x) { const uint8_t* p = px(x, y); creditInk += p[0] < 120 && p[1] < 120 && p[2] < 120; }
  EXPECT_GT(creditInk, 20) << "credit row text";
  // beside the frame (outside the card): only the photo, never white card fill
  int white = 0;
  for (int k = 3; k <= 30; k += 3)
    for (int y = y0; y < y1; y += 5) { white += whiteish(px(x0 - k, y)) + whiteish(px(x1 + k, y)); }
  EXPECT_EQ(white, 0);
  const uint8_t* in = px((x0 + x1) / 2, (y0 + y1) / 2);
  EXPECT_LT(in[0], 30);  // the tweet itself
}

TEST_F(Wave3D, ClassicCardsKeepTheirWhiteCard) {
  // a headline + tweet, and a tweet with frame-only switched off: both keep the white Newsroom card
  for (Json d : {photoDoc("Minister responds", true), photoDoc("", true, false)}) {
    EXPECT_FALSE(quoteFrameOnly(d));
    Layout L = computeLayout(d, defaultShaper());
    EXPECT_FALSE(L.frameOnly);
    const auto* h = headline(L); ASSERT_TRUE(h);
    EXPECT_EQ(h->fill, "#ffffff");
    Renderer r(2);
    r.setAsset("ast_tweet", tweetPng()); r.setAsset("ast_bg", greenPng());
    Bitmap b; r.renderFull(d, "2026-12-13", 1.0f, b);
    const uint8_t* p = b.row(static_cast<int>(h->y + h->quoteY + 10)) + static_cast<int>(h->x + h->quoteX - h->padX / 2) * 4;
    EXPECT_TRUE(whiteish(p));
  }
  // plain Newsroom Classic (no quote) renders exactly as before: identical with or without the flag set
  Json plain = photoDoc("Rains return to Kampala", false);
  Json flagged = plain; flagged["card"]["quoteFrameOnly"] = true;
  Renderer a(2), c(2);
  a.setAsset("ast_bg", greenPng()); c.setAsset("ast_bg", greenPng());
  Bitmap x, y; a.renderFull(plain, "2026-12-13", 0.5f, x); c.renderFull(validateDesign(flagged).doc, "2026-12-13", 0.5f, y);
  EXPECT_EQ(x.px, y.px);
}

TEST_F(Wave3D, FrameOnlyFlagSurvivesValidationForVideo) {
  Json d = createDocument(Kind::Video, "2026-12-13");
  d["video"]["quoteAssetId"] = "q"; d["video"]["quoteAspect"] = 2.0; d["video"]["quoteFrameOnly"] = false;
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["video"]["quoteFrameOnly"], false);
  EXPECT_FALSE(quoteFrameOnly(v.doc));
  v.doc["video"].erase("quoteFrameOnly");
  EXPECT_TRUE(quoteFrameOnly(v.doc));
  Layout L = computeLayout(v.doc, defaultShaper());
  EXPECT_TRUE(L.frameOnly);
}

TEST_F(Wave3D, StingerPngIsBrandedAndOpaque) {
  Bitmap logo; logo.resize(200, 200); fillRect(logo, 0, 0, 200, 200, {1, 0, 0, 1});
  std::string lp = tmpPath("w3d_logo.png"); writePng(logo, lp);
  std::string out = tmpPath("w3d_stinger.png");
  Json o = {{"width", 540}, {"height", 960}, {"kind", "outro"}, {"title", "Chameleon News"}, {"subtitle", "Follow @chameleon"}, {"accent", "#00ff00"}, {"logoPath", lp}};
  ASSERT_EQ(cc_render_stinger_png(o.dump().c_str(), out.c_str()), CC_OK);
  int w, h, n;
  unsigned char* px = stbi_load(out.c_str(), &w, &h, &n, 4);
  ASSERT_TRUE(px);
  EXPECT_EQ(w, 540); EXPECT_EQ(h, 960);
  auto at = [&](int x, int y) { return px + (static_cast<size_t>(y) * w + x) * 4; };
  EXPECT_EQ(at(5, 5)[3], 255); EXPECT_LT(at(5, 5)[1], 40);  // dark top
  EXPECT_GT(at(5, h - 3)[1], at(5, 5)[1] + 60);              // fades toward the accent
  int red = 0, white = 0;
  for (int y = 0; y < h; y += 2) for (int x = 0; x < w; x += 2) { auto p = at(x, y); red += p[0] > 200 && p[1] < 60; white += p[0] > 230 && p[1] > 230 && p[2] > 230; }
  EXPECT_GT(red, 500);    // the logo
  EXPECT_GT(white, 200);  // the title text
  stbi_image_free(px);
  EXPECT_NE(cc_render_stinger_png("nope", out.c_str()), CC_OK);
  EXPECT_NE(cc_render_stinger_png(nullptr, out.c_str()), CC_OK);
}
