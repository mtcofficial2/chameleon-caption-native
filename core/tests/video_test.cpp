#include <gtest/gtest.h>
#include <algorithm>
#include <cstdlib>
#include "chameleon_core.h"
#include "video/lru_cache.hpp"
#include "video/video.hpp"
#include "test_util.hpp"
using namespace cc;

TEST(VideoPlan, CapsAt1080AndNeverUpscales) {
  Json v = validateDesign(createDocument(Kind::Video, "2026-12-12")).doc;
  auto p = planExport(v, 2160, 3840, 30);
  EXPECT_EQ(p.width, 1080); EXPECT_EQ(p.height, 1920); EXPECT_FALSE(p.limitedBySource);
  auto small = planExport(v, 360, 640, 30);
  EXPECT_EQ(small.width, 1080); EXPECT_EQ(small.height, 1920); EXPECT_TRUE(small.limitedBySource);
  v["video"]["exportQuality"] = "720";
  auto q = planExport(v, 1080, 1920, 30);
  EXPECT_EQ(q.width, 720); EXPECT_EQ(q.height, 1280);
  v["video"]["trimEnd"] = 500;
  EXPECT_TRUE(planExport(v, 1080, 1920, 600).trimLimited);
  EXPECT_EQ(exportBitrate(1080, 1920), 10000000);
}
TEST(VideoCache, LruRespectsByteBudget) {
  ByteLru<int> lru(10000);
  for (int i = 0; i < 100; ++i) lru.put(i, std::vector<uint8_t>(1000, uint8_t(i)));
  EXPECT_LE(lru.usedBytes(), 10000u);
  std::vector<uint8_t> out;
  EXPECT_TRUE(lru.get(99, out));
  EXPECT_FALSE(lru.get(0, out));
}
namespace {
struct FakeSource : FrameSource {
  int n = 0, total;
  explicit FakeSource(int t) : total(t) {}
  bool next(Bitmap& b, double& pts) override { if (n >= total) return false; std::fill(b.px.begin(), b.px.end(), uint8_t(n)); pts = n++ / 30.0; return true; }
  double duration() const override { return total / 30.0; }
};
struct FakeSink : FrameSink {
  int frames = 0; bool finished = false;
  bool write(const Bitmap&, double) override { ++frames; return true; }
  bool finish() override { finished = true; return true; }
};
}  // namespace
TEST(VideoPipeline, StreamsWithBoundedFramesAndTrims) {
  BitmapPool pool(3);
  Bitmap overlay; overlay.resize(108, 192);
  FakeSource src(300); FakeSink sink;
  std::atomic<bool> cancel{false};
  PipelineStats st;
  int r = runPipeline(src, sink, overlay, pool, 108, 192, 1.0, 5.0, cancel, nullptr, &st);
  EXPECT_EQ(r, 0);
  EXPECT_EQ(sink.frames, 120);  // 4 s at 30 fps
  EXPECT_TRUE(sink.finished);
  EXPECT_LE(st.allocatedBuffers, 3u);
}
TEST(VideoPipeline, Cancellation) {
  BitmapPool pool(2);
  Bitmap overlay; overlay.resize(16, 16);
  FakeSource src(100000); FakeSink sink;
  std::atomic<bool> cancel{false};
  int r = runPipeline(src, sink, overlay, pool, 16, 16, 0, 0, cancel, [&](double) { if (sink.frames > 10) cancel = true; }, nullptr);
  EXPECT_EQ(r, 5);
  EXPECT_FALSE(sink.finished);
}
#if defined(CC_FFMPEG_EXE)
TEST(VideoFfmpeg, EndToEndMp4Export) {
  std::string src = tmpPath("src.mp4"), dst = tmpPath("out.mp4");
  std::string cmd = std::string(CC_FFMPEG_EXE) + " -y -loglevel error -f lavfi -i testsrc=size=360x640:rate=30 -t 3 -pix_fmt yuv420p " + src;
  ASSERT_EQ(std::system(cmd.c_str()), 0);
  cc_video_info info{};
  ASSERT_EQ(cc_video_probe(src.c_str(), &info), CC_OK);
  EXPECT_EQ(info.width, 360);
  cc_document* d = cc_document_new(CC_KIND_VIDEO);
  cc_document_set(d, "/video/trimStart", "1");
  cc_renderer* r = cc_renderer_new(3);
  cc_export_job* job = cc_video_export_start(r, d, src.c_str(), dst.c_str(), nullptr, nullptr, nullptr);
  ASSERT_NE(job, nullptr);
  EXPECT_EQ(cc_export_job_wait(job), 0);
  cc_export_job_free(job);
  cc_video_info out{};
  ASSERT_EQ(cc_video_probe(dst.c_str(), &out), CC_OK);
  EXPECT_EQ(out.width, 1080);   // captions stay sharp on the 1080 canvas
  EXPECT_EQ(out.height, 1920);
  EXPECT_NEAR(out.duration_s, 2.0, 0.3);
  cc_renderer_free(r); cc_document_free(d);
}
#endif
