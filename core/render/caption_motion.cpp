#include "render/caption_motion.hpp"
#include "layout/shaper.hpp"
#include <algorithm>
#include <cmath>

namespace cc {
namespace {
constexpr double kBlinkPeriodMs = 640.0;     // 1.0x: crisp TV-news on/off
constexpr double kTypingCps = 14.0;          // 1.0x characters per second
constexpr double kTypingHoldMs = 1200.0;
constexpr double kTypingGapMs = 280.0;
constexpr double kCursorPeriodMs = 530.0;

double readSpeedValue(const Json& overlay, const char* key, const Json& legacy) {
  if (overlay.contains(key) && overlay[key].is_number()) return clampMotionSpeed(overlay[key].get<double>());
  if (legacy.is_string()) {
    const std::string s = legacy.get<std::string>();
    if (s == "slow") return 0.62;
    if (s == "fast") return 1.55;
  }
  if (legacy.is_number()) return clampMotionSpeed(legacy.get<double>());
  return 1.0;
}

CardMotion parseCard(const Json& v) {
  if (!v.is_string()) return CardMotion::None;
  const std::string s = v.get<std::string>();
  // v2.5.0 Breaking News maps onto the red blink. Removed weak presets open as Off.
  if (s == "breakingNews" || s == "breakingNewsBlink") return CardMotion::BreakingNews;
  return CardMotion::None;
}
WordMotion parseWord(const Json& v) {
  if (!v.is_string()) return WordMotion::GlowPulse;
  const std::string s = v.get<std::string>();
  if (s == "pop") return WordMotion::Pop;
  if (s == "shimmer") return WordMotion::Shimmer;
  if (s == "colorWave") return WordMotion::ColorWave;
  return WordMotion::GlowPulse;
}
const char* wordId(WordMotion s) {
  switch (s) {
    case WordMotion::Pop: return "pop";
    case WordMotion::Shimmer: return "shimmer";
    case WordMotion::ColorWave: return "colorWave";
    default: return "glowPulse";
  }
}
bool spaceCp(uint32_t c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }
bool typingOn(const Json& v) {
  if (v.is_boolean()) return v.get<bool>();
  if (v.is_string()) {
    const std::string s = v.get<std::string>();
    return s == "typing" || s == "on" || s == "true";
  }
  return false;
}
}  // namespace

double clampMotionSpeed(double s) { return std::clamp(s, 0.25, 3.0); }

double blinkPeriodMs(double blinkSpeed) { return kBlinkPeriodMs / clampMotionSpeed(blinkSpeed); }

double typingCharsPerSec(double typingSpeed) { return kTypingCps * clampMotionSpeed(typingSpeed); }

std::vector<std::string> publisherWords(const std::string& text) {
  std::vector<std::string> out;
  auto cps = decodeUtf8(text);
  size_t i = 0;
  while (i < cps.size()) {
    while (i < cps.size() && spaceCp(cps[i])) ++i;
    if (i >= cps.size()) break;
    size_t j = i;
    while (j < cps.size() && !spaceCp(cps[j])) ++j;
    out.push_back(encodeUtf8(cps, i, j));
    i = j;
  }
  return out;
}

std::vector<int> lineWordIndices(const std::string& line, int& wordBase) {
  auto cps = decodeUtf8(line);
  std::vector<int> idx(cps.size(), -1);
  bool in = false;
  for (size_t i = 0; i < cps.size(); ++i) {
    if (spaceCp(cps[i])) { in = false; continue; }
    if (!in) { ++wordBase; in = true; }
    idx[i] = wordBase;
  }
  return idx;
}

bool wordHighlighted(const PublisherHighlight& h, int index, const std::string& word) {
  if (index < 0) return false;
  for (int i : h.indices) if (i == index) return true;
  if (!word.empty()) for (const auto& w : h.words) if (w == word) return true;
  return false;
}

CaptionMotion captionMotionOf(const Json& doc) {
  CaptionMotion m;
  if (!doc.is_object() || !doc.contains("overlay") || !doc["overlay"].is_object()) return m;
  const Json& o = doc["overlay"];
  m.card = parseCard(o.contains("cardMotion") ? o["cardMotion"] : Json());
  m.blinkSpeed = readSpeedValue(o, "blinkSpeed", o.contains("cardMotionSpeed") ? o["cardMotionSpeed"] : Json());
  m.typing = typingOn(o.contains("publisherTyping") ? o["publisherTyping"] : Json());
  m.typingSpeed = readSpeedValue(o, "typingSpeed", Json());
  if (o.contains("publisherHighlight") && o["publisherHighlight"].is_object()) {
    const Json& h = o["publisherHighlight"];
    if (h.contains("indices") && h["indices"].is_array()) {
      for (auto& v : h["indices"]) if (v.is_number_integer() && v.get<int>() >= 0 && m.highlight.indices.size() < 48)
        m.highlight.indices.push_back(v.get<int>());
    }
    if (h.contains("words") && h["words"].is_array()) {
      for (auto& v : h["words"]) if (v.is_string() && !v.get<std::string>().empty() && m.highlight.words.size() < 48)
        m.highlight.words.push_back(v.get<std::string>());
    }
    if (h.contains("color") && h["color"].is_string()) m.highlight.color = h["color"].get<std::string>();
    m.highlight.style = parseWord(h.contains("style") ? h["style"] : Json());
  }
  return m;
}

bool captionMotionActive(const Json& doc) { return captionMotionOf(doc).active(); }

Json readCaptionMotionOverlay(const Json& overlay) {
  Json o = Json::object();
  if (!overlay.is_object()) return o;
  CardMotion card = parseCard(overlay.contains("cardMotion") ? overlay["cardMotion"] : Json());
  double blink = readSpeedValue(overlay, "blinkSpeed", overlay.contains("cardMotionSpeed") ? overlay["cardMotionSpeed"] : Json());
  bool typing = typingOn(overlay.contains("publisherTyping") ? overlay["publisherTyping"] : Json());
  double typeSpeed = readSpeedValue(overlay, "typingSpeed", Json());
  if (card != CardMotion::None) {
    o["cardMotion"] = "breakingNews";
    o["blinkSpeed"] = blink;
  }
  if (typing) {
    o["publisherTyping"] = "typing";
    o["typingSpeed"] = typeSpeed;
  }
  if (overlay.contains("publisherHighlight") && overlay["publisherHighlight"].is_object()) {
    const Json& src = overlay["publisherHighlight"];
    Json h = Json::object();
    Json idx = Json::array(), words = Json::array();
    if (src.contains("indices") && src["indices"].is_array()) {
      for (auto& v : src["indices"]) if (v.is_number() && v.get<double>() >= 0 && idx.size() < 48)
        idx.push_back(static_cast<int>(std::lround(v.get<double>())));
    }
    if (src.contains("words") && src["words"].is_array()) {
      for (auto& v : src["words"]) if (v.is_string()) {
        std::string w = v.get<std::string>();
        if (!w.empty() && w.size() <= 80 && words.size() < 48) words.push_back(w);
      }
    }
    h["indices"] = idx;
    h["words"] = words;
    std::string color = "#ffd60a";
    if (src.contains("color")) {
      if (auto hex = normalizeHex(src["color"])) color = *hex;
      else if (src["color"].is_string()) color = src["color"].get<std::string>();
    }
    h["color"] = color;
    h["style"] = wordId(parseWord(src.contains("style") ? src["style"] : Json()));
    if (!idx.empty() || !words.empty() || src.contains("color") || src.contains("style")) o["publisherHighlight"] = h;
  }
  return o;
}

double posterAnimMs(const CaptionMotion& m) {
  // Stills keep Breaking News on the bright flash. Typing stills show the full publisher line.
  (void)m;
  return 0.0;
}

double animTimeMs(const Json& doc) {
  if (doc.is_object() && doc.contains("_animMs") && doc["_animMs"].is_number()) return std::max(0.0, doc["_animMs"].get<double>());
  auto m = captionMotionOf(doc);
  return m.active() ? posterAnimMs(m) : 0.0;
}

int animBucket(double ms) { return static_cast<int>(std::floor(std::max(0.0, ms) / 33.0)); }

BlinkSample sampleBreakingBlink(const CaptionMotion& m, double ms) {
  BlinkSample s;
  if (m.card != CardMotion::BreakingNews) return s;
  const double period = blinkPeriodMs(m.blinkSpeed);
  const double t = std::max(0.0, ms);
  s.on = std::fmod(t, period) < period * 0.5;
  s.opacity = s.on ? 1.f : 0.f;
  return s;
}

TypingSample sampleTyping(const CaptionMotion& m, double ms, int totalChars) {
  TypingSample s;
  s.visible = std::max(0, totalChars);
  s.complete = true;
  s.cursor = false;
  if (!m.typing || totalChars <= 0) return s;
  const double cps = typingCharsPerSec(m.typingSpeed);
  const double typeMs = (static_cast<double>(totalChars) / cps) * 1000.0;
  const double cycle = typeMs + kTypingHoldMs + kTypingGapMs;
  const double t = std::fmod(std::max(0.0, ms), std::max(1.0, cycle));
  const bool caretOn = std::fmod(std::max(0.0, ms), kCursorPeriodMs) < kCursorPeriodMs * 0.62;
  if (t < typeMs) {
    s.visible = std::min(totalChars, static_cast<int>(std::floor(t / 1000.0 * cps)));
    s.complete = s.visible >= totalChars;
    s.cursor = caretOn;
  } else if (t < typeMs + kTypingHoldMs) {
    s.visible = totalChars;
    s.complete = true;
    s.cursor = caretOn;
  } else {
    s.visible = 0;
    s.complete = false;
    s.cursor = caretOn;
  }
  return s;
}

OverlayAnimState overlayAnimStateOf(const CaptionMotion& m, double ms, int totalChars) {
  OverlayAnimState s;
  s.pillVisible = m.card != CardMotion::BreakingNews || sampleBreakingBlink(m, ms).on;
  if (!m.typing) {
    s.typedCharCount = std::max(0, totalChars);
    s.cursorVisible = false;
    return s;
  }
  const TypingSample t = sampleTyping(m, ms, totalChars);
  s.typedCharCount = t.visible;
  s.cursorVisible = t.cursor;
  return s;
}

uint64_t packOverlayAnimState(const OverlayAnimState& s) {
  return (s.pillVisible ? 1ull : 0ull) | (s.cursorVisible ? 2ull : 0ull) |
         (static_cast<uint64_t>(std::max(0, s.typedCharCount)) << 2);
}

OverlayAnimState unpackOverlayAnimState(uint64_t key) {
  OverlayAnimState s;
  s.pillVisible = (key & 1ull) != 0;
  s.cursorVisible = (key & 2ull) != 0;
  s.typedCharCount = static_cast<int>(key >> 2);
  return s;
}

RGBA highlightInk(const PublisherHighlight& h) { return parseColor(h.color); }

}  // namespace cc
