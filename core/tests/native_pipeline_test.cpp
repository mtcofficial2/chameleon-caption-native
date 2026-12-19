#include <gtest/gtest.h>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>
#include "audio/audio_stream.hpp"
#include "chameleon_core.h"
#include "common/image_ops.hpp"
#include "render/dynamic_overlay.hpp"
using namespace cc;
using namespace cc::audio;

TEST(NativePipeline, CropRgbaCopiesRect) {
  std::vector<uint8_t> src(8 * 6 * 4);
  for (int y = 0; y < 6; ++y)
    for (int x = 0; x < 8; ++x) {
      uint8_t* p = src.data() + (y * 8 + x) * 4;
      p[0] = static_cast<uint8_t>(x);
      p[1] = static_cast<uint8_t>(y);
      p[2] = 9;
      p[3] = 255;
    }
  std::vector<uint8_t> dst(3 * 2 * 4);
  ASSERT_TRUE(cropRgba(src.data(), 8, 6, 2, 1, 3, 2, dst.data()));
  EXPECT_EQ(dst[0], 2);
  EXPECT_EQ(dst[1], 1);
  EXPECT_EQ(dst[8], 4);
  EXPECT_FALSE(cropRgba(src.data(), 8, 6, 7, 0, 3, 2, dst.data()));
  std::vector<uint8_t> capi(3 * 2 * 4);
  EXPECT_EQ(cc_crop_rgba(src.data(), 8, 6, 2, 1, 3, 2, capi.data()), 0);
  EXPECT_EQ(capi[0], 2);
}

TEST(NativePipeline, PaletteFindsSaturatedAccents) {
  std::vector<uint8_t> img(40 * 40 * 4, 255);
  for (int i = 0; i < 40 * 40; ++i) {
    img[i * 4] = 220;
    img[i * 4 + 1] = 30;
    img[i * 4 + 2] = 40;
  }
  auto cols = extractPalette(img.data(), 40, 40, 5);
  ASSERT_FALSE(cols.empty());
  EXPECT_EQ(cols[0][0], '#');
  char* json = cc_extract_palette_json(img.data(), 40, 40, 3);
  ASSERT_NE(json, nullptr);
  EXPECT_NE(std::string(json).find('#'), std::string::npos);
  cc_string_free(json);
}

TEST(NativePipeline, MixFadeLimiterAndWaveformBars) {
  MixRequest req;
  req.clipVolume = 1;
  req.fadeIn = 0.1;
  req.fadeOut = 0.1;
  req.waveform = true;
  req.bgVolume = 0.25;
  std::vector<float> clip(44100 * 2, 0.2f), voice(44100 * 2, 0.05f), music(44100 * 2, 0.1f);
  auto r = mixDecoded(req, clip, voice, music);
  ASSERT_TRUE(r.ok);
  ASSERT_FALSE(r.bars.empty());
  EXPECT_EQ(r.bars.size() % kWaveBars, 0u);
  for (float b : r.bars) {
    EXPECT_GE(b, 0.f);
    EXPECT_LE(b, 1.f);
  }
  std::vector<int16_t> pcm(8);
  std::vector<float> hot(8, 1.3f);
  finishChunk(hot.data(), pcm.data(), 4, 1.f, 0.0, 1.0, 0.0, 0.0);
  for (auto s : pcm) EXPECT_LE(std::abs(int(s)), 32767);
  uint8_t packed[8];
  int16_t src[4] = {1, -2, 3, -4};
  packI16le(src, 2, packed);
  EXPECT_EQ(packed[0], 1);
}

TEST(NativePipeline, WaveformEnvelopeCApi) {
  std::vector<float> mono(44100, 0.f);
  for (int i = 22050; i < 44100; ++i) mono[static_cast<size_t>(i)] = 0.6f;
  std::vector<float> out(60 * 28);
  const int n = cc_waveform_envelope_f32(mono.data(), 44100, 44100, 30, 28, out.data(), static_cast<int>(out.size()));
  EXPECT_EQ(n, 30 * 28);
  double silent = 0, loud = 0;
  for (int i = 0; i < 10 * 28; ++i) silent += out[static_cast<size_t>(i)];
  for (int i = 20 * 28; i < 30 * 28; ++i) loud += out[static_cast<size_t>(i)];
  EXPECT_LT(silent, loud);
}

TEST(NativePipeline, TickerUvScrollAndWaveformBars) {
  EXPECT_NEAR(tickerSpeedPx("slow", 1000), 80.0, 1e-9);
  EXPECT_NEAR(tickerOffset(1.0, 100.0, 250.0), 100.0, 1e-9);
  EXPECT_NEAR(tickerOffset(3.0, 100.0, 250.0), 50.0, 1e-9);
  float u0 = 0, u1 = 0;
  tickerUv(50, 200, 100, u0, u1);
  EXPECT_NEAR(u0, 0.25f, 1e-5);
  EXPECT_NEAR(u1, 0.75f, 1e-5);
  std::vector<float> levels(28, 0.8f);
  auto bars = waveformBars(levels.data(), 28, 0, 1080, 80, "bars");
  ASSERT_EQ(bars.size(), 28u);
  EXPECT_GT(bars[0].b, bars[0].t);
  std::vector<uint8_t> strip(1080 * 80 * 4);
  rasterWaveform(levels.data(), 28, 0, 1080, 80, "mirror", 0xFFFFFFFFu, strip.data());
  int opaque = 0;
  for (size_t i = 3; i < strip.size(); i += 4) opaque += strip[i] > 0;
  EXPECT_GT(opaque, 100);
}

TEST(NativePipeline, TickerStripRasterAndSubtitleDirtyRect) {
  const int w = 320, h = tickerBarH(640);
  std::vector<uint8_t> dst(static_cast<size_t>(w * h * 4));
  double loop = 0;
  rasterTickerStrip("HELLO • WORLD", "LIVE", w, h, 0xFFD92D20u, 0xFFFFFFFFu, dst.data(), &loop);
  EXPECT_GT(loop, 10.0);
  EXPECT_EQ(dst[3], 255);
  int x = 0, y = 0, dw = 0, dh = 0;
  subtitleDirtyRect(1080, 1920, 0.82, 1.0, &x, &y, &dw, &dh);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(dw, 1080);
  EXPECT_GT(dh, 20);
  EXPECT_GE(y, 0);
  EXPECT_LE(y + dh, 1920);
}

TEST(NativePipeline, TickerLoopGeometryKeepsLabelSeparate) {
  const int barH = tickerBarH(1080);
  const int loopW = tickerLoopWidth("HELLO WORLD", barH);
  EXPECT_GT(loopW, 8);
  std::vector<uint8_t> loop(static_cast<size_t>(loopW) * barH * 4);
  double loopPx = 0;
  rasterTickerLoop("HELLO WORLD", barH, 0xFFD92D20u, 0xFFFFFFFFu, loop.data(), loopW, &loopPx);
  EXPECT_NEAR(loopPx, static_cast<double>(loopW), 2.0);
  EXPECT_EQ(loop[3], 255);
  const int labW = tickerLabelWidth("LIVE", barH);
  EXPECT_GT(labW, 8);
  EXPECT_LT(labW, loopW + 200);
  std::vector<uint8_t> badge(static_cast<size_t>(labW) * barH * 4);
  rasterTickerLabel("LIVE", barH, 0xFFD92D20u, 0xFFFFFFFFu, badge.data(), labW);
  EXPECT_EQ(badge[3], 255);
  float u0 = 0, u1 = 0;
  tickerUv(loopPx * 0.25, loopPx, 1080, u0, u1);
  EXPECT_NEAR(u0, 0.25f, 1e-4);
  EXPECT_GT(u1, u0);
}

TEST(NativePipeline, TrimDropFreezeSilenceAndVoiceWindow) {
  EXPECT_EQ(firstKeptFrame(0, 0, 44100, 100), 0);
  EXPECT_GT(firstKeptFrame(0, 100000, 44100, 10000), 4000);
  std::vector<float> kept;
  std::vector<float> src(20, 0.5f);
  appendKeptStereo(kept, src.data(), 10, 0, 1000, 3000, 8000);
  EXPECT_EQ(kept.size() / 2, 6u);  // 3ms..8ms at 1 kHz keeps frames 3..8

  std::vector<float> clip(44100 * 2, 0.4f);
  auto frozen = insertFreezeSilence(clip, {{500000, 250000}}, 44100);
  EXPECT_EQ(frozen.size() / 2, 44100u + 44100u / 4);
  const size_t mid = (44100 / 2 + 100) * 2;
  EXPECT_FLOAT_EQ(frozen[mid], 0.f);
  EXPECT_FLOAT_EQ(frozen[100], 0.4f);

  std::vector<float> bus(1000 * 2, 0.f);
  std::vector<float> voice(800 * 2, 0.2f);
  const size_t wrote = mixVoiceWindow(bus, voice, 100000, 200000, 500000, 1.f, 1000);
  EXPECT_EQ(wrote, 300u);
  EXPECT_FLOAT_EQ(bus[100 * 2], 0.2f);
  EXPECT_FLOAT_EQ(bus[0], 0.f);
}
