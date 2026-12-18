#pragma once
#include <string>
#include <vector>
#include "common/util.hpp"

namespace cc {
enum class Kind { CaptionCard = 0, PhotoGraphic = 1, Video = 2 };
const char* kindName(Kind k);
std::optional<Kind> kindFromName(const std::string& s);

struct FontChoice { const char* id; const char* name; const char* group; };
// Accurate labels: "sans" is the system UI face (Segoe UI / Roboto / SF), "oxygen" is Oxygen (default for new designs), "figtree" is Figtree.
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
// v2.2.2 Wave 3C: optional timing window {startMs, endMs} (edit-timeline ms) on stickers and privacy boxes; absent = whole video.
void readTiming(const Json& in, Json& out);
bool timingActiveAt(const Json& item, double ms);
bool hasTiming(const Json& item);
// Copy of doc with the stickers / privacy boxes that are not visible at ms removed (live preview at the playhead).
Json timeFilteredDoc(const Json& doc, double ms);
// "#RRGGBB" (upper-cased) or fallback.
std::string hexColorOr(const Json& v, const std::string& fallback);
Json defaultCompareSettings();
Json readCompareSettings(const Json& value);

// Wave 2 Phase C (all optional, backwards-compatible; older files serialize unchanged):
// - top-level "grade" {preset none|crisp|cinematic|bw|warm, brightness -0.5..0.5, contrast 0.5..1.5, saturation 0..2,
//   warmth -0.5..0.5, vignette 0..1} for photo + video posts. The sliders are authoritative (a preset chip sets them).
// - top-level "privacyBoxes" [{id, style blur|pixelate, x, y (top-left, 0..1), w, h (0.05..0.9), strength 0.2..1}],
//   always kept inside the frame, drawn on the media under the caption card.
// - top-level "motion" {style zoomInOut|zoomIn|zoomOut|panLeft|panRight|still, durationSec whole 3..120, default zoomInOut / 8} (photo or card -> MP4 Ken Burns; v2.1.4).
// - video: blurBg + blurRadius 0..1 (blurred cover-fill behind a contained clip), transition none|crossfade|dipToBlack,
//   transitionMs 200..800, freezeFrames [{id, atMs, durationMs 1000..5000, callout}] (sorted by atMs).
extern const char* const kGradePresets[5];
extern const char* const kMotionStyles[6];
struct Grade { double brightness = 0, contrast = 1, saturation = 1, warmth = 0, vignette = 0; };
constexpr double kGradeBrightnessMax = 0.5, kGradeContrastMin = 0.5, kGradeContrastMax = 1.5, kGradeSaturationMax = 2.0,
                 kGradeWarmthMax = 0.5, kGradeWarmthShift = 0.2, kVignetteStrength = 0.85, kVignetteInner = 0.35, kVignetteOuter = 1.0;
Json defaultGrade();
Json gradePreset(const std::string& preset);  // the full grade object a preset chip writes (unknown id -> none)
Json readGrade(const Json& value);
Grade gradeOf(const Json& doc);  // doc["grade"], identity when absent
bool gradeIsIdentity(const Grade& g);
// Applies the grade to one straight-alpha RGB triple (0..1) at normalized frame position (u, v); shared math with
// the Flutter colour matrix and the VideoExporter.kt fragment shader.
void gradePixel(const Grade& g, float u, float v, float& r, float& gch, float& b);
constexpr size_t kMaxPrivacyBoxes = 8, kMaxFreezeFrames = 20, kMaxCallout = 40;
constexpr double kPrivacyMin = 0.05, kPrivacyMax = 0.9, kPrivacyStrengthMin = 0.2, kPrivacyStrengthMax = 1.0, kPrivacyStrengthDefault = 0.7;
constexpr double kTransitionMsMin = 200, kTransitionMsMax = 800, kTransitionMsDefault = 400;
constexpr double kFreezeMsMin = 1000, kFreezeMsMax = 5000, kFreezeMsDefault = 2500, kBlurRadiusDefault = 0.5;
Json readPrivacyBoxes(const Json& value);
Json readFreezeFrames(const Json& value);
Json defaultMotion();
Json readMotion(const Json& value);
// Pixel sizes (frame of w x h) shared with the preview + shader: blur radius / mosaic cell for a strength.
int privacyBlurRadiusPx(double strength, int w, int h);
int privacyCellPx(double strength, int w, int h);

// Wave 2 Phase D (optional, backwards-compatible):
// - video: autoDuck bool, duckDb -6|-12|-18 (Low/Medium/Strong), voiceoverPath|null, voiceoverStartMs (edit timeline),
//   voiceoverDurationMs, voiceoverVolume 0..2, originalVolume 0..1 (clip gain while the voiceover plays), audioCleanup bool.
//   voiceoverClips [{id, path, startMs, durationMs, inMs, outMs, volume}] (v2.3.1; empty = fall back to the single-clip keys).
// - top-level "waveform" {enabled, style bars|mirror|pill, color, yPos 0.1..0.9, height 0.04..0.16} (video + photo reels).
extern const char* const kWaveformStyles[3];
extern const double kDuckLevels[3];
constexpr double kDuckDbDefault = -12, kVoiceoverVolumeMax = 2.0;
constexpr size_t kMaxVoiceoverClips = 16;
constexpr int64_t kMinVoiceoverMs = 120;
Json readVoiceoverClips(const Json& value, double fallbackVolume);
constexpr double kWaveformYMin = 0.1, kWaveformYMax = 0.9, kWaveformYDefault = 0.78, kWaveformHMin = 0.04, kWaveformHMax = 0.16, kWaveformHDefault = 0.08;
Json defaultWaveform();
Json readWaveform(const Json& value);

// v2.1 Universal Blog & Post import: optional top-level "credit" {text, url, show, prefix} (any kind).
// text: the formatted credit line ("Source: Daily Monitor", <=160 code points, single line); url: the original post
// (http/https only, else ""); show: draw it on the card (default true); prefix: Source|Credit|Via|From (the user's chip).
// Only written when the design carries a "credit" object, so older files serialize unchanged.
constexpr size_t kMaxCreditText = 160, kMaxCreditUrl = 2048;
extern const char* const kCreditPrefixes[4];
Json defaultCredit();
Json readCredit(const Json& value);
// The credit line drawn on the card ("" when there is none, it is blank or show == false).
std::string creditLine(const Json& doc);

// v2.2.1 Wave 3B: optional top-level "bgTransform" {rotation 0|90|180|270 (clockwise), flipH, flipV} for the main
// background photo / video clip (photo + video posts). Applied as: rotate clockwise, then mirror in screen axes.
// Only written when the design carries a "bgTransform" object, so older files serialize unchanged.
struct BgTransform { int rotation = 0; bool flipH = false, flipV = false; };
Json defaultBgTransform();
Json readBgTransform(const Json& value);
BgTransform bgTransformOf(const Json& doc);  // identity when absent
inline bool bgTransformIsIdentity(const BgTransform& t) { return t.rotation == 0 && !t.flipH && !t.flipV; }
// Maps a destination pixel (dx, dy) of the transformed image (size dw x dh) back to its source pixel in a w x h image.
void bgTransformSource(const BgTransform& t, int w, int h, int dx, int dy, int& sx, int& sy);

Json createDocument(Kind kind, const std::string& today);
int heightForAspect(const std::string& aspect, double width = 1080);

struct ParsedFile { bool ok; Json doc; std::string error; };
ParsedFile parseDesignFile(const std::string& text);
Json designFile(const Json& doc);

std::string resolvedDate(const Json& video, const std::string& today);
struct Trim { double start, end; bool limited; };
Trim clampTrim(double start, double end, double duration);
}  // namespace cc
