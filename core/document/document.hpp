#pragma once
#include <string>
#include <vector>
#include "common/util.hpp"

namespace cc {
enum class Kind { CaptionCard = 0, PhotoGraphic = 1, Video = 2 };
const char* kindName(Kind k);
std::optional<Kind> kindFromName(const std::string& s);

struct FontChoice { const char* id; const char* name; const char* group; };
// Accurate labels: "sans" is the system UI face (Segoe UI / Roboto / SF), "figtree" is Figtree.
const std::vector<FontChoice>& fontCatalog();
bool isFontToken(const std::string& id);
// "custom:<slug>" (slug: a-z 0-9 '-', 1-48 chars) for a user-imported TrueType/OpenType font.
bool isCustomFontToken(const std::string& id);

constexpr double kCaptionScaleMin = 0.45, kCaptionScaleMax = 1.25, kTextScaleMin = 0.5, kTextScaleMax = 1.3;
constexpr double kMaxExportSeconds = 180.0;
constexpr double kQuoteScaleMin = 0.6, kQuoteScaleMax = 1.0, kQuoteAspectMin = 0.2, kQuoteAspectMax = 8.0;
extern const char* const kSocials[6];

// The validated, normalized DesignDocument v1 is held as ordered JSON whose key order
// matches the web app's .chameleon.json output byte-for-byte after serialization.
struct ValidationResult { bool ok; Json doc; std::string error; };
ValidationResult validateDesign(const Json& value);
Json readVideoSettings(const Json& value, const std::string& today);
Json defaultVideoSettings(const std::string& today);
// Phase 3 video settings (all optional, defaults keep the fast AAC passthrough export):
// cardAnimation none|fadeIn|slideUp, playbackSpeed (snapped to kPlaybackSpeeds), clipVolume 0..2 (>1 = voice boost
// with a soft limiter), audioFadeIn/OutSec, background track (path, name, volume, loops), ordered clip segments
// [{path,startMs,endMs}] (empty = single clip + trimStart/trimEnd) and timed subtitles [{startMs,endMs,text}]
// in edit-timeline milliseconds (sorted).
constexpr double kPlaybackSpeeds[6] = {0.5, 0.75, 1.0, 1.25, 1.5, 2.0};
constexpr double kClipVolumeMax = 2.0, kAudioFadeMax = 5.0, kBgAudioVolumeDefault = 0.25;
constexpr double kSubtitleSizeMin = 0.6, kSubtitleSizeMax = 1.8, kSubtitleYMin = 0.05, kSubtitleYMax = 0.95, kSubtitleYDefault = 0.82;
constexpr double kMinSegmentMs = 100;
constexpr size_t kMaxSegments = 24, kMaxSubtitleCues = 600, kMaxSubtitleText = 240, kMaxMediaPath = 1024;
// Wave 2 Phase B: wordHighlight off|color|pop + wordHighlightColor; subtitle cues may carry
// words [{text,startMs,endMs}]; ticker {enabled, items[], speed slow|normal|fast, bgColor, textColor, label};
// lowerThirds [{id,name,role,startMs,endMs,accentColor,position left|right}] (sorted by start).
constexpr size_t kMaxSubtitleWords = 64, kMaxTickerItems = 20, kMaxTickerItemText = 160, kMaxLowerThirds = 40;
Json defaultTicker();
Json readTicker(const Json& value);
Json readLowerThirds(const Json& value);
double snapPlaybackSpeed(const Json& v);
Json readSegments(const Json& value);
Json readSubtitles(const Json& value);
// Optional per-design caption-card extras (any kind): quote screenshot for photo / text cards
// (video posts keep theirs in "video"), editorial tag pill and ==keyword== highlight style.
// Only written when the design carries a "card" object, so older files serialize unchanged.
Json defaultCardSettings();
Json readCardSettings(const Json& value);
// Phase 2 corner watermark (lives in the optional "card" object, off by default).
constexpr double kWatermarkOpacityMin = 0.15, kWatermarkOpacityMax = 0.8, kWatermarkOpacityDefault = 0.35;
constexpr size_t kMaxTags = 12, kMaxTagLength = 24, kMaxPostCaption = 2200;
// Optional per-project metadata (folders / tags and the companion social post text + hashtags).
// Only written when the design carries a "meta" object, so older files serialize unchanged.
Json defaultMetaSettings();
Json readMetaSettings(const Json& value);

// Wave 2 Phase A: card styles, sticker/badge overlays, before/after compare (all optional, backwards-compatible).
extern const char* const kCardStyles[6];
extern const char* const kBadgeTypes[6];
bool isCardStyle(const std::string& s);
constexpr size_t kMaxOverlays = 24;
Json readOverlays(const Json& value);
Json defaultCompareSettings();
Json readCompareSettings(const Json& value);

Json createDocument(Kind kind, const std::string& today);
int heightForAspect(const std::string& aspect, double width = 1080);

struct ParsedFile { bool ok; Json doc; std::string error; };
ParsedFile parseDesignFile(const std::string& text);
Json designFile(const Json& doc);

std::string resolvedDate(const Json& video, const std::string& today);
struct Trim { double start, end; bool limited; };
Trim clampTrim(double start, double end, double duration);
}  // namespace cc
