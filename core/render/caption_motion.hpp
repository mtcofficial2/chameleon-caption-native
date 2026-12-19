#pragma once
#include <string>
#include <vector>
#include "common/util.hpp"
#include "render/bitmap.hpp"

namespace cc {

// v2.5.2 caption-card motion: blink the small red BREAKING pill + publisher typing.
enum class CardMotion { None, BreakingNews };
enum class WordMotion { GlowPulse, Pop, Shimmer, ColorWave };  // kept so v2.5.0 highlight JSON still opens

struct PublisherHighlight {
  std::vector<int> indices;
  std::vector<std::string> words;
  std::string color = "#FFD60A";
  WordMotion style = WordMotion::GlowPulse;
  bool active() const { return !indices.empty() || !words.empty(); }
};

struct CaptionMotion {
  CardMotion card = CardMotion::None;
  double blinkSpeed = 1.0;     // 0.25x .. 3.0x
  bool typing = false;
  double typingSpeed = 1.0;    // 0.25x .. 3.0x
  PublisherHighlight highlight;
  bool active() const { return card != CardMotion::None || typing; }
};

CaptionMotion captionMotionOf(const Json& doc);
bool captionMotionActive(const Json& doc);
Json readCaptionMotionOverlay(const Json& overlay);  // keys to merge into a validated overlay (empty when default)

double clampMotionSpeed(double s);
double blinkPeriodMs(double blinkSpeed);
double typingCharsPerSec(double typingSpeed);
double animTimeMs(const Json& doc);           // _animMs, else poster time when animation is active
double posterAnimMs(const CaptionMotion& m);  // settled still: full publisher line, blink on
int animBucket(double ms);                    // ~30 fps cache bucket

std::vector<std::string> publisherWords(const std::string& text);
// Per-codepoint word index for a wrapped line (-1 = space / gap). Continues numbering from [wordBase].
std::vector<int> lineWordIndices(const std::string& line, int& wordBase);
bool wordHighlighted(const PublisherHighlight& h, int index, const std::string& word);

struct BlinkSample {
  bool on = true;
  float opacity = 1.f;  // 1 = bright pill, 0 = hidden; layout space stays reserved
};
BlinkSample sampleBreakingBlink(const CaptionMotion& m, double ms);

struct TypingSample {
  int visible = 0;     // codepoints revealed
  bool cursor = false; // draw the typing caret
  bool complete = true;
};
TypingSample sampleTyping(const CaptionMotion& m, double ms, int totalChars);

// Discrete export / preview cache key: blink has 2 states; typing changes only with chars or caret.
struct OverlayAnimState {
  bool pillVisible = true;
  int typedCharCount = 0;
  bool cursorVisible = false;
};
OverlayAnimState overlayAnimStateOf(const CaptionMotion& m, double ms, int totalChars);
uint64_t packOverlayAnimState(const OverlayAnimState& s);
OverlayAnimState unpackOverlayAnimState(uint64_t key);

RGBA highlightInk(const PublisherHighlight& h);

}  // namespace cc
