#include "render/caption_motion.hpp"
#include "layout/shaper.hpp"
#include <algorithm>
#include <cmath>
#include <cctype>

namespace cc {
namespace {
constexpr double kPi = 3.14159265358979323846;

double clamp01(double v) { return std::clamp(v, 0.0, 1.0); }
float fract(double v) { return static_cast<float>(v - std::floor(v)); }
float easeOutCubic(float t) {
  t = static_cast<float>(clamp01(t));
  float u = 1.f - t;
  return 1.f - u * u * u;
}
// Smooth 0..1 breath, never a hard on/off.
float breath(double ms, double periodMs) {
  if (periodMs <= 1) return 0.5f;
  return static_cast<float>(0.5 + 0.5 * std::sin(2.0 * kPi * ms / periodMs));
}
RGBA mixRgba(RGBA a, RGBA b, float t) {
  t = static_cast<float>(clamp01(t));
  return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t};
}
RGBA lift(RGBA c, float amt) {
  return mixRgba(c, RGBA{1, 1, 1, c.a}, amt);
}

CardMotion parseCard(const Json& v) {
  if (!v.is_string()) return CardMotion::None;
  const std::string s = v.get<std::string>();
  if (s == "breakingNews") return CardMotion::BreakingNews;
  if (s == "livePulse") return CardMotion::LivePulse;
  if (s == "slideIn") return CardMotion::SlideIn;
  if (s == "cardShine") return CardMotion::CardShine;
  return CardMotion::None;
}
MotionSpeed parseSpeed(const Json& v) {
  if (!v.is_string()) return MotionSpeed::Normal;
  const std::string s = v.get<std::string>();
  if (s == "slow") return MotionSpeed::Slow;
  if (s == "fast") return MotionSpeed::Fast;
  return MotionSpeed::Normal;
}
WordMotion parseWord(const Json& v) {
  if (!v.is_string()) return WordMotion::GlowPulse;
  const std::string s = v.get<std::string>();
  if (s == "pop") return WordMotion::Pop;
  if (s == "shimmer") return WordMotion::Shimmer;
  if (s == "colorWave") return WordMotion::ColorWave;
  return WordMotion::GlowPulse;
}
const char* cardId(CardMotion m) {
  switch (m) {
    case CardMotion::BreakingNews: return "breakingNews";
    case CardMotion::LivePulse: return "livePulse";
    case CardMotion::SlideIn: return "slideIn";
    case CardMotion::CardShine: return "cardShine";
    default: return "none";
  }
}
const char* speedId(MotionSpeed s) { return s == MotionSpeed::Slow ? "slow" : s == MotionSpeed::Fast ? "fast" : "normal"; }
const char* wordId(WordMotion s) {
  switch (s) {
    case WordMotion::Pop: return "pop";
    case WordMotion::Shimmer: return "shimmer";
    case WordMotion::ColorWave: return "colorWave";
    default: return "glowPulse";
  }
}
bool spaceCp(uint32_t c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }
}  // namespace

double motionSpeedScale(MotionSpeed s) {
  if (s == MotionSpeed::Slow) return 0.62;
  if (s == MotionSpeed::Fast) return 1.55;
  return 1.0;
}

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
  m.speed = parseSpeed(o.contains("cardMotionSpeed") ? o["cardMotionSpeed"] : Json());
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
  MotionSpeed speed = parseSpeed(overlay.contains("cardMotionSpeed") ? overlay["cardMotionSpeed"] : Json());
  if (card != CardMotion::None) o["cardMotion"] = cardId(card);
  if (speed != MotionSpeed::Normal && card != CardMotion::None) o["cardMotionSpeed"] = speedId(speed);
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
  // Stills keep the card fully arrived and the highlight colour visible, mid-breath so it still looks alive.
  double slide = m.card == CardMotion::SlideIn ? 900.0 : 420.0;
  return slide;
}

double animTimeMs(const Json& doc) {
  if (doc.is_object() && doc.contains("_animMs") && doc["_animMs"].is_number()) return std::max(0.0, doc["_animMs"].get<double>());
  auto m = captionMotionOf(doc);
  return m.active() ? posterAnimMs(m) : 0.0;
}

int animBucket(double ms) { return static_cast<int>(std::floor(std::max(0.0, ms) / 33.0)); }

CardMotionSample sampleCardMotion(const CaptionMotion& m, double ms) {
  CardMotionSample s;
  const double k = motionSpeedScale(m.speed);
  const double t = std::max(0.0, ms);
  if (m.card == CardMotion::SlideIn) {
    const double dur = 720.0 / k;
    float p = easeOutCubic(static_cast<float>(t / dur));
    s.alpha = 0.18f + 0.82f * p;
    s.dx = (1.f - p) * -0.16f;  // fraction of card width, applied by the renderer
    s.dy = (1.f - p) * 0.035f;
    s.pulse = breath(t, 2200.0 / k) * p;
  } else if (m.card == CardMotion::BreakingNews) {
    s.sweep = fract(t * k / 2400.0);
    s.pulse = breath(t, 1600.0 / k);
    s.live = 0.45f + 0.55f * breath(t, 1100.0 / k);
  } else if (m.card == CardMotion::LivePulse) {
    s.pulse = breath(t, 1800.0 / k);
  } else if (m.card == CardMotion::CardShine) {
    s.shine = fract(t * k / 3200.0);
    s.pulse = breath(t, 3200.0 / k);
  }
  return s;
}

WordMotionSample sampleWordMotion(const PublisherHighlight& h, int wordIndex, double ms, MotionSpeed speed, float glyphU) {
  WordMotionSample s;
  RGBA base = parseColor(h.color);
  const double k = motionSpeedScale(speed);
  const double t = std::max(0.0, ms);
  s.color = base;
  if (h.style == WordMotion::GlowPulse) {
    float p = breath(t, 1400.0 / k);
    s.glow = 0.35f + 0.65f * p;
    s.color = lift(base, 0.08f + 0.18f * p);
  } else if (h.style == WordMotion::Pop) {
    float p = breath(t + wordIndex * 90.0, 1200.0 / k);
    s.scale = 1.f + 0.07f * p;
    s.glow = 0.25f + 0.4f * p;
    s.color = lift(base, 0.1f * p);
  } else if (h.style == WordMotion::Shimmer) {
    float sweep = fract(t * k / 1600.0);
    float d = std::fabs(glyphU - sweep);
    float band = std::max(0.f, 1.f - d / 0.22f);
    band = band * band * (3.f - 2.f * band);
    s.shimmer = band;
    s.color = mixRgba(base, RGBA{1, 1, 1, 1}, 0.15f + 0.7f * band);
    s.glow = 0.3f + 0.5f * band;
  } else {  // ColorWave
    float wave = breath(t - wordIndex * 160.0 - glyphU * 280.0, 1800.0 / k);
    RGBA alt = lift(base, 0.45f);
    s.color = mixRgba(base, alt, wave);
    s.glow = 0.28f + 0.5f * wave;
  }
  return s;
}

void applySweep(Bitmap& b, float x, float y, float w, float h, float t, RGBA light, float strength) {
  if (w <= 1 || h <= 1 || strength <= 0) return;
  int x0 = std::max(0, static_cast<int>(std::floor(x)));
  int y0 = std::max(0, static_cast<int>(std::floor(y)));
  int x1 = std::min(b.w, static_cast<int>(std::ceil(x + w)));
  int y1 = std::min(b.h, static_cast<int>(std::ceil(y + h)));
  float cx = x + t * (w + w * 0.42f) - w * 0.18f;
  float band = std::max(8.f, w * 0.16f);
  for (int py = y0; py < y1; ++py) {
    uint8_t* row = b.row(py);
    for (int px = x0; px < x1; ++px) {
      float d = std::fabs((px + 0.5f) - cx) / band;
      if (d >= 1.f) continue;
      float k = 0.5f * (1.f + std::cos(static_cast<float>(kPi) * d)) * strength;
      uint8_t* p = row + px * 4;
      float a = p[3] / 255.f;
      if (a <= 0.01f) continue;
      p[0] = static_cast<uint8_t>(std::min(255.f, p[0] + light.r * k * 255.f * a));
      p[1] = static_cast<uint8_t>(std::min(255.f, p[1] + light.g * k * 255.f * a));
      p[2] = static_cast<uint8_t>(std::min(255.f, p[2] + light.b * k * 255.f * a));
    }
  }
}

void applyGlowRect(Bitmap& b, float x, float y, float w, float h, float radius, RGBA c, float strength) {
  if (strength <= 0.01f) return;
  RGBA g = c;
  g.a = std::clamp(c.a * strength, 0.f, 0.85f);
  fillRoundRect(b, x, y, w, h, radius, g, std::max(6.f, std::min(w, h) * 0.18f));
}

}  // namespace cc
