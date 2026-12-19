#include <gtest/gtest.h>
#include <cstring>
#include <string>
#include <vector>
#include "chameleon_core.h"
#include "test_util.hpp"

static std::string take(char* s) { std::string r = s ? s : ""; cc_string_free(s); return r; }

TEST(CApi, DocumentLifecycleUndoAndErrors) {
  EXPECT_EQ(cc_abi_version(), 1u);
  cc_document* d = cc_document_from_json(kWebCaptionCard);
  ASSERT_NE(d, nullptr);
  EXPECT_EQ(cc_document_set(d, "/blocks/1/text", "\"Hello\""), CC_OK);
  EXPECT_EQ(take(cc_document_get(d, "/blocks/1/text")), "\"Hello\"");
  EXPECT_EQ(cc_document_set(d, "/overlay/radius", "999"), CC_ERR_INVALID_ARGUMENT);
  EXPECT_NE(take(cc_last_error()).find("outside"), std::string::npos);
  EXPECT_EQ(cc_document_undo(d), CC_OK);
  EXPECT_EQ(take(cc_document_get(d, "/blocks/1/text")), "\"Rains return to Kampala\"");
  EXPECT_NE(take(cc_document_to_file_json(d)).find("\"document\""), std::string::npos);
  EXPECT_EQ(cc_document_from_json("{}"), nullptr);
  cc_document_free(d);
}
TEST(CApi, PreviewIntoCallerBufferAndTemplates) {
  cc_document* d = cc_document_new(CC_KIND_PHOTO_GRAPHIC);
  cc_renderer* r = cc_renderer_new(2);
  std::vector<uint8_t> buf(270 * 480 * 4);
  uint32_t w = 0, h = 0;
  ASSERT_EQ(cc_render_preview_rgba(r, d, 270, 480, buf.data(), 270 * 4, &w, &h), CC_OK);
  EXPECT_EQ(w, 270u); EXPECT_EQ(h, 480u);
  std::string t = take(cc_document_make_template(d, "Mine"));
  cc_document* v = cc_document_new(CC_KIND_VIDEO);
  EXPECT_EQ(cc_document_apply_template(v, t.c_str()), CC_OK);
  EXPECT_EQ(take(cc_document_get(v, "/kind")), "\"video\"");
  EXPECT_EQ(cc_document_can_undo(v), 1);
  std::string plan = take(cc_video_plan_json(v, 720, 1280, 10));
  EXPECT_NE(plan.find("\"width\":1080"), std::string::npos);
  std::string fonts = take(cc_fonts_catalog_json());
  EXPECT_NE(fonts.find("\"Figtree\""), std::string::npos);
  cc_document_free(v); cc_renderer_free(r); cc_document_free(d);
}
TEST(CApi, ExactOverlaySizeAcrossAspectsAndCrops) {
  const char* aspects[] = {"9/16", "4/5", "3/4", "1/1", "16/9"};
  const int shorts[] = {1080, 720};
  cc_renderer* r = cc_renderer_new(2);
  for (const char* aspect : aspects) {
    for (int shortEdge : shorts) {
      cc_document* d = cc_document_new(CC_KIND_VIDEO);
      ASSERT_EQ(cc_document_set(d, "/canvas/aspectRatio", (std::string("\"") + aspect + "\"").c_str()), CC_OK);
      int w = shortEdge, h = shortEdge;
      if (std::string(aspect) == "9/16") { w = shortEdge; h = shortEdge * 16 / 9; }
      else if (std::string(aspect) == "4/5") { w = shortEdge; h = shortEdge * 5 / 4; }
      else if (std::string(aspect) == "3/4") { w = shortEdge; h = shortEdge * 4 / 3; }
      else if (std::string(aspect) == "1/1") { w = shortEdge; h = shortEdge; }
      else { w = shortEdge * 16 / 9; h = shortEdge; }
      w -= w % 2; h -= h % 2;
      std::vector<uint8_t> buf(static_cast<size_t>(w) * h * 4);
      uint32_t ow = 0, oh = 0;
      ASSERT_EQ(cc_render_exact_rgba(r, d, static_cast<uint32_t>(w), static_cast<uint32_t>(h), buf.data(), static_cast<uint32_t>(w) * 4, &ow, &oh), CC_OK) << aspect << " " << shortEdge;
      EXPECT_EQ(ow, static_cast<uint32_t>(w));
      EXPECT_EQ(oh, static_cast<uint32_t>(h));
      cc_document_free(d);
    }
  }
  // Odd freeform crop sizes, including the 16:9 720p 1278x720 case that preview-fit truncated.
  const int crops[][2] = {{1278, 720}, {1079, 1351}, {999, 777}, {641, 641}, {1280, 719}};
  cc_document* cropDoc = cc_document_new(CC_KIND_VIDEO);
  for (auto& c : crops) {
    std::vector<uint8_t> buf(static_cast<size_t>(c[0]) * c[1] * 4);
    uint32_t ow = 0, oh = 0;
    ASSERT_EQ(cc_render_exact_rgba(r, cropDoc, static_cast<uint32_t>(c[0]), static_cast<uint32_t>(c[1]), buf.data(), static_cast<uint32_t>(c[0]) * 4, &ow, &oh), CC_OK);
    EXPECT_EQ(ow, static_cast<uint32_t>(c[0]));
    EXPECT_EQ(oh, static_cast<uint32_t>(c[1]));
  }
  cc_document_free(cropDoc);
  cc_renderer_free(r);
}
TEST(CApi, OverlayAnimStateKeyIsStableWithinABlinkHalf) {
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  ASSERT_EQ(cc_document_set(d, "/overlay/cardMotion", "\"breakingNews\""), CC_OK);
  const uint64_t onA = cc_overlay_anim_state_key(d, 0);
  const uint64_t onB = cc_overlay_anim_state_key(d, 100);
  const uint64_t off = cc_overlay_anim_state_key(d, 400);
  EXPECT_EQ(onA, onB);
  EXPECT_NE(onA, off);
  cc_document_free(d);
}
TEST(CApi, StoreRoundTrip) {
  std::string p = tmpPath("capi.db"); std::remove(p.c_str());
  cc_store* s = cc_store_open(p.c_str());
  ASSERT_NE(s, nullptr);
  EXPECT_EQ(cc_store_put_design(s, kWebCaptionCard), CC_OK);
  EXPECT_NE(take(cc_store_list_designs_json(s)).find("prj_1"), std::string::npos);
  EXPECT_EQ(cc_store_register_asset(s, "v1", "video/mp4", "/x.mp4"), CC_OK);
  EXPECT_EQ(take(cc_store_sync_pending_json(s)).find("v1"), std::string::npos);
  cc_store_close(s);
}
