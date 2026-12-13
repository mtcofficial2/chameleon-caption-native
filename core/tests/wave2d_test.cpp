#include <gtest/gtest.h>
#include "document/history.hpp"
#include "test_util.hpp"
using namespace cc;

// Wave 2 Phase D schema: auto-duck, voiceover, audio cleanup, waveform overlay.
namespace {
Json videoDoc() { auto v = validateDesign(createDocument(Kind::Video, "2026-12-13")); EXPECT_TRUE(v.ok) << v.error; return v.doc; }
Json photoDoc() { auto v = validateDesign(createDocument(Kind::PhotoGraphic, "2026-12-13")); EXPECT_TRUE(v.ok) << v.error; return v.doc; }
}

TEST(Wave2D, DefaultsAndOldFiles) {
  Json v = videoDoc();
  EXPECT_EQ(v["video"]["autoDuck"], false);
  EXPECT_EQ(v["video"]["duckDb"], -12);
  EXPECT_TRUE(v["video"]["voiceoverPath"].is_null());
  EXPECT_EQ(v["video"]["voiceoverVolume"], 1);
  EXPECT_EQ(v["video"]["originalVolume"], 1);
  EXPECT_EQ(v["video"]["audioCleanup"], false);
  EXPECT_FALSE(v.contains("waveform"));
  EXPECT_FALSE(photoDoc().contains("waveform"));
  Json old = v;
  for (auto k : {"autoDuck", "duckDb", "voiceoverPath", "voiceoverStartMs", "voiceoverDurationMs", "voiceoverVolume", "originalVolume", "audioCleanup"}) old["video"].erase(k);
  auto r = validateDesign(old); ASSERT_TRUE(r.ok);
  EXPECT_EQ(r.doc["video"], v["video"]);
}

TEST(Wave2D, ValidationClamps) {
  Json v = videoDoc();
  v["video"]["autoDuck"] = true; v["video"]["duckDb"] = -7;
  v["video"]["voiceoverPath"] = "/data/vo.wav"; v["video"]["voiceoverStartMs"] = 1234.6; v["video"]["voiceoverDurationMs"] = 5000;
  v["video"]["voiceoverVolume"] = 9; v["video"]["originalVolume"] = -1; v["video"]["audioCleanup"] = true;
  v["waveform"] = Json{{"enabled", true}, {"style", "pill"}, {"color", "#ff0000"}, {"yPos", 2}, {"height", 0.01}};
  auto r = validateDesign(v); ASSERT_TRUE(r.ok);
  auto& o = r.doc["video"];
  EXPECT_EQ(o["autoDuck"], true);
  EXPECT_EQ(o["duckDb"], -12);  // only Low / Medium / Strong
  EXPECT_EQ(o["voiceoverStartMs"], 1235);
  EXPECT_DOUBLE_EQ(o["voiceoverVolume"].get<double>(), 2.0);
  EXPECT_DOUBLE_EQ(o["originalVolume"].get<double>(), 0.0);
  EXPECT_EQ(o["audioCleanup"], true);
  EXPECT_EQ(r.doc["waveform"]["style"], "pill");
  EXPECT_DOUBLE_EQ(r.doc["waveform"]["yPos"].get<double>(), 0.9);
  EXPECT_DOUBLE_EQ(r.doc["waveform"]["height"].get<double>(), 0.04);
  auto again = validateDesign(r.doc); ASSERT_TRUE(again.ok); EXPECT_EQ(again.doc, r.doc);
  for (double x : {-6.0, -18.0}) { Json z = r.doc; z["video"]["duckDb"] = x; EXPECT_EQ(validateDesign(z).doc["video"]["duckDb"], x); }
  // no voiceover path -> timing reset
  Json n = r.doc; n["video"]["voiceoverPath"] = nullptr;
  EXPECT_EQ(validateDesign(n).doc["video"]["voiceoverStartMs"], 0);
  // bad style / colour fall back; text cards never carry a waveform
  EXPECT_EQ(readWaveform(Json{{"style", "x"}, {"color", "red"}})["style"], "bars");
  EXPECT_EQ(readWaveform(Json{{"color", "red"}})["color"], "#ffffff");
  Json card = createDocument(Kind::CaptionCard, "2026-12-13"); card["waveform"] = defaultWaveform();
  EXPECT_FALSE(validateDesign(card).doc.contains("waveform"));
  Json p = photoDoc(); p["waveform"] = Json{{"enabled", true}};
  EXPECT_EQ(validateDesign(p).doc["waveform"]["enabled"], true);
}

TEST(Wave2D, TemplatesDropVoiceoverKeepLook) {
  Json v = videoDoc();
  v["video"]["voiceoverPath"] = "/data/vo.wav"; v["video"]["voiceoverDurationMs"] = 3000; v["video"]["autoDuck"] = true; v["video"]["audioCleanup"] = true;
  v["waveform"] = Json{{"enabled", true}, {"style", "mirror"}};
  v = validateDesign(v).doc;
  Json t = makeTemplate(v, "Look");
  EXPECT_TRUE(t["document"]["video"]["voiceoverPath"].is_null());
  EXPECT_EQ(t["document"]["video"]["autoDuck"], true);
  EXPECT_EQ(t["document"]["waveform"]["style"], "mirror");
  Json applied = applyTemplate(v, t);
  EXPECT_EQ(applied["video"]["voiceoverPath"], "/data/vo.wav");
}
