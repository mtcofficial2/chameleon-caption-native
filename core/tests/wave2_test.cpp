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

// Wave 2 Phase A: 6 card styles, sticker/badge overlays, before/after compare.
namespace {
std::vector<uint8_t> slurpW(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
class Wave2 : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurpW(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static Json photo() {
    Json d = createDocument(Kind::PhotoGraphic, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Minister says the new bridge opens next week";
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json video() {
    Json d = createDocument(Kind::Video, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Breaking: storm closes the main highway";
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json styled(Json d, const std::string& style) {
    if (d["kind"] == "video") d["video"]["frame"] = style;
    else { Json c = d.contains("card") ? d["card"] : defaultCardSettings(); c["style"] = style; d["card"] = c; }
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Bitmap render(const Json& d, unsigned layers = kLayerAll, float s = 0.25f) { Renderer r(2); Bitmap b; r.renderLayer(d, "2026-12-13", s, layers, b); return b; }
  static uint64_t hash(const Bitmap& b) { uint64_t h = 1469598103934665603ull; for (auto c : b.px) { h ^= c; h *= 1099511628211ull; } return h; }
  static double alphaIn(const Bitmap& b, int x0, int y0, int x1, int y1) {
    double s = 0;
    for (int y = std::max(0, y0); y < std::min(b.h, y1); ++y) for (int x = std::max(0, x0); x < std::min(b.w, x1); ++x) s += b.px[(static_cast<size_t>(y) * b.w + x) * 4 + 3];
    return s;
  }
  static std::string writeSolidPng(const std::string& name, int w, int h, uint8_t r, uint8_t g, uint8_t b) {
    Bitmap bm; bm.resize(w, h);
    for (size_t i = 0; i < bm.px.size(); i += 4) { bm.px[i] = r; bm.px[i + 1] = g; bm.px[i + 2] = b; bm.px[i + 3] = 255; }
    std::string p = tmpPath(name); EXPECT_TRUE(writePng(bm, p)); return p;
  }
  static const uint8_t* px(const Bitmap& b, int x, int y) { return b.px.data() + (static_cast<size_t>(y) * b.w + x) * 4; }
};
}  // namespace

TEST_F(Wave2, DefaultStyleIsNewsroomAndOldFilesUnchanged) {
  Json d = photo();
  EXPECT_EQ(cardStyle(d), "newsroom");
  EXPECT_FALSE(d.contains("overlays"));
  EXPECT_FALSE(d.contains("compare"));
  EXPECT_FALSE(defaultCardSettings().contains("style"));
  EXPECT_EQ(cardStyle(video()), "newsroom");
  Json card = createDocument(Kind::CaptionCard, "2026-12-13");
  card["card"] = defaultCardSettings(); card["card"]["style"] = "magazine";
  EXPECT_EQ(cardStyle(validateDesign(card).doc), "newsroom");  // text cards keep the classic card
}

TEST_F(Wave2, AllSixStylesValidateRoundTripAndRenderDistinctly) {
  std::set<uint64_t> photoHashes, videoHashes;
  for (auto style : kCardStyles) {
    Json p = styled(photo(), style);
    EXPECT_EQ(cardStyle(p), style);
    auto back = parseDesignFile(designFile(p).dump());
    ASSERT_TRUE(back.ok) << back.error;
    EXPECT_EQ(back.doc, p);
    EXPECT_EQ(cardStyle(back.doc), style);
    Bitmap b = render(p);
    EXPECT_GT(alphaIn(b, 0, 0, b.w, b.h), 0);
    photoHashes.insert(hash(b));
    Json v = styled(video(), style);
    EXPECT_EQ(v["video"]["frame"], style);
    videoHashes.insert(hash(render(v, kLayerOverlay)));
    Json lj = layoutToJsonFor(p, computeLayout(p, defaultShaper()), defaultShaper());
    EXPECT_EQ(lj["style"], style);
  }
  EXPECT_EQ(photoHashes.size(), 6u);
  EXPECT_EQ(videoHashes.size(), 6u);
  Json bad = photo(); bad["card"] = defaultCardSettings(); bad["card"]["style"] = "bogus";
  EXPECT_FALSE(validateDesign(bad).doc["card"].contains("style"));
  Json badV = video(); badV["video"]["frame"] = "bogus";
  EXPECT_EQ(validateDesign(badV).doc["video"]["frame"], "newsroom");
}

TEST_F(Wave2, StyleZonesClampTheCardAndDragLayersStillComposite) {
  Json s = styled(photo(), "splitScreen");
  Layout L = computeLayout(s, defaultShaper());
  EXPECT_GE(L.cardY + 0.5f, std::min(std::round(L.frameH * kSplitPanelTop), L.frameH - L.cardH));
  Json m = styled(photo(), "magazine");
  Layout M = computeLayout(m, defaultShaper());
  EXPECT_GE(M.cardY, magazineBarH(M.frameW, M.frameH));
  for (auto& b : M.blocks) EXPECT_NE(b.role, "masthead");
  // split layers composite back to the full render for every new style
  for (auto style : {"fullBleed", "splitScreen", "pullQuote", "magazine"}) {
    Json d = styled(photo(), style);
    Bitmap full = render(d, kLayerAll), base = render(d, kLayerBackground | kLayerChromeUnder), card = render(d, kLayerCard), top = render(d, kLayerChromeOver);
    composite(base, card); composite(base, top);
    ASSERT_EQ(base.px.size(), full.px.size());
    size_t diff = 0; for (size_t i = 0; i < full.px.size(); ++i) diff += std::abs(int(full.px[i]) - int(base.px[i])) > 2;
    EXPECT_LT(diff, full.px.size() / 200) << style;
  }
}

TEST_F(Wave2, OverlaysValidateClampAndRoundTrip) {
  Json d = photo();
  d["overlays"] = Json::array({
      Json{{"id", "b1"}, {"kind", "badge"}, {"badgeType", "live"}, {"label", ""}, {"x", 2.0}, {"y", -1}, {"scale", 9}, {"rotation", 400}, {"opacity", 0}},
      Json{{"id", "i1"}, {"kind", "image"}, {"assetId", "ast_sticker"}, {"x", 0.3}, {"y", 0.4}, {"scale", 0.5}, {"rotation", -30}, {"opacity", 0.5}, {"aspect", 2}},
      Json{{"id", "x"}, {"kind", "badge"}, {"badgeType", "nope"}},
      Json{{"id", "y"}, {"kind", "image"}},
      Json{{"kind", "badge"}, {"badgeType", "live"}}});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  const Json& o = v.doc["overlays"];
  ASSERT_EQ(o.size(), 2u);
  EXPECT_DOUBLE_EQ(o[0]["x"].get<double>(), 1.0); EXPECT_DOUBLE_EQ(o[0]["y"].get<double>(), 0.0);
  EXPECT_DOUBLE_EQ(o[0]["scale"].get<double>(), 3.0); EXPECT_DOUBLE_EQ(o[0]["rotation"].get<double>(), 180.0);
  EXPECT_DOUBLE_EQ(o[0]["opacity"].get<double>(), 0.1);
  EXPECT_EQ(o[1]["assetId"], "ast_sticker"); EXPECT_TRUE(o[1]["badgeType"].is_null());
  auto back = parseDesignFile(designFile(v.doc).dump()); ASSERT_TRUE(back.ok); EXPECT_EQ(back.doc, v.doc);
  for (auto t : kBadgeTypes) { Json j = photo(); j["overlays"] = Json::array({Json{{"id", "a"}, {"kind", "badge"}, {"badgeType", t}}}); EXPECT_EQ(validateDesign(j).doc["overlays"].size(), 1u) << t; }
  // templates drop stickers (content) but keep the card style (look)
  Json t = makeTemplate(styled(v.doc, "pullQuote"), "Look");
  EXPECT_FALSE(t["document"].contains("overlays"));
  EXPECT_EQ(t["document"]["card"]["style"], "pullQuote");
}

TEST_F(Wave2, BadgesAndImageStickersRenderOnTopLayerAtTheirPosition) {
  Json d = photo();
  for (auto t : kBadgeTypes) {
    d["overlays"] = Json::array({Json{{"id", "a"}, {"kind", "badge"}, {"badgeType", t}, {"x", 0.25}, {"y", 0.2}, {"rotation", 15}}});
    Json v = validateDesign(d).doc;
    auto boxes = stickerBoxes(v, 1080, 1920, defaultShaper());
    ASSERT_EQ(boxes.size(), 1u);
    EXPECT_GT(boxes[0].w, boxes[0].h);
    Bitmap top = render(v, kLayerChromeOver);
    int cx = static_cast<int>(0.25 * top.w), cy = static_cast<int>(0.2 * top.h);
    EXPECT_GT(alphaIn(top, cx - 5, cy - 5, cx + 5, cy + 5), 0) << t;
    EXPECT_EQ(alphaIn(top, 0, top.h * 3 / 4, top.w, top.h), 0) << t;  // nothing elsewhere
    Json lj = layoutToJsonFor(v, computeLayout(v, defaultShaper()), defaultShaper());
    ASSERT_EQ(lj["stickers"].size(), 1u);
  }
  std::string png = writeSolidPng("w2_sticker.png", 40, 20, 255, 0, 0);
  d["overlays"] = Json::array({Json{{"id", "i"}, {"kind", "image"}, {"assetId", "stk"}, {"x", 0.5}, {"y", 0.5}, {"aspect", 2}, {"opacity", 1}}});
  Json v = validateDesign(d).doc;
  Renderer r(2); r.setAsset("stk", png);
  Bitmap full; r.renderFull(v, "2026-12-13", 0.25f, full);
  const uint8_t* c = px(full, full.w / 2, full.h / 2);
  EXPECT_GT(c[0], 240); EXPECT_LT(c[1], 15);
  // moving a sticker never re-rasterizes the cached caption overlay
  uint64_t before = r.overlayRasterizations();
  v["overlays"][0]["x"] = 0.3; r.renderFull(v, "2026-12-13", 0.25f, full);
  EXPECT_EQ(r.overlayRasterizations(), before);
}

TEST_F(Wave2, BeforeAfterSplitsSideBySideAndTopBottom) {
  std::string a = writeSolidPng("w2_a.png", 64, 64, 255, 0, 0), b = writeSolidPng("w2_b.png", 64, 64, 0, 0, 255);
  Json d = photo();
  d["canvas"]["background"]["assetId"] = "A"; d["canvas"]["background"]["scrim"] = false;
  d["compare"] = Json{{"enabled", true}, {"secondAssetId", "B"}, {"orientation", "sideBySide"}, {"splitPos", 0.5}, {"showLabels", false}, {"dividerWidth", 16}};
  Json v = validateDesign(d).doc;
  EXPECT_EQ(v["compare"]["labelA"], "BEFORE");
  auto back = parseDesignFile(designFile(v).dump()); ASSERT_TRUE(back.ok); EXPECT_EQ(back.doc, v);
  Renderer r(2); r.setAsset("A", a); r.setAsset("B", b);
  Bitmap bg; r.renderLayer(v, "2026-12-13", 0.25f, kLayerBackground, bg);
  EXPECT_GT(px(bg, bg.w / 4, bg.h / 10)[0], 240); EXPECT_GT(px(bg, bg.w * 3 / 4, bg.h / 10)[2], 240);
  EXPECT_GT(px(bg, bg.w / 2, bg.h / 10)[1], 200);  // white divider
  v["compare"]["orientation"] = "topBottom"; v["compare"]["splitPos"] = 0.3;
  r.renderLayer(v, "2026-12-13", 0.25f, kLayerBackground, bg);
  EXPECT_GT(px(bg, bg.w / 2, bg.h / 10)[0], 240); EXPECT_GT(px(bg, bg.w / 2, bg.h * 2 / 3)[2], 240);
  // labels draw dark pills in each half
  v["compare"]["showLabels"] = true; v["compare"]["orientation"] = "sideBySide"; v["compare"]["splitPos"] = 0.5;
  Bitmap lab; r.renderLayer(v, "2026-12-13", 0.25f, kLayerBackground, lab);
  int m = static_cast<int>(1080 * 0.04 * 0.25) + 2;
  EXPECT_LT(px(lab, m + 1, m + 2)[0], 120);
  // clamps + disabled / video ignore
  d["compare"]["splitPos"] = 0.99; EXPECT_DOUBLE_EQ(validateDesign(d).doc["compare"]["splitPos"].get<double>(), 0.8);
  Json vid = video(); vid["compare"] = d["compare"]; EXPECT_FALSE(validateDesign(vid).doc.contains("compare"));
  v["compare"]["enabled"] = false; r.renderLayer(v, "2026-12-13", 0.25f, kLayerBackground, bg);
  EXPECT_GT(px(bg, bg.w * 3 / 4, bg.h / 10)[0], 240);  // single photo again
}
