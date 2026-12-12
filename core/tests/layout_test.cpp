#include <gtest/gtest.h>
#include <algorithm>
#include "layout/layout.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(Layout, DeterministicAndContentHeight) {
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  auto a = computeLayout(d, defaultShaper()), b = computeLayout(d, defaultShaper());
  EXPECT_EQ(layoutToJson(a).dump(), layoutToJson(b).dump());
  EXPECT_FLOAT_EQ(a.frameW, 1000);
  EXPECT_FLOAT_EQ(a.frameH, a.cardH);
  ASSERT_EQ(a.blocks.size(), 3u);
  EXPECT_LT(a.blocks[0].y, a.blocks[1].y);
}
TEST(Layout, WrapsWithinWidthAndShrinksToMaxLines) {
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  std::string longText;
  for (int i = 0; i < 80; ++i) longText += "Breaking news update ";
  d["blocks"][1]["text"] = longText;
  auto L = computeLayout(d, defaultShaper());
  auto& h = L.blocks[1];
  EXPECT_LE(h.lines.size(), 8u);
  EXPECT_LT(h.fontSize, 48);
  for (auto& ln : h.lines) EXPECT_LE(ln.width, h.w - 2 * h.padX + 0.5f);
}
TEST(Layout, ShowFooterFalseHidesFooter) {
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  d["showFooter"] = false;
  EXPECT_EQ(computeLayout(d, defaultShaper()).blocks.size(), 2u);
}
TEST(Layout, SnapGuides) {
  auto r = snapCaption(0.505, 0.3, 800, 300, 1080, 1920, "newsroom");
  EXPECT_DOUBLE_EQ(r.x, 0.5);
  ASSERT_FALSE(r.guides.empty());
  EXPECT_EQ(r.guides[0], "cx");
  double safe = 1080 * 0.04;
  auto b = snapCaption(0.3, (1920 - safe - 150 + 5) / 1920.0, 400, 300, 1080, 1920, "minimal");
  EXPECT_NE(std::find(b.guides.begin(), b.guides.end(), "bottom"), b.guides.end());
}
TEST(Layout, VideoCaptionClampedInsideFrame) {
  Json v = createDocument(Kind::Video, "2026-12-12");
  v["video"]["captionY"] = 1.0;
  auto L = computeLayout(validateDesign(v).doc, defaultShaper());
  EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.01f);
}

TEST(Layout, TypographyControlsWeightLeadingAlign) {
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  d["blocks"][1]["text"] = "Kampala floods ease as rains stop across the city tonight";
  d["blocks"][1]["font"]["leading"] = 1.0;
  auto tight = computeLayout(d, defaultShaper());
  d["blocks"][1]["font"]["leading"] = 1.5;
  d["blocks"][1]["font"]["weight"] = 800;
  d["blocks"][1]["align"] = "right";
  auto loose = computeLayout(d, defaultShaper());
  EXPECT_GT(loose.blocks[1].lineHeight, tight.blocks[1].lineHeight * 1.3f);
  EXPECT_GE(loose.blocks[1].h, tight.blocks[1].h);
  EXPECT_EQ(loose.blocks[1].weight, 800);
  EXPECT_EQ(loose.blocks[1].align, "right");
}
