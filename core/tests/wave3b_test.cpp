#include <gtest/gtest.h>
#include <vector>
#include "document/history.hpp"
#include "render/renderer.hpp"
#include "test_util.hpp"
using namespace cc;

// v2.2.1 Wave 3B: rotate 90 / flip H / flip V of the main background photo or video frame.
namespace {
Json photoDoc() {
  Json d = createDocument(Kind::PhotoGraphic, "2026-12-13");
  for (auto& b : d["blocks"]) if (b["role"] == "headline") b["text"] = "Rotate and flip";
  auto v = validateDesign(d); EXPECT_TRUE(v.ok) << v.error; return v.doc;
}
Image grid(int w, int h) {
  Image im; im.w = w; im.h = h; im.px.resize(static_cast<size_t>(w) * h * 4);
  for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) {
    uint8_t* p = im.px.data() + (static_cast<size_t>(y) * w + x) * 4;
    p[0] = static_cast<uint8_t>(x); p[1] = static_cast<uint8_t>(y); p[2] = 0; p[3] = 255;
  }
  return im;
}
std::pair<int, int> at(const Image& im, int x, int y) { const uint8_t* p = im.px.data() + (static_cast<size_t>(y) * im.w + x) * 4; return {p[0], p[1]}; }
const uint8_t* px(const Bitmap& b, int x, int y) { return b.px.data() + (static_cast<size_t>(y) * b.w + x) * 4; }
}  // namespace

TEST(Wave3B, BgTransformSchemaIsOptionalAndNormalized) {
  Json d = photoDoc();
  EXPECT_FALSE(d.contains("bgTransform"));
  EXPECT_TRUE(bgTransformIsIdentity(bgTransformOf(d)));
  d["bgTransform"] = Json{{"rotation", 450}, {"flipH", true}, {"flipV", "yes"}};
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  EXPECT_EQ(v.doc["bgTransform"]["rotation"], 90);
  EXPECT_EQ(v.doc["bgTransform"]["flipH"], true);
  EXPECT_EQ(v.doc["bgTransform"]["flipV"], false);
  d["bgTransform"] = Json{{"rotation", -90}};
  v = validateDesign(d); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["bgTransform"]["rotation"], 270);
  auto t = bgTransformOf(v.doc); EXPECT_EQ(t.rotation, 270); EXPECT_FALSE(t.flipH);
  Json card = createDocument(Kind::CaptionCard, "2026-12-13");
  card["bgTransform"] = Json{{"rotation", 90}};
  v = validateDesign(card); ASSERT_TRUE(v.ok);
  EXPECT_FALSE(v.doc.contains("bgTransform"));  // text cards have no background media
  Json vid = createDocument(Kind::Video, "2026-12-13");
  vid["bgTransform"] = Json{{"rotation", 180}, {"flipV", true}};
  v = validateDesign(vid); ASSERT_TRUE(v.ok);
  EXPECT_EQ(v.doc["bgTransform"]["rotation"], 180);
  EXPECT_EQ(v.doc["bgTransform"]["flipV"], true);
}

TEST(Wave3B, TransformImageRotatesClockwiseThenMirrors) {
  Image src = grid(3, 2);  // pixel (x, y) stores r = x, g = y
  BgTransform r90; r90.rotation = 90;
  auto a = transformImage(src, r90);
  ASSERT_EQ(a->w, 2); ASSERT_EQ(a->h, 3);
  EXPECT_EQ(at(*a, 0, 0), std::make_pair(0, 1));  // clockwise: the bottom-left corner becomes the top-left
  EXPECT_EQ(at(*a, 1, 0), std::make_pair(0, 0));  // the top-left becomes the top-right
  EXPECT_EQ(at(*a, 1, 2), std::make_pair(2, 0));
  BgTransform r180; r180.rotation = 180;
  auto b = transformImage(src, r180);
  EXPECT_EQ(at(*b, 0, 0), std::make_pair(2, 1));
  BgTransform r270; r270.rotation = 270;
  auto c = transformImage(src, r270);
  ASSERT_EQ(c->w, 2);
  EXPECT_EQ(at(*c, 0, 0), std::make_pair(2, 0));  // counter-clockwise: the top-right becomes the top-left
  BgTransform fh; fh.flipH = true;
  auto e = transformImage(src, fh);
  EXPECT_EQ(at(*e, 0, 0), std::make_pair(2, 0));
  BgTransform fv; fv.flipV = true;
  auto f = transformImage(src, fv);
  EXPECT_EQ(at(*f, 0, 0), std::make_pair(0, 1));
  BgTransform both; both.rotation = 90; both.flipH = true;  // rotate, then mirror the rotated picture
  auto g = transformImage(src, both);
  EXPECT_EQ(at(*g, 0, 0), std::make_pair(0, 0));
  EXPECT_EQ(at(*g, 1, 0), std::make_pair(0, 1));
}

TEST(Wave3B, StillRenderAppliesFlipAndRotation) {
  Renderer r(2);
  Bitmap bm; bm.resize(200, 200);  // left half red, right half blue
  for (int y = 0; y < bm.h; ++y) for (int x = 0; x < bm.w; ++x) {
    uint8_t* p = bm.row(y) + x * 4; bool left = x < 100; bool top = y < 100;
    p[0] = left ? 255 : 0; p[1] = top ? 255 : 0; p[2] = left ? 0 : 255; p[3] = 255;
  }
  std::string path = tmpPath("w3b_photo.png");
  ASSERT_TRUE(writePng(bm, path));
  r.setAsset("img3b", path);
  Json d = photoDoc();
  d["canvas"]["background"]["assetId"] = "img3b";
  d["canvas"]["background"]["scrim"] = false;
  d["canvas"]["background"]["fit"] = "contain";
  d["canvas"]["aspectRatio"] = "1:1"; d["canvas"]["mode"] = "fixed"; d["canvas"]["height"] = 1080;
  auto v = validateDesign(d); ASSERT_TRUE(v.ok) << v.error;
  auto render = [&](const Json& doc) { Bitmap b; r.renderLayer(doc, "2026-12-13", 0.25f, kLayerBackground, b); return b; };
  Bitmap plain = render(v.doc);
  ASSERT_GT(plain.w, 20);
  int qx = plain.w / 4, qy = plain.h / 4;
  EXPECT_GT(px(plain, qx, qy)[0], 200);  // top-left is red + green
  Json flipped = v.doc; flipped["bgTransform"] = Json{{"rotation", 0}, {"flipH", true}, {"flipV", false}};
  Bitmap fb = render(validateDesign(flipped).doc);
  EXPECT_LT(px(fb, qx, qy)[0], 40);    // mirrored: blue on the left now
  EXPECT_GT(px(fb, qx, qy)[2], 200);
  Json rot = v.doc; rot["bgTransform"] = Json{{"rotation", 90}, {"flipH", false}, {"flipV", false}};
  Bitmap rb = render(validateDesign(rot).doc);
  // clockwise: the left (red) half moves to the top; the top (green) half moves to the right
  EXPECT_GT(px(rb, rb.w * 3 / 4, qy)[0], 200);
  EXPECT_GT(px(rb, rb.w * 3 / 4, qy)[1], 200);
  EXPECT_LT(px(rb, qx, rb.h * 3 / 4)[0], 40);
  EXPECT_LT(px(rb, qx, rb.h * 3 / 4)[1], 40);
}

TEST(Wave3B, TemplatesKeepTheProjectsBgTransform) {
  Json d = photoDoc();
  d["bgTransform"] = Json{{"rotation", 270}, {"flipH", false}, {"flipV", true}};
  d = validateDesign(d).doc;
  Json tmpl = photoDoc();
  Json out = applyTemplate(d, tmpl);
  ASSERT_TRUE(out.contains("bgTransform"));
  EXPECT_EQ(out["bgTransform"]["rotation"], 270);
  EXPECT_EQ(out["bgTransform"]["flipV"], true);
}
