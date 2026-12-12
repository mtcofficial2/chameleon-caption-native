#include <gtest/gtest.h>
#include <fstream>
#include <vector>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// Phase 2: corner watermark (C++ renderer), multi-ratio retargeting, project meta (tags / post caption).
namespace {
std::vector<uint8_t> slurp2(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
class Phase2 : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurp2(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static Json photo(const std::string& aspect = "9/16") {
    Json d = createDocument(Kind::PhotoGraphic, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Minister says the new bridge opens next week";
    d["canvas"]["aspectRatio"] = aspect; d["canvas"]["height"] = heightForAspect(aspect);
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json video() {
    Json d = createDocument(Kind::Video, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Breaking: storm closes the main highway";
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json withWatermark(Json d, const std::string& corner, double opacity, bool on = true) {
    Json c = d.contains("card") ? d["card"] : defaultCardSettings();
    c["watermarkEnabled"] = on; c["watermarkText"] = "@chameleon.news"; c["watermarkCorner"] = corner; c["watermarkOpacity"] = opacity;
    d["card"] = c;
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  // Renders only the stationary top layer (chrome over + watermark) at scale 0.5.
  static Bitmap top(const Json& d) { Renderer r(2); Bitmap b; r.renderLayer(d, "2026-12-13", 0.5f, kLayerChromeOver, b); return b; }
  static double alphaIn(const Bitmap& b, int x0, int y0, int x1, int y1) {
    double s = 0;
    for (int y = std::max(0, y0); y < std::min(b.h, y1); ++y) for (int x = std::max(0, x0); x < std::min(b.w, x1); ++x) s += b.px[(static_cast<size_t>(y) * b.w + x) * 4 + 3];
    return s;
  }
  static int maxAlpha(const Bitmap& b) { int m = 0; for (size_t i = 3; i < b.px.size(); i += 4) m = std::max<int>(m, b.px[i]); return m; }
};
}  // namespace

TEST_F(Phase2, WatermarkOffByDefaultAndOldFilesUnchanged) {
  Json d = photo();
  EXPECT_FALSE(d.contains("card"));  // a design without the optional card object serializes exactly as before
  EXPECT_FALSE(d.contains("meta"));
  Json c = defaultCardSettings();
  EXPECT_EQ(c["watermarkEnabled"], false);
  EXPECT_EQ(c["watermarkCorner"], "bottom-right");
  EXPECT_DOUBLE_EQ(c["watermarkOpacity"].get<double>(), 0.35);
  // Phase 1 card objects without any watermark keys read back with the watermark off.
  Json old = d; old["card"] = Json{{"tagPillEnabled", true}, {"tagPillText", "BREAKING"}};
  auto v = validateDesign(old);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["card"]["watermarkEnabled"], false);
  EXPECT_EQ(v.doc["card"]["tagPillText"], "BREAKING");
  EXPECT_EQ(watermarkBox(v.doc, 1080, 1920, defaultShaper()).w, 0.f);
  EXPECT_EQ(maxAlpha(top(v.doc)), 0);  // photo graphic has no chrome, so an empty top layer proves nothing was drawn
  // enabled with blank text draws nothing either
  Json blank = withWatermark(d, "top-left", 0.5); blank["card"]["watermarkText"] = "   ";
  EXPECT_EQ(watermarkBox(validateDesign(blank).doc, 1080, 1920, defaultShaper()).w, 0.f);
}

TEST_F(Phase2, WatermarkValidationClampsAndNormalizes) {
  Json d = photo();
  d["card"] = Json{{"watermarkEnabled", true}, {"watermarkText", std::string(80, 'w')}, {"watermarkCorner", "middle"}, {"watermarkOpacity", 3.0}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["card"]["watermarkCorner"], "bottom-right");
  EXPECT_DOUBLE_EQ(v.doc["card"]["watermarkOpacity"].get<double>(), 0.8);
  EXPECT_LE(v.doc["card"]["watermarkText"].get<std::string>().size(), 40u);
  d["card"]["watermarkOpacity"] = 0.01;
  EXPECT_DOUBLE_EQ(validateDesign(d).doc["card"]["watermarkOpacity"].get<double>(), 0.15);
  d["card"]["watermarkOpacity"] = "x";
  EXPECT_DOUBLE_EQ(validateDesign(d).doc["card"]["watermarkOpacity"].get<double>(), 0.35);
}

TEST_F(Phase2, WatermarkRendersInEachOfTheFourCorners) {
  struct C { const char* corner; bool left, top; } cs[] = {{"top-left", true, true}, {"top-right", false, true}, {"bottom-left", true, false}, {"bottom-right", false, false}};
  for (auto& c : cs) {
    Json d = withWatermark(photo(), c.corner, 0.6);
    WatermarkBox wb = watermarkBox(d, 1080, 1920, defaultShaper());
    ASSERT_GT(wb.w, 0.f) << c.corner;
    EXPECT_EQ(wb.x < 540, c.left) << c.corner;
    EXPECT_EQ(wb.y < 960, c.top) << c.corner;
    EXPECT_GE(wb.x, 0.f); EXPECT_LE(wb.x + wb.w, 1080.f); EXPECT_GE(wb.y, 0.f); EXPECT_LE(wb.y + wb.h, 1920.f);
    Bitmap b = top(d);  // 540 x 960
    ASSERT_EQ(b.w, 540); ASSERT_EQ(b.h, 960);
    const int hx0 = c.left ? 0 : 270, hx1 = c.left ? 270 : 540, hy0 = c.top ? 0 : 480, hy1 = c.top ? 480 : 960;
    double inside = alphaIn(b, hx0, hy0, hx1, hy1), total = alphaIn(b, 0, 0, b.w, b.h);
    EXPECT_GT(inside, 0) << c.corner;
    EXPECT_DOUBLE_EQ(inside, total) << c.corner << " ink leaked outside its corner";
  }
}

TEST_F(Phase2, WatermarkOpacityIsSubtleAndScales) {
  Bitmap lo = top(withWatermark(photo(), "bottom-right", 0.15));
  Bitmap hi = top(withWatermark(photo(), "bottom-right", 0.8));
  int aLo = maxAlpha(lo), aHi = maxAlpha(hi);
  EXPECT_GT(aLo, 0);
  auto cap = [](double o) { return static_cast<int>((o + 0.45 * o * (1 - o)) * 255) + 2; };  // ink over its faint shadow
  EXPECT_LE(aLo, cap(0.15));   // semi-transparent, never solid
  EXPECT_LE(aHi, cap(0.8));
  EXPECT_LT(aHi, 250);
  EXPECT_GT(aHi, aLo * 3);
  EXPECT_GT(alphaIn(hi, 0, 0, hi.w, hi.h), alphaIn(lo, 0, 0, lo.w, lo.h));
}

TEST_F(Phase2, WatermarkInFullRenderPngAndVideoOverlayAndClearOfChrome) {
  Json v = withWatermark(video(), "top-right", 0.5);
  Layout L = computeLayout(v, defaultShaper());
  WatermarkBox wb = watermarkBox(v, L.frameW, L.frameH, defaultShaper());
  ASSERT_GT(wb.w, 0.f);
  EXPECT_GE(wb.y, headerBottom(L.frameW, L.frameH, "newsroom"));  // below the brand / date header
  Json vb = withWatermark(video(), "bottom-left", 0.5);
  WatermarkBox wbb = watermarkBox(vb, L.frameW, L.frameH, defaultShaper());
  EXPECT_LE(wbb.y + wbb.h, L.frameH - std::round(L.frameW * 0.11f) + 0.5f);  // above the footer bug
  // the cached video overlay (MP4 export path) differs once the watermark is on
  Renderer r(2);
  auto off = r.overlay(video(), "2026-12-13", 0.5f);
  auto offCopy = *off;
  auto on = r.overlay(v, "2026-12-13", 0.5f);
  EXPECT_NE(offCopy.px, on->px);
  // PNG export
  std::string p = tmpPath("phase2_watermark.png");
  ASSERT_TRUE(r.renderPng(withWatermark(photo(), "bottom-right", 0.6), "2026-12-13", p));
  EXPECT_GT(slurp2(p).size(), 1000u);
}

TEST_F(Phase2, RetargetAspectKeepsCaptionInsideEveryRatio) {
  for (const char* from : {"9/16", "4/5", "1/1"}) {
    Json d = photo(from);
    d["overlay"]["centerX"] = 0.97; d["overlay"]["centerY"] = 0.98;  // dragged hard into the corner
    d = validateDesign(d).doc;
    for (const char* to : {"9/16", "4/5", "1/1"}) {
      Json r = retargetAspect(d, to, defaultShaper());
      EXPECT_EQ(r["canvas"]["aspectRatio"], to);
      EXPECT_EQ(r["canvas"]["height"].get<int>(), heightForAspect(to));
      EXPECT_EQ(r["id"], d["id"]);
      Layout L = computeLayout(r, defaultShaper());
      EXPECT_GE(L.cardX, -0.5f); EXPECT_GE(L.cardY, -0.5f);
      EXPECT_LE(L.cardX + L.cardW, L.frameW + 0.5f) << from << "->" << to;
      EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.5f) << from << "->" << to;
      // the stored centre itself is clamped, so later drags start from where the card is drawn
      double cy = r["overlay"]["centerY"].get<double>() * L.frameH;
      EXPECT_NEAR(cy, L.cardY + L.cardH / 2, 1.0) << from << "->" << to;
    }
  }
}

TEST_F(Phase2, RetargetVideoClampsCaptionAndKeepsClipTrimAndWatermark) {
  Json d = video();
  d["video"]["captionX"] = 0.5; d["video"]["captionY"] = 0.99; d["video"]["trimStart"] = 2; d["video"]["trimEnd"] = 9; d["video"]["sourceDuration"] = 20;
  d = withWatermark(validateDesign(d).doc, "top-left", 0.4);
  for (const char* to : {"4/5", "1/1"}) {
    Json r = retargetAspect(d, to, defaultShaper());
    Layout L = computeLayout(r, defaultShaper());
    EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.5f);
    EXPECT_NEAR(r["video"]["captionY"].get<double>() * L.frameH, L.cardY + L.cardH / 2, 12.0);  // video card height tracks captionY slightly
    EXPECT_EQ(r["video"]["trimStart"], 2); EXPECT_EQ(r["video"]["trimEnd"], 9);
    EXPECT_EQ(r["card"]["watermarkEnabled"], true);
    EXPECT_EQ(r["canvas"]["background"]["type"], "video");
  }
  // a centred caption that fits stays exactly where it was (relative)
  Json c = video(); c["video"]["captionY"] = 0.5; c = validateDesign(c).doc;
  EXPECT_NEAR(retargetAspect(c, "1/1", defaultShaper())["video"]["captionX"].get<double>(), 0.5, 1e-6);
}

TEST_F(Phase2, RetargetTextCardIsUnchangedAndCApiWorks) {
  Json card = createDocument(Kind::CaptionCard, "2026-12-13");
  EXPECT_EQ(retargetAspect(card, "1/1", defaultShaper()), card);
  cc_document* d = cc_document_new(CC_KIND_PHOTO_GRAPHIC);
  char* j = cc_document_retarget_json(d, "4/5");
  ASSERT_NE(j, nullptr);
  Json r = Json::parse(j);
  EXPECT_EQ(r["canvas"]["aspectRatio"], "4/5");
  EXPECT_EQ(r["canvas"]["height"], 1350);
  cc_string_free(j);
  EXPECT_EQ(cc_document_retarget_json(d, "7/3"), nullptr);
  cc_document_free(d);
}

TEST_F(Phase2, ProjectMetaTagsAndPostCaptionPersist) {
  Json d = photo();
  d["meta"] = Json{{"tags", {"Breaking", " Sports ", "breaking", "", 7, std::string(60, 'x')}}, {"postCaption", "Big news tonight #breaking #uganda"}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  ASSERT_EQ(v.doc["meta"]["tags"].size(), 3u);
  EXPECT_EQ(v.doc["meta"]["tags"][0], "Breaking");
  EXPECT_EQ(v.doc["meta"]["tags"][1], "Sports");  // trimmed, case-insensitive de-dupe
  EXPECT_LE(v.doc["meta"]["tags"][2].get<std::string>().size(), 24u);
  EXPECT_EQ(v.doc["meta"]["postCaption"], "Big news tonight #breaking #uganda");
  // round trip through the .chameleon.json file format
  auto parsed = parseDesignFile(designFile(v.doc).dump(2));
  ASSERT_TRUE(parsed.ok) << parsed.error;
  EXPECT_EQ(parsed.doc["meta"], v.doc["meta"]);
  // templates never carry project tags / post caption, applying one keeps them
  Json t = makeTemplate(v.doc, "Look");
  EXPECT_FALSE(t["document"].contains("meta"));
  Json applied = validateDesign(applyTemplate(v.doc, t)).doc;
  EXPECT_EQ(applied["meta"], v.doc["meta"]);
  // editable through the undoable document API
  EditableDocument ed(v.doc);
  ed.set("/meta", Json{{"tags", {"Politics"}}, {"postCaption", "x"}});
  EXPECT_EQ(ed.json()["meta"]["tags"][0], "Politics");
  ASSERT_TRUE(ed.undo());
  EXPECT_EQ(ed.json()["meta"]["tags"].size(), 3u);
}
