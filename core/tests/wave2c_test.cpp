#include <gtest/gtest.h>
#include <cstring>
#include <vector>
#include "document/history.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// Wave 2 Phase C: colour grade, privacy boxes, blur fill / transitions / freeze-frame schema, photo motion.
namespace {
Json photoDoc() {
  Json d = createDocument(Kind::PhotoGraphic, "2026-12-13");
  for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Police seal off the market after the blast";
  auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
}
Json videoDoc() {
  Json d = createDocument(Kind::Video, "2026-12-13");
  auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
}
// Photo with a 4-quadrant + stripes test image so blur / mosaic visibly change pixels.
Json photoWithImage(Renderer& r) {
  Bitmap bm; bm.resize(270, 480);
  for (int y = 0; y < bm.h; ++y) for (int x = 0; x < bm.w; ++x) {
    uint8_t* p = bm.row(y) + x * 4;
    bool stripe = ((x / 3) + (y / 3)) % 2 == 0;
    p[0] = stripe ? 230 : 20; p[1] = static_cast<uint8_t>(x * 255 / bm.w); p[2] = static_cast<uint8_t>(y * 255 / bm.h); p[3] = 255;
  }
  std::string path = tmpPath("w2c_photo.png");
  EXPECT_TRUE(writePng(bm, path));
  r.setAsset("img1", path);
  Json d = photoDoc();
  d["canvas"]["background"]["assetId"] = "img1";
  d["canvas"]["background"]["scrim"] = false;
  auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
}
Bitmap bg(Renderer& r, const Json& d) { Bitmap b; r.renderLayer(d, "2026-12-13", 0.25f, kLayerBackground, b); return b; }
const uint8_t* px(const Bitmap& b, int x, int y) { return b.px.data() + (static_cast<size_t>(y) * b.w + x) * 4; }
}  // namespace

TEST(Wave2C, OldFilesUnchangedAndVideoDefaults) {
  Json p = photoDoc();
  EXPECT_FALSE(p.contains("grade"));
  EXPECT_FALSE(p.contains("privacyBoxes"));
  EXPECT_FALSE(p.contains("motion"));
  Json v = videoDoc();
  EXPECT_EQ(v["video"]["blurBg"], false);
  EXPECT_DOUBLE_EQ(v["video"]["blurRadius"].get<double>(), 0.5);
  EXPECT_EQ(v["video"]["transition"], "none");
  EXPECT_EQ(v["video"]["transitionMs"].get<double>(), 400);
  EXPECT_TRUE(v["video"]["freezeFrames"].empty());
  // the video settings of an older file get the defaults
  Json old = v; for (auto k : {"blurBg", "blurRadius", "transition", "transitionMs", "freezeFrames"}) old["video"].erase(k);
  auto r = validateDesign(old); ASSERT_TRUE(r.ok);
  EXPECT_EQ(r.doc["video"], v["video"]);
}

TEST(Wave2C, GradeValidationClampsAndPresets) {
  EXPECT_EQ(gradePreset("none")["contrast"].get<double>(), 1);
  EXPECT_EQ(gradePreset("bw")["saturation"].get<double>(), 0);
  EXPECT_EQ(gradePreset("bogus")["preset"], "none");
  for (auto id : kGradePresets) EXPECT_EQ(readGrade(gradePreset(id)), gradePreset(id)) << id;
  Json g = readGrade(Json{{"preset", "warm"}, {"brightness", 3}, {"contrast", 0.1}, {"saturation", -1}, {"warmth", 9}, {"vignette", 2}});
  EXPECT_EQ(g["preset"], "warm");
  EXPECT_DOUBLE_EQ(g["brightness"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(g["contrast"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(g["saturation"].get<double>(), 0);
  EXPECT_DOUBLE_EQ(g["warmth"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(g["vignette"].get<double>(), 1);
  // missing sliders fall back to the preset's values
  Json c = readGrade(Json{{"preset", "cinematic"}});
  EXPECT_EQ(c, gradePreset("cinematic"));
  Json d = photoDoc(); d["grade"] = Json{{"preset", "crisp"}, {"contrast", 1.2}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  EXPECT_DOUBLE_EQ(v.doc["grade"]["contrast"].get<double>(), 1.2);
  auto again = validateDesign(v.doc); ASSERT_TRUE(again.ok); EXPECT_EQ(again.doc, v.doc);
  EXPECT_TRUE(gradeIsIdentity(gradeOf(photoDoc())));
  EXPECT_FALSE(gradeIsIdentity(gradeOf(v.doc)));
  // text cards never carry a grade
  Json card = createDocument(Kind::CaptionCard, "2026-12-13"); card["grade"] = gradePreset("bw");
  auto cv = validateDesign(card); ASSERT_TRUE(cv.ok); EXPECT_FALSE(cv.doc.contains("grade"));
}

TEST(Wave2C, GradePixelMathMatchesMatrixChain) {
  Grade id; float r = 0.3f, g = 0.6f, b = 0.9f; gradePixel(id, 0.5f, 0.5f, r, g, b);
  EXPECT_NEAR(r, 0.3f, 1e-6); EXPECT_NEAR(g, 0.6f, 1e-6); EXPECT_NEAR(b, 0.9f, 1e-6);
  Grade bw; bw.saturation = 0; r = 0.3f; g = 0.6f; b = 0.9f; gradePixel(bw, 0.5f, 0.5f, r, g, b);
  EXPECT_NEAR(r, g, 1e-6); EXPECT_NEAR(g, b, 1e-6);
  Grade br; br.brightness = 0.1; r = 0.3f; g = 0.3f; b = 0.3f; gradePixel(br, 0.5f, 0.5f, r, g, b);
  EXPECT_NEAR(r, 0.4f, 1e-6);
  Grade ct; ct.contrast = 1.5; r = 0.7f; g = 0.5f; b = 0.3f; gradePixel(ct, 0.5f, 0.5f, r, g, b);
  EXPECT_NEAR(r, 0.8f, 1e-6); EXPECT_NEAR(g, 0.5f, 1e-6); EXPECT_NEAR(b, 0.2f, 1e-6);
  Grade wm; wm.warmth = 0.5; r = 0.5f; g = 0.5f; b = 0.5f; gradePixel(wm, 0.5f, 0.5f, r, g, b);
  EXPECT_GT(r, 0.5f); EXPECT_LT(b, 0.5f); EXPECT_NEAR(g, 0.5f, 1e-6);
  Grade vg; vg.vignette = 1; float cr = 0.8f, cg = 0.8f, cb = 0.8f, kr = 0.8f, kg = 0.8f, kb = 0.8f;
  gradePixel(vg, 0.5f, 0.5f, cr, cg, cb); gradePixel(vg, 0.0f, 0.0f, kr, kg, kb);
  EXPECT_NEAR(cr, 0.8f, 1e-6);  // centre untouched
  EXPECT_NEAR(kr, 0.8f * 0.15f, 1e-4);  // corners darkened by vignette * 0.85
}

TEST(Wave2C, GradeChangesRenderedPhotoPixels) {
  Renderer r(2);
  Json d = photoWithImage(r);
  Bitmap plain = bg(r, d);
  Json g = d; g["grade"] = gradePreset("bw");
  auto v = validateDesign(g); ASSERT_TRUE(v.ok);
  Bitmap mono = bg(r, v.doc);
  ASSERT_EQ(plain.w, mono.w);
  int x = plain.w / 2, y = plain.h / 2;
  const uint8_t* m = px(mono, x, y);
  EXPECT_LE(std::abs(m[0] - m[1]), 1); EXPECT_LE(std::abs(m[1] - m[2]), 1);
  EXPECT_NE(plain.px, mono.px);
  // brighter
  Json b = d; b["grade"] = Json{{"preset", "none"}, {"brightness", 0.3}};
  Bitmap bright = bg(r, validateDesign(b).doc);
  double s0 = 0, s1 = 0; for (size_t i = 0; i < plain.px.size(); i += 4) { s0 += plain.px[i + 1]; s1 += bright.px[i + 1]; }
  EXPECT_GT(s1, s0 * 1.1);
  // a full PNG export still works
  EXPECT_TRUE(r.renderPng(v.doc, "2026-12-13", tmpPath("w2c_grade.png")));
  // grade never re-rasterizes the cached caption overlay
  EXPECT_EQ(overlayCacheKey(d, "2026-12-13", 1), overlayCacheKey(v.doc, "2026-12-13", 1));
}

TEST(Wave2C, PrivacyBoxesValidateClampAndRoundTrip) {
  Json d = photoDoc();
  d["privacyBoxes"] = Json::array({
      Json{{"id", "a"}, {"style", "pixelate"}, {"x", 0.95}, {"y", -1}, {"w", 0.01}, {"h", 2}, {"strength", 5}},
      Json{{"style", "weird"}},
      "not-a-box"});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  auto& pb = v.doc["privacyBoxes"];
  ASSERT_EQ(pb.size(), 2u);
  EXPECT_EQ(pb[0]["style"], "pixelate");
  EXPECT_DOUBLE_EQ(pb[0]["w"].get<double>(), 0.05);
  EXPECT_DOUBLE_EQ(pb[0]["h"].get<double>(), 0.9);
  EXPECT_DOUBLE_EQ(pb[0]["x"].get<double>(), 0.95);
  EXPECT_DOUBLE_EQ(pb[0]["y"].get<double>(), 0);
  EXPECT_LE(pb[0]["x"].get<double>() + pb[0]["w"].get<double>(), 1.0 + 1e-9);
  EXPECT_DOUBLE_EQ(pb[0]["strength"].get<double>(), 1.0);
  EXPECT_EQ(pb[1]["style"], "blur");
  EXPECT_EQ(pb[1]["id"], "pb2");
  EXPECT_DOUBLE_EQ(pb[1]["strength"].get<double>(), 0.7);
  auto again = validateDesign(v.doc); ASSERT_TRUE(again.ok); EXPECT_EQ(again.doc, v.doc);
  auto file = parseDesignFile(designFile(v.doc).dump()); ASSERT_TRUE(file.ok); EXPECT_EQ(file.doc, v.doc);
  Json many = photoDoc(); many["privacyBoxes"] = Json::array(); for (int i = 0; i < 30; ++i) many["privacyBoxes"].push_back(Json{{"id", "b" + std::to_string(i)}});
  EXPECT_EQ(validateDesign(many).doc["privacyBoxes"].size(), kMaxPrivacyBoxes);
  // templates drop the boxes (content), applyTemplate keeps the project's own
  Json t = makeTemplate(v.doc, "Look");
  EXPECT_FALSE(t["document"].contains("privacyBoxes"));
  Json applied = applyTemplate(v.doc, t);
  EXPECT_EQ(applied["privacyBoxes"], v.doc["privacyBoxes"]);
  EXPECT_GE(privacyCellPx(0.2, 100, 100), 4);
  EXPECT_GT(privacyBlurRadiusPx(1.0, 1080, 1920), privacyBlurRadiusPx(0.2, 1080, 1920));
}

static void expectOnlyInsideChanged(const Bitmap& a, const Bitmap& b, int x0, int y0, int x1, int y1) {
  ASSERT_EQ(a.w, b.w); ASSERT_EQ(a.h, b.h);
  size_t outsideDiff = 0, insideDiff = 0;
  for (int y = 0; y < a.h; ++y) for (int x = 0; x < a.w; ++x) {
    bool in = x >= x0 && x < x1 && y >= y0 && y < y1;
    bool diff = std::memcmp(px(a, x, y), px(b, x, y), 4) != 0;
    if (diff && !in) ++outsideDiff;
    if (diff && in) ++insideDiff;
  }
  EXPECT_EQ(outsideDiff, 0u);
  EXPECT_GT(insideDiff, static_cast<size_t>((x1 - x0) * (y1 - y0) / 4));
}

TEST(Wave2C, BlurAndPixelateTouchOnlyPixelsInsideTheBox) {
  for (const char* style : {"blur", "pixelate"}) {
    Renderer r(2);
    Json d = photoWithImage(r);
    Bitmap plain = bg(r, d);
    Json p = d; p["privacyBoxes"] = Json::array({Json{{"id", "f"}, {"style", style}, {"x", 0.25}, {"y", 0.3}, {"w", 0.4}, {"h", 0.2}, {"strength", 0.8}}});
    auto v = validateDesign(p); ASSERT_TRUE(v.ok);
    Bitmap boxed = bg(r, v.doc);
    int x0 = static_cast<int>(std::lround(0.25 * plain.w)), y0 = static_cast<int>(std::lround(0.3 * plain.h));
    int x1 = static_cast<int>(std::lround(0.65 * plain.w)), y1 = static_cast<int>(std::lround(0.5 * plain.h));
    SCOPED_TRACE(style);
    expectOnlyInsideChanged(plain, boxed, x0, y0, x1, y1);
  }
}

TEST(Wave2C, PixelateCellsAreUniform) {
  Bitmap b; b.resize(100, 100);
  for (int y = 0; y < 100; ++y) for (int x = 0; x < 100; ++x) { uint8_t* p = b.row(y) + x * 4; p[0] = static_cast<uint8_t>(x * 2); p[1] = static_cast<uint8_t>(y * 2); p[2] = 7; p[3] = 255; }
  applyPrivacyBoxes(b, Json::array({Json{{"style", "pixelate"}, {"x", 0.0}, {"y", 0.0}, {"w", 0.5}, {"h", 0.5}, {"strength", 1.0}}}));
  int cell = privacyCellPx(1.0, 100, 100);
  ASSERT_GE(cell, 4);
  for (int y = 0; y < cell; ++y) for (int x = 0; x < cell; ++x) EXPECT_EQ(std::memcmp(px(b, x, y), px(b, 0, 0), 4), 0);
  EXPECT_EQ(px(b, 60, 60)[0], 120);  // outside
}

TEST(Wave2C, VideoTransitionsFreezeFramesAndBlurFillValidate) {
  Json d = videoDoc();
  d["video"]["blurBg"] = true; d["video"]["blurRadius"] = 4;
  d["video"]["transition"] = "crossfade"; d["video"]["transitionMs"] = 50;
  d["video"]["freezeFrames"] = Json::array({
      Json{{"id", "late"}, {"atMs", 9000}, {"durationMs", 99999}, {"callout", "LOOK CLOSELY at this very long callout text beyond forty chars"}},
      Json{{"atMs", 1200.4}},
      Json{{"id", "bad"}}});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  auto& vv = v.doc["video"];
  EXPECT_EQ(vv["blurBg"], true);
  EXPECT_DOUBLE_EQ(vv["blurRadius"].get<double>(), 1.0);
  EXPECT_EQ(vv["transition"], "crossfade");
  EXPECT_EQ(vv["transitionMs"].get<double>(), 200);
  ASSERT_EQ(vv["freezeFrames"].size(), 2u);
  EXPECT_EQ(vv["freezeFrames"][0]["atMs"], 1200);
  EXPECT_EQ(vv["freezeFrames"][0]["durationMs"], 2500);
  EXPECT_EQ(vv["freezeFrames"][1]["durationMs"], 5000);
  EXPECT_LE(vv["freezeFrames"][1]["callout"].get<std::string>().size(), kMaxCallout);
  d["video"]["transition"] = "spin"; d["video"]["transitionMs"] = 5000;
  auto w = validateDesign(d); ASSERT_TRUE(w.ok);
  EXPECT_EQ(w.doc["video"]["transition"], "none");
  EXPECT_EQ(w.doc["video"]["transitionMs"].get<double>(), 800);
  // freeze frames are content: a template drops them, applyTemplate keeps the project's
  Json t = makeTemplate(v.doc, "Look");
  EXPECT_TRUE(t["document"]["video"]["freezeFrames"].empty());
  EXPECT_EQ(t["document"]["video"]["transition"], "crossfade");
  EXPECT_EQ(applyTemplate(v.doc, t)["video"]["freezeFrames"], vv["freezeFrames"]);
  Json plain = v.doc; plain["video"]["blurBg"] = false; plain["video"]["transition"] = "none"; plain["video"]["freezeFrames"] = Json::array();
  EXPECT_EQ(overlayCacheKey(plain, "2026-12-13", 1), overlayCacheKey(v.doc, "2026-12-13", 1));
}

TEST(Wave2C, PhotoMotionSettings) {
  Json d = photoDoc(); d["motion"] = Json{{"style", "panLeft"}, {"durationSec", 15}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["motion"]["style"], "panLeft");
  EXPECT_EQ(v.doc["motion"]["durationSec"], 15);
  EXPECT_EQ(readMotion(Json{{"style", "spin"}, {"durationSec", 7}}), (Json{{"style", "zoomInOut"}, {"durationSec", 7}}));
  EXPECT_EQ(readMotion(Json{{"style", "zoomInOut"}, {"durationSec", 90}})["durationSec"], 90);
  EXPECT_EQ(readMotion(Json{{"style", "zoomInOut"}, {"durationSec", 121}}), defaultMotion());
  EXPECT_EQ(readMotion(Json{{"style", "zoomInOut"}, {"durationSec", 2}}), defaultMotion());
  EXPECT_EQ(readMotion(Json{{"style", "zoomInOut"}, {"durationSec", 7.5}}), defaultMotion());
  Json cd = photoDoc(); cd["kind"] = "caption-card"; cd["motion"] = Json{{"style", "zoomInOut"}, {"durationSec", 12}};
  { auto cv = validateDesign(cd); if (cv.ok) EXPECT_EQ(cv.doc["motion"]["durationSec"], 12); }
  Json vd = videoDoc(); vd["motion"] = defaultMotion();
  EXPECT_FALSE(validateDesign(vd).doc.contains("motion"));
}

TEST(Wave2C, PhotoTemplateKeepsReelMotion) {  // v2.1.4: photo templates carry the photo -> video motion
  Json d = photoDoc(); d["motion"] = Json{{"style", "zoomInOut"}, {"durationSec", 30}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  Json t = makeTemplate(v.doc, "Reel look");
  EXPECT_EQ(t["document"]["motion"]["style"], "zoomInOut");
  EXPECT_EQ(t["document"]["motion"]["durationSec"], 30);
  Json proj = projectFromTemplate(t);
  EXPECT_EQ(proj["motion"]["durationSec"], 30);
  // a template with no motion keeps the project's own reel motion
  Json plain = photoDoc();
  Json tplain = makeTemplate(validateDesign(plain).doc, "plain");
  Json mine = v.doc;
  Json applied = applyTemplate(mine, tplain);
  EXPECT_EQ(applied["motion"]["durationSec"], 30);
  // a template with a motion wins
  Json applied2 = applyTemplate(validateDesign(plain).doc, t);
  EXPECT_EQ(applied2["motion"]["style"], "zoomInOut");
  EXPECT_EQ(applied2["motion"]["durationSec"], 30);
}

TEST(Wave2C, EditsThroughHistoryAndUndo) {
  EditableDocument ed(photoDoc());
  ed.set("/grade", gradePreset("cinematic"));
  EXPECT_EQ(ed.json()["grade"]["preset"], "cinematic");
  ed.set("/privacyBoxes", Json::array({Json{{"id", "x"}}}));
  EXPECT_EQ(ed.json()["privacyBoxes"].size(), 1u);
  ed.undo(); EXPECT_FALSE(ed.json().contains("privacyBoxes"));
  ed.undo(); EXPECT_FALSE(ed.json().contains("grade"));
}
