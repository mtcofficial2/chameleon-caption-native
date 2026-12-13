#include <gtest/gtest.h>
#include <cstdio>
#include <cstring>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// v2.2.2 Wave 3C: solid redaction bars, timed stickers / privacy boxes, per-clip volume.
namespace {
Json videoDoc() { auto v = validateDesign(createDocument(Kind::Video, "2026-12-13")); EXPECT_TRUE(v.ok); return v.doc; }
}

TEST(Wave3C, SolidPrivacyBoxValidatesWithColour) {
  Json d = videoDoc();
  d["privacyBoxes"] = Json::array({Json{{"id", "a"}, {"style", "solid"}, {"color", "#ff0000"}},
                                   Json{{"id", "b"}, {"style", "solid"}, {"color", "nope"}},
                                   Json{{"id", "c"}, {"style", "blur"}, {"color", "#ffffff"}}});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  auto& pb = v.doc["privacyBoxes"];
  EXPECT_EQ(pb[0]["style"], "solid"); EXPECT_EQ(pb[0]["color"], "#FF0000");
  EXPECT_EQ(pb[1]["color"], "#000000");
  EXPECT_FALSE(pb[2].contains("color"));
  EXPECT_FALSE(pb[2].contains("startMs"));
}

TEST(Wave3C, SolidFillIsOpaqueInsideOnly) {
  Bitmap b; b.resize(100, 100);
  for (int y = 0; y < 100; ++y) for (int x = 0; x < 100; ++x) { uint8_t* p = b.row(y) + x * 4; p[0] = 10; p[1] = 200; p[2] = 30; p[3] = 255; }
  applyPrivacyBoxes(b, Json::array({Json{{"style", "solid"}, {"color", "#FFD60A"}, {"x", 0.1}, {"y", 0.2}, {"w", 0.5}, {"h", 0.3}}}));
  const uint8_t* in = b.row(30) + 30 * 4;
  EXPECT_EQ(in[0], 0xFF); EXPECT_EQ(in[1], 0xD6); EXPECT_EQ(in[2], 0x0A); EXPECT_EQ(in[3], 255);
  const uint8_t* out = b.row(80) + 80 * 4;
  EXPECT_EQ(out[0], 10); EXPECT_EQ(out[1], 200);
}

TEST(Wave3C, TimingIsOptionalAndValidated) {
  Json d = videoDoc();
  d["overlays"] = Json::array({Json{{"id", "s1"}, {"kind", "badge"}, {"badgeType", "live"}, {"startMs", 1000}, {"endMs", 3000}},
                               Json{{"id", "s2"}, {"kind", "badge"}, {"badgeType", "live"}},
                               Json{{"id", "s3"}, {"kind", "badge"}, {"badgeType", "live"}, {"startMs", 2000}, {"endMs", 2050}}});
  d["privacyBoxes"] = Json::array({Json{{"id", "p"}, {"style", "blur"}, {"startMs", 500.4}}});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  auto& o = v.doc["overlays"];
  EXPECT_EQ(o[0]["startMs"], 1000); EXPECT_EQ(o[0]["endMs"], 3000);
  EXPECT_FALSE(hasTiming(o[1]));
  EXPECT_FALSE(o[2].contains("endMs"));  // window shorter than 100 ms dropped
  EXPECT_EQ(v.doc["privacyBoxes"][0]["startMs"], 500);
  EXPECT_TRUE(timingActiveAt(o[0], 1000)); EXPECT_FALSE(timingActiveAt(o[0], 999)); EXPECT_FALSE(timingActiveAt(o[0], 3000));
  EXPECT_TRUE(timingActiveAt(o[1], 99999));
  Json f = timeFilteredDoc(v.doc, 500);
  EXPECT_EQ(f["overlays"].size(), 1u);  // only the untimed s2 (s3 starts at 2000)
  EXPECT_EQ(f["privacyBoxes"].size(), 1u);
  EXPECT_EQ(timeFilteredDoc(v.doc, 1500)["overlays"].size(), 2u);
}

TEST(Wave3C, SegmentVolumeIsClampedAndOptional) {
  Json d = videoDoc();
  d["video"]["segments"] = Json::array({Json{{"path", "/a.mp4"}, {"startMs", 0}, {"endMs", 2000}, {"volume", 0.5}},
                                        Json{{"path", "/a.mp4"}, {"startMs", 2000}, {"endMs", 4000}, {"volume", 9}},
                                        Json{{"path", "/a.mp4"}, {"startMs", 4000}, {"endMs", 6000}}});
  auto v = validateDesign(d); ASSERT_TRUE(v.ok);
  auto& s = v.doc["video"]["segments"];
  EXPECT_DOUBLE_EQ(s[0]["volume"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(s[1]["volume"].get<double>(), 2.0);
  EXPECT_FALSE(s[2].contains("volume"));
}

TEST(Wave3C, CapiPreviewTimeAndStickerLayer) {
  Json d = videoDoc();
  d["overlays"] = Json::array({Json{{"id", "s1"}, {"kind", "badge"}, {"badgeType", "live"}, {"x", 0.5}, {"y", 0.5}, {"startMs", 1000}, {"endMs", 3000}}});
  cc_document* doc = cc_document_from_json(d.dump().c_str());
  ASSERT_NE(doc, nullptr);
  cc_renderer* r = cc_renderer_new(2);
  std::vector<uint8_t> a(200 * 400 * 4), b(a.size());
  uint32_t w = 0, h = 0;
  cc_document_set_time_ms(doc, 0);
  ASSERT_EQ(cc_render_preview_rgba(r, doc, 200, 400, a.data(), 200 * 4, &w, &h), CC_OK);
  cc_document_set_time_ms(doc, 2000);
  ASSERT_EQ(cc_render_preview_rgba(r, doc, 200, 400, b.data(), 200 * 4, &w, &h), CC_OK);
  EXPECT_NE(std::memcmp(a.data(), b.data(), size_t(w) * h * 4), 0);  // the sticker appears inside its window
  std::string path = tmpPath("w3c_sticker.png");
  EXPECT_EQ(cc_render_stickers_png(r, doc, "[\"s1\"]", path.c_str()), CC_OK);
  FILE* f = std::fopen(path.c_str(), "rb"); ASSERT_NE(f, nullptr);
  std::fseek(f, 0, SEEK_END); long n = std::ftell(f); std::fclose(f);
  EXPECT_GT(n, 100);
  EXPECT_NE(cc_render_stickers_png(r, doc, "not json", path.c_str()), CC_OK);
  cc_renderer_free(r); cc_document_free(doc);
}
