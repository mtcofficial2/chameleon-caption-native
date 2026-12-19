#include "document/history.hpp"

namespace cc {
Json makeTemplate(const Json& doc, const std::string& name) {
  std::string stamp = nowIso();
  Json d = doc;
  for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "";
  if (d["canvas"]["background"]["type"] == "image") d["canvas"]["background"]["assetId"] = nullptr;
  if (d.contains("video")) {  // a template is a look: never carry a clip or a trim
    d["video"]["trimStart"] = 0; d["video"]["trimEnd"] = 0; d["video"]["sourceDuration"] = 0;
    d["video"]["quoteAssetId"] = nullptr; d["video"]["quoteAspect"] = nullptr;  // the quote is content, like the headline
    // clips, music and subtitle text are content too; the animation, speed, mix and subtitle style are the look
    d["video"]["segments"] = Json::array(); d["video"]["subtitles"] = Json::array(); d["video"]["lowerThirds"] = Json::array(); d["video"]["freezeFrames"] = Json::array();
    d["video"]["bgAudioPath"] = nullptr; d["video"]["bgAudioName"] = nullptr;
    d["video"]["voiceoverPath"] = nullptr; d["video"]["voiceoverStartMs"] = 0; d["video"]["voiceoverDurationMs"] = 0;
    d["video"]["voiceoverClips"] = Json::array();
  }
  if (d.contains("card") && d["card"].is_object()) { d["card"]["quoteAssetId"] = nullptr; d["card"]["quoteAspect"] = nullptr; }
  d.erase("overlays"); d.erase("compare"); d.erase("privacyBoxes");  // stickers, privacy boxes and the before/after photos are content
  d.erase("meta");  // tags and the post caption belong to the project, not the look
  if (d.contains("credit") && d["credit"].is_object()) { d["credit"]["text"] = ""; d["credit"]["url"] = ""; }  // keep show + prefix (the look)
  Json t;
  t["schemaVersion"] = 1; t["id"] = createId("tpl"); t["name"] = name.substr(0, 40); t["kind"] = d["kind"];
  t["document"] = d; t["createdAt"] = stamp; t["updatedAt"] = stamp;
  return t;
}

Json projectFromTemplate(const Json& tmpl) {
  Json doc = tmpl.at("document");
  std::string stamp = nowIso();
  doc["id"] = createId("prj"); doc["name"] = tmpl.at("name"); doc["templateId"] = tmpl.at("id");
  doc["createdAt"] = stamp; doc["updatedAt"] = stamp;
  for (auto& b : doc["blocks"]) if (b["role"] == "headline") b["text"] = "";
  if (doc["canvas"]["background"]["type"] == "image") doc["canvas"]["background"]["assetId"] = nullptr;
  if (doc.contains("video") && doc["video"].is_object()) {
    doc["video"]["quoteAssetId"] = nullptr; doc["video"]["quoteAspect"] = nullptr;
    doc["video"]["segments"] = Json::array(); doc["video"]["subtitles"] = Json::array(); doc["video"]["lowerThirds"] = Json::array(); doc["video"]["freezeFrames"] = Json::array();
    doc["video"]["bgAudioPath"] = nullptr; doc["video"]["bgAudioName"] = nullptr;
    doc["video"]["voiceoverPath"] = nullptr; doc["video"]["voiceoverStartMs"] = 0; doc["video"]["voiceoverDurationMs"] = 0;
    doc["video"]["voiceoverClips"] = Json::array();
  }
  if (doc.contains("card") && doc["card"].is_object()) { doc["card"]["quoteAssetId"] = nullptr; doc["card"]["quoteAspect"] = nullptr; }
  doc.erase("meta"); doc.erase("privacyBoxes");
  if (doc.contains("credit") && doc["credit"].is_object()) { doc["credit"]["text"] = ""; doc["credit"]["url"] = ""; }
  return doc;
}

static const Json* blockByRole(const Json& doc, const std::string& role) {
  for (auto& b : doc["blocks"]) if (b["role"] == role) return &b;
  return nullptr;
}


// v2.1.9 universal templates: the card look carried between a photo graphic and a video post (either direction).
// The project's own media (photo / clip, trim, segments, audio), headline and content are never touched.
static bool isStyleName(const Json& j) {
  if (!j.is_string()) return false;
  const std::string s = j.get<std::string>();
  return s == "newsroom" || s == "minimal" || isCardStyle(s);
}

static void ensureCard(Json& out) { if (!out.contains("card") || !out["card"].is_object()) out["card"] = defaultCardSettings(); }

static void transferMediaLook(Json& out, const Json& src) {
  const bool outVideo = out.at("kind") == "video", srcVideo = src.at("kind") == "video";
  // card geometry: width, corner radius, shadow, text scales and a dragged position
  for (auto k : {"widthPercent", "topPercent", "radius", "shadow", "captionScale", "publisherScale", "headlineScale", "footerScale", "cardMotion", "cardMotionSpeed", "blinkSpeed", "publisherTyping", "typingSpeed", "publisherHighlight"})
    if (src["overlay"].contains(k)) out["overlay"][k] = src["overlay"][k];
  double cx = 0, cy = 0; bool hasPos = false;
  if (srcVideo && src.contains("video") && src["video"].is_object() && src["video"].contains("captionX") && src["video"].contains("captionY")) {
    cx = src["video"]["captionX"].get<double>(); cy = src["video"]["captionY"].get<double>(); hasPos = true;
  } else if (!srcVideo && src["overlay"].contains("centerX") && src["overlay"].contains("centerY")) {
    cx = src["overlay"]["centerX"].get<double>(); cy = src["overlay"]["centerY"].get<double>(); hasPos = true;
  }
  if (hasPos) {
    if (outVideo) { out["video"]["captionX"] = cx; out["video"]["captionY"] = cy; }
    else { out["overlay"]["centerX"] = cx; out["overlay"]["centerY"] = cy; }
  }
  // canvas size / aspect (both are fixed canvases) and the background framing (never the picture itself)
  if (src["canvas"].value("mode", std::string()) == "fixed" && out["canvas"].value("mode", std::string()) == "fixed") {
    for (auto k : {"width", "height", "aspectRatio"}) if (src["canvas"].contains(k)) out["canvas"][k] = src["canvas"][k];
  }
  const Json& sb = src["canvas"]["background"];
  Json& ob = out["canvas"]["background"];
  for (auto k : {"fit", "focus", "fallback"}) if (sb.contains(k)) ob[k] = sb[k];
  if (ob["type"] == "image" && sb.contains("scrim")) ob["scrim"] = sb["scrim"];
  if (src.contains("grade") && src["grade"].is_object()) out["grade"] = src["grade"];
  // card style (frame), badge / brand / watermark, pill and highlight
  ensureCard(out);
  Json style;
  if (srcVideo) { if (src.contains("video") && src["video"].is_object() && src["video"].contains("frame")) style = src["video"]["frame"]; }
  else if (src.contains("card") && src["card"].is_object() && src["card"].contains("style")) style = src["card"]["style"];
  if (isStyleName(style)) { if (outVideo) out["video"]["frame"] = style; else out["card"]["style"] = style; }
  if (src.contains("card") && src["card"].is_object())
    for (auto k : {"tagPillEnabled", "tagPillText", "tagPillColor", "highlightColor", "highlightStyle", "watermarkEnabled", "watermarkText", "watermarkCorner", "watermarkOpacity"})
      if (src["card"].contains(k)) out["card"][k] = src["card"][k];
  if (srcVideo && src.contains("video") && src["video"].is_object()) {
    const Json& v = src["video"];
    if (v.value("showBrand", false) && v.contains("brandName") && v["brandName"].is_string() && !v["brandName"].get<std::string>().empty()) {
      out["card"]["watermarkEnabled"] = true; out["card"]["watermarkText"] = v["brandName"];
    }
  } else if (outVideo && src.contains("card") && src["card"].is_object() && src["card"].value("watermarkEnabled", false) &&
             src["card"].contains("watermarkText") && src["card"]["watermarkText"].is_string() && !src["card"]["watermarkText"].get<std::string>().empty()) {
    out["video"]["showBrand"] = true; out["video"]["brandName"] = src["card"]["watermarkText"];
  }
}

// Same format: take the whole look but keep identity, headline, photo, clip and trim.
// Other format: transfer text styling (texts except headline, colors, fills, fonts) by role.
Json applyTemplate(const Json& doc, const Json& tmpl) {
  const Json& src = tmpl.contains("document") ? tmpl.at("document") : tmpl;
  Json out;
  std::string headline;
  if (auto h = blockByRole(doc, "headline")) headline = (*h)["text"];
  if (src.at("kind") == doc.at("kind")) {
    out = src;
    for (auto k : {"id", "name", "createdAt", "kind", "starterId"}) out[k] = doc[k];
    out["templateId"] = tmpl.contains("id") ? tmpl["id"] : doc["templateId"];
    if (doc.contains("motion") && !src.contains("motion")) out["motion"] = doc["motion"];  // v2.1.4: a template without a reel motion keeps the project's
    for (auto& b : out["blocks"]) if (b["role"] == "headline") b["text"] = headline;
    if (doc["canvas"]["background"]["type"] == "image" && out["canvas"]["background"]["type"] == "image")
      out["canvas"]["background"]["assetId"] = doc["canvas"]["background"]["assetId"];
    if (doc.contains("video") && out.contains("video"))
      for (auto k : {"trimStart", "trimEnd", "sourceDuration", "quoteAssetId", "quoteAspect", "quoteScale", "segments", "subtitles", "lowerThirds", "freezeFrames", "bgAudioPath", "bgAudioName", "voiceoverPath", "voiceoverStartMs", "voiceoverDurationMs", "voiceoverClips"})
        if (doc["video"].contains(k)) out["video"][k] = doc["video"][k];
    if (doc.contains("card") && doc["card"].is_object()) {  // the project's own quote screenshot stays (photo / text cards)
      if (!out.contains("card") || !out["card"].is_object()) out["card"] = defaultCardSettings();
      for (auto k : {"quoteAssetId", "quoteAspect", "quoteScale"}) if (doc["card"].contains(k)) out["card"][k] = doc["card"][k];
    }
    if (doc.contains("meta")) out["meta"] = doc["meta"]; else out.erase("meta");
    for (auto k : {"overlays", "compare", "privacyBoxes", "bgTransform"}) { if (doc.contains(k)) out[k] = doc[k]; else out.erase(k); }  // keep the project's tags / post caption
    // the project's source credit (text + url) is content; the template only carries the show / prefix preference
    if (doc.contains("credit") && doc["credit"].is_object()) {
      Json c = doc["credit"];
      if (src.contains("credit") && src["credit"].is_object()) { c["show"] = src["credit"].value("show", true); c["prefix"] = src["credit"].value("prefix", std::string("Source")); }
      out["credit"] = c;
    } else if (out.contains("credit") && out["credit"].is_object()) { out["credit"]["text"] = ""; out["credit"]["url"] = ""; }
  } else {
    out = doc;
    for (auto& b : out["blocks"]) {
      const Json* s = blockByRole(src, b["role"].get<std::string>());
      if (!s) continue;
      if (b["role"] != "headline") b["text"] = (*s)["text"];
      b["color"] = (*s)["color"]; b["fill"] = (*s)["fill"];
      b["font"]["family"] = (*s)["font"]["family"]; b["font"]["weight"] = (*s)["font"]["weight"];
      b["font"]["trackingEm"] = (*s)["font"]["trackingEm"]; b["font"]["leading"] = (*s)["font"]["leading"];
    }
    out["overlay"]["radius"] = src["overlay"]["radius"];
    if (src.at("kind") != "caption-card" && doc.at("kind") != "caption-card") transferMediaLook(out, src);
    if (tmpl.contains("id")) out["templateId"] = tmpl["id"];
  }
  out["updatedAt"] = nowIso();
  return out;
}

// v2.1.9: switch a project's media type in place (photo <-> video <-> text card). The design (card look, frame, brand, text,
// styling, credit, tags, stickers, quote) moves over; the old media does not - the caller then attaches the new photo / clip.
Json convertKind(const Json& doc, const std::string& target) {
  Kind k;
  if (target == "video") k = Kind::Video; else if (target == "photo-graphic") k = Kind::PhotoGraphic; else if (target == "caption-card") k = Kind::CaptionCard;
  else throw Error(1, "Unknown design type: " + target);
  if (doc.at("kind") == target) return doc;
  Json out = applyTemplate(createDocument(k, localDate()), doc);
  for (auto kk : {"id", "name", "createdAt"}) out[kk] = doc[kk];
  out["templateId"] = doc.contains("templateId") ? doc["templateId"] : out["templateId"];
  out["showFooter"] = doc.value("showFooter", true);
  for (auto& b : out["blocks"]) if (b["role"] == "headline") if (auto h = blockByRole(doc, "headline")) b["text"] = (*h)["text"];
  for (auto kk : {"meta", "overlays", "privacyBoxes", "credit"}) if (doc.contains(kk)) out[kk] = doc[kk];
  // the quote screenshot lives in video.* on a video post and in card.* on a photo / text card
  Json q = Json::object();
  if (doc.at("kind") == "video" && doc.contains("video")) q = doc["video"]; else if (doc.contains("card") && doc["card"].is_object()) q = doc["card"];
  if (q.is_object() && q.contains("quoteAssetId") && !q["quoteAssetId"].is_null()) {
    Json& dst = k == Kind::Video ? out["video"] : (out["card"] = out.contains("card") && out["card"].is_object() ? out["card"] : defaultCardSettings());
    for (auto kk : {"quoteAssetId", "quoteAspect", "quoteScale"}) if (q.contains(kk)) dst[kk] = q[kk];
  }
  out["updatedAt"] = nowIso();
  return out;
}
}  // namespace cc
