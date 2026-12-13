#include <gtest/gtest.h>
#include "document/history.hpp"
#include "test_util.hpp"
#include "chameleon_core.h"
using namespace cc;

// v2.1.9 universal templates: every template works on both a photo graphic and a video post.
namespace {
std::string take(char* s) { std::string r = s ? s : ""; cc_string_free(s); return r; }
Json mk(Kind k) { auto v = validateDesign(createDocument(k, "2026-12-13")); EXPECT_TRUE(v.ok) << v.error; return v.doc; }
}

TEST(UniversalTemplates, VideoTemplateOnPhotoKeepsPhotoAndTakesLook) {
  Json v = mk(Kind::Video);
  v["video"]["frame"] = "minimal"; v["video"]["brandName"] = "Acme News"; v["video"]["showBrand"] = true;
  v["overlay"]["radius"] = 33; v["overlay"]["widthPercent"] = 71;
  v["blocks"][1]["color"] = "#ff0000";
  Json photo = mk(Kind::PhotoGraphic);
  photo["canvas"]["background"]["assetId"] = "ast_photo";
  photo["blocks"][1]["text"] = "Keep my headline";
  photo["motion"] = Json{{"style", "zoomIn"}, {"durationSec", 12}};
  Json tpl = makeTemplate(v, "Reel look");
  Json out = applyTemplate(photo, tpl);
  auto r = validateDesign(out);
  ASSERT_TRUE(r.ok) << r.error;
  EXPECT_EQ(out["kind"], "photo-graphic");
  EXPECT_EQ(out["canvas"]["background"]["assetId"], "ast_photo");  // the photo stays
  EXPECT_EQ(out["blocks"][1]["text"], "Keep my headline");
  EXPECT_EQ(out["blocks"][1]["color"], "#ff0000");                 // typography / colour came over
  EXPECT_EQ(out["overlay"]["radius"], 33);
  EXPECT_EQ(out["overlay"]["widthPercent"], 71);
  EXPECT_EQ(out["card"]["style"], "minimal");                       // frame -> card style
  EXPECT_EQ(out["card"]["watermarkEnabled"], true);                 // brand -> watermark
  EXPECT_EQ(out["card"]["watermarkText"], "Acme News");
  EXPECT_EQ(out["motion"]["durationSec"], 12);                      // the project's own reel motion stays
  EXPECT_FALSE(out.contains("video"));
}

TEST(UniversalTemplates, PhotoTemplateOnVideoKeepsClipAndTakesLook) {
  Json p = mk(Kind::PhotoGraphic);
  p["card"] = defaultCardSettings();
  p["card"]["style"] = "minimal"; p["card"]["watermarkEnabled"] = true; p["card"]["watermarkText"] = "Brand X";
  p["card"]["tagPillEnabled"] = true; p["card"]["tagPillText"] = "LIVE";
  p["overlay"]["radius"] = 9; p["blocks"][1]["fill"] = "#00ff00";
  Json vid = mk(Kind::Video);
  vid["video"]["trimStart"] = 2; vid["video"]["trimEnd"] = 9; vid["video"]["sourceDuration"] = 20;
  vid["video"]["segments"] = Json::array({Json{{"path", "/x/a.mp4"}, {"startMs", 0}, {"endMs", 4000}}});
  vid["video"]["bgAudioPath"] = "/x/music.mp3";
  vid["blocks"][1]["text"] = "Video headline";
  Json out = applyTemplate(vid, makeTemplate(p, "Photo look"));
  auto r = validateDesign(out);
  ASSERT_TRUE(r.ok) << r.error;
  EXPECT_EQ(out["kind"], "video");
  EXPECT_EQ(out["canvas"]["background"]["type"], "video");
  EXPECT_EQ(out["video"]["trimStart"], 2);
  EXPECT_EQ(out["video"]["trimEnd"], 9);
  EXPECT_EQ(out["video"]["sourceDuration"], 20);
  EXPECT_EQ(out["video"]["segments"].size(), 1u);
  EXPECT_EQ(out["video"]["bgAudioPath"], "/x/music.mp3");
  EXPECT_EQ(out["blocks"][1]["text"], "Video headline");
  EXPECT_EQ(out["blocks"][1]["fill"], "#00ff00");
  EXPECT_EQ(out["overlay"]["radius"], 9);
  EXPECT_EQ(out["video"]["frame"], "minimal");
  EXPECT_EQ(out["video"]["brandName"], "Brand X");
  EXPECT_EQ(out["card"]["tagPillText"], "LIVE");
}

TEST(UniversalTemplates, ConvertKindKeepsContentAndDesign) {
  Json v = mk(Kind::Video);
  v["video"]["frame"] = "minimal"; v["blocks"][1]["text"] = "Breaking story"; v["overlay"]["radius"] = 25;
  v["credit"] = Json{{"show", true}, {"prefix", "Source"}, {"text", "Reuters"}, {"url", ""}};
  v["video"]["trimEnd"] = 8;
  Json photo = convertKind(v, "photo-graphic");
  auto r = validateDesign(photo);
  ASSERT_TRUE(r.ok) << r.error;
  EXPECT_EQ(photo["kind"], "photo-graphic");
  EXPECT_EQ(photo["id"], v["id"]);
  EXPECT_EQ(photo["name"], v["name"]);
  EXPECT_EQ(photo["blocks"][1]["text"], "Breaking story");
  EXPECT_EQ(photo["card"]["style"], "minimal");
  EXPECT_EQ(photo["overlay"]["radius"], 25);
  EXPECT_EQ(photo["credit"]["text"], "Reuters");
  EXPECT_EQ(photo["canvas"]["background"]["type"], "image");
  EXPECT_TRUE(photo["canvas"]["background"]["assetId"].is_null());
  Json back = convertKind(photo, "video");
  ASSERT_TRUE(validateDesign(back).ok);
  EXPECT_EQ(back["kind"], "video");
  EXPECT_EQ(back["video"]["frame"], "minimal");
  EXPECT_EQ(back["blocks"][1]["text"], "Breaking story");
  EXPECT_EQ(convertKind(photo, "photo-graphic"), photo);
  EXPECT_THROW(convertKind(photo, "nope"), Error);
}

TEST(UniversalTemplates, CApiConvertKindInPlaceIsUndoable) {
  cc_document* d = cc_document_new(CC_KIND_PHOTO_GRAPHIC);
  EXPECT_EQ(cc_document_apply_template(d, "{\"convertKind\":\"video\"}"), CC_OK);
  EXPECT_EQ(take(cc_document_get(d, "/kind")), "\"video\"");
  EXPECT_EQ(cc_document_undo(d), CC_OK);
  EXPECT_EQ(take(cc_document_get(d, "/kind")), "\"photo-graphic\"");
  cc_document_free(d);
}
