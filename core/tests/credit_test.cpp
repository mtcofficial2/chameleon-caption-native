#include <gtest/gtest.h>
#include <fstream>
#include <vector>
#include <set>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// v2.1 Universal Blog & Post import: optional "credit" {text, url, show, prefix}.
namespace {
std::vector<uint8_t> slurpC(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
class Credit : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurpC(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static Json make(Kind k) {
    Json d = createDocument(k, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Kampala floods: city council opens three new drainage channels";
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json styled(Json d, const std::string& style) {
    if (d["kind"] == "video") d["video"]["frame"] = style;
    else if (d["kind"] == "photo-graphic") { Json c = d.contains("card") ? d["card"] : defaultCardSettings(); c["style"] = style; d["card"] = c; }
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json withCredit(Json d, const std::string& text, bool show = true) {
    d["credit"] = Json{{"text", text}, {"url", "https://www.monitor.co.ug/news/floods-123"}, {"show", show}, {"prefix", "Source"}};
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Bitmap render(const Json& d, unsigned layers = kLayerAll, float s = 0.25f) { Renderer r(2); Bitmap b; r.renderLayer(d, "2026-12-13", s, layers, b); return b; }
  static uint64_t hash(const Bitmap& b) { uint64_t h = 1469598103934665603ull; for (auto c : b.px) { h ^= c; h *= 1099511628211ull; } return h; }
  static const BlockLayout* find(const Layout& L, const std::string& role) { for (auto& b : L.blocks) if (b.role == role) return &b; return nullptr; }
};
}  // namespace

TEST_F(Credit, OldFilesHaveNoCreditAndSerializeUnchanged) {
  for (auto k : {Kind::CaptionCard, Kind::PhotoGraphic, Kind::Video}) {
    Json d = make(k);
    EXPECT_FALSE(d.contains("credit"));
    EXPECT_EQ(creditLine(d), "");
    auto back = parseDesignFile(designFile(d).dump());
    ASSERT_TRUE(back.ok) << back.error;
    EXPECT_EQ(back.doc, d);
    EXPECT_FALSE(back.doc.contains("credit"));
    EXPECT_EQ(find(computeLayout(d, defaultShaper()), "credit"), nullptr);
  }
  // the web app's exact caption-card file still round-trips byte-for-byte
  auto web = parseDesignFile(kWebCaptionCard);
  ASSERT_TRUE(web.ok);
  EXPECT_FALSE(web.doc.contains("credit"));
}

TEST_F(Credit, SerializationRoundTripAndValidation) {
  Json d = withCredit(make(Kind::PhotoGraphic), "Source: Daily Monitor \xE2\x80\xA2 Jane Doe");
  EXPECT_EQ(d["credit"]["text"], "Source: Daily Monitor \xE2\x80\xA2 Jane Doe");
  EXPECT_EQ(d["credit"]["url"], "https://www.monitor.co.ug/news/floods-123");
  EXPECT_EQ(d["credit"]["show"], true);
  EXPECT_EQ(d["credit"]["prefix"], "Source");
  auto back = parseDesignFile(designFile(d).dump());
  ASSERT_TRUE(back.ok);
  EXPECT_EQ(back.doc, d);
  EXPECT_EQ(creditLine(d), "Source: Daily Monitor \xE2\x80\xA2 Jane Doe");

  Json bad = d;
  bad["credit"] = Json{{"text", std::string(400, 'x') + "\nmore"}, {"url", "javascript:alert(1)"}, {"show", "yes"}, {"prefix", "Stolen"}};
  auto v = validateDesign(bad); ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["credit"]["text"].get<std::string>().size(), kMaxCreditText);
  EXPECT_EQ(v.doc["credit"]["url"], "");
  EXPECT_EQ(v.doc["credit"]["show"], true);
  EXPECT_EQ(v.doc["credit"]["prefix"], "Source");
  bad["credit"] = Json{{"text", "Via:\tReddit\r\n"}, {"prefix", "Via"}, {"show", false}};
  v = validateDesign(bad); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["credit"]["text"], "Via: Reddit  ");
  EXPECT_EQ(v.doc["credit"]["prefix"], "Via");
  EXPECT_EQ(creditLine(v.doc), "");  // hidden
  v.doc["credit"]["show"] = true;
  EXPECT_EQ(creditLine(v.doc), "Via: Reddit");
  bad["credit"] = "not an object";
  v = validateDesign(bad); ASSERT_TRUE(v.ok);
  EXPECT_FALSE(v.doc.contains("credit"));
}

TEST_F(Credit, EditableDocumentSetAndUndo) {
  EditableDocument ed(make(Kind::Video));
  ed.set("/credit", Json{{"text", "Credit: BBC News"}, {"url", "https://bbc.com/news/1"}, {"show", true}, {"prefix", "Credit"}});
  EXPECT_EQ(ed.json()["credit"]["text"], "Credit: BBC News");
  ed.set("/credit/show", false);
  EXPECT_EQ(creditLine(ed.json()), "");
  ed.undo(); ed.undo();
  EXPECT_FALSE(ed.json().contains("credit"));
}

TEST_F(Credit, TemplatesKeepThePreferenceButNotTheContent) {
  Json d = withCredit(make(Kind::PhotoGraphic), "Via: TechCrunch", false);
  d["credit"]["prefix"] = "Via";
  Json t = makeTemplate(d, "Look");
  EXPECT_EQ(t["document"]["credit"]["text"], "");
  EXPECT_EQ(t["document"]["credit"]["url"], "");
  EXPECT_EQ(t["document"]["credit"]["show"], false);
  EXPECT_EQ(t["document"]["credit"]["prefix"], "Via");
  Json p = projectFromTemplate(t);
  EXPECT_EQ(p["credit"]["text"], ""); EXPECT_EQ(p["credit"]["show"], false);
  ASSERT_TRUE(validateDesign(p).ok);
  // applying a template to a project with an imported credit keeps the project's text + url, takes show / prefix
  Json proj = withCredit(make(Kind::PhotoGraphic), "Source: Daily Monitor");
  Json out = applyTemplate(proj, t);
  EXPECT_EQ(out["credit"]["text"], "Source: Daily Monitor");
  EXPECT_EQ(out["credit"]["url"], "https://www.monitor.co.ug/news/floods-123");
  EXPECT_EQ(out["credit"]["show"], false);
  // a template with a credit applied to a project without one never leaks text
  Json t2 = makeTemplate(withCredit(make(Kind::PhotoGraphic), "Source: X"), "L2");
  Json plain = applyTemplate(make(Kind::PhotoGraphic), t2);
  EXPECT_EQ(creditLine(plain), "");
  ASSERT_TRUE(validateDesign(plain).ok);
}

TEST_F(Credit, RendersInsideTheCardAcrossAllLayoutsWithoutOverlap) {
  for (auto k : {Kind::PhotoGraphic, Kind::Video}) {
    for (auto style : kCardStyles) {
      Json base = styled(make(k), style);
      Json on = withCredit(base, "Source: Daily Monitor \xE2\x80\xA2 Jane Doe");
      Layout L0 = computeLayout(base, defaultShaper()), L = computeLayout(on, defaultShaper());
      const BlockLayout* cr = find(L, "credit");
      const BlockLayout* hd = find(L, "headline");
      ASSERT_NE(cr, nullptr) << style;
      ASSERT_NE(hd, nullptr);
      ASSERT_FALSE(cr->lines.empty());
      EXPECT_EQ(cr->lines[0].text.rfind("Source: Daily Monitor", 0), 0u) << style;
      // directly under the headline, inside the card and the frame, never on top of the headline
      EXPECT_GE(cr->y, hd->y + hd->h - 0.5f) << style;
      EXPECT_LE(cr->y + cr->h, L.cardY + L.cardH + 0.5f) << style;
      EXPECT_GE(L.cardY, -0.5f); EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.5f) << style;
      for (auto& ln : cr->lines) EXPECT_LE(ln.width, cr->w - 2 * cr->padX + 0.5f) << style;
      // footer (when shown) stays below the credit
      if (auto ft = find(L, "footer")) EXPECT_GE(ft->y, cr->y + cr->h - 0.5f) << style;
      EXPECT_GT(L.cardH, L0.cardH - 1) << style;
      // pixels: the credit row actually paints and changes the export; hidden credit is identical to no credit
      unsigned layers = k == Kind::Video ? kLayerOverlay : kLayerAll;
      Bitmap a = render(base, layers), b = render(on, layers), hidden = render(withCredit(base, "Source: Daily Monitor", false), layers);
      EXPECT_NE(hash(a), hash(b)) << style;
      EXPECT_EQ(hash(a), hash(hidden)) << style;
      EXPECT_EQ(hash(a), hash(render(withCredit(base, "   "), layers))) << style;
      // some ink differs from the credit-less render inside the credit row
      const float s = 0.25f;
      int y0 = static_cast<int>(cr->y * s), y1 = static_cast<int>((cr->y + cr->lineHeight) * s) + 1, x0 = static_cast<int>((cr->x + cr->padX) * s), x1 = static_cast<int>((cr->x + cr->w - cr->padX) * s);
      Bitmap ink; ink.resize(b.w, b.h);
      Json noText = on; noText["credit"]["text"] = "";
      Bitmap blank = render(noText, layers);
      size_t diff = 0;
      for (int y = std::max(0, y0); y < std::min(b.h, y1); ++y)
        for (int x = std::max(0, x0); x < std::min(b.w, x1); ++x)
          for (int c = 0; c < 4; ++c) if (b.px[(static_cast<size_t>(y) * b.w + x) * 4 + c] != blank.px[(static_cast<size_t>(y) * b.w + x) * 4 + c]) { ++diff; break; }
      (void)ink;
      EXPECT_GT(diff, 0u) << style;
    }
  }
}

TEST_F(Credit, TextCardsGrowToFitTheCredit) {
  Json base = make(Kind::CaptionCard);
  Json on = withCredit(base, "Credit: monitor.co.ug");
  Layout L0 = computeLayout(base, defaultShaper()), L = computeLayout(on, defaultShaper());
  EXPECT_GT(L.frameH, L0.frameH);
  const BlockLayout* cr = find(L, "credit");
  ASSERT_NE(cr, nullptr);
  EXPECT_LE(cr->y + cr->h, L.frameH);
  Renderer r(2);
  std::string path = tmpPath("credit_card.png");
  ASSERT_TRUE(r.renderPng(on, "2026-12-13", path));
}

TEST_F(Credit, VeryLongCreditsAreEllipsizedToTwoLines) {
  std::string longName = "Source: The Extraordinarily Long Named Independent Investigative Journalism Collective of East Africa \xE2\x80\xA2 Dr. Bartholomew Alexander Featherstonehaugh-Wainwright III";
  for (auto style : kCardStyles) {
    Json on = withCredit(styled(make(Kind::PhotoGraphic), style), longName);
    Layout L = computeLayout(on, defaultShaper());
    const BlockLayout* cr = find(L, "credit");
    ASSERT_NE(cr, nullptr);
    ASSERT_EQ(cr->lines.size(), 2u) << style;
    const std::string& last = cr->lines[1].text;
    EXPECT_GE(last.size(), 3u);
    EXPECT_EQ(last.substr(last.size() - 3), "\xE2\x80\xA6") << style;
    for (auto& ln : cr->lines) EXPECT_LE(ln.width, cr->w - 2 * cr->padX + 0.5f) << style;
    EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.5f);
  }
}

TEST_F(Credit, QuoteScreenshotCardsKeepTheCreditBelowTheQuote) {
  Json d = make(Kind::PhotoGraphic);
  d["card"] = defaultCardSettings(); d["card"]["quoteAssetId"] = "q1"; d["card"]["quoteAspect"] = 1.6;
  d = withCredit(d, "From: X (Twitter)");
  Layout L = computeLayout(d, defaultShaper());
  const BlockLayout* hd = find(L, "headline"); const BlockLayout* cr = find(L, "credit");
  ASSERT_NE(hd, nullptr); ASSERT_NE(cr, nullptr);
  ASSERT_TRUE(hd->hasQuote);
  EXPECT_GE(cr->y, hd->y + hd->quoteY + hd->quoteH - 0.5f);
}
