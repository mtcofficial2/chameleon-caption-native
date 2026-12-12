#include <gtest/gtest.h>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <vector>
#include "chameleon_core.h"
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// Free X/Y caption placement and the split-layer render the editor drags on the GPU.
namespace {
std::vector<uint8_t> slurp(const std::string& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }

class Drag : public ::testing::Test {
 protected:
  static void SetUpTestSuite() {
    const std::string dir = CC_FONT_DIR;
    struct F { const char* tok; int w; const char* file; } fs[] = {{"sans", 400, "Roboto-400.ttf"}, {"sans", 600, "Roboto-600.ttf"}, {"sans", 700, "Roboto-700.ttf"},
      {"serif", 700, "PlayfairDisplay-700.ttf"}, {"figtree", 700, "Figtree-700.ttf"}, {"figtree", 800, "Figtree-800.ttf"}};
    for (auto& f : fs) { auto b = slurp(dir + "/" + f.file); ASSERT_FALSE(b.empty()) << f.file; ASSERT_EQ(cc_fonts_register_bytes(f.tok, f.w, b.data(), b.size()), CC_OK); }
  }
  static Json video(double x, double y, int widthPercent = 60) {
    Json d = createDocument(Kind::Video, "2026-12-12");
    d["canvas"]["height"] = 1920; d["canvas"]["aspectRatio"] = "9/16";
    d["overlay"]["widthPercent"] = widthPercent;
    for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Rains return to Kampala";
    d["video"]["captionX"] = x; d["video"]["captionY"] = y;
    auto v = validateDesign(d);
    EXPECT_TRUE(v.ok) << v.error;
    return v.doc;
  }
  static Json photo(double x, double y) {
    Json d = createDocument(Kind::PhotoGraphic, "2026-12-12");
    d["overlay"]["widthPercent"] = 60;
    d["overlay"]["centerX"] = x; d["overlay"]["centerY"] = y;
    auto v = validateDesign(d);
    EXPECT_TRUE(v.ok) << v.error;
    return v.doc;
  }
  // Source-over of premultiplied layers, the way Flutter composites the drag stack.
  static void over(Bitmap& dst, const Bitmap& src) { composite(dst, src); }
  static int maxDiff(const Bitmap& a, const Bitmap& b, size_t* bad = nullptr, int tol = 3) {
    EXPECT_EQ(a.w, b.w); EXPECT_EQ(a.h, b.h);
    int m = 0; size_t n = 0;
    for (size_t i = 0; i < std::min(a.px.size(), b.px.size()); ++i) { int d = std::abs(int(a.px[i]) - int(b.px[i])); m = std::max(m, d); if (d > tol) ++n; }
    if (bad) *bad = n;
    return m;
  }
};
}  // namespace

TEST_F(Drag, DefaultsKeepExistingPosition) {
  Json d = createDocument(Kind::Video, "2026-12-12");
  EXPECT_DOUBLE_EQ(d["video"]["captionX"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(d["video"]["captionY"].get<double>(), 0.7);
  // An old saved video design without captionX/captionY loads at the historic default (centre, 70%).
  Json old = d; old["video"].erase("captionX"); old["video"].erase("captionY");
  auto v = validateDesign(old);
  ASSERT_TRUE(v.ok) << v.error;
  EXPECT_DOUBLE_EQ(v.doc["video"]["captionX"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(v.doc["video"]["captionY"].get<double>(), 0.7);
  Layout L = computeLayout(v.doc, defaultShaper());
  EXPECT_NEAR(L.cardX + L.cardW / 2, L.frameW / 2, 0.5);
  EXPECT_NEAR(L.cardY, std::clamp(0.7f * L.frameH - L.cardH / 2, L.minCardY, L.maxCardY), 0.5);
  // A photo design that never had centerX/centerY still positions from topPercent.
  Json p = createDocument(Kind::PhotoGraphic, "2026-12-12");
  Layout P = computeLayout(p, defaultShaper());
  EXPECT_NEAR(P.cardY, std::clamp(p["overlay"]["topPercent"].get<float>() / 100.f * P.frameH, 0.f, P.frameH - P.cardH), 0.5);
}

TEST_F(Drag, FreeHorizontalAndVerticalPlacement) {
  Layout L = computeLayout(video(0.3, 0.35), defaultShaper());
  EXPECT_NEAR(L.cardX + L.cardW / 2, 0.3f * L.frameW, 0.5);
  EXPECT_NEAR(L.cardY + L.cardH / 2, 0.35f * L.frameH, 0.5);
  Layout R = computeLayout(video(0.7, 0.55), defaultShaper());
  EXPECT_NEAR(R.cardX - L.cardX, 0.4f * L.frameW, 0.5);
  EXPECT_NEAR(R.cardY - L.cardY, 0.2f * L.frameH, 1.0);
  Layout P = computeLayout(photo(0.32, 0.6), defaultShaper());
  EXPECT_NEAR(P.cardX + P.cardW / 2, 0.32f * P.frameW, 0.5);
  EXPECT_NEAR(P.cardY + P.cardH / 2, 0.6f * P.frameH, 0.5);
  // Text blocks travel with the card.
  for (auto& b : R.blocks) if (b.insideCard) { EXPECT_FLOAT_EQ(b.x, R.cardX); EXPECT_GE(b.y, R.cardY); }
}

TEST_F(Drag, ClampsInsideFrameAndExposesDragBounds) {
  for (auto [x, y] : std::vector<std::pair<double, double>>{{0, 0}, {1, 1}, {0, 1}, {1, 0}}) {
    Layout L = computeLayout(video(x, y), defaultShaper());
    EXPECT_GE(L.cardX, 0.f); EXPECT_LE(L.cardX + L.cardW, L.frameW + 0.01f);
    EXPECT_GE(L.cardY, 0.f); EXPECT_LE(L.cardY + L.cardH, L.frameH + 0.01f);
    EXPECT_FLOAT_EQ(L.cardX, x < 0.5 ? L.minCardX : L.maxCardX);
    EXPECT_FLOAT_EQ(L.cardY, y < 0.5 ? L.minCardY : L.maxCardY);
  }
  Layout L = computeLayout(video(0.5, 0.5), defaultShaper());
  EXPECT_FLOAT_EQ(L.minCardX, 0); EXPECT_FLOAT_EQ(L.maxCardX, L.frameW - L.cardW);
  EXPECT_FLOAT_EQ(L.minCardY, 0); EXPECT_FLOAT_EQ(L.maxCardY, L.frameH - L.cardH);
  Json j = layoutToJson(L);
  ASSERT_TRUE(j.contains("drag"));
  EXPECT_FLOAT_EQ(j["drag"]["maxX"].get<float>(), L.maxCardX);
  EXPECT_FLOAT_EQ(j["drag"]["maxY"].get<float>(), L.maxCardY);
  // Content-height text cards are not movable: zero-size bounds.
  Layout C = computeLayout(createDocument(Kind::CaptionCard, "2026-12-12"), defaultShaper());
  EXPECT_FLOAT_EQ(C.maxCardX, 0); EXPECT_FLOAT_EQ(C.maxCardY, 0);
}

TEST_F(Drag, PositionSurvivesSaveTemplateAndFileRoundTrip) {
  Json d = video(0.27, 0.41);
  auto file = parseDesignFile(designFile(d).dump());
  ASSERT_TRUE(file.ok) << file.error;
  EXPECT_DOUBLE_EQ(file.doc["video"]["captionX"].get<double>(), 0.27);
  EXPECT_DOUBLE_EQ(file.doc["video"]["captionY"].get<double>(), 0.41);
  Json p = photo(0.31, 0.66);
  auto pv = validateDesign(Json::parse(p.dump()));
  ASSERT_TRUE(pv.ok);
  EXPECT_DOUBLE_EQ(pv.doc["overlay"]["centerX"].get<double>(), 0.31);
  EXPECT_DOUBLE_EQ(pv.doc["overlay"]["centerY"].get<double>(), 0.66);
  // One atomic, undoable edit for X and Y together.
  EditableDocument ed(video(0.5, 0.7));
  ed.beginGroup(); ed.set("/video/captionX", 0.2); ed.set("/video/captionY", 0.3); ed.endGroup();
  ASSERT_TRUE(ed.undo());
  EXPECT_DOUBLE_EQ(ed.json()["video"]["captionX"].get<double>(), 0.5);
  EXPECT_DOUBLE_EQ(ed.json()["video"]["captionY"].get<double>(), 0.7);
}

TEST_F(Drag, LayersCompositeToTheFullRender) {
  for (const Json& doc : {video(0.4, 0.6), photo(0.45, 0.5)}) {
    Renderer r(2);
    r.setAsset("__video_frame", "live");
    const float scale = 0.5f;
    Bitmap full; r.renderFull(doc, "2026-12-12", scale, full);
    Bitmap base, card, top;
    r.renderLayer(doc, "2026-12-12", scale, kLayerBackground | kLayerChromeUnder, base);
    r.renderLayer(doc, "2026-12-12", scale, kLayerCard, card);
    r.renderLayer(doc, "2026-12-12", scale, kLayerChromeOver, top);
    ASSERT_EQ(base.w, full.w); ASSERT_EQ(card.h, full.h);
    over(base, card); over(base, top);
    size_t bad = 0;
    int m = maxDiff(base, full, &bad);
    EXPECT_LE(m, 4) << doc["kind"];
    EXPECT_EQ(bad, 0u) << doc["kind"];
    Bitmap all; r.renderLayer(doc, "2026-12-12", scale, kLayerAll, all);
    EXPECT_LE(maxDiff(all, full), 2);
    // The card layer is transparent away from the card (the frame shows through while dragging).
    Layout L = computeLayout(doc, defaultShaper());
    int px = std::max(1, int(L.cardX * scale) - 40), py = std::max(1, int(L.cardY * scale) - 40);
    EXPECT_EQ(card.px[(size_t(py) * card.w + px) * 4 + 3], 0);
  }
}

TEST_F(Drag, TranslatedCardLayerMatchesTheCommittedRender) {
  // What the GPU shows mid-drag (card layer shifted by whole pixels) equals the render after commit.
  Renderer r(2);
  const float scale = 0.5f;
  Json a = video(0.4, 0.5), b = video(0.4 + 108.0 / 1080, 0.5 + 96.0 / 1920);  // +54 px, +48 px at 0.5x
  Layout La = computeLayout(a, defaultShaper()), Lb = computeLayout(b, defaultShaper());
  ASSERT_FLOAT_EQ(La.cardH, Lb.cardH);
  Bitmap ca, cb;
  r.renderLayer(a, "", scale, kLayerCard, ca);
  r.renderLayer(b, "", scale, kLayerCard, cb);
  int dx = int(std::lround((Lb.cardX - La.cardX) * scale)), dy = int(std::lround((Lb.cardY - La.cardY) * scale));
  EXPECT_EQ(dx, 54); EXPECT_EQ(dy, 48);
  Bitmap shifted; shifted.resize(ca.w, ca.h);
  composite(shifted, ca, dx, dy);
  size_t bad = 0;
  maxDiff(shifted, cb, &bad, 8);
  EXPECT_LT(bad, cb.px.size() / 2000) << "mismatched channels: " << bad;
}

TEST_F(Drag, CapiRendersLayersOnceAtPreviewSize) {
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  ASSERT_NE(d, nullptr);
  ASSERT_EQ(cc_document_set(d, "/video/captionX", "0.3"), CC_OK);
  ASSERT_EQ(cc_document_set(d, "/video/captionY", "0.4"), CC_OK);
  cc_renderer* r = cc_renderer_new(2);
  ASSERT_EQ(cc_renderer_set_asset(r, "__video_frame", "live"), CC_OK);
  const uint32_t mw = 270, mh = 480, stride = mw * 4;
  std::vector<uint8_t> full(stride * (mh + 1)), base(full.size()), card(full.size()), top(full.size());
  uint32_t w = 0, h = 0, w2 = 0, h2 = 0;
  ASSERT_EQ(cc_render_preview_rgba(r, d, mw, mh, full.data(), stride, &w, &h), CC_OK);
  uint64_t before = cc_renderer_overlay_rasterizations(r);
  ASSERT_EQ(cc_render_layers_rgba(r, d, mw, mh, base.data(), card.data(), top.data(), stride, &w2, &h2), CC_OK);
  EXPECT_EQ(cc_renderer_overlay_rasterizations(r), before);  // the cached full overlay is untouched
  EXPECT_EQ(w, w2); EXPECT_EQ(h, h2);
  Bitmap B, C, T, F;
  for (auto [bm, src] : std::vector<std::pair<Bitmap*, std::vector<uint8_t>*>>{{&B, &base}, {&C, &card}, {&T, &top}, {&F, &full}}) {
    bm->resize(int(w), int(h));
    for (uint32_t y = 0; y < h; ++y) std::memcpy(bm->row(int(y)), src->data() + y * stride, w * 4);
  }
  composite(B, C); composite(B, T);
  size_t bad = 0;
  EXPECT_LE(maxDiff(B, F, &bad), 4);
  EXPECT_EQ(bad, 0u);
  EXPECT_EQ(cc_render_layers_rgba(r, d, mw, mh, nullptr, card.data(), nullptr, 4, &w2, &h2), CC_ERR_INVALID_ARGUMENT);  // stride too small
  char* lj = cc_layout_json(d);
  Json j = Json::parse(lj); cc_string_free(lj);
  EXPECT_TRUE(j.contains("drag"));
  EXPECT_GT(j["drag"]["maxX"].get<double>(), 0);
  cc_renderer_free(r);
  cc_document_free(d);
}
