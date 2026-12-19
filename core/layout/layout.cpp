#include "layout/layout.hpp"
#include "common/util.hpp"
#include <algorithm>
#include <atomic>
#include <cctype>
#include <cmath>
#include <mutex>
#include <unordered_map>

namespace cc {
std::string stripHighlights(const std::string& text, std::vector<uint8_t>& flags) {
  flags.clear();
  auto cps = decodeUtf8(text);
  std::vector<uint32_t> out;
  out.reserve(cps.size());
  bool on = false;
  auto marker = [&](size_t k) { return k + 1 < cps.size() && cps[k] == '=' && cps[k + 1] == '='; };
  for (size_t k = 0; k < cps.size();) {
    if (marker(k)) {
      if (on) { on = false; k += 2; continue; }
      size_t j = k + 2;  // only open when a closing marker follows
      while (j < cps.size() && !marker(j)) ++j;
      if (j < cps.size()) { on = true; k += 2; continue; }
    }
    out.push_back(cps[k]);
    flags.push_back(on ? 1 : 0);
    ++k;
  }
  bool any = false;
  for (auto f : flags) any = any || f;
  if (!any) flags.clear();
  return encodeUtf8(out, 0, out.size());
}

const Json& quoteSettings(const Json& doc) {
  static const Json empty = Json::object();
  const char* key = doc.is_object() && doc.contains("kind") && doc["kind"] == "video" ? "video" : "card";
  return doc.is_object() && doc.contains(key) && doc[key].is_object() ? doc[key] : empty;
}
bool quoteFrameOnly(const Json& doc) {
  const Json& qs = quoteSettings(doc);
  if (!(qs.contains("quoteAssetId") && qs["quoteAssetId"].is_string() && !qs["quoteAssetId"].get<std::string>().empty())) return false;
  if (!(qs.contains("quoteAspect") && qs["quoteAspect"].is_number() && qs["quoteAspect"].get<double>() > 0)) return false;
  if (qs.contains("quoteFrameOnly") && qs["quoteFrameOnly"].is_boolean() && !qs["quoteFrameOnly"].get<bool>()) return false;
  if (!doc.contains("blocks") || !doc["blocks"].is_array()) return false;
  for (auto& b : doc["blocks"]) {
    if (!b.is_object() || b.value("role", std::string()) != "headline") continue;
    std::vector<uint8_t> hl;
    std::string t = stripHighlights(b.value("text", std::string()), hl);
    return t.find_first_not_of(" \t\r\n") == std::string::npos;
  }
  return false;
}
const Json& cardSettings(const Json& doc) {
  static const Json empty = Json::object();
  return doc.is_object() && doc.contains("card") && doc["card"].is_object() ? doc["card"] : empty;
}

std::vector<LineBox> wrapText(TextShaper& s, const std::string& text, const std::string& family, int weight, float size, float tracking, float maxW,
                              const std::vector<uint8_t>* flags) {
  std::vector<LineBox> lines;
  auto cps = decodeUtf8(text);
  if (flags && flags->size() != cps.size()) flags = nullptr;
  size_t i = 0;
  while (i <= cps.size()) {
    // honour explicit newlines
    size_t end = i;
    while (end < cps.size() && cps[end] != '\n') ++end;
    std::string para = encodeUtf8(cps, i, end);
    auto run = s.shape(para, family, weight, size, tracking);
    size_t start = 0;
    while (start < run.codepoints.size() || (start == 0 && run.codepoints.empty())) {
      if (run.codepoints.empty()) { lines.push_back({"", 0, {}}); break; }
      float w = 0; size_t lastBreak = std::string::npos, j = start;
      for (; j < run.codepoints.size(); ++j) {
        if (run.codepoints[j] == ' ') lastBreak = j;
        if (w + run.advances[j] > maxW && j > start) break;
        w += run.advances[j];
      }
      size_t stop = j;
      if (j < run.codepoints.size() && lastBreak != std::string::npos && lastBreak > start) stop = lastBreak;
      float lw = 0;
      for (size_t k = start; k < stop; ++k) lw += run.advances[k];
      size_t trimEnd = stop;
      while (trimEnd > start && run.codepoints[trimEnd - 1] == ' ') { lw -= run.advances[trimEnd - 1]; --trimEnd; }
      LineBox lb{encodeUtf8(run.codepoints, start, trimEnd), lw, {}};
      if (flags && run.codepoints.size() == end - i) {
        bool any = false;
        for (size_t k = start; k < trimEnd; ++k) any = any || (*flags)[i + k];
        if (any) lb.hl.assign(flags->begin() + static_cast<std::ptrdiff_t>(i + start), flags->begin() + static_cast<std::ptrdiff_t>(i + trimEnd));
      }
      lines.push_back(std::move(lb));
      start = stop;
      while (start < run.codepoints.size() && run.codepoints[start] == ' ') ++start;
    }
    if (end >= cps.size()) break;
    i = end + 1;
  }
  return lines;
}

std::string cardStyle(const Json& doc) {
  if (!doc.is_object() || doc.value("kind", std::string()) == "caption-card") return "newsroom";
  const Json& src = doc.value("kind", std::string()) == "video" ? (doc.contains("video") ? doc["video"] : Json()) : cardSettings(doc);
  std::string k = doc.value("kind", std::string()) == "video" ? "frame" : "style";
  if (src.is_object() && src.contains(k) && src[k].is_string() && isCardStyle(src[k].get<std::string>())) return src[k].get<std::string>();
  return "newsroom";
}
std::string chromeFrame(const std::string& style) { return style == "newsroom" ? "newsroom" : "minimal"; }
float magazineBarH(float W, float H) { return std::round(std::max(H * 0.07f, W * 0.12f)); }
float magazineStripH(float W) { return std::round(W * 0.085f); }

static const char* badgeDefault(const std::string& t) {
  return t == "swipe" ? "SWIPE" : t == "live" ? "LIVE" : t == "exclusive" ? "EXCLUSIVE" : t == "breaking" ? "BREAKING" : t == "verified" ? "VERIFIED" : "SOURCE";
}
std::vector<StickerBox> stickerBoxes(const Json& doc, float W, float H, TextShaper& sh) {
  std::vector<StickerBox> out;
  if (!doc.is_object() || !doc.contains("overlays") || !doc["overlays"].is_array()) return out;
  for (auto& o : doc["overlays"]) {
    StickerBox b;
    b.id = o.value("id", std::string()); b.kind = o.value("kind", std::string());
    float sc = o.value("scale", 1.f);
    b.cx = o.value("x", 0.5f) * W; b.cy = o.value("y", 0.5f) * H; b.rotation = o.value("rotation", 0.f); b.opacity = o.value("opacity", 1.f);
    if (b.kind == "image") {
      b.assetId = o["assetId"].is_string() ? o["assetId"].get<std::string>() : std::string();
      float aspect = std::max(0.1f, o.value("aspect", 1.f));
      b.w = std::max(4.f, std::round(W * 0.3f * sc)); b.h = std::max(4.f, std::round(b.w / aspect));
    } else {
      b.badgeType = o["badgeType"].is_string() ? o["badgeType"].get<std::string>() : std::string("live");
      std::string t = o.value("label", std::string());
      if (t.find_first_not_of(" \t\r\n") == std::string::npos) t = badgeDefault(b.badgeType);
      for (auto& ch : t) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
      b.text = t;
      b.h = std::max(8.f, std::round(W * 0.06f * sc));
      b.font = std::round(b.h * 0.42f);
      b.icon = b.badgeType == "live" ? b.h * 0.42f : (b.badgeType == "verified" || b.badgeType == "swipe") ? b.h * 0.62f : 0.f;
      float tw = sh.shape(t, "figtree", 800, b.font, 0.08f).width - 0.08f * b.font;
      b.w = std::round(std::max(0.f, tw) + b.h * 0.9f + b.icon);
    }
    out.push_back(std::move(b));
  }
  return out;
}

static float num(const Json& j, const char* k, float fb) { return j.is_object() && j.contains(k) && j[k].is_number() ? j[k].get<float>() : fb; }

Layout computeLayout(const Json& doc, TextShaper& shaper) {
  Layout L;
  const Json& canvas = doc["canvas"];
  const Json& ov = doc["overlay"];
  bool fixed = canvas["mode"] == "fixed";
  L.frameW = canvas["width"].get<float>();
  float capScale = num(ov, "captionScale", 1.f);
  L.cardW = std::round(L.frameW * num(ov, "widthPercent", 100) / 100.f * (fixed ? capScale : 1.f));
  L.radius = num(ov, "radius", 0) * (fixed ? capScale : 1.f);
  bool showFooter = doc.value("showFooter", true);
  float headlineSize = 48;
  for (auto& b : doc["blocks"]) if (b["role"] == "headline" && b["font"]["size"].is_number()) headlineSize = b["font"]["size"].get<float>();
  float pubSize = 60;
  for (auto& b : doc["blocks"]) if (b["role"] == "masthead" && b["font"]["size"].is_number()) pubSize = b["font"]["size"].get<float>();

  std::vector<BlockLayout> outside;
  float cardWU = std::round(L.frameW * num(ov, "widthPercent", 100) / 100.f);  // before captionScale (layout.ts cardWidthOf)
  if (doc.value("kind", std::string()) == "caption-card") cardWU = L.frameW;
  // composeCard(): inset = min(max(36, 5.2%), 11%) of the card width
  float insetU = std::min(std::max(36.f, std::round(cardWU * 0.052f)), std::round(cardWU * 0.11f));
  // Quote screenshot (video only): aspect-fit inside the headline block, never cropped or stretched.
  const Json& vid = doc.contains("video") && doc["video"].is_object() ? doc["video"] : Json::object();
  // Photo graphics and text cards keep theirs in the optional "card" object (same fields, same look).
  const Json& qs = quoteSettings(doc);
  const bool isVideo = doc.value("kind", std::string()) == "video";
  const bool quote = qs.contains("quoteAssetId") && qs["quoteAssetId"].is_string() && !qs["quoteAssetId"].get<std::string>().empty() &&
                     num(qs, "quoteAspect", 0) > 0;
  const float quoteAspect = num(qs, "quoteAspect", 1), quoteScale = std::clamp(num(qs, "quoteScale", 1), 0.6f, 1.f);
  // Editorial tag pill and ==keyword== highlight style (optional "card" object).
  const Json& cx_ = cardSettings(doc);
  std::string pillText = cx_.value("tagPillText", std::string());
  for (auto& ch : pillText) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
  while (!pillText.empty() && pillText.back() == ' ') pillText.pop_back();
  while (!pillText.empty() && pillText.front() == ' ') pillText.erase(pillText.begin());
  const bool userPill = cx_.value("tagPillEnabled", false) && !pillText.empty();
  const Json emptyOverlay = Json::object();
  const Json& ovMotion = doc.contains("overlay") && doc["overlay"].is_object() ? doc["overlay"] : emptyOverlay;
  const std::string motionId = ovMotion.contains("cardMotion") && ovMotion["cardMotion"].is_string() ? ovMotion["cardMotion"].get<std::string>() : std::string();
  const bool blinkPill = motionId == "breakingNews" || motionId == "breakingNewsBlink";
  // Breaking News Blink needs the classic small red pill even if the category badge is still Off.
  if (blinkPill && pillText.empty()) pillText = "BREAKING";
  const bool pill = userPill || (blinkPill && !pillText.empty());
  std::string pillColor = cx_.value("tagPillColor", std::string("#e5484d"));
  if (blinkPill && !userPill) pillColor = "#e5484d";
  const std::string hlColor = cx_.value("highlightColor", std::string("#facc15"));
  const std::string hlStyle = cx_.value("highlightStyle", std::string("marker")) == "text" ? "text" : "marker";
  const float frameHc = fixed && canvas["height"].is_number() ? canvas["height"].get<float>() : 0.f;
  const float sizeK = fixed ? capScale : 1.f;
  float outsideH = 0;
  L.quote = quote;
  const bool frameOnly = quote && quoteFrameOnly(doc);
  L.frameOnly = frameOnly;
  const std::string style = cardStyle(doc);
  // v2.2.5: the v2.1 source/credit row is not laid out. Old documents may still carry "credit"; it is ignored.
  // The classic blue footer band stays, directly under the headline, joined to the publisher bar as one card.
  auto build = [&](float t) -> float {
  float y = 0;
  outsideH = 0;
  L.blocks.clear(); outside.clear();
  for (auto& b : doc["blocks"]) {
    std::string role = b["role"];
    if (role == "footer" && !showFooter) continue;
    if (style == "magazine" && (role == "masthead" || role == "footer")) continue;  // drawn in the masthead bar / social strip
    BlockLayout bl;
    bl.id = b["id"]; bl.role = role; bl.align = b["align"]; bl.color = b["color"]; bl.fill = b["fill"];
    const Json& f = b["font"];
    bl.family = f["family"]; bl.weight = f["weight"].get<int>(); bl.tracking = f["trackingEm"].get<float>();
    float mn = f["min"].get<float>();
    int maxLines = f["maxLines"].get<int>();
    float scale = role == "masthead" ? num(ov, "publisherScale", 1) : role == "headline" ? num(ov, "headlineScale", 1) : role == "footer" ? num(ov, "footerScale", 1) : 1;
    // measureCard(): numeric sizes, else web defaults; fixed frames interpolate min..preferred by t to fit the room.
    float baseSize = f["size"].is_number() ? f["size"].get<float>()
        : role == "footer" ? std::clamp(std::round(cardWU * 0.018f), 15.f, 20.f)
        : role == "masthead" ? std::clamp(std::round(cardWU * 0.06f), 40.f, 68.f) : pubSize * 0.36f;
    float pref = baseSize * scale * (role == "headline" && (style == "fullBleed" || style == "magazine") ? 1.12f : 1.f), lo = std::min(mn, baseSize) * scale;
    float size = role == "tagline" ? std::max(mn, baseSize) : std::round(lo + (pref - lo) * t);
    size *= (fixed ? capScale : 1.f);
    mn *= (fixed ? capScale : 1.f);
    bl.insideCard = role != "tagline";
    bl.w = L.cardW;
    bl.padX = std::round(insetU * (fixed ? capScale : 1.f));
    std::string text = b["text"];
    std::vector<uint8_t> hl;
    if (role == "headline") { text = stripHighlights(text, hl); bl.hlColor = hlColor; bl.hlStyle = hlStyle; }
    const bool q = quote && role == "headline";
    const bool hasText = text.find_first_not_of(" \t\r\n") != std::string::npos;
    // Empty headline keeps the white box (one blank line) and never paints placeholder copy into preview or export.
    float avail = bl.w - 2 * bl.padX;
    const std::vector<uint8_t>* flags = hl.empty() ? nullptr : &hl;
    auto lines = wrapText(shaper, text, bl.family, bl.weight, size, bl.tracking, avail, flags);
    while (static_cast<int>(lines.size()) > maxLines && size > mn) {  // auto-fit down to min
      size = std::max(mn, size - 2);
      lines = wrapText(shaper, text, bl.family, bl.weight, size, bl.tracking, avail, flags);
    }
    // Publisher + headline stay fully visible: keep shrinking instead of dropping lines or adding an ellipsis.
    while ((role == "headline" || role == "masthead") && static_cast<int>(lines.size()) > maxLines && size > 6) {
      size = std::max(6.f, size - 1);
      lines = wrapText(shaper, text, bl.family, bl.weight, size, bl.tracking, avail, flags);
    }
    if (static_cast<int>(lines.size()) > maxLines && role != "headline" && role != "masthead") lines.resize(static_cast<size_t>(maxLines));
    if (q && !hasText) lines.clear();  // quote-only: the screenshot is the headline
    bl.fontSize = size;
    bl.lineHeight = std::round(size * f["leading"].get<float>());
    float padTop = role == "masthead" ? 0.4f : role == "headline" ? 0.7f : role == "footer" ? 0.52f : 0.3f;
    float padBot = role == "headline" ? 0.58f : padTop;
    bl.padTop = std::round(size * padTop);
    if (style == "pullQuote") { bl.align = "center"; if (role == "headline") bl.padTop += std::round(size * 1.1f); }
    bl.h = bl.padTop + bl.lineHeight * static_cast<float>(lines.size()) + std::round(size * padBot);
    float pillBlock = 0;
    if (pill && role == "headline") {  // rounded editorial pill anchored above the headline, aligned with it
      bl.hasPill = true;
      bl.pillText = pillText; bl.pillColor = pillColor;
      bl.pillFont = std::round(std::max(14.f * sizeK, size * 0.36f));
      bl.pillTracking = 0.12f;
      bl.pillH = std::round(bl.pillFont * 1.75f);
      float tw = shaper.shape(pillText, "figtree", 800, bl.pillFont, bl.pillTracking).width - bl.pillTracking * bl.pillFont;
      bl.pillW = std::min(avail, std::round(tw + bl.pillFont * 1.5f));
      bl.pillX = bl.align == "center" ? bl.padX + std::round((avail - bl.pillW) / 2) : bl.align == "right" ? bl.padX + avail - bl.pillW : bl.padX;
      bl.pillY = bl.padTop;
      pillBlock = bl.pillH + std::round(bl.pillFont * 0.7f);
      bl.padTop += pillBlock; bl.h += pillBlock;
    }
    if (q) {
      // Width follows the user's scale (60-100% of the inner card width); tight frames shrink it a little with t.
      float qW = std::round(avail * quoteScale * (0.72f + 0.28f * t)), qH = std::round(qW / quoteAspect);
      if (frameHc > 0) {  // tall screenshots: cap the height so the card always fits between header and footer
        float maxH = std::round(frameHc * 0.42f * sizeK);
        if (qH > maxH) { qH = maxH; qW = std::round(qH * quoteAspect); }
      }
      float pad = bl.padX;  // the same editorial margin on every side of the insert
      bl.hasQuote = true;
      bl.quoteW = qW; bl.quoteH = qH;
      bl.quoteX = bl.padX + std::round((avail - qW) / 2);
      bl.quoteRadius = std::round(L.frameW * 0.015f * sizeK);
      if (frameOnly) {
        // v2.2.4: the tweet frame IS the headline: it fills the headline text slot (inner width, top of the headline block),
        // with no white fill or padding of its own. The publisher band sits flush above it and the footer band flush below.
        qW = std::round(bl.w * quoteScale * (0.72f + 0.28f * t)); qH = std::round(qW / quoteAspect);
        if (frameHc > 0) { float maxH = std::round(frameHc * 0.42f * sizeK); if (qH > maxH) { qH = maxH; qW = std::round(qH * quoteAspect); } }
        bl.quoteW = qW; bl.quoteH = qH;
        bl.quoteX = std::round((bl.w - qW) / 2);
        bl.fill = "transparent";  // no white behind the frame (sides when the frame is scaled down, rounded corners)
        if (bl.hasPill) { bl.pillY = 0; bl.pillX = bl.align == "center" ? std::round((bl.w - bl.pillW) / 2) : bl.align == "right" ? bl.w - bl.pillW : 0.f; }
        bl.quoteY = pillBlock;
        bl.h = pillBlock + qH;
      }
      else if (lines.empty()) { bl.pillY = pad; bl.padTop = pad + pillBlock; bl.quoteY = pad + pillBlock; bl.h = pad + pillBlock + qH + pad; }
      else {
        float gap = std::round(std::max(size * 0.5f, pad * 0.6f));
        bl.quoteY = bl.padTop + bl.lineHeight * static_cast<float>(lines.size()) + gap;
        bl.h = bl.quoteY + qH + pad;
      }
    }
    bl.lines = std::move(lines);
    if (bl.insideCard) {
      bl.y = y; y += bl.h; L.blocks.push_back(std::move(bl));
    }
    else { outsideH += bl.h; outside.push_back(std::move(bl)); }
  }
  return y;
  };
  float y = build(1);
  if (fixed && canvas["height"].is_number()) {  // layout.ts cardRoom()
    float Hc = canvas["height"].get<float>();
    float top = doc.contains("video") ? std::max(0.f, doc["video"].value("captionY", 0.7f) * Hc - Hc * 0.18f) : Hc * num(ov, "topPercent", 0) / 100.f;
    float room = std::max(48.f, Hc - top - std::round(L.frameW * 0.08f)) * capScale;
    if (quote && !isVideo)  // photo graphics: the card may use the whole frame (it is draggable), minus a safe margin
      room = std::max(48.f, Hc - std::round(L.frameW * 0.08f) - outsideH - 8);
    else if (quote)  // keep the whole card clear of the date badge / brand header and the footer bug
      room = std::max(48.f, Hc - static_cast<float>(headerBottom(L.frameW, Hc, vid.value("frame", std::string("newsroom")))) - std::round(L.frameW * 0.11f) - outsideH - 8);
    if (y > room) {
      float tight = build(0);
      if (tight <= room) {
        float lo = 0, hi = 1;
        for (int step = 0; step < 14; ++step) { float mid = (lo + hi) / 2; if (build(mid) <= room) lo = mid; else hi = mid; }
        y = build(lo);
      } else y = tight;
    }
  }
  L.cardH = y;
  if (!fixed) {
    L.frameH = L.cardH; L.cardX = 0; L.cardY = 0;
  } else {
    L.frameH = canvas["height"].get<float>();
    float cx, cy;
    if (doc.contains("video")) {
      cx = doc["video"]["captionX"].get<float>() * L.frameW; cy = doc["video"]["captionY"].get<float>() * L.frameH;
    } else {
      cx = num(ov, "centerX", 0.5f) * L.frameW;
      cy = ov.contains("centerY") ? ov["centerY"].get<float>() * L.frameH : num(ov, "topPercent", 0) / 100.f * L.frameH + L.cardH / 2;
    }
    L.minCardX = 0; L.maxCardX = std::max(0.f, L.frameW - L.cardW);
    L.minCardY = 0; L.maxCardY = std::max(0.f, L.frameH - L.cardH);
    L.cardX = std::clamp(cx - L.cardW / 2, L.minCardX, L.maxCardX);
    L.cardY = std::clamp(cy - L.cardH / 2, L.minCardY, L.maxCardY);
    if (quote && doc.contains("video")) {
      float top = static_cast<float>(headerBottom(L.frameW, L.frameH, vid.value("frame", std::string("newsroom"))));
      float bottom = L.frameH - std::round(L.frameW * 0.11f) - outsideH - 8 - L.cardH;
      L.cardY = bottom >= top ? std::clamp(L.cardY, top, bottom) : top;
      L.minCardY = top; L.maxCardY = std::max(top, bottom);
    }
  }
  if (fixed && (style == "splitScreen" || style == "magazine")) {  // keep the card inside the style's editorial zone
    float lo = style == "splitScreen" ? std::round(L.frameH * kSplitPanelTop) : magazineBarH(L.frameW, L.frameH) + std::round(L.frameW * 0.03f);
    float hi = style == "magazine" ? L.frameH - magazineStripH(L.frameW) - std::round(L.frameW * 0.02f) - L.cardH : L.frameH - L.cardH;
    hi = std::max(0.f, hi); lo = std::min(lo, hi);
    L.minCardY = std::max(L.minCardY, lo); L.maxCardY = std::max(L.minCardY, std::min(L.maxCardY, hi));
    L.cardY = std::clamp(L.cardY, L.minCardY, L.maxCardY);
  }
  for (auto& b : L.blocks) { b.x = L.cardX; b.y += L.cardY; }
  float ty = L.cardY + L.cardH + 8;
  for (auto& b : outside) { b.x = L.cardX; b.y = ty; ty += b.h; L.blocks.push_back(std::move(b)); }
  return L;
}

namespace {
struct LayoutCacheKey {
  uint64_t rev = 0;
  int w = 0, h = 0;
  bool operator==(const LayoutCacheKey& o) const { return rev == o.rev && w == o.w && h == o.h; }
};
struct LayoutCacheKeyHash {
  size_t operator()(const LayoutCacheKey& k) const {
    return static_cast<size_t>(k.rev * 1315423911ull + static_cast<uint64_t>(k.w) * 2654435761ull + static_cast<uint64_t>(k.h));
  }
};
std::mutex gLayoutMu;
std::unordered_map<LayoutCacheKey, Layout, LayoutCacheKeyHash> gLayoutCache;
std::atomic<uint64_t> gLayoutHits{0}, gLayoutMisses{0};
uint64_t layoutDocKey(const Json& doc, uint64_t docRevision) {
  if (docRevision != 0) return docRevision;
  Json k = doc;
  k.erase("_animMs");
  k.erase("updatedAt");
  return fnv1a(k.dump());
}
}  // namespace

Layout cachedLayout(const Json& doc, TextShaper& shaper, uint64_t docRevision, int reqW, int reqH) {
  const LayoutCacheKey key{layoutDocKey(doc, docRevision), reqW, reqH};
  std::lock_guard<std::mutex> l(gLayoutMu);
  if (auto it = gLayoutCache.find(key); it != gLayoutCache.end()) {
    ++gLayoutHits;
    return it->second;
  }
  ++gLayoutMisses;
  if (gLayoutCache.size() >= 32) gLayoutCache.clear();
  auto [it, _] = gLayoutCache.emplace(key, computeLayout(doc, shaper));
  return it->second;
}
uint64_t layoutCacheHits() { return gLayoutHits.load(); }
uint64_t layoutCacheMisses() { return gLayoutMisses.load(); }
void resetLayoutCacheStats() { gLayoutHits = 0; gLayoutMisses = 0; }

Json retargetAspect(const Json& doc, const std::string& aspect, TextShaper& shaper) {
  if (!doc.contains("canvas") || doc["canvas"].value("mode", std::string()) != "fixed" || doc.value("kind", std::string()) == "caption-card") return doc;
  Layout before = computeLayout(doc, shaper);
  const double ncx = (before.cardX + before.cardW / 2) / std::max(1.f, before.frameW);
  const double ncy = (before.cardY + before.cardH / 2) / std::max(1.f, before.frameH);
  Json d = doc;
  d["canvas"]["aspectRatio"] = aspect;
  d["canvas"]["height"] = heightForAspect(aspect, d["canvas"]["width"].get<double>());
  const bool isVideo = d.contains("video") && d["video"].is_object();
  auto place = [&](double cx, double cy) {
    if (isVideo) { d["video"]["captionX"] = num(cx); d["video"]["captionY"] = num(cy); }
    else { d["overlay"]["centerX"] = num(cx); d["overlay"]["centerY"] = num(cy); }
  };
  place(ncx, ncy);
  for (int pass = 0; pass < 2; ++pass) {  // card height can change with the frame (auto-fit), so settle twice
    Layout L = computeLayout(d, shaper);
    double fw = std::max(1.f, L.frameW), fh = std::max(1.f, L.frameH);
    double minX = (L.minCardX + L.cardW / 2) / fw, maxX = (L.maxCardX + L.cardW / 2) / fw;
    double minY = (L.minCardY + L.cardH / 2) / fh, maxY = (L.maxCardY + L.cardH / 2) / fh;
    double cx = std::clamp(ncx, std::min(minX, maxX), std::max(minX, maxX));
    double cy = std::clamp(ncy, std::min(minY, maxY), std::max(minY, maxY));
    place(std::clamp(cx, 0.0, 1.0), std::clamp(cy, 0.0, 1.0));
  }
  auto v = validateDesign(d);
  if (!v.ok) throw std::runtime_error(v.error);
  return v.doc;
}

WatermarkBox watermarkBox(const Json& doc, float W, float H, TextShaper& sh) {
  WatermarkBox box;
  const Json& c = cardSettings(doc);
  if (!c.is_object() || !c.value("watermarkEnabled", false)) return box;
  std::string t = c.value("watermarkText", std::string());
  if (t.find_first_not_of(" \t\r\n") == std::string::npos) return box;
  box.text = t;
  box.corner = c.value("watermarkCorner", std::string("bottom-right"));
  box.opacity = std::clamp(c.value("watermarkOpacity", static_cast<float>(kWatermarkOpacityDefault)), static_cast<float>(kWatermarkOpacityMin), static_cast<float>(kWatermarkOpacityMax));
  const float base = std::min(W, H);
  box.size = std::max(12.f, std::round(base * 0.028f));
  const float margin = std::round(W * 0.04f);
  auto run = sh.shape(t, "figtree", 700, box.size, 0.04f);
  box.w = std::max(1.f, run.width - 0.04f * box.size);
  box.h = std::round(box.size * 1.2f);
  const bool left = box.corner == "top-left" || box.corner == "bottom-left";
  const bool top = box.corner == "top-left" || box.corner == "top-right";
  float topY = margin, bottomY = H - margin - box.h;
  if (doc.contains("video") && doc["video"].is_object()) {  // stay clear of the brand / date header and the footer bug
    topY = static_cast<float>(headerBottom(W, H, cardStyle(doc))) + std::round(margin * 0.25f);
    bottomY = H - std::round(W * 0.11f) - box.h;
  }
  if (doc["canvas"].value("mode", std::string()) != "fixed") { topY = std::round(box.size * 0.6f); bottomY = H - box.h - std::round(box.size * 0.6f); }
  box.x = left ? margin : W - margin - box.w;
  box.y = top ? topY : bottomY;
  box.x = std::clamp(box.x, 0.f, std::max(0.f, W - box.w));
  box.y = std::clamp(box.y, 0.f, std::max(0.f, H - box.h));
  return box;
}

Json layoutToJson(const Layout& l) {
  Json j;
  j["frame"] = {{"width", l.frameW}, {"height", l.frameH}};
  j["card"] = {{"x", l.cardX}, {"y", l.cardY}, {"width", l.cardW}, {"height", l.cardH}, {"radius", l.radius}};
  j["drag"] = {{"minX", l.minCardX}, {"maxX", l.maxCardX}, {"minY", l.minCardY}, {"maxY", l.maxCardY}};
  Json bs = Json::array();
  for (auto& b : l.blocks) {
    Json lines = Json::array();
    for (auto& ln : b.lines) lines.push_back({{"text", ln.text}, {"width", ln.width}});
    Json bj = {{"id", b.id}, {"role", b.role}, {"x", b.x}, {"y", b.y}, {"width", b.w}, {"height", b.h}, {"fontSize", b.fontSize}, {"lineHeight", b.lineHeight}, {"lines", lines}};
    if (b.hasPill) bj["pill"] = {{"x", b.x + b.pillX}, {"y", b.y + b.pillY}, {"width", b.pillW}, {"height", b.pillH}, {"text", b.pillText}};
    if (b.hasQuote && l.frameOnly) bj["frameOnly"] = true;
    if (b.hasQuote) bj["quote"] = {{"x", b.x + b.quoteX}, {"y", b.y + b.quoteY}, {"width", b.quoteW}, {"height", b.quoteH}, {"radius", b.quoteRadius}};
    bs.push_back(bj);
  }
  j["blocks"] = bs;
  return j;
}

Json layoutToJsonFor(const Json& doc, const Layout& l, TextShaper& sh) {
  Json j = layoutToJson(l);
  j["style"] = cardStyle(doc);
  Json st = Json::array();
  for (auto& b : stickerBoxes(doc, l.frameW, l.frameH, sh))
    st.push_back({{"id", b.id}, {"kind", b.kind}, {"cx", b.cx}, {"cy", b.cy}, {"width", b.w}, {"height", b.h}, {"rotation", b.rotation}});
  j["stickers"] = st;
  return j;
}

// Mirrors video/settings.ts chromeLayout() header geometry.
double headerBottom(double width, double height, const std::string& frame) {
  if (frame == "magazine") return magazineBarH(static_cast<float>(width), static_cast<float>(height)) + std::round(width * 0.012);
  if (frame != "newsroom") {
    double margin = std::round(width * 0.046), chipH = std::round(width * 0.042);
    return margin + chipH + std::round(width * 0.012);
  }
  double margin = std::round(width * 0.04);
  double brandBottom = margin + std::round(width * 0.012) + std::round(width * 0.11);
  double dateBottom = margin + std::round(width * 0.02) + std::round(width * 0.2);
  return std::max(brandBottom, dateBottom) + std::round(width * 0.012);
}

SnapResult snapCaption(double x, double y, double cardW, double cardH, double frameW, double frameH, const std::string& frame) {
  double tolX = frameW * 0.018, tolY = frameH * 0.018, safe = frameW * 0.04, topLine = headerBottom(frameW, frameH, frame);
  double cx = x * frameW, cy = y * frameH, halfW = cardW / 2, halfH = cardH / 2;
  SnapResult r{0, 0, {}};
  if (std::abs(cx - frameW / 2) < tolX) { cx = frameW / 2; r.guides.push_back("cx"); }
  if (std::abs(cy - frameH / 2) < tolY) { cy = frameH / 2; r.guides.push_back("cy"); }
  if (std::abs(cx - halfW - safe) < tolX) { cx = safe + halfW; r.guides.push_back("left"); }
  if (std::abs(cx + halfW - (frameW - safe)) < tolX) { cx = frameW - safe - halfW; r.guides.push_back("right"); }
  if (std::abs(cy - halfH - topLine) < tolY) { cy = topLine + halfH; r.guides.push_back("top"); }
  if (std::abs(cy + halfH - (frameH - safe)) < tolY) { cy = frameH - safe - halfH; r.guides.push_back("bottom"); }
  r.x = cx / frameW; r.y = cy / frameH;
  return r;
}
}  // namespace cc
