#include <gtest/gtest.h>
#include "document/history.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(History, SetUndoRedo) {
  EditableDocument d(validateDesign(Json::parse(kWebCaptionCard)).doc);
  d.set("/blocks/1/text", "New headline");
  d.set("/overlay/radius", 24);
  EXPECT_EQ(d.json()["blocks"][1]["text"], "New headline");
  ASSERT_TRUE(d.undo());
  EXPECT_EQ(d.json()["overlay"]["radius"], 16);
  ASSERT_TRUE(d.undo());
  EXPECT_EQ(d.json()["blocks"][1]["text"], "Rains return to Kampala");
  EXPECT_FALSE(d.canUndo());
  ASSERT_TRUE(d.redo());
  EXPECT_EQ(d.json()["blocks"][1]["text"], "New headline");
}
TEST(History, RejectsInvalidEditsWithoutRecording) {
  EditableDocument d(validateDesign(Json::parse(kWebCaptionCard)).doc);
  EXPECT_THROW(d.set("/overlay/radius", 500), Error);
  EXPECT_THROW(d.set("/id", "x"), Error);
  EXPECT_FALSE(d.canUndo());
}
TEST(History, GroupCoalescesDrag) {
  EditableDocument d(validateDesign(Json::parse(kWebCaptionCard)).doc);
  d.beginGroup();
  for (int i = 0; i < 30; ++i) d.set("/overlay/radius", i);
  d.endGroup();
  ASSERT_TRUE(d.undo());
  EXPECT_EQ(d.json()["overlay"]["radius"], 16);
  EXPECT_FALSE(d.canUndo());
}
TEST(History, BoundedHistory) {
  EditableDocument d(validateDesign(Json::parse(kWebCaptionCard)).doc);
  for (int i = 0; i < 300; ++i) d.set("/overlay/radius", i % 80);
  int n = 0;
  while (d.undo()) ++n;
  EXPECT_LE(n, static_cast<int>(EditableDocument::kMaxHistory));
}
TEST(Templates, UnifiedAcrossFormatsKeepsClipTrimAndHeadline) {
  Json video = createDocument(Kind::Video, "2026-12-12");
  video["blocks"][1]["text"] = "Live";
  video["video"]["trimStart"] = 3; video["video"]["trimEnd"] = 9; video["video"]["sourceDuration"] = 20;
  Json look = createDocument(Kind::Video, "2026-12-12");
  look["video"]["frame"] = "minimal"; look["blocks"][0]["fill"] = "#8d1d2c";
  Json t = makeTemplate(look, "Crimson minimal");
  EXPECT_EQ(t["kind"], "video");
  EXPECT_EQ(t["document"]["video"]["trimEnd"], 0);
  Json out = validateDesign(applyTemplate(video, t)).doc;
  EXPECT_EQ(out["video"]["frame"], "minimal");
  EXPECT_EQ(out["video"]["trimStart"], 3);
  EXPECT_EQ(out["video"]["trimEnd"], 9);
  EXPECT_EQ(out["blocks"][1]["text"], "Live");
  EXPECT_EQ(out["id"], video["id"]);
  // cross-format: a photo template restyles a text card
  Json photo = createDocument(Kind::PhotoGraphic, "2026-12-12");
  photo["blocks"][0]["fill"] = "#0f6a4c";
  Json card = validateDesign(applyTemplate(Json::parse(kWebCaptionCard), makeTemplate(photo, "Forest"))).doc;
  EXPECT_EQ(card["kind"], "caption-card");
  EXPECT_EQ(card["blocks"][0]["fill"], "#0f6a4c");
  EXPECT_EQ(card["blocks"][1]["text"], "Rains return to Kampala");
}
