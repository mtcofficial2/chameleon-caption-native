#include <gtest/gtest.h>
#include "document/document.hpp"
#include "document/history.hpp"
#include "render/renderer.hpp"
using namespace cc;

// Phase 3: card entrance, playback speed, audio mixer, multi-clip segments, timed subtitles (validation + templates).
namespace {
Json video() { auto v = validateDesign(createDocument(Kind::Video, "2026-12-13")); EXPECT_TRUE(v.ok) << v.error; return v.doc; }
}

TEST(Phase3, DefaultsKeepFastPassthrough) {
  Json d = video();
  EXPECT_EQ(d["video"]["cardAnimation"], "none");
  EXPECT_EQ(d["video"]["playbackSpeed"], 1);
  EXPECT_EQ(d["video"]["clipVolume"], 1);
  EXPECT_TRUE(d["video"]["segments"].empty());
  EXPECT_TRUE(d["video"]["subtitles"].empty());
  EXPECT_EQ(d["video"]["subtitlesEnabled"], false);
  EXPECT_TRUE(d["video"]["bgAudioPath"].is_null());
}

TEST(Phase3, ValidatesAndClamps) {
  Json d = video();
  d["video"]["cardAnimation"] = "slideUp"; d["video"]["playbackSpeed"] = 1.3; d["video"]["clipVolume"] = 9;
  d["video"]["audioFadeInSec"] = 0.5; d["video"]["bgAudioPath"] = "/data/a.mp3"; d["video"]["bgAudioName"] = "a.mp3"; d["video"]["bgAudioVolume"] = 0.4;
  d["video"]["segments"] = Json::array({Json{{"path", "/c1.mp4"}, {"startMs", 0}, {"endMs", 4000}}, Json{{"path", ""}, {"startMs", 0}, {"endMs", 10}},
                                         Json{{"path", "/c2.mp4"}, {"startMs", 2500.4}, {"endMs", 9000}}});
  d["video"]["subtitles"] = Json::array({Json{{"startMs", 3000}, {"endMs", 4000}, {"text", "second"}}, Json{{"startMs", 0}, {"endMs", 1500}, {"text", "first 🎤"}},
                                          Json{{"startMs", 10}, {"endMs", 5}, {"text", "bad"}}});
  d["video"]["subtitlesEnabled"] = true; d["video"]["subtitleStyle"] = "bottom"; d["video"]["subtitleSize"] = 7;
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  auto& o = v.doc["video"];
  EXPECT_EQ(o["cardAnimation"], "slideUp");
  EXPECT_DOUBLE_EQ(o["playbackSpeed"].get<double>(), 1.25);
  EXPECT_EQ(o["clipVolume"], 1);
  EXPECT_DOUBLE_EQ(o["audioFadeInSec"].get<double>(), 0.5);
  EXPECT_EQ(o["bgAudioName"], "a.mp3");
  ASSERT_EQ(o["segments"].size(), 2u);
  EXPECT_EQ(o["segments"][1]["startMs"], 2500);
  ASSERT_EQ(o["subtitles"].size(), 2u);
  EXPECT_EQ(o["subtitles"][0]["text"], "first 🎤");
  EXPECT_EQ(o["subtitleStyle"], "bottom");
  EXPECT_EQ(o["subtitleSize"], 1);
  d["video"]["playbackSpeed"] = 3; EXPECT_EQ(validateDesign(d).doc["video"]["playbackSpeed"], 1);
}

TEST(Phase3, TemplatesKeepLookDropContent) {
  Json d = video();
  d["video"]["cardAnimation"] = "fadeIn"; d["video"]["bgAudioPath"] = "/m.mp3";
  d["video"]["segments"] = Json::array({Json{{"path", "/c1.mp4"}, {"startMs", 0}, {"endMs", 4000}}});
  d["video"]["subtitles"] = Json::array({Json{{"startMs", 0}, {"endMs", 900}, {"text", "hi"}}});
  d = validateDesign(d).doc;
  Json t = makeTemplate(d, "Look");
  EXPECT_EQ(t["document"]["video"]["cardAnimation"], "fadeIn");
  EXPECT_TRUE(t["document"]["video"]["segments"].empty());
  EXPECT_TRUE(t["document"]["video"]["subtitles"].empty());
  EXPECT_TRUE(t["document"]["video"]["bgAudioPath"].is_null());
  Json applied = applyTemplate(d, t);
  EXPECT_EQ(applied["video"]["segments"].size(), 1u);
  EXPECT_EQ(applied["video"]["subtitles"].size(), 1u);
}

TEST(Phase3, TimingSettingsNeverReRasterize) {
  Json d = video();
  auto k = overlayCacheKey(d, "2026-12-13", 1.f);
  d["video"]["subtitles"] = Json::array({Json{{"startMs", 0}, {"endMs", 900}, {"text", "hi"}}});
  d["video"]["playbackSpeed"] = 2; d["video"]["cardAnimation"] = "slideUp";
  EXPECT_EQ(k, overlayCacheKey(d, "2026-12-13", 1.f));
}
