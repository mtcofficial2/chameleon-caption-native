#include <gtest/gtest.h>
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/caption_motion.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(CaptionMotion, DefaultsStayOffAndClassicOverlayRoundTrips) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  EXPECT_FALSE(d["overlay"].contains("cardMotion"));
  EXPECT_FALSE(captionMotionActive(d));
  Json card = validateDesign(Json::parse(kWebCaptionCard)).doc;
  EXPECT_EQ(card.dump(), Json::parse(kWebCaptionCard).dump());
}

TEST(CaptionMotion, PersistsPresetSpeedHighlightAndTemplate) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA";
  d["overlay"]["cardMotion"] = "breakingNews";
  d["overlay"]["cardMotionSpeed"] = "fast";
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0, 2})}, {"words", Json::array({"BREAKING", "UGANDA"})}, {"color", "#FFD60A"}, {"style", "shimmer"}};
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["overlay"]["cardMotion"], "breakingNews");
  EXPECT_EQ(v.doc["overlay"]["cardMotionSpeed"], "fast");
  EXPECT_EQ(v.doc["overlay"]["publisherHighlight"]["style"], "shimmer");
  EXPECT_EQ(v.doc["overlay"]["publisherHighlight"]["indices"].size(), 2u);
  Json tpl = makeTemplate(v.doc, "Alert look");
  EXPECT_EQ(tpl["document"]["overlay"]["cardMotion"], "breakingNews");
  EXPECT_EQ(tpl["document"]["overlay"]["publisherHighlight"]["words"][0], "BREAKING");
  Json photo = validateDesign(createDocument(Kind::PhotoGraphic, "2026-12-12")).doc;
  Json applied = applyTemplate(photo, tpl);
  auto a = validateDesign(applied);
  ASSERT_TRUE(a.ok) << a.error;
  EXPECT_EQ(a.doc["overlay"]["cardMotion"], "breakingNews");
  EXPECT_EQ(a.doc["overlay"]["publisherHighlight"]["color"], "#ffd60a");
}

TEST(CaptionMotion, PublisherWordsSplitWithoutDroppingText) {
  auto w = publisherWords("BREAKING NEWS UGANDA");
  ASSERT_EQ(w.size(), 3u);
  EXPECT_EQ(w[0], "BREAKING");
  EXPECT_EQ(w[2], "UGANDA");
  int base = -1;
  auto ix = lineWordIndices("NEWS UGANDA", base);
  EXPECT_EQ(base, 1);
  EXPECT_EQ(ix.front(), 0);
}

TEST(CaptionMotion, HighlightDoesNotChangeLayoutOrEllipsize) {
  Json d = validateDesign(createDocument(Kind::CaptionCard, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA TONIGHT LIVE FROM KAMPALA";
  auto plain = computeLayout(d, defaultShaper());
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0})}, {"words", Json::array({"BREAKING"})}, {"color", "#ff3b30"}, {"style", "glowPulse"}};
  d = validateDesign(d).doc;
  auto hot = computeLayout(d, defaultShaper());
  ASSERT_EQ(plain.blocks.size(), hot.blocks.size());
  EXPECT_FLOAT_EQ(plain.blocks[0].h, hot.blocks[0].h);
  EXPECT_EQ(plain.blocks[0].lines.size(), hot.blocks[0].lines.size());
  std::string joined;
  for (auto& ln : hot.blocks[0].lines) joined += ln.text;
  EXPECT_EQ(joined.find("..."), std::string::npos);
  EXPECT_NE(joined.find("BREAKING"), std::string::npos);
  EXPECT_NE(joined.find("KAMPALA"), std::string::npos);
}

TEST(CaptionMotion, AnimatedFramesDifferAndNoneMatchesStatic) {
  Renderer r(2);
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA";
  auto stillA = r.overlay(d, "2026-12-12", 0.35f);
  auto stillB = r.overlay(d, "2026-12-12", 0.35f);
  EXPECT_EQ(stillA.get(), stillB.get());
  d["overlay"]["cardMotion"] = "breakingNews";
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0})}, {"words", Json::array({"BREAKING"})}, {"color", "#ffd60a"}, {"style", "glowPulse"}};
  d = validateDesign(d).doc;
  d["_animMs"] = 0;
  Renderer r2(2);
  auto f0 = r2.overlay(d, "2026-12-12", 0.35f);
  std::vector<uint8_t> a = f0->px;
  d["_animMs"] = 800;
  auto f1 = r2.overlay(d, "2026-12-12", 0.35f);
  EXPECT_NE(a, f1->px);
  EXPECT_GT(r2.overlayRasterizations(), 1u);
}

TEST(CaptionMotion, SamplesAreSmoothNotBinaryBlinks) {
  CaptionMotion m;
  m.card = CardMotion::BreakingNews;
  auto a = sampleCardMotion(m, 0);
  auto b = sampleCardMotion(m, 200);
  auto c = sampleCardMotion(m, 400);
  EXPECT_GE(a.live, 0.f); EXPECT_LE(a.live, 1.f);
  EXPECT_NE(a.sweep, b.sweep);
  EXPECT_GT(std::abs(b.pulse - a.pulse) + std::abs(c.pulse - b.pulse), 0.f);
  PublisherHighlight h; h.color = "#FFD60A"; h.style = WordMotion::GlowPulse; h.indices = {0};
  auto w0 = sampleWordMotion(h, 0, 0, MotionSpeed::Normal, 0.2f);
  auto w1 = sampleWordMotion(h, 0, 350, MotionSpeed::Normal, 0.2f);
  EXPECT_GT(w0.glow, 0.f);
  EXPECT_NE(w0.glow, w1.glow);
}
