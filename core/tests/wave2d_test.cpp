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
  EXPECT_TRUE(v["video"]["voiceoverClips"].is_array());
  EXPECT_TRUE(v["video"]["voiceoverClips"].empty());
  EXPECT_EQ(v["video"]["voiceoverVolume"], 1);
  EXPECT_EQ(v["video"]["originalVolume"], 1);
  EXPECT_EQ(v["video"]["audioCleanup"], false);
  EXPECT_FALSE(v.contains("waveform"));
  EXPECT_FALSE(photoDoc().contains("waveform"));
  Json old = v;
  for (auto k : {"autoDuck", "duckDb", "voiceoverPath", "voiceoverStartMs", "voiceoverDurationMs", "voiceoverVolume", "originalVolume", "audioCleanup", "voiceoverClips"}) old["video"].erase(k);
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
  ASSERT_EQ(o["voiceoverClips"].size(), 1u);
  EXPECT_EQ(o["voiceoverClips"][0]["path"], "/data/vo.wav");
  EXPECT_DOUBLE_EQ(o["voiceoverVolume"].get<double>(), 2.0);
  EXPECT_DOUBLE_EQ(o["originalVolume"].get<double>(), 0.0);
  EXPECT_EQ(o["audioCleanup"], true);
  EXPECT_EQ(r.doc["waveform"]["style"], "pill");
  EXPECT_DOUBLE_EQ(r.doc["waveform"]["yPos"].get<double>(), 0.9);
  EXPECT_DOUBLE_EQ(r.doc["waveform"]["height"].get<double>(), 0.04);
  auto again = validateDesign(r.doc); ASSERT_TRUE(again.ok); EXPECT_EQ(again.doc, r.doc);
  for (double x : {-6.0, -18.0}) { Json z = r.doc; z["video"]["duckDb"] = x; EXPECT_EQ(validateDesign(z).doc["video"]["duckDb"], x); }
  // no voiceover path and no clips -> timing reset
  Json n = r.doc; n["video"]["voiceoverPath"] = nullptr; n["video"]["voiceoverClips"] = Json::array();
  EXPECT_EQ(validateDesign(n).doc["video"]["voiceoverStartMs"], 0);
  EXPECT_TRUE(validateDesign(n).doc["video"]["voiceoverClips"].empty());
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
  EXPECT_TRUE(t["document"]["video"]["voiceoverClips"].empty());
  EXPECT_EQ(t["document"]["video"]["autoDuck"], true);
  EXPECT_EQ(t["document"]["waveform"]["style"], "mirror");
  Json applied = applyTemplate(v, t);
  EXPECT_EQ(applied["video"]["voiceoverPath"], "/data/vo.wav");
  ASSERT_EQ(applied["video"]["voiceoverClips"].size(), 1u);
}

TEST(Wave2D, MultipleVoiceoverClips) {
  Json v = videoDoc();
  v["video"]["voiceoverClips"] = Json::array({
      Json{{"id", "b"}, {"path", "/data/b.wav"}, {"startMs", 4000}, {"durationMs", 1500}, {"inMs", 100}, {"outMs", 1400}, {"volume", 0.8}},
      Json{{"id", "a"}, {"path", "/data/a.wav"}, {"startMs", 500}, {"durationMs", 2000}, {"volume", 1.2}},
      Json{{"path", ""}, {"durationMs", 900}},
  });
  auto r = validateDesign(v); ASSERT_TRUE(r.ok);
  auto& clips = r.doc["video"]["voiceoverClips"];
  ASSERT_EQ(clips.size(), 2u);
  EXPECT_EQ(clips[0]["id"], "a");
  EXPECT_EQ(clips[1]["id"], "b");
  EXPECT_EQ(clips[1]["inMs"], 100);
  EXPECT_EQ(clips[1]["outMs"], 1400);
  EXPECT_EQ(r.doc["video"]["voiceoverPath"], "/data/a.wav");
  EXPECT_EQ(r.doc["video"]["voiceoverStartMs"], 500);
  EXPECT_EQ(r.doc["video"]["voiceoverDurationMs"], 2000);
}
