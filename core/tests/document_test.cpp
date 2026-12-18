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
TEST(Document, FontCatalogLabelsAreAccurate) {
  bool sawFigtree = false;
  for (auto& f : fontCatalog()) {
    if (std::string(f.id) == "figtree") { EXPECT_STREQ(f.name, "Figtree"); sawFigtree = true; }
    if (std::string(f.id) == "sans") { EXPECT_STRNE(f.name, "Figtree"); }
  }
  EXPECT_TRUE(sawFigtree);
}
