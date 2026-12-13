#include <gtest/gtest.h>
#include <nlohmann/json.hpp>
#include "subtitle/cue_chunker.hpp"

using namespace cc;

static std::vector<TimedToken> words(std::initializer_list<const char*> ws, int64_t step = 400) {
  std::vector<TimedToken> v; int64_t t = 0;
  for (auto w : ws) { v.push_back({t, t + step - 50, w}); t += step; }
  return v;
}

TEST(Subtitles, MergesSubwordTokensAndDropsNonSpeech) {
  std::vector<TimedToken> toks = {{0, 100, " Kam"}, {100, 300, "pala"}, {300, 500, " is"}, {500, 700, " [BLANK_AUDIO]"}, {700, 900, " busy"}, {900, 950, "."}};
  auto w = mergeTokensToWords(toks);
  ASSERT_EQ(w.size(), 3u);
  EXPECT_EQ(w[0].text, "Kampala"); EXPECT_EQ(w[0].t0Ms, 0); EXPECT_EQ(w[0].t1Ms, 300);
  EXPECT_EQ(w[2].text, "busy."); EXPECT_EQ(w[2].t1Ms, 950);
}

TEST(Subtitles, ChunksIntoShortOrderedCues) {
  auto w = words({"The", "minister", "said", "on", "Monday", "that", "roads", "in", "the", "city", "will", "be", "repaired", "before", "Christmas"});
  auto c = chunkWords(w);
  ASSERT_GE(c.size(), 2u);
  for (size_t i = 0; i < c.size(); ++i) {
    EXPECT_LT(c[i].startMs, c[i].endMs);
    if (i) EXPECT_GE(c[i].startMs, c[i - 1].endMs);
    int n = 1; for (char ch : c[i].text) n += ch == ' ' || ch == '\n';
    EXPECT_LE(n, 7) << c[i].text;
    EXPECT_LE(std::count(c[i].text.begin(), c[i].text.end(), '\n'), 1);
  }
  EXPECT_EQ(c.front().startMs, 0);
  EXPECT_GE(c.back().endMs, w.back().t1Ms);  // may be stretched to the readable minimum
  EXPECT_LE(c.back().endMs, w.back().t1Ms + ChunkOptions{}.minDurMs);
}

TEST(Subtitles, BreaksOnSentencesAndPauses) {
  auto w = words({"Hello", "there", "everyone.", "Welcome", "back"});
  auto c = chunkWords(w);
  ASSERT_EQ(c.size(), 2u);
  EXPECT_EQ(c[0].text, "Hello there everyone.");
  std::vector<TimedToken> p = {{0, 300, "Good"}, {300, 600, "morning"}, {3000, 3300, "Uganda"}};
  auto c2 = chunkWords(p);
  ASSERT_EQ(c2.size(), 2u);
  EXPECT_EQ(c2[1].startMs, 3000);
  EXPECT_EQ(c2[1].endMs, 3600);  // stretched to the minimum duration
}

TEST(Subtitles, WrapsLongCueOntoTwoBalancedLines) {
  EXPECT_EQ(wrapTwoLines("short", 22), "short");
  auto t = wrapTwoLines("Parliament approves the new budget", 22);
  ASSERT_NE(t.find('\n'), std::string::npos);
  EXPECT_EQ(t, "Parliament approves\nthe new budget");
}

TEST(Subtitles, RepairsInvalidTokenTimesAcrossSegment) {
  std::vector<TimedToken> t = {{-1, -1, " ab"}, {-1, -1, " cd"}};
  repairTokenTimes(t, 1000, 2000);
  EXPECT_EQ(t[0].t0Ms, 1000); EXPECT_EQ(t[1].t1Ms, 2000);
  EXPECT_LE(t[0].t1Ms, t[1].t0Ms);
  std::vector<TimedToken> ok = {{1000, 1400, " a"}, {1400, 1990, " b"}};
  repairTokenTimes(ok, 1000, 2000);
  EXPECT_EQ(ok[1].t0Ms, 1400);
}

TEST(Subtitles, JsonRoundTripAndEmpty) {
  EXPECT_EQ(chunksToJson({}), "[]");
  auto j = nlohmann::json::parse(chunksToJson({{0, 1200, "Hi \"there\""}, {1200, 2000, "Kampala\nUganda"}}));
  ASSERT_EQ(j.size(), 2u);
  EXPECT_EQ(j[0]["text"], "Hi \"there\"");
  EXPECT_EQ(j[1]["startMs"], 1200);
  EXPECT_TRUE(chunkWords({}).empty());
}
