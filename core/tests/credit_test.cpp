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

// v2.2.5: "credit" still loads, but it is not a layout block and it does not change the picture.
// The classic footer band stays, flush under the headline. Publisher and headline touch.
TEST_F(Credit, IgnoredInLayoutAndExportButFooterStays) {
  for (auto k : {Kind::PhotoGraphic, Kind::Video, Kind::CaptionCard}) {
    for (auto style : kCardStyles) {
      if (k == Kind::CaptionCard && style != "newsroom") continue;
      Json base = k == Kind::CaptionCard ? make(k) : styled(make(k), style);
      Json on = withCredit(base, "Source: Daily Monitor \xE2\x80\xA2 Jane Doe");
      Layout L0 = computeLayout(base, defaultShaper()), L = computeLayout(on, defaultShaper());
      EXPECT_EQ(find(L, "credit"), nullptr) << style;
      EXPECT_EQ(layoutToJson(L0).dump(), layoutToJson(L).dump()) << style;
      const BlockLayout* hd = find(L, "headline");
      const BlockLayout* mast = find(L, "masthead");
      ASSERT_NE(hd, nullptr);
      if (mast) EXPECT_NEAR(hd->y, mast->y + mast->h, 0.5) << style;  // publisher bar flush on the headline box
      if (auto ft = find(L, "footer")) EXPECT_NEAR(ft->y, hd->y + hd->h, 0.5) << style;  // classic footer stays, directly under the headline
      unsigned layers = k == Kind::Video ? kLayerOverlay : kLayerAll;
      EXPECT_EQ(hash(render(base, layers)), hash(render(on, layers))) << style;
      EXPECT_EQ(hash(render(base, layers)), hash(render(withCredit(base, "Source: Daily Monitor", false), layers))) << style;
    }
  }
}

TEST_F(Credit, EmptyHeadlineBoxStaysAndJoinsThePublisherBar) {
  for (auto k : {Kind::CaptionCard, Kind::PhotoGraphic, Kind::Video}) {
    Json d = createDocument(k, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "";
    d = withCredit(validateDesign(d).doc, "Source: X (@jane)");
    Layout L = computeLayout(d, defaultShaper());
    const BlockLayout* hd = find(L, "headline");
    const BlockLayout* mast = find(L, "masthead");
    ASSERT_NE(hd, nullptr);
    ASSERT_NE(mast, nullptr);
    EXPECT_EQ(find(L, "credit"), nullptr);
    EXPECT_GT(hd->h, 20.f);  // the empty white headline box is never hidden
    EXPECT_FALSE(hd->lines.empty());
    EXPECT_TRUE(hd->lines.front().text.empty());  // no fake placeholder copy
    EXPECT_NEAR(hd->y, mast->y + mast->h, 0.5);
    if (auto ft = find(L, "footer")) EXPECT_NEAR(ft->y, hd->y + hd->h, 0.5);
  }
}

TEST_F(Credit, NewsroomBandsArePixelFlush) {
  Json d = make(Kind::PhotoGraphic);
  d["canvas"]["background"]["scrim"] = false;
  d = validateDesign(d).doc;
  Renderer r(2);
  Bitmap b; r.renderFull(d, "2026-12-13", 1.f, b);
  Layout L = computeLayout(d, defaultShaper());
  const BlockLayout* mast = find(L, "masthead");
  const BlockLayout* hd = find(L, "headline");
  const BlockLayout* ft = find(L, "footer");
  ASSERT_NE(mast, nullptr); ASSERT_NE(hd, nullptr); ASSERT_NE(ft, nullptr);
  auto px = [&](int x, int y) { return b.row(std::clamp(y, 0, b.h - 1)) + std::clamp(x, 0, b.w - 1) * 4; };
  auto blue = [](const uint8_t* p) { return p[2] > 120 && p[0] < 80 && p[1] < 120 && p[3] > 200; };
  auto white = [](const uint8_t* p) { return p[0] > 240 && p[1] > 240 && p[2] > 240 && p[3] > 200; };
  const int x = static_cast<int>(L.cardX + L.cardW / 2);
  const int seam = static_cast<int>(std::lround(hd->y));
  EXPECT_TRUE(blue(px(x, seam - 1))) << "publisher bar ends on the headline";
  EXPECT_TRUE(white(px(x, seam))) << "headline box starts on the publisher bar";
  const int foot = static_cast<int>(std::lround(ft->y));
  EXPECT_TRUE(white(px(x, foot - 1)));
  EXPECT_TRUE(blue(px(x, foot))) << "classic footer band stays, flush under the headline";
}
