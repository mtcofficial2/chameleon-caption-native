#pragma once
#include <string>
#include <vector>
#include "common/util.hpp"
#include "render/bitmap.hpp"

namespace cc {

// v2.5.0 caption-card motion: broadcast-grade light / glow / glide, never harsh on-off blinks.
enum class CardMotion { None, BreakingNews, LivePulse, SlideIn, CardShine };
enum class MotionSpeed { Slow, Normal, Fast };
enum class WordMotion { GlowPulse, Pop, Shimmer, ColorWave };

struct PublisherHighlight {
  std::vector<int> indices;
  std::vector<std::string> words;
  std::string color = "#FFD60A";
  WordMotion style = WordMotion::GlowPulse;
  bool active() const { return !indices.empty() || !words.empty(); }
};

struct CaptionMotion {
  CardMotion card = CardMotion::None;
  MotionSpeed speed = MotionSpeed::Normal;
  PublisherHighlight highlight;
  bool active() const { return card != CardMotion::None || highlight.active(); }
};

CaptionMotion captionMotionOf(const Json& doc);
bool captionMotionActive(const Json& doc);
Json readCaptionMotionOverlay(const Json& overlay);  // keys to merge into a validated overlay (empty when default)

double motionSpeedScale(MotionSpeed s);
double animTimeMs(const Json& doc);          // _animMs, else poster time when animation is active
double posterAnimMs(const CaptionMotion& m);  // settled still: slide-in finished, highlight colours visible
int animBucket(double ms);                   // ~30 fps cache bucket

std::vector<std::string> publisherWords(const std::string& text);
// Per-codepoint word index for a wrapped line (-1 = space / gap). Continues numbering from [wordBase].
std::vector<int> lineWordIndices(const std::string& line, int& wordBase);
bool wordHighlighted(const PublisherHighlight& h, int index, const std::string& word);

struct CardMotionSample {
  float alpha = 1, dx = 0, dy = 0;     // card entrance (slide-in)
  float pulse = 0;                     // 0..1 smooth breath
  float sweep = 0;                     // 0..1 looping light position
  float shine = 0;                     // 0..1 looping specular position
  float live = 0;                      // 0..1 live-dot energy
};
CardMotionSample sampleCardMotion(const CaptionMotion& m, double ms);

struct WordMotionSample {
  RGBA color;
  float glow = 0;     // 0..1
  float scale = 1;    // pop
  float shimmer = 0;  // 0..1 mix toward white
};
WordMotionSample sampleWordMotion(const PublisherHighlight& h, int wordIndex, double ms, MotionSpeed speed, float glyphU);

void applySweep(Bitmap& b, float x, float y, float w, float h, float t, RGBA light, float strength);
void applyGlowRect(Bitmap& b, float x, float y, float w, float h, float radius, RGBA c, float strength);

}  // namespace cc
