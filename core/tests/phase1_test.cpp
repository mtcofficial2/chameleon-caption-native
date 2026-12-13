#include <gtest/gtest.h>
#include <fstream>
#include <vector>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// Phase 1: quote screenshots on photo posts, editorial tag pills, ==keyword== headline highlights.
namespace {
std::vector<uint8_t> slurp(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
class Phase1 : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurp(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static std::string quotePng() {
    Bitmap q; q.resize(900, 300);
    fillRect(q, 0, 0, 900, 300, {0, 0, 0, 1});
    for (int i = 0; i < 3; ++i) fillRect(q, 100, 110.f + i * 50, 700, 24, {1, 1, 1, 1});
    std::string p = tmpPath("phase1_quote.png");
    writePng(q, p);
    return p;
  }
  static Json doc(Kind k, const std::string& headline, Json card = Json()) {
    Json d = createDocument(k, "2026-12-12");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = headline;
    if (!card.is_null()) d["card"] = card;
    auto v = validateDesign(d);
    EXPECT_TRUE(v.ok) << v.error;
    return v.doc;
  }
  static const BlockLayout& head(const Layout& L) { for (auto& b : L.blocks) if (b.role == "headline") return b; throw std::runtime_error("no headline"); }
};
}  // namespace

TEST_F(Phase1, CardSettingsAreOptionalAndNormalized) {
  Json plain = doc(Kind::PhotoGraphic, "Plain");
  EXPECT_FALSE(plain.contains("card"));  // older designs serialize byte-for-byte as before
  Json c = {{"quoteAssetId", "ast_q"}, {"quoteAspect", 3.0}, {"quoteScale", 9}, {"tagPillEnabled", true}, {"tagPillText", "breaking"},
            {"tagPillColor", "#F59E0B"}, {"highlightColor", "nope"}, {"highlightStyle", "weird"}};
  Json d = doc(Kind::PhotoGraphic, "x", c);
  EXPECT_EQ(d["card"]["quoteAssetId"], "ast_q");
  EXPECT_EQ(d["card"]["quoteScale"], 1);
  EXPECT_EQ(d["card"]["tagPillColor"], "#f59e0b");
  EXPECT_EQ(d["card"]["highlightColor"], "#facc15");
  EXPECT_EQ(d["card"]["highlightStyle"], "marker");
  Json noAspect = d; noAspect["card"]["quoteAspect"] = nullptr;
  EXPECT_TRUE(validateDesign(noAspect).doc["card"]["quoteAssetId"].is_null());
  auto parsed = parseDesignFile(designFile(d).dump());
  ASSERT_TRUE(parsed.ok);
  EXPECT_EQ(parsed.doc, d);
  Json t = makeTemplate(d, "Look");  // templates keep the pill / highlight look, never the quote
  EXPECT_TRUE(t["document"]["card"]["quoteAssetId"].is_null());
  EXPECT_TRUE(t["document"]["card"]["tagPillEnabled"].get<bool>());
  Json applied = applyTemplate(d, t);
  EXPECT_EQ(applied["card"]["quoteAssetId"], "ast_q");
  // the atomic /card set used by the Flutter sheet is one undo step
  EditableDocument ed(plain);
  ed.set("/card", d["card"]);
  EXPECT_EQ(ed.json()["card"]["quoteAssetId"], "ast_q");
  ASSERT_TRUE(ed.undo());
  EXPECT_FALSE(ed.json().contains("card"));
}

TEST_F(Phase1, PhotoPostQuoteFitsInsideCard) {
  Json d = doc(Kind::PhotoGraphic, "", {{"quoteAssetId", "ast_q"}, {"quoteAspect", 3.0}});
  Layout L = computeLayout(d, defaultShaper());
  const auto& h = head(L);
  ASSERT_TRUE(L.quote);
  ASSERT_TRUE(h.hasQuote);
  EXPECT_TRUE(h.lines.empty());
  EXPECT_NEAR(h.quoteW / h.quoteH, 3.0, 0.03);
  EXPECT_NEAR(h.quoteY, h.h - h.quoteY - h.quoteH, 0.5);
  EXPECT_LE(L.cardY + L.cardH, L.frameH);
  Json withText = doc(Kind::PhotoGraphic, "Minister responds", {{"quoteAssetId", "ast_q"}, {"quoteAspect", 3.0}, {"quoteScale", 0.8}});
  const Layout L2 = computeLayout(withText, defaultShaper());  // keep the Layout alive: head() returns a reference into it
  const auto& h2 = head(L2);
  EXPECT_FALSE(h2.lines.empty());
  EXPECT_GT(h2.quoteY, h2.padTop + h2.lineHeight * h2.lines.size());
  Renderer r(2);
  r.setAsset("ast_q", quotePng());
  Bitmap b; r.renderFull(d, "2026-12-12", 1.0f, b);
  int qx = static_cast<int>(h.x + h.quoteX), qy = static_cast<int>(h.y + h.quoteY);
  EXPECT_LT(b.row(qy + 30)[(qx + 30) * 4], 30);                       // black screenshot body
  EXPECT_GT(b.row(qy + static_cast<int>(h.quoteH * 122 / 300))[(qx + static_cast<int>(h.quoteW / 2)) * 4], 100);  // text bar
  // card layer moves it (split render equals full render)
  Bitmap card; r.renderLayer(d, "2026-12-12", 1.0f, kLayerCard, card);
  EXPECT_GT(card.row(qy + 30)[(qx + 30) * 4 + 3], 250);
}

TEST_F(Phase1, TagPillSitsAboveHeadlineInsideCard) {
  Json off = doc(Kind::Video, "Floods hit the city");
  Json on = doc(Kind::Video, "Floods hit the city", {{"tagPillEnabled", true}, {"tagPillText", " breaking "}, {"tagPillColor", "#e5484d"}});
  Layout a = computeLayout(off, defaultShaper()), b = computeLayout(on, defaultShaper());
  const auto& ha = head(a); const auto& hb = head(b);
  EXPECT_FALSE(ha.hasPill);
  ASSERT_TRUE(hb.hasPill);
  EXPECT_EQ(hb.pillText, "BREAKING");
  EXPECT_GT(hb.h, ha.h);
  EXPECT_NEAR(hb.pillX, hb.padX, 0.5);                       // left aligned with the headline
  EXPECT_LE(hb.pillY + hb.pillH, hb.padTop);                 // above the first line
  EXPECT_GT(hb.pillW, hb.pillH);
  EXPECT_TRUE(layoutToJson(b)["blocks"][1].contains("pill"));
  // disabled or blank pill = identical layout to no card at all
  Json blank = doc(Kind::Video, "Floods hit the city", {{"tagPillEnabled", true}, {"tagPillText", "  "}});
  EXPECT_EQ(layoutToJson(computeLayout(blank, defaultShaper())), layoutToJson(a));
  Renderer r(2);
  Bitmap card; r.renderLayer(on, "2026-12-12", 1.0f, kLayerCard, card);
  int px = static_cast<int>(hb.x + hb.pillX + 4), py = static_cast<int>(hb.y + hb.pillY + hb.pillH / 2);
  const uint8_t* p = card.row(py) + px * 4;
  EXPECT_GT(p[0], 200); EXPECT_LT(p[1], 110);                // Breaking Red, in the card layer (drags with the card)
  // pill + quote-only: pill above the screenshot
  Json pq = doc(Kind::PhotoGraphic, "", {{"quoteAssetId", "ast_q"}, {"quoteAspect", 3.0}, {"tagPillEnabled", true}, {"tagPillText", "LIVE"}});
  const Layout L3 = computeLayout(pq, defaultShaper());
  const auto& h3 = head(L3);
  EXPECT_LE(h3.pillY + h3.pillH, h3.quoteY);
  // centred headline centres the pill
  Json centred = on; for (auto& bl : centred["blocks"]) if (bl["role"] == "headline") bl["align"] = "center";
  const Layout Lc = computeLayout(validateDesign(centred).doc, defaultShaper());
  const auto& hc = head(Lc);
  EXPECT_NEAR(hc.pillX + hc.pillW / 2, hc.w / 2, 1.0);
}

TEST_F(Phase1, HighlightMarkersAreStrippedAndFlagged) {
  std::vector<uint8_t> f;
  EXPECT_EQ(stripHighlights("President announces ==50% fuel cut== today", f), "President announces 50% fuel cut today");
  ASSERT_EQ(f.size(), std::string("President announces 50% fuel cut today").size());
  EXPECT_EQ(f[0], 0); EXPECT_EQ(f[20], 1); EXPECT_EQ(f[31], 1); EXPECT_EQ(f[33], 0);
  EXPECT_EQ(stripHighlights("a == b", f), "a == b"); EXPECT_TRUE(f.empty());   // unmatched stays literal
  EXPECT_EQ(stripHighlights("plain headline", f), "plain headline"); EXPECT_TRUE(f.empty());
  EXPECT_EQ(stripHighlights("==Kampala== \xF0\x9F\x94\xA5 ==rain==", f), "Kampala \xF0\x9F\x94\xA5 rain");  // emoji keeps one flag slot
  ASSERT_EQ(f.size(), 14u);
  EXPECT_EQ(f[7], 0); EXPECT_EQ(f[8], 0); EXPECT_EQ(f[10], 1);
}

TEST_F(Phase1, HighlightLayoutWrapsAndPlainHeadlinesUnchanged) {
  Json plain = doc(Kind::Video, "President announces fuel cut today across all regions of the country");
  Json marked = doc(Kind::Video, "President announces ==fuel cut today across all regions== of the country");
  Layout a = computeLayout(plain, defaultShaper()), b = computeLayout(marked, defaultShaper());
  const auto& ha = head(a); const auto& hb = head(b);
  ASSERT_EQ(ha.lines.size(), hb.lines.size());
  for (size_t i = 0; i < ha.lines.size(); ++i) { EXPECT_EQ(ha.lines[i].text, hb.lines[i].text); EXPECT_TRUE(ha.lines[i].hl.empty()); }
  EXPECT_EQ(layoutToJson(a), layoutToJson(b));  // identical geometry: markers never take space
  int marked_lines = 0;
  for (auto& ln : hb.lines) if (!ln.hl.empty()) { ++marked_lines; EXPECT_EQ(ln.hl.size(), decodeUtf8(ln.text).size()); }
  EXPECT_GE(marked_lines, 2);  // the highlight wraps across lines
}

TEST_F(Phase1, HighlightRendersMarkerAndTextStyles) {
  auto render = [](const Json& d) { Renderer r(2); Bitmap b; r.renderLayer(d, "2026-12-12", 1.0f, kLayerCard, b); return b; };
  Json plain = doc(Kind::Video, "Rains return today");
  Json marker = doc(Kind::Video, "Rains ==return== today", {{"highlightStyle", "marker"}, {"highlightColor", "#facc15"}});
  Json text = doc(Kind::Video, "Rains ==return== today", {{"highlightStyle", "text"}, {"highlightColor", "#e5484d"}});
  Bitmap p = render(plain), m = render(marker), t = render(text);
  auto count = [](const Bitmap& b, auto pred) { size_t n = 0; for (size_t i = 0; i < b.px.size(); i += 4) n += pred(b.px.data() + i); return n; };
  auto yellow = [](const uint8_t* q) { return q[0] > 220 && q[1] > 180 && q[2] < 80; };
  auto red = [](const uint8_t* q) { return q[0] > 180 && q[1] < 110 && q[2] < 110; };
  EXPECT_EQ(count(p, yellow), 0u);
  EXPECT_GT(count(m, yellow), 2000u);
  EXPECT_GT(count(t, red), 200u);
  EXPECT_EQ(count(t, yellow), 0u);
  // Photo graphic plain headline renders identically with and without an empty card object
  Json a = doc(Kind::PhotoGraphic, "Same"), b = doc(Kind::PhotoGraphic, "Same", Json::object());
  Renderer r1(2), r2(2); Bitmap x, y; r1.renderFull(a, "2026-12-12", 0.5f, x); r2.renderFull(b, "2026-12-12", 0.5f, y);
  EXPECT_EQ(x.px, y.px);
}

TEST_F(Phase1, PreviewPng) {
  const char* out = std::getenv("CC_PHASE1_PREVIEW_OUT");
  if (!out) GTEST_SKIP();
  Json d = doc(Kind::Video, "President announces ==50% fuel cut== today", {{"tagPillEnabled", true}, {"tagPillText", "BREAKING"}});
  d["canvas"]["height"] = 1350; d["canvas"]["aspectRatio"] = "4/5"; d = validateDesign(d).doc;
  Renderer r(2);
  Json png = d; png["export"]["pixelRatio"] = 1;
  ASSERT_TRUE(r.renderPng(png, "2026-12-12", std::string(out) + "_video.png"));
  Json p = doc(Kind::PhotoGraphic, "", {{"quoteAssetId", "ast_q"}, {"quoteAspect", 3.0}, {"tagPillEnabled", true}, {"tagPillText", "EXCLUSIVE"}, {"tagPillColor", "#f59e0b"}});
  r.setAsset("ast_q", quotePng());
  ASSERT_TRUE(r.renderPng(p, "2026-12-12", std::string(out) + "_photo.png"));
}
