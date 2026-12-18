#include <gtest/gtest.h>
#include "test_util.hpp"
using namespace cc;

TEST(Document, WebCaptionCardRoundTripsByteForByte) {
  auto v = validateDesign(Json::parse(kWebCaptionCard));
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc.dump(), Json::parse(kWebCaptionCard).dump());
}
TEST(Document, StartersValidateForAllThreeFormats) {
  for (Kind k : {Kind::CaptionCard, Kind::PhotoGraphic, Kind::Video}) {
    Json d = createDocument(k, "2026-12-12");
    auto v = validateDesign(d);
    ASSERT_TRUE(v.ok) << kindName(k) << ": " << v.error;
    EXPECT_EQ(v.doc["kind"], kindName(k));
  }
  Json p = createDocument(Kind::PhotoGraphic, "2026-12-12");
  EXPECT_EQ(p["canvas"]["height"], 1920);
  EXPECT_EQ(p["blocks"].size(), 4u);
  Json vid = createDocument(Kind::Video, "2026-12-12");
  EXPECT_EQ(vid["video"]["frame"], "newsroom");
  EXPECT_EQ(vid["video"]["exportQuality"], "1080");
  EXPECT_EQ(vid["video"]["date"], "2026-12-12");
  EXPECT_EQ(vid["blocks"][0]["font"]["family"], "oxygen");
  EXPECT_EQ(vid["blocks"][1]["font"]["family"], "oxygen");
}
TEST(Document, RejectsNewerSchemaAndMissingHeadline) {
  Json d = Json::parse(kWebCaptionCard);
  d["schemaVersion"] = 2;
  EXPECT_EQ(validateDesign(d).error, "This file was made with a newer version of Chameleon. It was not opened.");
  Json e = Json::parse(kWebCaptionCard);
  e["blocks"].erase(1);
  EXPECT_EQ(validateDesign(e).error, "The headline is missing.");
}
TEST(Document, NormalizesColorsAndClampsScales) {
  Json d = Json::parse(kWebCaptionCard);
  d["blocks"][0]["fill"] = "#ABC";
  d["overlay"]["captionScale"] = 9;
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["blocks"][0]["fill"], "#aabbcc");
  EXPECT_DOUBLE_EQ(v.doc["overlay"]["captionScale"].get<double>(), 1.25);
}
TEST(Document, ParsesChameleonFileWrapper) {
  Json f = designFile(Json::parse(kWebCaptionCard));
  auto p = parseDesignFile(f.dump());
  ASSERT_TRUE(p.ok);
  EXPECT_EQ(p.doc["id"], "prj_1");
  EXPECT_FALSE(parseDesignFile("{nope").ok);
}
TEST(Document, VideoSettingsAutoDateAndTrimCap) {
  Json v = defaultVideoSettings("2026-01-01");
  EXPECT_EQ(resolvedDate(v, "2026-12-12"), "2026-12-12");
  v["autoDate"] = false;
  EXPECT_EQ(resolvedDate(v, "2026-12-12"), "2026-01-01");
  auto t = clampTrim(10, 0, 600);
  EXPECT_TRUE(t.limited);
  EXPECT_DOUBLE_EQ(t.end - t.start, 180.0);
}
TEST(Document, FreeformCropClampsAndOmitsIdentity) {
  Json d = createDocument(Kind::Video, "2026-12-12");
  EXPECT_FALSE(d["canvas"].contains("crop"));
  d["canvas"]["crop"] = Json{{"left", -0.2}, {"top", 0.1}, {"right", 1.4}, {"bottom", 0.12}};
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  ASSERT_TRUE(v.doc["canvas"].contains("crop"));
  EXPECT_GE(v.doc["canvas"]["crop"]["left"].get<double>(), 0.0);
  EXPECT_LE(v.doc["canvas"]["crop"]["right"].get<double>(), 1.0);
  EXPECT_GE(v.doc["canvas"]["crop"]["bottom"].get<double>() - v.doc["canvas"]["crop"]["top"].get<double>(), 0.08 - 1e-9);
  d["canvas"]["crop"] = Json{{"left", 0}, {"top", 0}, {"right", 1}, {"bottom", 1}};
  auto id = validateDesign(d);
  ASSERT_TRUE(id.ok);
  EXPECT_FALSE(id.doc["canvas"].contains("crop"));
  Json card = Json::parse(kWebCaptionCard);
  card["canvas"]["crop"] = Json{{"left", 0.1}, {"top", 0.1}, {"right", 0.9}, {"bottom", 0.9}};
  auto c = validateDesign(card);
  ASSERT_TRUE(c.ok);
  EXPECT_FALSE(c.doc["canvas"].contains("crop"));
}
TEST(Document, FontCatalogLabelsAreAccurate) {
  bool sawFigtree = false;
  for (auto& f : fontCatalog()) {
    if (std::string(f.id) == "figtree") { EXPECT_STREQ(f.name, "Figtree"); sawFigtree = true; }
    if (std::string(f.id) == "sans") { EXPECT_STRNE(f.name, "Figtree"); }
  }
  EXPECT_TRUE(sawFigtree);
}
