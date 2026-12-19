#include <gtest/gtest.h>
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/caption_motion.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

static int countRedPixels(Bitmap& b, int x0, int y0, int x1, int y1) {
  int n = 0;
  x0 = std::max(0, x0); y0 = std::max(0, y0);
  x1 = std::min(b.w, x1); y1 = std::min(b.h, y1);
  for (int y = y0; y < y1; ++y) {
    const uint8_t* row = b.row(y);
    for (int x = x0; x < x1; ++x) {
      const uint8_t* p = row + x * 4;
      if (p[3] > 80 && p[0] > 90 && p[0] > p[1] + 40 && p[0] > p[2] + 40) ++n;
    }
  }
  return n;
}

static int countLitPixels(Bitmap& b, int x0, int y0, int x1, int y1) {
  int n = 0;
  x0 = std::max(0, x0); y0 = std::max(0, y0);
  x1 = std::min(b.w, x1); y1 = std::min(b.h, y1);
  for (int y = y0; y < y1; ++y) {
    const uint8_t* row = b.row(y);
    for (int x = x0; x < x1; ++x) {
      const uint8_t* p = row + x * 4;
      if (p[3] > 80 && p[0] > 180 && p[1] > 180 && p[2] > 180) ++n;
    }
  }
  return n;
}

TEST(CaptionMotion, DefaultsStayOffAndClassicOverlayRoundTrips) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  EXPECT_FALSE(d["overlay"].contains("cardMotion"));
  EXPECT_FALSE(d["overlay"].contains("publisherTyping"));
  EXPECT_FALSE(captionMotionActive(d));
  Json card = validateDesign(Json::parse(kWebCaptionCard)).doc;
  EXPECT_EQ(card.dump(), Json::parse(kWebCaptionCard).dump());
}

TEST(CaptionMotion, PersistsBlinkTypingHighlightAndTemplate) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA";
  d["overlay"]["cardMotion"] = "breakingNews";
  d["overlay"]["blinkSpeed"] = 1.8;
  d["overlay"]["publisherTyping"] = "typing";
  d["overlay"]["typingSpeed"] = 2.5;
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0, 2})}, {"words", Json::array({"BREAKING", "UGANDA"})}, {"color", "#FFD60A"}, {"style", "shimmer"}};
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["overlay"]["cardMotion"], "breakingNews");
  EXPECT_DOUBLE_EQ(v.doc["overlay"]["blinkSpeed"].get<double>(), 1.8);
  EXPECT_EQ(v.doc["overlay"]["publisherTyping"], "typing");
  EXPECT_DOUBLE_EQ(v.doc["overlay"]["typingSpeed"].get<double>(), 2.5);
  EXPECT_EQ(v.doc["overlay"]["publisherHighlight"]["indices"].size(), 2u);
  Json tpl = makeTemplate(v.doc, "Alert look");
  EXPECT_EQ(tpl["document"]["overlay"]["cardMotion"], "breakingNews");
  EXPECT_EQ(tpl["document"]["overlay"]["publisherTyping"], "typing");
  EXPECT_EQ(tpl["document"]["overlay"]["publisherHighlight"]["words"][0], "BREAKING");
  Json photo = validateDesign(createDocument(Kind::PhotoGraphic, "2026-12-12")).doc;
  Json applied = applyTemplate(photo, tpl);
  auto a = validateDesign(applied);
  ASSERT_TRUE(a.ok) << a.error;
  EXPECT_EQ(a.doc["overlay"]["cardMotion"], "breakingNews");
  EXPECT_EQ(a.doc["overlay"]["publisherHighlight"]["color"], "#ffd60a");
}

TEST(CaptionMotion, V250PresetsDeserializeWithoutBreakingClassicFiles) {
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["overlay"]["cardMotion"] = "breakingNews";
  d["overlay"]["cardMotionSpeed"] = "fast";
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0})}, {"words", Json::array({"CHAMELEON"})}, {"color", "#FFD60A"}, {"style", "glowPulse"}};
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["overlay"]["cardMotion"], "breakingNews");
  EXPECT_NEAR(v.doc["overlay"]["blinkSpeed"].get<double>(), 1.55, 1e-6);
  Json weak = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  weak["overlay"]["cardMotion"] = "livePulse";
  auto w = validateDesign(weak);
  ASSERT_TRUE(w.ok) << w.error;
  EXPECT_FALSE(w.doc["overlay"].contains("cardMotion"));
  EXPECT_FALSE(captionMotionActive(w.doc));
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

TEST(CaptionMotion, HighlightAndTypingDoNotChangeLayoutOrEllipsize) {
  Json d = validateDesign(createDocument(Kind::CaptionCard, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA TONIGHT LIVE FROM KAMPALA";
  auto plain = computeLayout(d, defaultShaper());
  d["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0})}, {"words", Json::array({"BREAKING"})}, {"color", "#ff3b30"}, {"style", "glowPulse"}};
  d["overlay"]["publisherTyping"] = "typing";
  d["overlay"]["typingSpeed"] = 2.2;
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

TEST(CaptionMotion, BreakingNewsBlinkIsCrispRedAndSpeedChangesPeriod) {
  CaptionMotion m;
  m.card = CardMotion::BreakingNews;
  m.blinkSpeed = 1.0;
  auto on = sampleBreakingBlink(m, 0);
  auto off = sampleBreakingBlink(m, blinkPeriodMs(1.0) * 0.6);
  EXPECT_TRUE(on.on);
  EXPECT_FALSE(off.on);
  EXPECT_GT(on.bar.r, 0.85f);
  EXPECT_LT(on.bar.g, 0.2f);
  EXPECT_LT(off.bar.r, 0.5f);
  EXPECT_GT(blinkPeriodMs(0.25), blinkPeriodMs(3.0));
  m.blinkSpeed = 3.0;
  EXPECT_NE(sampleBreakingBlink(m, 180).on, sampleBreakingBlink([&]{ CaptionMotion s = m; s.blinkSpeed = 0.25; return s; }(), 180).on);
}

TEST(CaptionMotion, TypingRevealHonoursSpeedAndHoldLoop) {
  CaptionMotion m;
  m.typing = true;
  m.typingSpeed = 1.0;
  auto a = sampleTyping(m, 0, 20);
  auto b = sampleTyping(m, 400, 20);
  EXPECT_EQ(a.visible, 0);
  EXPECT_GT(b.visible, a.visible);
  m.typingSpeed = 2.5;
  auto fast = sampleTyping(m, 400, 20);
  EXPECT_GT(fast.visible, b.visible);
  m.typingSpeed = 1.0;
  double typeMs = 20.0 / typingCharsPerSec(1.0) * 1000.0;
  auto hold = sampleTyping(m, typeMs + 200.0, 20);
  EXPECT_EQ(hold.visible, 20);
  EXPECT_TRUE(hold.complete);
  auto loop = sampleTyping(m, typeMs + 1200.0 + 280.0 + 40.0, 20);
  EXPECT_LT(loop.visible, 20);
}

TEST(CaptionMotion, AnimatedFramesDifferAndNoneMatchesStatic) {
  Renderer r(2);
  Json d = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "BREAKING NEWS UGANDA";
  auto stillA = r.overlay(d, "2026-12-12", 0.35f);
  auto stillB = r.overlay(d, "2026-12-12", 0.35f);
  EXPECT_EQ(stillA.get(), stillB.get());
  d["overlay"]["cardMotion"] = "breakingNews";
  d["overlay"]["blinkSpeed"] = 1.0;
  d = validateDesign(d).doc;
  d["_animMs"] = 0;
  Renderer r2(2);
  auto f0 = r2.overlay(d, "2026-12-12", 0.35f);
  std::vector<uint8_t> a = f0->px;
  d["_animMs"] = blinkPeriodMs(1.0) * 0.6;
  auto f1 = r2.overlay(d, "2026-12-12", 0.35f);
  EXPECT_NE(a, f1->px);
  EXPECT_GT(r2.overlayRasterizations(), 1u);
}

TEST(CaptionMotion, BreakingNewsPaintsRedHeaderAndTypingRevealsPublisher) {
  Json d = validateDesign(createDocument(Kind::CaptionCard, "2026-12-12")).doc;
  d["blocks"][0]["text"] = "CHAMELEON NEWS";
  d["overlay"]["cardMotion"] = "breakingNews";
  d = validateDesign(d).doc;
  d["_animMs"] = 0;
  Renderer r(2);
  auto on = r.overlay(d, "2026-12-12", 1.f);
  Bitmap onBmp = *on;
  Layout L = computeLayout(d, defaultShaper());
  const BlockLayout* mast = nullptr;
  for (auto& b : L.blocks) if (b.role == "masthead") mast = &b;
  ASSERT_NE(mast, nullptr);
  int red = countRedPixels(onBmp, static_cast<int>(mast->x), static_cast<int>(mast->y), static_cast<int>(mast->x + mast->w), static_cast<int>(mast->y + mast->h));
  EXPECT_GT(red, 40);

  Json t = validateDesign(createDocument(Kind::CaptionCard, "2026-12-12")).doc;
  t["blocks"][0]["text"] = "CHAMELEON NEWS";
  t["overlay"]["publisherTyping"] = "typing";
  t["overlay"]["typingSpeed"] = 1.0;
  t["overlay"]["publisherHighlight"] = Json{{"indices", Json::array({0})}, {"words", Json::array({"CHAMELEON"})}, {"color", "#FFD60A"}};
  t = validateDesign(t).doc;
  t["_animMs"] = 0;
  Renderer rt(2);
  auto early = rt.overlay(t, "2026-12-12", 1.f);
  Bitmap earlyBmp = *early;
  std::vector<uint8_t> earlyPx = early->px;
  t["_animMs"] = 900;
  auto later = rt.overlay(t, "2026-12-12", 1.f);
  Bitmap laterBmp = *later;
  EXPECT_NE(earlyPx, later->px);
  Layout Lt = computeLayout(t, defaultShaper());
  const BlockLayout* mastT = nullptr;
  for (auto& b : Lt.blocks) if (b.role == "masthead") mastT = &b;
  ASSERT_NE(mastT, nullptr);
  int earlyLit = countLitPixels(earlyBmp, static_cast<int>(mastT->x), static_cast<int>(mastT->y), static_cast<int>(mastT->x + mastT->w), static_cast<int>(mastT->y + mastT->h));
  int laterLit = countLitPixels(laterBmp, static_cast<int>(mastT->x), static_cast<int>(mastT->y), static_cast<int>(mastT->x + mastT->w), static_cast<int>(mastT->y + mastT->h));
  EXPECT_GT(laterLit, earlyLit);
}
