#pragma once
#include "document/document.hpp"
#include "layout/shaper.hpp"

namespace cc {
// hl: per-codepoint highlight flags for the line's text (empty when the line has no ==highlight==).
struct LineBox { std::string text; float width = 0; std::vector<uint8_t> hl; };
struct BlockLayout {
  std::string id, role, align, color, fill, family;
  int weight = 400;
  float x = 0, y = 0, w = 0, h = 0, fontSize = 0, lineHeight = 0, padX = 0, padTop = 0, tracking = 0;
  bool insideCard = true;
  std::vector<LineBox> lines;
  // Optional quote screenshot (video headline): rect relative to the block's top-left, in frame units.
  bool hasQuote = false;
  float quoteX = 0, quoteY = 0, quoteW = 0, quoteH = 0, quoteRadius = 0;
  // Optional editorial tag pill (BREAKING / EXCLUSIVE ...) above the headline, relative to the block.
  bool hasPill = false;
  float pillX = 0, pillY = 0, pillW = 0, pillH = 0, pillFont = 0, pillTracking = 0;
  std::string pillText, pillColor;
  // ==keyword== highlight look for this block's lines ("marker" background or "text" coloured glyphs).
  std::string hlColor = "#facc15", hlStyle = "marker";
};
struct Layout {
  float frameW = 0, frameH = 0, cardX = 0, cardY = 0, cardW = 0, cardH = 0, radius = 0;
  bool quote = false;  // a quote screenshot sits inside the headline block
  // v2.2.4: the quote / tweet frame is the headline (no headline text): it fills the headline slot; publisher + footer bands stay, joined.
  bool frameOnly = false;
  // Where the card's top-left may go when dragged (frame units); the same clamp computeLayout applies.
  float minCardX = 0, maxCardX = 0, minCardY = 0, maxCardY = 0;
  std::vector<BlockLayout> blocks;
};
struct SnapResult { double x, y; std::vector<std::string> guides; };

Layout computeLayout(const Json& doc, TextShaper& shaper);
// Cached computeLayout keyed by (docRevision, reqW, reqH). anim clock is ignored: layout uses the full masthead text.
Layout cachedLayout(const Json& doc, TextShaper& shaper, uint64_t docRevision, int reqW, int reqH);
uint64_t layoutCacheHits();
uint64_t layoutCacheMisses();
void resetLayoutCacheStats();
Json layoutToJson(const Layout& l);
Json layoutToJsonFor(const Json& doc, const Layout& l, TextShaper& shaper);  // + "style" and "stickers"
std::vector<LineBox> wrapText(TextShaper& s, const std::string& text, const std::string& family, int weight, float size, float tracking, float maxW,
                              const std::vector<uint8_t>* flags = nullptr);
// Strips ==highlight== markers: returns the visible text and one flag per codepoint (1 = highlighted).
// An unmatched "==" stays literal, so plain headlines (and "a == b") are untouched.
std::string stripHighlights(const std::string& text, std::vector<uint8_t>& flags);
// Same JSON object the quote screenshot is read from: "video" for video posts, else the optional "card".
const Json& quoteSettings(const Json& doc);
const Json& cardSettings(const Json& doc);
// v2.2.3: true when the design's quote / tweet frame is the only thing in its headliner (quote attached, headline text empty,
// "quoteFrameOnly" not switched off): the frame then floats on the photo / video with zero card fill or padding behind it.
bool quoteFrameOnly(const Json& doc);
SnapResult snapCaption(double x, double y, double cardW, double cardH, double frameW, double frameH, const std::string& frame);
double headerBottom(double w, double h, const std::string& frame);
// Multi-ratio export: a validated copy of a fixed-size design (photo graphic / video post) at another
// aspect ratio ("9/16", "4/5", "1/1"...). The caption keeps its relative position but its centre is
// clamped into the new frame's drag bounds so the card never clips. Text cards come back unchanged.
Json retargetAspect(const Json& doc, const std::string& aspect, TextShaper& shaper);
// Corner watermark box (frame units) for a design whose "card" enables it; w == 0 when it is off.
struct WatermarkBox { float x = 0, y = 0, w = 0, h = 0, size = 0, opacity = 0; std::string text, corner; };
WatermarkBox watermarkBox(const Json& doc, float frameW, float frameH, TextShaper& shaper);
// Wave 2: card style of a design (video: video.frame; photo: card.style; text cards: always "newsroom").
std::string cardStyle(const Json& doc);
// Chrome geometry family for a style ("newsroom" or "minimal").
std::string chromeFrame(const std::string& style);
constexpr float kSplitPanelTop = 0.58f;
float magazineBarH(float W, float H);
float magazineStripH(float W);
// Sticker / badge overlays: unrotated box (frame units) centred at (cx, cy).
struct StickerBox { std::string id, kind, badgeType, text, assetId; float cx = 0, cy = 0, w = 0, h = 0, rotation = 0, opacity = 1, font = 0, icon = 0; };
std::vector<StickerBox> stickerBoxes(const Json& doc, float W, float H, TextShaper& shaper);
}  // namespace cc
