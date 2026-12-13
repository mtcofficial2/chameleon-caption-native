#include <gtest/gtest.h>
#include <fstream>
#include <nlohmann/json.hpp>
#include <vector>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/shaper.hpp"
#include "render/renderer.hpp"
#include "subtitle/cue_chunker.hpp"
#include "test_util.hpp"
using namespace cc;

// Wave 2 Phase B: word-level subtitle timings, custom fonts, ticker + lower-thirds settings.
namespace {
std::vector<uint8_t> slurpB(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }

class Wave2B : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 700, "Roboto-700.ttf"}, {"serif", 700, "PlayfairDisplay-700.ttf"}};
    for (auto& f : fs) { auto b = slurpB(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static Json video() {
    Json d = createDocument(Kind::Video, "2026-12-13");
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Storm closes the main highway tonight";
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static Json withHeadlineFont(Json d, const std::string& family) {
    for (auto& b : d["blocks"]) b["font"]["family"] = family;
    auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
  }
  static uint64_t renderHash(const Json& d) {
    Renderer r(2); Bitmap b; r.renderLayer(d, "2026-12-13", 0.25f, kLayerAll, b);
    uint64_t h = 1469598103934665603ull; for (auto c : b.px) { h ^= c; h *= 1099511628211ull; } return h;
  }
};
}  // namespace

TEST(Wave2BSubtitle, WordTimestampsPreservedInChunkJson) {
  std::vector<TimedToken> words = {{0, 300, "Hello"}, {320, 700, "there"}, {720, 1500, "everyone."}, {3000, 3400, "Next"}, {3420, 3900, "cue"}};
  auto cues = chunkWords(words);
  ASSERT_EQ(cues.size(), 2u);
  ASSERT_EQ(cues[0].words.size(), 3u);
  EXPECT_EQ(cues[0].words[0], (TimedToken{0, 300, "Hello"}));
  EXPECT_EQ(cues[0].words[1], (TimedToken{320, 700, "there"}));
  EXPECT_EQ(cues[0].words[2].t0Ms, 720);
  EXPECT_EQ(cues[0].words[2].t1Ms, cues[0].endMs);
  auto j = nlohmann::json::parse(chunksToJson(cues));
  ASSERT_TRUE(j[0].contains("words"));
  ASSERT_EQ(j[0]["words"].size(), 3u);
  EXPECT_EQ(j[0]["words"][1]["text"], "there");
  EXPECT_EQ(j[0]["words"][1]["startMs"], 320);
  EXPECT_EQ(j[0]["words"][1]["endMs"], 700);
  EXPECT_EQ(j[1]["words"][0]["text"], "Next");
  EXPECT_EQ(j[1]["words"][0]["startMs"], 3000);
  // every word sits inside its cue, in order
  for (auto& c : cues) {
    int64_t prev = c.startMs;
    for (auto& w : c.words) { EXPECT_GE(w.t0Ms, prev); EXPECT_LE(w.t1Ms, c.endMs); EXPECT_LE(w.t0Ms, w.t1Ms); prev = w.t0Ms; }
  }
  // cues built by hand (no words) keep the old JSON shape
  auto plain = nlohmann::json::parse(chunksToJson({{0, 1000, "Manual"}}));
  EXPECT_FALSE(plain[0].contains("words"));
}

TEST(Wave2BSubtitle, StretchedCueClampsWordsInside) {
  auto cues = chunkWords({{1000, 1100, "Hi"}, {1100, 1200, "all"}});
  ASSERT_EQ(cues.size(), 1u);
  EXPECT_EQ(cues[0].endMs, 1600);  // stretched to the 600 ms minimum
  EXPECT_EQ(cues[0].words.back().t1Ms, 1600);
  EXPECT_EQ(cues[0].words.front().t0Ms, 1000);
}

TEST(Wave2BSubtitle, InterpolateWordsByCharacterLength) {
  auto w = interpolateWords("Hi  everyone\nnow", 1000, 2300);
  ASSERT_EQ(w.size(), 3u);
  EXPECT_EQ(w[0].text, "Hi");
  EXPECT_EQ(w[0].t0Ms, 1000);
  EXPECT_EQ(w[0].t1Ms, 1200);   // 2 of 13 chars
  EXPECT_EQ(w[1].t1Ms, 2000);   // 10 of 13
  EXPECT_EQ(w[2].t1Ms, 2300);
  EXPECT_TRUE(interpolateWords("   ", 0, 100).empty());
}

TEST(Wave2BDocument, SubtitleWordsTickerAndLowerThirdsNormalized) {
  Json d = createDocument(Kind::Video, "2026-12-13");
  for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Headline";
  d["video"]["subtitles"] = Json::array({
      Json{{"startMs", 1000}, {"endMs", 2000}, {"text", "Hello world"}, {"words", Json::array({Json{{"text", "Hello"}, {"startMs", 900}, {"endMs", 1400}}, Json{{"text", "world"}, {"startMs", 1400}, {"endMs", 2500}}})}},
      Json{{"startMs", 0}, {"endMs", 500}, {"text", "bad words"}, {"words", Json::array({Json{{"text", 3}}})}}});
  d["video"]["wordHighlight"] = "pop";
  d["video"]["wordHighlightColor"] = "#FFD60A";
  d["video"]["ticker"] = Json{{"enabled", true}, {"items", "Roads closed \xE2\x80\xA2 Schools shut \xE2\x80\xA2  "}, {"speed", "fast"}, {"bgColor", "nope"}, {"label", "LIVE"}};
  d["video"]["lowerThirds"] = Json::array({Json{{"id", "b"}, {"name", "Jane Doe"}, {"role", "Reporter"}, {"startMs", 5000}, {"endMs", 9000}, {"position", "right"}, {"accentColor", "#0750AD"}},
                                           Json{{"name", "First"}, {"startMs", 1000}, {"endMs", 4000}},
                                           Json{{"name", "Broken"}, {"startMs", 4000}, {"endMs", 4000}}});
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  const Json& vid = v.doc["video"];
  ASSERT_EQ(vid["subtitles"].size(), 2u);
  EXPECT_FALSE(vid["subtitles"][0].contains("words"));  // malformed words dropped, cue kept
  const Json& ws = vid["subtitles"][1]["words"];
  ASSERT_EQ(ws.size(), 2u);
  EXPECT_EQ(ws[0]["startMs"], 1000);  // clamped into the cue
  EXPECT_EQ(ws[1]["endMs"], 2000);
  EXPECT_EQ(vid["wordHighlight"], "pop");
  EXPECT_EQ(vid["wordHighlightColor"], "#ffd60a");
  EXPECT_EQ(vid["ticker"]["enabled"], true);
  EXPECT_EQ(vid["ticker"]["items"], Json::array({"Roads closed", "Schools shut"}));
  EXPECT_EQ(vid["ticker"]["speed"], "fast");
  EXPECT_EQ(vid["ticker"]["bgColor"], "#d92d20");
  EXPECT_EQ(vid["ticker"]["textColor"], "#ffffff");
  EXPECT_EQ(vid["ticker"]["label"], "LIVE");
  ASSERT_EQ(vid["lowerThirds"].size(), 2u);
  EXPECT_EQ(vid["lowerThirds"][0]["name"], "First");
  EXPECT_EQ(vid["lowerThirds"][0]["position"], "left");
  EXPECT_EQ(vid["lowerThirds"][1]["accentColor"], "#0750ad");
  EXPECT_EQ(vid["lowerThirds"][1]["position"], "right");
}

TEST(Wave2BDocument, OlderVideoGetsPhaseBDefaultsAndTemplatesDropSpeakers) {
  Json d = createDocument(Kind::Video, "2026-12-13");
  for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Headline";
  for (auto k : {"wordHighlight", "wordHighlightColor", "ticker", "lowerThirds"}) d["video"].erase(k);
  auto v = validateDesign(d);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["video"]["wordHighlight"], "off");
  EXPECT_EQ(v.doc["video"]["ticker"]["enabled"], false);
  EXPECT_EQ(v.doc["video"]["ticker"]["label"], "BREAKING");
  EXPECT_TRUE(v.doc["video"]["lowerThirds"].empty());
  Json doc = v.doc;
  doc["video"]["lowerThirds"] = Json::array({Json{{"id", "a"}, {"name", "N"}, {"role", "R"}, {"startMs", 0}, {"endMs", 1000}, {"accentColor", "#d92d20"}, {"position", "left"}}});
  doc["video"]["ticker"]["enabled"] = true;
  Json t = makeTemplate(doc, "Ticker look");
  EXPECT_TRUE(t["document"]["video"]["lowerThirds"].empty());
  EXPECT_EQ(t["document"]["video"]["ticker"]["enabled"], true);  // the ticker is part of the look
}

TEST_F(Wave2B, CustomFontTokenValidation) {
  EXPECT_TRUE(isFontToken("custom:my-brand"));
  EXPECT_TRUE(isFontToken("custom:a1"));
  EXPECT_FALSE(isFontToken("custom:"));
  EXPECT_FALSE(isFontToken("custom:Bad Slug"));
  EXPECT_FALSE(isFontToken("custom:-lead"));
  EXPECT_FALSE(isFontToken("custom:" + std::string(49, 'a')));
  EXPECT_FALSE(isFontToken("customfont"));
  EXPECT_TRUE(isFontToken("figtree"));
  Json d = withHeadlineFont(video(), "custom:my-brand");
  for (auto& b : d["blocks"]) EXPECT_EQ(b["font"]["family"], "custom:my-brand");
  Json bad = video();
  for (auto& b : bad["blocks"]) b["font"]["family"] = "custom:NOT OK";
  EXPECT_FALSE(validateDesign(bad).ok);
}

TEST_F(Wave2B, CustomFontRegistersAndRendersAndFallsBack) {
  // A token nobody registered on this device renders exactly like sans (graceful fallback, no failure).
  EXPECT_EQ(renderHash(withHeadlineFont(video(), "custom:ghost-font")), renderHash(withHeadlineFont(video(), "sans")));
  auto bytes = slurpB(std::string(CC_FONT_DIR) + "/Oswald-600.ttf");
  ASSERT_FALSE(bytes.empty());
  EXPECT_EQ(cc_fonts_register_bytes("custom:oswald-import", 400, bytes.data(), bytes.size()), CC_OK);
  EXPECT_NE(renderHash(withHeadlineFont(video(), "custom:oswald-import")), renderHash(withHeadlineFont(video(), "sans")));
  // the shaper really uses the imported face: Oswald is much narrower than Roboto
  auto& sh = defaultShaper();
  float wide = sh.shape("BREAKING NEWS TONIGHT", "sans", 400, 40, 0).width;
  float narrow = sh.shape("BREAKING NEWS TONIGHT", "custom:oswald-import", 400, 40, 0).width;
  EXPECT_LT(narrow, wide * 0.9f);
  EXPECT_FLOAT_EQ(sh.shape("BREAKING", "custom:ghost-font", 400, 40, 0).width, sh.shape("BREAKING", "sans", 400, 40, 0).width);
  // bad tokens and non-font bytes are rejected
  EXPECT_NE(cc_fonts_register_bytes("custom:Bad Token", 400, bytes.data(), bytes.size()), CC_OK);
  const uint8_t junk[] = {'n', 'o', 't', ' ', 'a', ' ', 'f', 'o', 'n', 't', 0, 0, 0, 0, 0, 0};
  EXPECT_NE(cc_fonts_register_bytes("custom:junk", 400, junk, sizeof junk), CC_OK);
}
