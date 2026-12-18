#include <cctype>
#include "document/document.hpp"
#include "render/caption_motion.hpp"
#include <algorithm>
#include <cmath>
#include <regex>

namespace cc {
const char* const kSocials[6] = {"facebook", "tiktok", "instagram", "x", "youtube", "whatsapp"};
const char* const kCardStyles[6] = {"newsroom", "minimal", "fullBleed", "splitScreen", "pullQuote", "magazine"};
const char* const kBadgeTypes[6] = {"swipe", "live", "exclusive", "breaking", "verified", "source"};
bool isCardStyle(const std::string& s) { for (auto c : kCardStyles) if (s == c) return true; return false; }

const char* kindName(Kind k) { return k == Kind::Video ? "video" : k == Kind::PhotoGraphic ? "photo-graphic" : "caption-card"; }
std::optional<Kind> kindFromName(const std::string& s) {
  if (s == "caption-card") return Kind::CaptionCard;
  if (s == "photo-graphic") return Kind::PhotoGraphic;
  if (s == "video") return Kind::Video;
  return std::nullopt;
}

const std::vector<FontChoice>& fontCatalog() {
  static const std::vector<FontChoice> f = {
      {"sans", "System Sans", "System"}, {"serif", "System Serif", "System"},
      {"newsreader", "Newsreader", "Serif"}, {"fraunces", "Fraunces", "Serif"}, {"source-serif", "Source Serif", "Serif"},
      {"playfair", "Playfair Display", "Serif"}, {"literata", "Literata", "Serif"}, {"garamond", "EB Garamond", "Serif"},
      {"bodoni", "Bodoni Moda", "Serif"}, {"cormorant", "Cormorant", "Serif"}, {"lora", "Lora", "Serif"}, {"crimson", "Crimson Pro", "Serif"},
      {"outfit", "Outfit", "Sans"}, {"manrope", "Manrope", "Sans"}, {"sora", "Sora", "Sans"}, {"figtree", "Figtree", "Sans"},
      {"oxygen", "Oxygen", "Sans"}, {"space", "Space Grotesk", "Sans"}, {"archivo", "Archivo", "Sans"}, {"oswald", "Oswald", "Sans"},
      {"syne", "Syne", "Sans"}, {"dm", "DM Sans", "Sans"}, {"shoulders", "Big Shoulders", "Sans"}};
  return f;
}
bool isCustomFontToken(const std::string& id) {
  static const std::regex re("^custom:[a-z0-9][a-z0-9-]{0,47}$");
  return id.size() <= 55 && std::regex_match(id, re);
}
bool isFontToken(const std::string& id) {
  for (auto& f : fontCatalog()) if (id == f.id) return true;
  return isCustomFontToken(id);  // imported .ttf/.otf; the shaper falls back to sans when it is not on this device
}

int heightForAspect(const std::string& aspect, double width) {
  struct A { const char* id; int w, h; };
  static const A as[] = {{"9/16", 9, 16}, {"4/5", 4, 5}, {"3/4", 3, 4}, {"1/1", 1, 1}, {"16/9", 16, 9}};
  const A* found = &as[0];
  for (auto& a : as) if (aspect == a.id) found = &a;
  return static_cast<int>(std::lround(width * found->h / found->w));
}

// ---------- helpers mirroring validate.ts ----------
namespace {
bool isRecord(const Json& v) { return v.is_object(); }
std::optional<std::string> text(const Json& v, size_t max) {
  if (!v.is_string()) return std::nullopt;
  // slice by UTF-16 units in JS; we slice by code points, never splitting UTF-8 sequences.
  const std::string& s = v.get_ref<const std::string&>();
  size_t cps = 0, i = 0;
  while (i < s.size() && cps < max) {
    unsigned char c = static_cast<unsigned char>(s[i]);
    i += c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    ++cps;
  }
  return s.substr(0, std::min(i, s.size()));
}
std::optional<double> numberIn(const Json& v, double mn, double mx) {
  if (!v.is_number()) return std::nullopt;
  double d = v.get<double>();
  if (!std::isfinite(d) || d < mn || d > mx) return std::nullopt;
  return d;
}
std::optional<double> scaleIn(const Json& v, double mn, double mx) {
  if (!v.is_number()) return std::nullopt;
  double d = v.get<double>();
  if (!std::isfinite(d)) return std::nullopt;
  d = std::max(mn, std::min(mx, d));
  return std::round(d * 1000) / 1000;
}
const Json& at(const Json& o, const char* k) {
  static const Json missing;  // null-ish "undefined"
  if (!o.is_object()) return missing;
  auto it = o.find(k);
  return it == o.end() ? missing : *it;
}
bool has(const Json& o, const char* k) { return o.is_object() && o.contains(k); }

std::optional<Json> parseBlock(const Json& v) {
  if (!isRecord(v)) return std::nullopt;
  const Json& role = at(v, "role"); const Json& align = at(v, "align"); const Json& font = at(v, "font");
  static const char* roles[] = {"masthead", "headline", "footer", "tagline"};
  static const char* aligns[] = {"left", "center", "right"};
  auto in = [](const Json& j, const char* const* list, int n) { if (!j.is_string()) return false; for (int i = 0; i < n; ++i) if (j == list[i]) return true; return false; };
  if (!in(role, roles, 4) || !in(align, aligns, 3) || !isRecord(font)) return std::nullopt;
  const Json& family = at(font, "family");
  if (!family.is_string() || !isFontToken(family.get<std::string>())) return std::nullopt;
  auto weight = numberIn(at(font, "weight"), 100, 900);
  auto mn = numberIn(at(font, "min"), 8, 200);
  auto tracking = numberIn(at(font, "trackingEm"), -0.2, 0.4);
  auto leading = numberIn(at(font, "leading"), 0.8, 2);
  auto maxLines = numberIn(at(font, "maxLines"), 1, 12);
  bool autoSize = at(font, "size") == "auto";
  auto size = autoSize ? std::optional<double>(0) : numberIn(at(font, "size"), 8, 240);
  std::string r = role.get<std::string>();
  auto color = normalizeHex(at(v, "color"));
  if (!color && r == "tagline") color = text(at(v, "color"), 32);
  std::optional<std::string> fill = at(v, "fill") == "transparent" ? std::optional<std::string>("transparent") : normalizeHex(at(v, "fill"));
  auto id = text(at(v, "id"), 80);
  auto copy = text(at(v, "text"), r == "headline" ? 2000 : 280);
  if (!weight || !mn || !tracking || !leading || !maxLines || !size || !color || color->empty() || !fill || !id || id->empty() || !copy) return std::nullopt;
  Json f;
  f["family"] = family; f["weight"] = num(*weight); f["size"] = autoSize ? Json("auto") : num(*size);
  f["min"] = num(*mn); f["trackingEm"] = num(*tracking); f["leading"] = num(*leading); f["maxLines"] = num(*maxLines);
  Json b;
  b["id"] = *id; b["role"] = r; b["text"] = *copy; b["align"] = align; b["color"] = *color; b["fill"] = *fill; b["font"] = f;
  return b;
}

std::optional<Json> parseBackground(const Json& v) {
  if (!isRecord(v)) return std::nullopt;
  const Json& type = at(v, "type");
  if (type == "transparent") return Json{{"type", "transparent"}};
  if (type == "solid") { auto c = normalizeHex(at(v, "color")); if (!c) return std::nullopt; Json o; o["type"] = "solid"; o["color"] = *c; return o; }
  const Json& fit = at(v, "fit"); const Json& focus = at(v, "focus");
  bool fitOk = fit == "cover" || fit == "contain";
  if (type == "video") {
    auto fb = normalizeHex(at(v, "fallback")).value_or("#101216");
    if (!fitOk || !isRecord(focus)) return std::nullopt;
    auto x = numberIn(at(focus, "x"), 0, 1), y = numberIn(at(focus, "y"), 0, 1);
    if (!x || !y) return std::nullopt;
    Json o; o["type"] = "video"; o["fit"] = fit; o["focus"] = Json{{"x", num(*x)}, {"y", num(*y)}}; o["fallback"] = fb; return o;
  }
  if (type != "image") return std::nullopt;
  auto fb = normalizeHex(at(v, "fallback"));
  if (!fitOk || !fb || !isRecord(focus)) return std::nullopt;
  auto x = numberIn(at(focus, "x"), 0, 1), y = numberIn(at(focus, "y"), 0, 1);
  if (!x || !y || !at(v, "scrim").is_boolean()) return std::nullopt;
  Json asset;
  if (at(v, "assetId").is_null() && has(v, "assetId")) asset = nullptr;
  else { auto a = text(at(v, "assetId"), 80); if (!a) return std::nullopt; asset = *a; }
  Json o; o["type"] = "image"; o["assetId"] = asset; o["fit"] = fit; o["focus"] = Json{{"x", num(*x)}, {"y", num(*y)}};
  o["fallback"] = *fb; o["scrim"] = at(v, "scrim"); return o;
}
bool validDate(const std::string& s) {
  static const std::regex re(R"(^(\d{4})-(\d{2})-(\d{2})$)");
  std::smatch m;
  if (!std::regex_match(s, m, re)) return false;
  int mo = std::stoi(m[2]), d = std::stoi(m[3]);
  return mo >= 1 && mo <= 12 && d >= 1 && d <= 31;
}
std::string hexColor(const Json& v, const std::string& fb) {
  static const std::regex re("^#[0-9a-fA-F]{6}$");
  if (v.is_string() && std::regex_match(v.get<std::string>(), re)) { auto s = v.get<std::string>(); for (auto& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c))); return s; }
  return fb;
}
double unit(const Json& v, double fb) { return v.is_number() && v.get<double>() >= 0 && v.get<double>() <= 1 ? v.get<double>() : fb; }
bool notBlank(const std::string& s) { return s.find_first_not_of(" \t\r\n") != std::string::npos; }
}  // namespace

Json defaultTicker() {
  return Json{{"enabled", false}, {"items", Json::array()}, {"speed", "normal"}, {"bgColor", "#d92d20"}, {"textColor", "#ffffff"}, {"label", "BREAKING"}};
}

Json readTicker(const Json& row) {
  Json o = defaultTicker();
  if (!row.is_object()) return o;
  o["enabled"] = at(row, "enabled").is_boolean() && at(row, "enabled").get<bool>();
  Json items = Json::array();
  auto addItem = [&](const std::string& raw) {
    auto t = text(Json(raw), kMaxTickerItemText);
    if (t && notBlank(*t) && items.size() < kMaxTickerItems) {
      std::string v = *t;
      size_t a = v.find_first_not_of(" \t\r\n"), b = v.find_last_not_of(" \t\r\n");
      items.push_back(v.substr(a, b - a + 1));
    }
  };
  const Json& it = at(row, "items");
  if (it.is_array()) { for (auto& x : it) if (x.is_string()) addItem(x.get<std::string>()); }
  else if (it.is_string()) {  // one "A • B • C" headline string
    const std::string src = it.get<std::string>(), sep = "\xE2\x80\xA2";
    size_t from = 0;
    while (true) { size_t k = src.find(sep, from); addItem(src.substr(from, k == std::string::npos ? std::string::npos : k - from)); if (k == std::string::npos) break; from = k + sep.size(); }
  }
  o["items"] = items;
  const Json& sp = at(row, "speed");
  o["speed"] = sp == "slow" || sp == "fast" ? sp.get<std::string>() : std::string("normal");
  o["bgColor"] = hexColor(at(row, "bgColor"), "#d92d20");
  o["textColor"] = hexColor(at(row, "textColor"), "#ffffff");
  auto label = at(row, "label").is_string() ? text(at(row, "label"), 24) : std::optional<std::string>("BREAKING");
  o["label"] = label ? *label : std::string("BREAKING");
  return o;
}

Json readLowerThirds(const Json& row) {
  std::vector<Json> out;
  if (row.is_array()) {
    for (auto& c : row) {
      if (out.size() >= kMaxLowerThirds) break;
      if (!c.is_object()) continue;
      auto a = numberIn(at(c, "startMs"), 0, 1e9), b = numberIn(at(c, "endMs"), 0, 1e9);
      if (!a || !b) continue;
      double st = std::round(*a), en = std::round(*b);
      if (en <= st) continue;
      auto id = text(at(c, "id"), 40);
      auto name = at(c, "name").is_string() ? text(at(c, "name"), 60) : std::optional<std::string>(std::string());
      auto role = at(c, "role").is_string() ? text(at(c, "role"), 80) : std::optional<std::string>(std::string());
      out.push_back(Json{{"id", id && notBlank(*id) ? *id : "lt" + std::to_string(out.size() + 1)}, {"name", *name}, {"role", *role},
                         {"startMs", static_cast<int64_t>(st)}, {"endMs", static_cast<int64_t>(en)},
                         {"accentColor", hexColor(at(c, "accentColor"), "#d92d20")}, {"position", at(c, "position") == "right" ? "right" : "left"}});
    }
  }
  std::stable_sort(out.begin(), out.end(), [](const Json& x, const Json& y) { return x["startMs"].get<int64_t>() < y["startMs"].get<int64_t>(); });
  Json a = Json::array();
  for (auto& c : out) a.push_back(c);
  return a;
}

Json defaultVideoSettings(const std::string& today) {
  Json v;
  v["frame"] = "newsroom"; v["showBrand"] = true; v["brandName"] = "Chameleon"; v["showDate"] = true; v["autoDate"] = true;
  v["date"] = today; v["dateStrip"] = "#0750ad"; v["dateInk"] = "#141820"; v["showFrame"] = true; v["gradient"] = 78;
  v["showBug"] = true; v["footerText"] = "Chameleon";
  Json s; for (auto id : kSocials) s[id] = true; v["socials"] = s;
  v["captionX"] = 0.5; v["captionY"] = 0.7; v["trimStart"] = 0; v["trimEnd"] = 0; v["sourceDuration"] = 0;
  v["exportQuality"] = "1080"; v["logoAssetId"] = nullptr;
  // Optional quote screenshot inside the headline card (aspect = width / height of the picked image).
  v["quoteAssetId"] = nullptr; v["quoteAspect"] = nullptr; v["quoteScale"] = 1;
  // Phase 3: card entrance animation, playback speed, audio mixer, multi-clip segments, timed subtitles.
  v["cardAnimation"] = "none"; v["playbackSpeed"] = 1; v["clipVolume"] = 1; v["audioFadeInSec"] = 0; v["audioFadeOutSec"] = 0;
  v["bgAudioPath"] = nullptr; v["bgAudioName"] = nullptr; v["bgAudioVolume"] = kBgAudioVolumeDefault;
  v["segments"] = Json::array();
  v["subtitlesEnabled"] = false; v["subtitles"] = Json::array(); v["subtitleStyle"] = "boxed"; v["subtitleSize"] = 1; v["subtitleY"] = kSubtitleYDefault;
  // Wave 2 Phase B: word-by-word highlight, scrolling news ticker, timed lower-third speaker cards.
  v["wordHighlight"] = "off"; v["wordHighlightColor"] = "#ffd60a";
  v["ticker"] = defaultTicker();
  v["lowerThirds"] = Json::array();
  // Wave 2 Phase C: blurred background fill, clip transitions, freeze-frame moments.
  v["blurBg"] = false; v["blurRadius"] = kBlurRadiusDefault;
  v["transition"] = "none"; v["transitionMs"] = kTransitionMsDefault;
  v["freezeFrames"] = Json::array();
  // Wave 2 Phase D: auto-duck music under speech, in-app voiceover, one-tap audio cleanup.
  v["autoDuck"] = false; v["duckDb"] = static_cast<int>(kDuckDbDefault);
  v["voiceoverPath"] = nullptr; v["voiceoverStartMs"] = 0; v["voiceoverDurationMs"] = 0; v["voiceoverVolume"] = 1; v["originalVolume"] = 1;
  v["voiceoverClips"] = Json::array();
  v["audioCleanup"] = false;
  return v;
}

double snapPlaybackSpeed(const Json& v) {
  if (!v.is_number()) return 1;
  double d = v.get<double>();
  if (!std::isfinite(d) || d < kPlaybackSpeeds[0] - 1e-9 || d > kPlaybackSpeeds[5] + 1e-9) return 1;
  double best = 1, err = 1e9;
  for (double s : kPlaybackSpeeds) if (std::abs(s - d) < err) { err = std::abs(s - d); best = s; }
  return best;
}

Json readSegments(const Json& row) {
  Json out = Json::array();
  if (!row.is_array()) return out;
  for (auto& s : row) {
    if (out.size() >= kMaxSegments) break;
    if (!s.is_object()) continue;
    auto path = text(at(s, "path"), kMaxMediaPath);
    auto a = numberIn(at(s, "startMs"), 0, 1e9), b = numberIn(at(s, "endMs"), 0, 1e9);
    if (!path || !notBlank(*path) || !a || !b) continue;
    double st = std::round(*a), en = std::round(*b);
    if (en - st < kMinSegmentMs) continue;
    Json seg{{"path", *path}, {"startMs", static_cast<int64_t>(st)}, {"endMs", static_cast<int64_t>(en)}};
    if (auto vol = numberIn(at(s, "volume"), -1e9, 1e9)) seg["volume"] = num(std::round(std::clamp(*vol, 0.0, 2.0) * 100) / 100);  // v2.2.2 per-clip volume
    out.push_back(seg);
  }
  return out;
}

Json readSubtitles(const Json& row) {
  std::vector<Json> cues;
  if (row.is_array()) {
    for (auto& c : row) {
      if (cues.size() >= kMaxSubtitleCues) break;
      if (!c.is_object()) continue;
      auto a = numberIn(at(c, "startMs"), 0, 1e9), b = numberIn(at(c, "endMs"), 0, 1e9);
      auto t = at(c, "text").is_string() ? text(at(c, "text"), kMaxSubtitleText) : std::optional<std::string>(std::string());
      if (!a || !b || !t) continue;
      double st = std::round(*a), en = std::round(*b);
      if (en <= st) continue;
      Json cue{{"startMs", static_cast<int64_t>(st)}, {"endMs", static_cast<int64_t>(en)}, {"text", *t}};
      // Optional word timings (whisper word timestamps), clamped inside the cue; dropped when malformed.
      if (at(c, "words").is_array() && !at(c, "words").empty()) {
        Json ws = Json::array();
        for (auto& w : at(c, "words")) {
          if (ws.size() >= kMaxSubtitleWords || !w.is_object()) break;
          auto wt = text(at(w, "text"), 80);
          auto w0 = numberIn(at(w, "startMs"), 0, 1e9), w1 = numberIn(at(w, "endMs"), 0, 1e9);
          if (!wt || !notBlank(*wt) || !w0 || !w1) { ws = Json::array(); break; }
          double s0 = std::clamp(std::round(*w0), st, en), s1 = std::clamp(std::round(*w1), s0, en);
          ws.push_back(Json{{"text", *wt}, {"startMs", static_cast<int64_t>(s0)}, {"endMs", static_cast<int64_t>(s1)}});
        }
        if (!ws.empty()) cue["words"] = ws;
      }
      cues.push_back(std::move(cue));
    }
  }
  std::stable_sort(cues.begin(), cues.end(), [](const Json& x, const Json& y) { return x["startMs"].get<int64_t>() < y["startMs"].get<int64_t>(); });
  Json out = Json::array();
  for (auto& c : cues) out.push_back(c);
  return out;
}

Json readVideoSettings(const Json& row, const std::string& today) {
  Json base = defaultVideoSettings(today);
  if (!row.is_object()) return base;
  Json socials = base["socials"];
  if (at(row, "socials").is_object()) for (auto id : kSocials) if (at(at(row, "socials"), id).is_boolean()) socials[id] = at(at(row, "socials"), id);
  auto str = [&](const char* k) { return at(row, k).is_string() ? std::optional<std::string>(at(row, k).get<std::string>()) : std::nullopt; };
  auto nonneg = [&](const char* k) { return at(row, k).is_number() && at(row, k).get<double>() >= 0 ? num(at(row, k).get<double>()) : Json(0); };
  Json o;
  o["frame"] = at(row, "frame").is_string() && isCardStyle(at(row, "frame").get<std::string>()) ? at(row, "frame").get<std::string>() : std::string("newsroom");
  o["showBrand"] = at(row, "showBrand") != false;
  auto bn = str("brandName");
  o["brandName"] = bn && notBlank(*bn) ? *text(Json(*bn), 40) : base["brandName"].get<std::string>();
  o["showDate"] = at(row, "showDate") != false;
  o["autoDate"] = at(row, "autoDate") != false;
  auto d = str("date");
  o["date"] = d && validDate(*d) ? *d : base["date"].get<std::string>();
  o["dateStrip"] = hexColor(at(row, "dateStrip"), "#0750ad");
  o["dateInk"] = hexColor(at(row, "dateInk"), "#141820");
  o["showFrame"] = at(row, "showFrame") != false;
  o["gradient"] = at(row, "gradient").is_number() && at(row, "gradient").get<double>() >= 0 && at(row, "gradient").get<double>() <= 100 ? num(at(row, "gradient").get<double>()) : Json(78);
  o["showBug"] = at(row, "showBug") != false;
  auto ft = str("footerText");
  o["footerText"] = ft ? *text(Json(*ft), 40) : std::string("Chameleon");
  o["socials"] = socials;
  o["captionX"] = num(unit(at(row, "captionX"), 0.5));
  o["captionY"] = num(unit(at(row, "captionY"), 0.7));
  o["trimStart"] = nonneg("trimStart"); o["trimEnd"] = nonneg("trimEnd"); o["sourceDuration"] = nonneg("sourceDuration");
  o["exportQuality"] = at(row, "exportQuality") == "720" ? "720" : "1080";
  auto logo = str("logoAssetId");
  o["logoAssetId"] = logo && notBlank(*logo) ? Json(*text(Json(*logo), 80)) : Json(nullptr);
  auto quote = str("quoteAssetId");
  auto aspect = at(row, "quoteAspect").is_number() ? numberIn(at(row, "quoteAspect"), kQuoteAspectMin, kQuoteAspectMax) : std::nullopt;
  bool hasQuote = quote && notBlank(*quote) && aspect;
  o["quoteAssetId"] = hasQuote ? Json(*text(Json(*quote), 80)) : Json(nullptr);
  o["quoteAspect"] = hasQuote ? num(*aspect) : Json(nullptr);
  o["quoteScale"] = at(row, "quoteScale").is_number() && at(row, "quoteScale").get<double>() >= kQuoteScaleMin && at(row, "quoteScale").get<double>() <= kQuoteScaleMax
      ? num(at(row, "quoteScale").get<double>()) : Json(1);
  if (at(row, "quoteFrameOnly").is_boolean()) o["quoteFrameOnly"] = at(row, "quoteFrameOnly").get<bool>();  // v2.2.3: absent = frame only
  const Json& anim = at(row, "cardAnimation");
  o["cardAnimation"] = anim == "fadeIn" || anim == "slideUp" ? anim.get<std::string>() : std::string("none");
  o["playbackSpeed"] = num(snapPlaybackSpeed(at(row, "playbackSpeed")));
  auto vol = numberIn(at(row, "clipVolume"), 0, kClipVolumeMax);
  o["clipVolume"] = vol ? num(*vol) : Json(1);
  auto fi = numberIn(at(row, "audioFadeInSec"), 0, kAudioFadeMax), fo = numberIn(at(row, "audioFadeOutSec"), 0, kAudioFadeMax);
  o["audioFadeInSec"] = fi ? num(*fi) : Json(0);
  o["audioFadeOutSec"] = fo ? num(*fo) : Json(0);
  auto bgp = str("bgAudioPath");
  bool hasBg = bgp && notBlank(*bgp);
  o["bgAudioPath"] = hasBg ? Json(*text(Json(*bgp), kMaxMediaPath)) : Json(nullptr);
  auto bgn = str("bgAudioName");
  o["bgAudioName"] = hasBg && bgn ? Json(*text(Json(*bgn), 80)) : Json(nullptr);
  auto bgv = numberIn(at(row, "bgAudioVolume"), 0, 1);
  o["bgAudioVolume"] = bgv ? num(*bgv) : Json(kBgAudioVolumeDefault);
  o["segments"] = readSegments(at(row, "segments"));
  o["subtitlesEnabled"] = at(row, "subtitlesEnabled").is_boolean() && at(row, "subtitlesEnabled").get<bool>();
  o["subtitles"] = readSubtitles(at(row, "subtitles"));
  o["subtitleStyle"] = at(row, "subtitleStyle") == "bottom" ? "bottom" : "boxed";
  auto ss = numberIn(at(row, "subtitleSize"), kSubtitleSizeMin, kSubtitleSizeMax);
  o["subtitleSize"] = ss ? num(*ss) : Json(1);
  auto sy = numberIn(at(row, "subtitleY"), kSubtitleYMin, kSubtitleYMax);
  o["subtitleY"] = sy ? num(*sy) : Json(kSubtitleYDefault);
  const Json& wh = at(row, "wordHighlight");
  o["wordHighlight"] = wh == "color" || wh == "pop" ? wh.get<std::string>() : std::string("off");
  o["wordHighlightColor"] = hexColor(at(row, "wordHighlightColor"), "#ffd60a");
  o["ticker"] = readTicker(at(row, "ticker"));
  o["lowerThirds"] = readLowerThirds(at(row, "lowerThirds"));
  o["blurBg"] = at(row, "blurBg").is_boolean() && at(row, "blurBg").get<bool>();
  o["blurRadius"] = at(row, "blurRadius").is_number() && std::isfinite(at(row, "blurRadius").get<double>())
      ? num(std::round(std::clamp(at(row, "blurRadius").get<double>(), 0.0, 1.0) * 1000) / 1000) : Json(kBlurRadiusDefault);
  const Json& tr = at(row, "transition");
  o["transition"] = tr == "crossfade" || tr == "dipToBlack" ? tr.get<std::string>() : std::string("none");
  o["transitionMs"] = at(row, "transitionMs").is_number() && std::isfinite(at(row, "transitionMs").get<double>())
      ? num(std::round(std::clamp(at(row, "transitionMs").get<double>(), kTransitionMsMin, kTransitionMsMax))) : Json(kTransitionMsDefault);
  o["freezeFrames"] = readFreezeFrames(at(row, "freezeFrames"));
  o["autoDuck"] = at(row, "autoDuck").is_boolean() && at(row, "autoDuck").get<bool>();
  o["duckDb"] = static_cast<int>(kDuckDbDefault);
  if (at(row, "duckDb").is_number()) for (double x : kDuckLevels) if (std::abs(at(row, "duckDb").get<double>() - x) < 1e-9) o["duckDb"] = static_cast<int>(x);
  auto clampNum = [&](const char* k, double lo, double hi) -> std::optional<double> {
    const Json& x = at(row, k);
    if (x.is_number() && std::isfinite(x.get<double>())) return std::clamp(x.get<double>(), lo, hi);
    return std::nullopt;
  };
  auto vov = clampNum("voiceoverVolume", 0, kVoiceoverVolumeMax), ogv = clampNum("originalVolume", 0, 1);
  o["voiceoverVolume"] = vov ? num(std::round(*vov * 100) / 100) : Json(1);
  o["originalVolume"] = ogv ? num(std::round(*ogv * 100) / 100) : Json(1);
  Json clips = readVoiceoverClips(at(row, "voiceoverClips"), o["voiceoverVolume"].get<double>());
  auto vop = str("voiceoverPath");
  bool hasVo = vop && notBlank(*vop);
  auto vst = clampNum("voiceoverStartMs", 0, 1e9), vdu = clampNum("voiceoverDurationMs", 0, 1e9);
  if (clips.empty() && hasVo) {
    Json one;
    one["id"] = "vo_legacy";
    one["path"] = *text(Json(*vop), kMaxMediaPath);
    one["startMs"] = vst ? static_cast<int64_t>(std::round(*vst)) : 0;
    one["durationMs"] = vdu ? static_cast<int64_t>(std::round(*vdu)) : 0;
    one["inMs"] = 0;
    one["outMs"] = one["durationMs"];
    one["volume"] = o["voiceoverVolume"];
    clips = readVoiceoverClips(Json::array({one}), o["voiceoverVolume"].get<double>());
  }
  o["voiceoverClips"] = clips;
  if (!clips.empty()) {
    o["voiceoverPath"] = clips[0]["path"];
    o["voiceoverStartMs"] = clips[0]["startMs"];
    o["voiceoverDurationMs"] = clips[0]["outMs"].get<int64_t>() - clips[0]["inMs"].get<int64_t>();
  } else {
    o["voiceoverPath"] = nullptr;
    o["voiceoverStartMs"] = 0;
    o["voiceoverDurationMs"] = 0;
  }
  o["audioCleanup"] = at(row, "audioCleanup").is_boolean() && at(row, "audioCleanup").get<bool>();
  return o;
}

// v2.4.0: freeform crop of the photo / video canvas. Identity crops are omitted so old files round-trip.
Json readCanvasCrop(const Json& canvas) {
  const Json& row = at(canvas, "crop");
  if (!row.is_object()) return Json();
  auto unitOr = [&](const char* k, double def) {
    const Json& v = at(row, k);
    if (v.is_number() && std::isfinite(v.get<double>())) return std::clamp(v.get<double>(), 0.0, 1.0);
    return def;
  };
  double l = unitOr("left", 0), t = unitOr("top", 0), r = unitOr("right", 1), b = unitOr("bottom", 1);
  constexpr double kMin = 0.08;
  if (r < l) std::swap(l, r);
  if (b < t) std::swap(t, b);
  if (r - l < kMin) {
    const double mid = (l + r) / 2;
    l = std::clamp(mid - kMin / 2, 0.0, 1.0 - kMin);
    r = l + kMin;
  }
  if (b - t < kMin) {
    const double mid = (t + b) / 2;
    t = std::clamp(mid - kMin / 2, 0.0, 1.0 - kMin);
    b = t + kMin;
  }
  if (l <= 1e-6 && t <= 1e-6 && r >= 1.0 - 1e-6 && b >= 1.0 - 1e-6) return Json();
  auto q = [](double v) { return num(std::round(v * 10000) / 10000); };
  return Json{{"left", q(l)}, {"top", q(t)}, {"right", q(r)}, {"bottom", q(b)}};
}

Json readVoiceoverClips(const Json& value, double fallbackVolume) {
  Json out = Json::array();
  if (!value.is_array()) return out;
  std::vector<Json> clips;
  for (auto& c : value) {
    if (clips.size() >= kMaxVoiceoverClips) break;
    if (!c.is_object()) continue;
    auto path = text(at(c, "path"), kMaxMediaPath);
    if (!path || !notBlank(*path)) continue;
    auto durN = numberIn(at(c, "durationMs"), 0, 1e9);
    int64_t duration = durN ? static_cast<int64_t>(std::round(*durN)) : 0;
    auto inN = numberIn(at(c, "inMs"), 0, 1e9), outN = numberIn(at(c, "outMs"), 0, 1e9), stN = numberIn(at(c, "startMs"), 0, 1e9);
    int64_t inn = inN ? static_cast<int64_t>(std::round(*inN)) : 0;
    int64_t outt = outN ? static_cast<int64_t>(std::round(*outN)) : duration;
    inn = std::clamp(inn, int64_t{0}, duration);
    outt = std::clamp(outt, int64_t{0}, duration);
    if (outt - inn < kMinVoiceoverMs) {
      if (duration < kMinVoiceoverMs) continue;
      inn = 0;
      outt = duration;
    }
    double vol = fallbackVolume;
    if (auto vn = numberIn(at(c, "volume"), 0, kVoiceoverVolumeMax)) vol = std::round(*vn * 100) / 100;
    auto id = text(at(c, "id"), 40);
    clips.push_back(Json{{"id", id && notBlank(*id) ? *id : "vo" + std::to_string(clips.size() + 1)},
                         {"path", *path},
                         {"startMs", stN ? static_cast<int64_t>(std::round(*stN)) : 0},
                         {"durationMs", duration},
                         {"inMs", inn},
                         {"outMs", outt},
                         {"volume", num(vol)}});
  }
  std::stable_sort(clips.begin(), clips.end(), [](const Json& a, const Json& b) { return a["startMs"].get<int64_t>() < b["startMs"].get<int64_t>(); });
  for (auto& c : clips) out.push_back(c);
  return out;
}

// ---------- Wave 2 Phase C ----------
const char* const kGradePresets[5] = {"none", "crisp", "cinematic", "bw", "warm"};
const char* const kMotionStyles[6] = {"zoomInOut", "zoomIn", "zoomOut", "panLeft", "panRight", "still"};

Json defaultGrade() { return gradePreset("none"); }

Json gradePreset(const std::string& p) {
  struct G { const char* id; double b, c, s, w, v; };
  static const G gs[] = {{"none", 0, 1, 1, 0, 0}, {"crisp", 0.03, 1.15, 1.12, 0, 0}, {"cinematic", -0.03, 1.12, 0.85, 0.08, 0.35},
                         {"bw", 0, 1.1, 0, 0, 0.2}, {"warm", 0.02, 1.03, 1.08, 0.18, 0}};
  const G* g = &gs[0];
  for (auto& x : gs) if (p == x.id) g = &x;
  return Json{{"preset", g->id}, {"brightness", num(g->b)}, {"contrast", num(g->c)}, {"saturation", num(g->s)}, {"warmth", num(g->w)}, {"vignette", num(g->v)}};
}

Json readGrade(const Json& row) {
  std::string preset = "none";
  if (at(row, "preset").is_string()) for (auto p : kGradePresets) if (at(row, "preset") == p) preset = p;
  Json o = gradePreset(preset);
  auto rd = [&](const char* k, double lo, double hi) {
    const Json& v = at(row, k);
    if (v.is_number() && std::isfinite(v.get<double>())) o[k] = num(std::round(std::clamp(v.get<double>(), lo, hi) * 1000) / 1000);
  };
  rd("brightness", -kGradeBrightnessMax, kGradeBrightnessMax);
  rd("contrast", kGradeContrastMin, kGradeContrastMax);
  rd("saturation", 0, kGradeSaturationMax);
  rd("warmth", -kGradeWarmthMax, kGradeWarmthMax);
  rd("vignette", 0, 1);
  return o;
}

Grade gradeOf(const Json& doc) {
  Grade g;
  if (!doc.is_object() || !doc.contains("grade") || !doc["grade"].is_object()) return g;
  Json o = readGrade(doc["grade"]);
  g.brightness = o["brightness"].get<double>(); g.contrast = o["contrast"].get<double>(); g.saturation = o["saturation"].get<double>();
  g.warmth = o["warmth"].get<double>(); g.vignette = o["vignette"].get<double>();
  return g;
}

bool gradeIsIdentity(const Grade& g) {
  return std::abs(g.brightness) < 1e-6 && std::abs(g.contrast - 1) < 1e-6 && std::abs(g.saturation - 1) < 1e-6 && std::abs(g.warmth) < 1e-6 && g.vignette < 1e-6;
}

void gradePixel(const Grade& g, float u, float v, float& r, float& gc, float& b) {
  // brightness -> contrast (around mid grey) -> saturation (Rec.709 luma) -> warmth (R up, B down); one clamp at the end
  // so the chain equals a single 4x5 colour matrix (what the Flutter preview uses).
  float c = static_cast<float>(g.contrast), br = static_cast<float>(g.brightness);
  float x[3] = {r, gc, b};
  for (auto& ch : x) ch = (ch + br - 0.5f) * c + 0.5f;
  float l = 0.2126f * x[0] + 0.7152f * x[1] + 0.0722f * x[2];
  float s = static_cast<float>(g.saturation);
  for (auto& ch : x) ch = l + (ch - l) * s;
  float w = static_cast<float>(g.warmth * kGradeWarmthShift);
  x[0] += w; x[2] -= w;
  float f = 1;
  if (g.vignette > 0) {
    float dx = u * 2 - 1, dy = v * 2 - 1;
    float d = std::sqrt(dx * dx + dy * dy) / 1.41421356f;
    float t = std::clamp((d - static_cast<float>(kVignetteInner)) / static_cast<float>(kVignetteOuter - kVignetteInner), 0.0f, 1.0f);
    f = 1 - static_cast<float>(g.vignette * kVignetteStrength) * t * t * (3 - 2 * t);
  }
  r = std::clamp(x[0], 0.0f, 1.0f) * f; gc = std::clamp(x[1], 0.0f, 1.0f) * f; b = std::clamp(x[2], 0.0f, 1.0f) * f;
}

Json readPrivacyBoxes(const Json& row) {
  Json out = Json::array();
  if (!row.is_array()) return out;
  auto cl = [](const Json& v, double lo, double hi, double fb) { return v.is_number() && std::isfinite(v.get<double>()) ? std::clamp(v.get<double>(), lo, hi) : fb; };
  auto r3 = [](double d) { return num(std::round(d * 1000) / 1000); };
  for (auto& it : row) {
    if (out.size() >= kMaxPrivacyBoxes) break;
    if (!it.is_object()) continue;
    auto id = text(at(it, "id"), 40);
    double w = cl(at(it, "w"), kPrivacyMin, kPrivacyMax, 0.3), h = cl(at(it, "h"), kPrivacyMin, kPrivacyMax, 0.2);
    double x = cl(at(it, "x"), 0, 1, 0.35), y = cl(at(it, "y"), 0, 1, 0.3);
    x = std::min(x, 1 - w); y = std::min(y, 1 - h);
    const Json& st = at(it, "style");
    std::string style = st == "pixelate" ? "pixelate" : st == "solid" ? "solid" : "blur";
    Json o{{"id", id && notBlank(*id) ? *id : "pb" + std::to_string(out.size() + 1)},
           {"style", style},
           {"x", r3(x)}, {"y", r3(y)}, {"w", r3(w)}, {"h", r3(h)},
           {"strength", r3(cl(at(it, "strength"), kPrivacyStrengthMin, kPrivacyStrengthMax, kPrivacyStrengthDefault))}};
    if (style == "solid") o["color"] = hexColorOr(at(it, "color"), "#000000");  // v2.2.2 solid redaction bar
    readTiming(it, o);
    out.push_back(o);
  }
  return out;
}

Json readFreezeFrames(const Json& row) {
  std::vector<Json> out;
  if (row.is_array()) {
    for (auto& f : row) {
      if (out.size() >= kMaxFreezeFrames) break;
      if (!f.is_object()) continue;
      auto at0 = numberIn(at(f, "atMs"), 0, 1e9);
      if (!at0) continue;
      double d = at(f, "durationMs").is_number() && std::isfinite(at(f, "durationMs").get<double>()) ? std::clamp(at(f, "durationMs").get<double>(), kFreezeMsMin, kFreezeMsMax) : kFreezeMsDefault;
      auto id = text(at(f, "id"), 40);
      auto callout = at(f, "callout").is_string() ? text(at(f, "callout"), kMaxCallout) : std::optional<std::string>(std::string());
      out.push_back(Json{{"id", id && notBlank(*id) ? *id : "fz" + std::to_string(out.size() + 1)}, {"atMs", static_cast<int64_t>(std::round(*at0))},
                         {"durationMs", static_cast<int64_t>(std::round(d))}, {"callout", callout ? *callout : std::string()}});
    }
  }
  std::stable_sort(out.begin(), out.end(), [](const Json& a, const Json& b) { return a["atMs"].get<int64_t>() < b["atMs"].get<int64_t>(); });
  Json a = Json::array();
  for (auto& f : out) a.push_back(f);
  return a;
}

// ---------- Wave 2 Phase D ----------
const char* const kWaveformStyles[3] = {"bars", "mirror", "pill"};
const double kDuckLevels[3] = {-6, -12, -18};
Json defaultWaveform() { return Json{{"enabled", false}, {"style", "bars"}, {"color", "#ffffff"}, {"yPos", kWaveformYDefault}, {"height", kWaveformHDefault}}; }
Json readWaveform(const Json& row) {
  Json o = defaultWaveform();
  if (!row.is_object()) return o;
  o["enabled"] = at(row, "enabled").is_boolean() && at(row, "enabled").get<bool>();
  for (auto s : kWaveformStyles) if (at(row, "style") == s) o["style"] = s;
  o["color"] = hexColor(at(row, "color"), "#ffffff");
  auto cl = [&](const char* k, double lo, double hi, double fb) {
    const Json& v = at(row, k);
    return v.is_number() && std::isfinite(v.get<double>()) ? num(std::round(std::clamp(v.get<double>(), lo, hi) * 1000) / 1000) : Json(fb);
  };
  o["yPos"] = cl("yPos", kWaveformYMin, kWaveformYMax, kWaveformYDefault);
  o["height"] = cl("height", kWaveformHMin, kWaveformHMax, kWaveformHDefault);
  return o;
}

// ---------- v2.1 source credit ----------
const char* const kCreditPrefixes[4] = {"Source", "Credit", "Via", "From"};
Json defaultCredit() { return Json{{"text", ""}, {"url", ""}, {"show", true}, {"prefix", "Source"}}; }
Json readCredit(const Json& row) {
  Json o = defaultCredit();
  if (!row.is_object()) return o;
  if (auto t = text(at(row, "text"), kMaxCreditText)) {
    std::string s = *t;
    for (auto& ch : s) if (ch == '\n' || ch == '\r' || ch == '\t') ch = ' ';
    o["text"] = s;
  }
  if (auto u = text(at(row, "url"), kMaxCreditUrl)) {
    std::string lower = *u;
    for (auto& ch : lower) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (lower.rfind("http://", 0) == 0 || lower.rfind("https://", 0) == 0) o["url"] = *u;
  }
  if (at(row, "show").is_boolean()) o["show"] = at(row, "show").get<bool>();
  for (auto p : kCreditPrefixes) if (at(row, "prefix") == p) o["prefix"] = p;
  return o;
}
std::string creditLine(const Json& doc) {
  if (!doc.is_object() || !doc.contains("credit") || !doc["credit"].is_object()) return "";
  const Json& c = doc["credit"];
  if (c.contains("show") && c["show"] == false) return "";
  std::string t = c.contains("text") && c["text"].is_string() ? c["text"].get<std::string>() : "";
  size_t a = t.find_first_not_of(" \t\r\n"), e = t.find_last_not_of(" \t\r\n");
  return a == std::string::npos ? "" : t.substr(a, e - a + 1);
}

Json defaultMotion() { return Json{{"style", "zoomInOut"}, {"durationSec", 8}}; }

Json readMotion(const Json& row) {
  Json o = defaultMotion();
  if (!row.is_object()) return o;
  for (auto s : kMotionStyles) if (at(row, "style") == s) o["style"] = s;
  const Json& d = at(row, "durationSec");
  if (d.is_number()) for (int s = 3; s <= 120; ++s) if (std::abs(d.get<double>() - s) < 1e-9) o["durationSec"] = s;  // v2.1.4: any whole 3..120 s
  return o;
}

int privacyBlurRadiusPx(double strength, int w, int h) { return std::max(2, static_cast<int>(std::lround(std::clamp(strength, kPrivacyStrengthMin, kPrivacyStrengthMax) * 0.04 * std::min(w, h)))); }
int privacyCellPx(double strength, int w, int h) { return std::max(4, static_cast<int>(std::lround(std::clamp(strength, kPrivacyStrengthMin, kPrivacyStrengthMax) * 0.06 * std::min(w, h)))); }

Json defaultCardSettings() {
  Json c;
  c["quoteAssetId"] = nullptr; c["quoteAspect"] = nullptr; c["quoteScale"] = 1;
  c["tagPillEnabled"] = false; c["tagPillText"] = ""; c["tagPillColor"] = "#e5484d";
  c["highlightColor"] = "#facc15"; c["highlightStyle"] = "marker";
  c["watermarkEnabled"] = false; c["watermarkText"] = ""; c["watermarkCorner"] = "bottom-right"; c["watermarkOpacity"] = kWatermarkOpacityDefault;
  return c;
}

Json readCardSettings(const Json& row) {
  Json o = defaultCardSettings();
  if (!row.is_object()) return o;
  auto quote = at(row, "quoteAssetId").is_string() ? std::optional<std::string>(at(row, "quoteAssetId").get<std::string>()) : std::nullopt;
  auto aspect = at(row, "quoteAspect").is_number() ? numberIn(at(row, "quoteAspect"), kQuoteAspectMin, kQuoteAspectMax) : std::nullopt;
  bool hasQuote = quote && notBlank(*quote) && aspect;
  o["quoteAssetId"] = hasQuote ? Json(*text(Json(*quote), 80)) : Json(nullptr);
  o["quoteAspect"] = hasQuote ? num(*aspect) : Json(nullptr);
  o["quoteScale"] = at(row, "quoteScale").is_number() && at(row, "quoteScale").get<double>() >= kQuoteScaleMin && at(row, "quoteScale").get<double>() <= kQuoteScaleMax
      ? num(at(row, "quoteScale").get<double>()) : Json(1);
  if (at(row, "quoteFrameOnly").is_boolean()) o["quoteFrameOnly"] = at(row, "quoteFrameOnly").get<bool>();  // v2.2.3: absent = frame only
  o["tagPillEnabled"] = at(row, "tagPillEnabled").is_boolean() && at(row, "tagPillEnabled").get<bool>();
  auto pill = text(at(row, "tagPillText"), 24);
  o["tagPillText"] = pill ? *pill : std::string();
  o["tagPillColor"] = hexColor(at(row, "tagPillColor"), "#e5484d");
  o["highlightColor"] = hexColor(at(row, "highlightColor"), "#facc15");
  o["highlightStyle"] = at(row, "highlightStyle") == "text" ? "text" : "marker";
  o["watermarkEnabled"] = at(row, "watermarkEnabled").is_boolean() && at(row, "watermarkEnabled").get<bool>();
  auto wm = text(at(row, "watermarkText"), 40);
  o["watermarkText"] = wm ? *wm : std::string();
  const Json& corner = at(row, "watermarkCorner");
  o["watermarkCorner"] = corner == "top-left" || corner == "top-right" || corner == "bottom-left" ? corner.get<std::string>() : std::string("bottom-right");
  const Json& op = at(row, "watermarkOpacity");
  o["watermarkOpacity"] = op.is_number() ? num(std::clamp(op.get<double>(), kWatermarkOpacityMin, kWatermarkOpacityMax)) : Json(kWatermarkOpacityDefault);
  if (at(row, "style").is_string() && isCardStyle(at(row, "style").get<std::string>())) o["style"] = at(row, "style");
  return o;
}

Json readOverlays(const Json& row) {
  Json out = Json::array();
  if (!row.is_array()) return out;
  auto clampNum = [](const Json& v, double lo, double hi, double fb) { return v.is_number() && std::isfinite(v.get<double>()) ? std::clamp(v.get<double>(), lo, hi) : fb; };
  for (auto& it : row) {
    if (out.size() >= kMaxOverlays) break;
    if (!it.is_object()) continue;
    auto id = text(at(it, "id"), 80);
    const Json& kind = at(it, "kind");
    if (!id || id->empty() || (kind != "badge" && kind != "image")) continue;
    Json o; o["id"] = *id; o["kind"] = kind;
    if (kind == "image") {
      auto a = text(at(it, "assetId"), 80);
      if (!a || !notBlank(*a)) continue;
      o["assetId"] = *a; o["badgeType"] = nullptr;
    } else {
      const Json& bt = at(it, "badgeType");
      bool ok = false; for (auto b : kBadgeTypes) if (bt == b) ok = true;
      if (!ok) continue;
      o["assetId"] = nullptr; o["badgeType"] = bt;
    }
    auto label = text(at(it, "label"), 32);
    o["label"] = label ? *label : std::string();
    o["x"] = num(clampNum(at(it, "x"), 0, 1, 0.5)); o["y"] = num(clampNum(at(it, "y"), 0, 1, 0.5));
    o["scale"] = num(clampNum(at(it, "scale"), 0.25, 3.0, 1)); o["rotation"] = num(clampNum(at(it, "rotation"), -180, 180, 0));
    o["opacity"] = num(clampNum(at(it, "opacity"), 0.1, 1.0, 1)); o["aspect"] = num(clampNum(at(it, "aspect"), 0.1, 10, 1));
    readTiming(it, o);
    out.push_back(o);
  }
  return out;
}

void readTiming(const Json& in, Json& out) {
  if (!in.is_object()) return;
  auto a = numberIn(at(in, "startMs"), 0, 1e9), b = numberIn(at(in, "endMs"), 0, 1e9);
  if (a) out["startMs"] = static_cast<int64_t>(std::llround(*a));
  if (b && (!a || *b - *a >= 100)) out["endMs"] = static_cast<int64_t>(std::llround(*b));
  if (a && !b && *a <= 0) out.erase("startMs");
}

bool hasTiming(const Json& item) { return item.is_object() && (item.contains("startMs") || item.contains("endMs")); }

bool timingActiveAt(const Json& item, double ms) {
  if (!item.is_object()) return true;
  if (item.contains("startMs") && item["startMs"].is_number() && ms < item["startMs"].get<double>()) return false;
  if (item.contains("endMs") && item["endMs"].is_number() && ms >= item["endMs"].get<double>()) return false;
  return true;
}

Json timeFilteredDoc(const Json& doc, double ms) {
  Json d = doc;
  for (auto key : {"overlays", "privacyBoxes"}) {
    if (!d.contains(key) || !d[key].is_array()) continue;
    Json keep = Json::array();
    for (auto& it : d[key]) if (timingActiveAt(it, ms)) keep.push_back(it);
    d[key] = keep;
  }
  return d;
}

std::string hexColorOr(const Json& v, const std::string& fallback) {
  if (!v.is_string()) return fallback;
  std::string s = v.get<std::string>();
  if (s.size() != 7 || s[0] != '#') return fallback;
  for (size_t i = 1; i < 7; ++i) { if (!std::isxdigit(static_cast<unsigned char>(s[i]))) return fallback; s[i] = static_cast<char>(std::toupper(static_cast<unsigned char>(s[i]))); }
  return s;
}

Json defaultBgTransform() { return Json{{"rotation", 0}, {"flipH", false}, {"flipV", false}}; }

Json readBgTransform(const Json& row) {
  Json o = defaultBgTransform();
  if (!row.is_object()) return o;
  const Json& r = at(row, "rotation");
  if (r.is_number() && std::isfinite(r.get<double>())) {
    int q = static_cast<int>(std::lround(r.get<double>() / 90.0)) % 4;
    if (q < 0) q += 4;
    o["rotation"] = q * 90;
  }
  o["flipH"] = at(row, "flipH").is_boolean() && at(row, "flipH").get<bool>();
  o["flipV"] = at(row, "flipV").is_boolean() && at(row, "flipV").get<bool>();
  return o;
}

BgTransform bgTransformOf(const Json& doc) {
  BgTransform t;
  if (!doc.is_object() || !doc.contains("bgTransform")) return t;
  Json o = readBgTransform(doc["bgTransform"]);
  t.rotation = o["rotation"].get<int>(); t.flipH = o["flipH"].get<bool>(); t.flipV = o["flipV"].get<bool>();
  return t;
}

void bgTransformSource(const BgTransform& t, int w, int h, int dx, int dy, int& sx, int& sy) {
  const bool swap = t.rotation == 90 || t.rotation == 270;
  const int dw = swap ? h : w, dh = swap ? w : h;
  int x = t.flipH ? dw - 1 - dx : dx, y = t.flipV ? dh - 1 - dy : dy;  // undo the screen-axis mirrors first
  switch (t.rotation) {  // then undo the clockwise rotation
    case 90: sx = y; sy = h - 1 - x; break;
    case 180: sx = w - 1 - x; sy = h - 1 - y; break;
    case 270: sx = w - 1 - y; sy = x; break;
    default: sx = x; sy = y; break;
  }
}

Json defaultCompareSettings() {
  Json c; c["enabled"] = false; c["secondAssetId"] = nullptr; c["orientation"] = "sideBySide"; c["splitPos"] = 0.5;
  c["labelA"] = "BEFORE"; c["labelB"] = "AFTER"; c["showLabels"] = true; c["dividerWidth"] = 4;
  return c;
}

Json readCompareSettings(const Json& row) {
  Json o = defaultCompareSettings();
  if (!row.is_object()) return o;
  o["enabled"] = at(row, "enabled").is_boolean() && at(row, "enabled").get<bool>();
  auto a = at(row, "secondAssetId").is_string() ? text(at(row, "secondAssetId"), 80) : std::nullopt;
  o["secondAssetId"] = a && notBlank(*a) ? Json(*a) : Json(nullptr);
  o["orientation"] = at(row, "orientation") == "topBottom" ? "topBottom" : "sideBySide";
  if (at(row, "splitPos").is_number()) o["splitPos"] = num(std::clamp(at(row, "splitPos").get<double>(), 0.2, 0.8));
  if (auto la = text(at(row, "labelA"), 24)) o["labelA"] = *la;
  if (auto lb = text(at(row, "labelB"), 24)) o["labelB"] = *lb;
  o["showLabels"] = at(row, "showLabels") != false;
  if (at(row, "dividerWidth").is_number()) o["dividerWidth"] = num(std::clamp(at(row, "dividerWidth").get<double>(), 0.0, 24.0));
  return o;
}

Json defaultMetaSettings() {
  Json m;
  m["tags"] = Json::array(); m["postCaption"] = "";
  return m;
}

Json readMetaSettings(const Json& row) {
  Json o = defaultMetaSettings();
  if (!row.is_object()) return o;
  if (at(row, "tags").is_array()) {
    for (auto& t : at(row, "tags")) {
      if (!t.is_string()) continue;
      std::string s = t.get<std::string>();
      auto b = s.find_first_not_of(" \t\r\n"), e = s.find_last_not_of(" \t\r\n");
      if (b == std::string::npos) continue;
      s = s.substr(b, e - b + 1);
      auto clipped = text(Json(s), kMaxTagLength);
      if (!clipped || clipped->empty()) continue;
      bool dup = false;
      for (auto& x : o["tags"]) {
        std::string a = x.get<std::string>(), c = *clipped;
        for (auto& ch : a) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        for (auto& ch : c) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        if (a == c) dup = true;
      }
      if (!dup && o["tags"].size() < kMaxTags) o["tags"].push_back(*clipped);
    }
  }
  auto pc = text(at(row, "postCaption"), kMaxPostCaption);
  o["postCaption"] = pc ? *pc : std::string();
  return o;
}

ValidationResult validateDesign(const Json& value) {
  auto fail = [](const char* e) { return ValidationResult{false, Json(), e}; };
  if (!isRecord(value)) return fail("This file is not a design.");
  const Json& sv = at(value, "schemaVersion");
  if (!(sv.is_number() && sv.get<double>() == 1)) {
    if (sv.is_number() && sv.get<double>() > 1) return fail("This file was made with a newer version of Chameleon. It was not opened.");
    return fail("This file is not a Chameleon design.");
  }
  const Json& kindJ = at(value, "kind");
  if (!kindJ.is_string() || !kindFromName(kindJ.get<std::string>())) return fail("The design type is missing.");
  const Json& canvas = at(value, "canvas"); const Json& overlay = at(value, "overlay"); const Json& exp = at(value, "export");
  if (!isRecord(canvas) || !isRecord(overlay) || !isRecord(exp)) return fail("The design is missing its canvas.");
  auto width = numberIn(at(canvas, "width"), 320, 2160);
  auto radius = numberIn(at(overlay, "radius"), 0, 80);
  auto widthPercent = numberIn(at(overlay, "widthPercent"), 40, 100);
  auto topPercent = numberIn(at(overlay, "topPercent"), 0, 70);
  auto pixelRatio = numberIn(at(exp, "pixelRatio"), 1, 3);
  auto background = parseBackground(at(canvas, "background"));
  if (!width || !radius || !widthPercent || !topPercent || !pixelRatio || !background) return fail("Some canvas settings are outside the supported range.");
  const Json& mode = at(canvas, "mode");
  if (mode != "content-height" && mode != "fixed") return fail("The canvas mode is not supported.");
  std::optional<double> height = at(canvas, "height").is_null() ? std::nullopt : numberIn(at(canvas, "height"), 200, 4000);
  if (mode == "fixed" && !height) return fail("The graphic size is missing.");
  if (!at(value, "blocks").is_array()) return fail("The design has no text.");
  Json blocks = Json::array();
  bool hasHeadline = false;
  for (auto& b : at(value, "blocks")) {
    auto pb = parseBlock(b);
    if (!pb) return fail("A text block could not be read.");
    if ((*pb)["role"] == "headline") hasHeadline = true;
    blocks.push_back(*pb);
  }
  if (!hasHeadline) return fail("The headline is missing.");
  Json shadow = nullptr;
  if (!at(overlay, "shadow").is_null()) {
    const Json& sh = at(overlay, "shadow");
    if (!isRecord(sh)) return fail("The shadow settings could not be read.");
    auto blur = numberIn(at(sh, "blur"), 0, 80); auto oy = numberIn(at(sh, "offsetY"), -40, 40); auto c = text(at(sh, "color"), 40);
    if (!blur || !oy || !c || c->empty()) return fail("The shadow settings could not be read.");
    shadow = Json::object(); shadow["color"] = *c; shadow["blur"] = num(*blur); shadow["offsetY"] = num(*oy);
  }
  auto id = text(at(value, "id"), 80), name = text(at(value, "name"), 80), starterId = text(at(value, "starterId"), 80);
  auto createdAt = text(at(value, "createdAt"), 40), updatedAt = text(at(value, "updatedAt"), 40), filename = text(at(exp, "filename"), 80);
  auto nonEmpty = [](const std::optional<std::string>& s) { return s && !s->empty(); };
  if (!nonEmpty(id) || !nonEmpty(name) || !nonEmpty(starterId) || !nonEmpty(createdAt) || !nonEmpty(updatedAt) || !nonEmpty(filename) ||
      (at(exp, "format") != "png" && at(exp, "format") != "mp4"))
    return fail("The design is missing a name or file setting.");
  std::string kind = kindJ.get<std::string>();
  if (kind == "video" && (*background)["type"] != "video") return fail("The video design is missing its frame.");
  Json templateId;
  if (at(value, "templateId").is_null() && has(value, "templateId")) templateId = nullptr;
  else { auto t = text(at(value, "templateId"), 80); if (!t) return fail("The template reference could not be read."); templateId = *t; }
  Json doc;
  doc["schemaVersion"] = 1; doc["id"] = *id; doc["name"] = *name; doc["kind"] = kind; doc["starterId"] = *starterId;
  doc["templateId"] = templateId; doc["createdAt"] = *createdAt; doc["updatedAt"] = *updatedAt;
  doc["showFooter"] = at(value, "showFooter") != false;
  Json c;
  c["mode"] = mode; c["width"] = num(*width); c["height"] = mode == "fixed" ? num(*height) : Json(nullptr);
  c["aspectRatio"] = at(canvas, "aspectRatio").is_null() ? Json(nullptr) : (text(at(canvas, "aspectRatio"), 16) ? Json(*text(at(canvas, "aspectRatio"), 16)) : Json(nullptr));
  c["background"] = *background;
  if (kind != "caption-card") {
    Json crop = readCanvasCrop(canvas);
    if (!crop.is_null() && crop.is_object()) c["crop"] = crop;
  }
  doc["canvas"] = c;
  Json o;
  o["widthPercent"] = num(*widthPercent); o["topPercent"] = num(*topPercent);
  if (auto v = numberIn(at(overlay, "centerX"), 0, 1)) o["centerX"] = num(*v);
  if (auto v = numberIn(at(overlay, "centerY"), 0, 1)) o["centerY"] = num(*v);
  if (auto v = scaleIn(at(overlay, "captionScale"), kCaptionScaleMin, kCaptionScaleMax)) o["captionScale"] = num(*v);
  if (auto v = scaleIn(at(overlay, "publisherScale"), kTextScaleMin, kTextScaleMax)) o["publisherScale"] = num(*v);
  if (auto v = scaleIn(at(overlay, "headlineScale"), kTextScaleMin, kTextScaleMax)) o["headlineScale"] = num(*v);
  if (auto v = scaleIn(at(overlay, "footerScale"), kTextScaleMin, kTextScaleMax)) o["footerScale"] = num(*v);
  o["radius"] = num(*radius); o["shadow"] = shadow;
  Json motion = readCaptionMotionOverlay(overlay);
  for (auto it = motion.begin(); it != motion.end(); ++it) o[it.key()] = it.value();
  doc["overlay"] = o;
  Json e; e["format"] = at(exp, "format") == "mp4" ? "mp4" : "png"; e["pixelRatio"] = num(*pixelRatio); e["filename"] = *filename;
  doc["export"] = e;
  doc["blocks"] = blocks;
  if (kind == "video") doc["video"] = readVideoSettings(at(value, "video"), localDate());
  if (has(value, "card") && !at(value, "card").is_null()) doc["card"] = readCardSettings(at(value, "card"));
  if (has(value, "meta") && !at(value, "meta").is_null()) doc["meta"] = readMetaSettings(at(value, "meta"));
  if (has(value, "overlays") && at(value, "overlays").is_array()) doc["overlays"] = readOverlays(at(value, "overlays"));
  if (kind == "photo-graphic" && has(value, "compare") && at(value, "compare").is_object()) doc["compare"] = readCompareSettings(at(value, "compare"));
  if (kind != "caption-card" && has(value, "grade") && at(value, "grade").is_object()) doc["grade"] = readGrade(at(value, "grade"));
  if (kind != "caption-card" && has(value, "privacyBoxes") && at(value, "privacyBoxes").is_array()) doc["privacyBoxes"] = readPrivacyBoxes(at(value, "privacyBoxes"));
  if (kind != "video" && has(value, "motion") && at(value, "motion").is_object()) doc["motion"] = readMotion(at(value, "motion"));
  if (kind != "caption-card" && has(value, "waveform") && at(value, "waveform").is_object()) doc["waveform"] = readWaveform(at(value, "waveform"));
  if (has(value, "credit") && at(value, "credit").is_object()) doc["credit"] = readCredit(at(value, "credit"));
  if (kind != "caption-card" && has(value, "bgTransform") && at(value, "bgTransform").is_object()) doc["bgTransform"] = readBgTransform(at(value, "bgTransform"));
  return {true, doc, ""};
}

// ---------- starters (catalog/starters.ts) ----------
namespace {
Json block(const char* id, const char* role, const std::string& txt, const char* align, const char* color, const char* fill,
           const char* family, int weight, Json size, double mn, double tracking, double leading, int maxLines) {
  Json f; f["family"] = family; f["weight"] = weight; f["size"] = size; f["min"] = num(mn); f["trackingEm"] = num(tracking); f["leading"] = num(leading); f["maxLines"] = maxLines;
  Json b; b["id"] = id; b["role"] = role; b["text"] = txt; b["align"] = align; b["color"] = color; b["fill"] = fill; b["font"] = f;
  return b;
}
const char* BRAND = "CHAMELEON NEWS";
const char* FOOTER = "Read the full story on Chameleon News";
const char* BLUE = "#0750ad";
constexpr double PUB_T = 0.022, PUB_L = 1.04, HEAD_T = -0.012, HEAD_L = 1.16, FOOT_T = 0.04, FOOT_L = 1.22;
}  // namespace

Json createDocument(Kind kind, const std::string& today) {
  std::string stamp = nowIso();
  Json d;
  d["schemaVersion"] = 1; d["id"] = createId("prj");
  d["name"] = kind == Kind::Video ? "Untitled video" : kind == Kind::PhotoGraphic ? "Untitled graphic" : "Untitled caption";
  d["kind"] = kindName(kind); d["starterId"] = kindName(kind);
  d["templateId"] = kind == Kind::CaptionCard ? "chameleon-news" : kindName(kind);
  d["createdAt"] = stamp; d["updatedAt"] = stamp; d["showFooter"] = true;
  Json canvas, overlay, exp, blocks = Json::array();
  if (kind == Kind::CaptionCard) {
    canvas["mode"] = "content-height"; canvas["width"] = 1000; canvas["height"] = nullptr; canvas["aspectRatio"] = nullptr;
    canvas["background"] = Json{{"type", "transparent"}};
    overlay["widthPercent"] = 100; overlay["topPercent"] = 0; overlay["radius"] = 16; overlay["shadow"] = nullptr;
    exp["format"] = "png"; exp["pixelRatio"] = 2; exp["filename"] = "chameleon-caption.png";
    blocks.push_back(block("mast", "masthead", BRAND, "center", "#ffffff", BLUE, "oxygen", 700, 60, 18, PUB_T, PUB_L, 2));
    blocks.push_back(block("head", "headline", "", "left", "#161310", "#ffffff", "oxygen", 700, 48, 24, HEAD_T, HEAD_L, 8));
    blocks.push_back(block("foot", "footer", FOOTER, "center", "#ffffff", BLUE, "oxygen", 700, "auto", 15, FOOT_T, FOOT_L, 2));
  } else {
    canvas["mode"] = "fixed"; canvas["width"] = 1080; canvas["height"] = heightForAspect("9/16"); canvas["aspectRatio"] = "9/16";
    Json bg; bool video = kind == Kind::Video;
    if (video) { bg["type"] = "video"; bg["fit"] = "cover"; bg["focus"] = Json{{"x", 0.5}, {"y", 0.5}}; bg["fallback"] = "#101216"; }
    else { bg["type"] = "image"; bg["assetId"] = nullptr; bg["fit"] = "cover"; bg["focus"] = Json{{"x", 0.5}, {"y", 0.5}}; bg["fallback"] = "#242424"; bg["scrim"] = true; }
    canvas["background"] = bg;
    overlay["widthPercent"] = video ? 86 : 82; overlay["topPercent"] = video ? 62 : 5; overlay["radius"] = video ? 18 : 20;
    if (video) overlay["shadow"] = nullptr;
    else { Json sh; sh["color"] = "rgba(0,0,0,0.28)"; sh["blur"] = 24; sh["offsetY"] = 8; overlay["shadow"] = sh; }
    exp["format"] = video ? "mp4" : "png"; exp["pixelRatio"] = 1; exp["filename"] = video ? "chameleon-video.mp4" : "chameleon-news-caption.png";
    blocks.push_back(block("mast", "masthead", BRAND, "center", "#ffffff", BLUE, "oxygen", 700, 84, 22, PUB_T, PUB_L, 2));
    blocks.push_back(block("head", "headline", "", "left", "#161310", "#ffffff", "oxygen", 700, 68, 32, HEAD_T, HEAD_L, video ? 6 : 8));
    blocks.push_back(block("foot", "footer", FOOTER, "center", "#ffffff", BLUE, "oxygen", 700, "auto", 15, FOOT_T, FOOT_L, 2));
    blocks.push_back(block("tag", "tagline", video ? "" : "NEWS-STYLE GRAPHIC \xE2\x80\xA2 Verify claims before sharing", "center",
                           "rgba(255,255,255,0.9)", "transparent", "oxygen", 400, "auto", 14, 0, 1.2, 2));
  }
  d["canvas"] = canvas; d["overlay"] = overlay; d["export"] = exp;
  if (kind == Kind::Video) d["video"] = defaultVideoSettings(today);
  d["blocks"] = blocks;
  return d;
}

ParsedFile parseDesignFile(const std::string& textIn) {
  Json raw = Json::parse(textIn, nullptr, false);
  if (raw.is_discarded()) return {false, Json(), "That file is not valid JSON."};
  if (raw.is_object() && raw.contains("document") && raw["document"].is_object()) {
    auto v = validateDesign(raw["document"]);
    return {v.ok, v.doc, v.error};
  }
  if (raw.is_object() && raw.contains("schemaVersion") && raw["schemaVersion"].is_number() && raw["schemaVersion"].get<double>() > 1)
    return {false, Json(), "This file was made with a newer version of Chameleon. It was not opened."};
  auto v = validateDesign(raw);
  return {v.ok, v.doc, v.error};
}

Json designFile(const Json& doc) { Json f; f["schemaVersion"] = 1; f["document"] = doc; return f; }

std::string resolvedDate(const Json& video, const std::string& today) {
  if (video.is_object() && video.value("autoDate", true) == false) return video.value("date", today);
  return today;
}

Trim clampTrim(double start, double end, double duration) {
  double length = std::isfinite(duration) ? std::max(0.0, duration) : 0;
  double from = std::max(0.0, std::min(start, length));
  double to = end > 0 ? std::min(end, length > 0 ? length : end) : length;
  if (to < from) to = from;
  bool limited = to - from > kMaxExportSeconds;
  if (limited) to = from + kMaxExportSeconds;
  return {from, to, limited};
}
}  // namespace cc
