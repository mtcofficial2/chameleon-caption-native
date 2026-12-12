#include <gtest/gtest.h>
#include <cstdio>
#include "document/history.hpp"
#include "storage/store.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(Storage, DesignsTemplatesPrefsAndLocalOnlyVideo) {
  std::string path = tmpPath("store.db");
  std::remove(path.c_str());
  Store s(path);
  Json d = validateDesign(Json::parse(kWebCaptionCard)).doc;
  s.putDesign(d);
  ASSERT_TRUE(s.getDesign("prj_1"));
  EXPECT_EQ(s.getDesign("prj_1")->dump(), d.dump());
  EXPECT_EQ(s.listDesigns().size(), 1u);
  for (Kind k : {Kind::CaptionCard, Kind::PhotoGraphic, Kind::Video}) s.putTemplate(makeTemplate(createDocument(k, "2026-12-12"), kindName(k)));
  EXPECT_EQ(s.listTemplates("").size(), 3u);
  EXPECT_EQ(s.listTemplates("video").size(), 1u);
  s.setPref("theme", "dark");
  EXPECT_EQ(*s.getPref("theme"), "dark");
  s.registerAsset("ast_photo", "image/jpeg", "/data/p.jpg");
  s.registerAsset("ast_clip", "video/mp4", "/data/c.mp4");
  Json pending = s.syncPending();
  ASSERT_EQ(pending["assets"].size(), 1u);
  EXPECT_EQ(pending["assets"][0]["id"], "ast_photo");
  s.markSynced("projects", "prj_1");
  EXPECT_EQ(s.syncPending()["projects"].size(), 0u);
  s.deleteDesign("prj_1");
  EXPECT_FALSE(s.getDesign("prj_1"));
  EXPECT_EQ(s.syncPending()["deletions"].size(), 1u);
}
