#include <gtest/gtest.h>
#include <cmath>
#include <random>
#include <vector>
#include "audio/audio_dsp.hpp"
#include "chameleon_core.h"
using namespace cc::audio;

// Wave 2 Phase D: pure on-device audio DSP.
namespace {
constexpr int kRate = 44100;
constexpr double kPi = 3.14159265358979323846;
std::vector<float> sine(double hz, double sec, double amp, int ch = 1) {
  size_t n = static_cast<size_t>(sec * kRate);
  std::vector<float> v(n * ch);
  for (size_t i = 0; i < n; ++i) for (int c = 0; c < ch; ++c) v[i * ch + c] = static_cast<float>(amp * std::sin(2 * kPi * hz * i / kRate));
  return v;
}
double rms(const std::vector<float>& v, size_t a = 0, size_t b = 0) {
  if (b == 0 || b > v.size()) b = v.size();
  double s = 0; for (size_t i = a; i < b; ++i) s += double(v[i]) * v[i];
  return std::sqrt(s / std::max<size_t>(1, b - a));
}
// Fundamental by zero crossings (mono) over the steady middle part.
double freqOf(const std::vector<float>& v, int ch = 1) {
  size_t n = v.size() / ch, a = n / 5, b = n * 4 / 5; int z = 0;
  for (size_t i = a + 1; i < b; ++i) if ((v[(i - 1) * ch] < 0) != (v[i * ch] < 0)) ++z;
  return z / 2.0 / (double(b - a) / kRate);
}
}  // namespace

TEST(AudioDsp, WsolaKeepsLengthPitchAndLevel) {
  for (int ch : {1, 2}) {
    auto in = sine(220, 2.0, 0.5, ch);
    size_t frames = in.size() / ch;
    for (double sp : {0.75, 1.0, 1.5, 2.0}) {
      auto out = timeStretch(in.data(), frames, ch, kRate, sp);
      size_t want = static_cast<size_t>(std::llround(frames / sp));
      EXPECT_EQ(out.size(), want * ch) << sp;
      float pk = 0; for (float x : out) { ASSERT_TRUE(std::isfinite(x)); pk = std::max(pk, std::abs(x)); }
      EXPECT_LE(pk, 0.62f) << sp;  // no clipping / overshoot
      EXPECT_NEAR(freqOf(out, ch), 220.0, 4.0) << "speed " << sp << " ch " << ch;  // pitch preserved
      std::vector<float> mid(out.begin() + out.size() / 5, out.begin() + out.size() * 4 / 5);
      EXPECT_NEAR(rms(mid), 0.5 / std::sqrt(2.0), 0.06) << sp;
    }
  }
  // speed 1.0 is bit-exact
  auto in = sine(440, 0.5, 0.3);
  auto same = timeStretch(in.data(), in.size(), 1, kRate, 1.0);
  ASSERT_EQ(same.size(), in.size());
  for (size_t i = 0; i < in.size(); ++i) ASSERT_EQ(same[i], in[i]);
  // 16-bit helper + clamped speed
  std::vector<int16_t> s16(kRate, 1000);
  EXPECT_EQ(timeStretch16(s16.data(), s16.size(), 1, kRate, 5.0).size(), size_t(kRate / 2));
}

TEST(AudioDsp, WsolaStreamingMatchesChunks) {
  auto in = sine(330, 1.0, 0.4);
  cc_audio* h = cc_wsola_create(1, kRate, 1.5);
  ASSERT_NE(h, nullptr);
  std::vector<float> out, tmp(777);
  for (size_t off = 0; off < in.size(); off += 500) {
    cc_wsola_push(h, in.data() + off, std::min<size_t>(500, in.size() - off));
    size_t g; while ((g = cc_wsola_pull(h, tmp.data(), tmp.size())) > 0) out.insert(out.end(), tmp.begin(), tmp.begin() + g);
  }
  cc_wsola_finish(h);
  size_t g; while ((g = cc_wsola_pull(h, tmp.data(), tmp.size())) > 0) out.insert(out.end(), tmp.begin(), tmp.begin() + g);
  cc_audio_free(h);
  EXPECT_NEAR(double(out.size()), in.size() / 1.5, 2500.0);
  EXPECT_NEAR(freqOf(out), 330.0, 5.0);
}

TEST(AudioDsp, DuckerDipsDuringSpeechAndRecovers) {
  // 1 s silence, 1 s speech burst, 2 s silence
  std::vector<float> sp(4 * kRate, 0.0f);
  for (int i = kRate; i < 2 * kRate; ++i) sp[i] = static_cast<float>(0.3 * std::sin(2 * kPi * 200 * i / kRate));
  std::vector<float> g(sp.size());
  Ducker d(kRate, -12);
  d.process(sp.data(), 1, sp.size(), g.data());
  EXPECT_NEAR(g[kRate - 1], 1.0, 1e-6);                 // untouched before speech
  EXPECT_GT(g[kRate + kRate / 200], 0.85);                // attack is smooth, not instant (5 ms in)
  EXPECT_NEAR(g[kRate + kRate / 2], dbToLin(-12), 0.02);  // fully ducked mid-burst
  EXPECT_LT(g[2 * kRate + kRate / 20], 0.5);              // hold + release: still low 50 ms after speech
  EXPECT_GT(g[4 * kRate - 1], 0.97);                      // recovered during the pause
  double maxStep = 0; for (size_t i = 1; i < g.size(); ++i) maxStep = std::max(maxStep, double(std::abs(g[i] - g[i - 1])));
  EXPECT_LT(maxStep, 0.002);                              // no zipper steps
  // release (250 ms) is slower than attack (40 ms)
  size_t down = 0, up = 0;
  for (size_t i = kRate; i < 2u * kRate; ++i) if (g[i] > 0.5) ++down;
  for (size_t i = 2u * kRate; i < g.size(); ++i) if (g[i] < 0.5) ++up;
  EXPECT_LT(down, up);
}

TEST(AudioDsp, HighPassRemovesRumbleKeepsVoice) {
  auto lo = sine(30, 1.0, 0.5), hi = sine(1000, 1.0, 0.5);
  HighPass(1, kRate).process(lo.data(), lo.size());
  HighPass(1, kRate).process(hi.data(), hi.size());
  EXPECT_LT(linToDb(rms(lo, kRate / 2) / (0.5 / std::sqrt(2.0))), -12.0);
  EXPECT_NEAR(linToDb(rms(hi, kRate / 2) / (0.5 / std::sqrt(2.0))), 0.0, 0.5);
}

TEST(AudioDsp, DenoiserLowersNoiseFloorKeepsSpeech) {
  std::mt19937 rng(7); std::normal_distribution<float> n(0, 0.003f);  // ~ -50 dBFS hiss
  std::vector<float> v(4 * kRate);
  for (size_t i = 0; i < v.size(); ++i) {
    v[i] = n(rng);
    if (i >= 2u * kRate && i < 3u * kRate) v[i] += static_cast<float>(0.25 * std::sin(2 * kPi * 300 * i / kRate));
  }
  auto ref = v;
  Denoiser(1, kRate).process(v.data(), v.size());
  double noiseIn = rms(ref, kRate, 2 * kRate), noiseOut = rms(v, kRate, 2 * kRate);
  EXPECT_LT(linToDb(noiseOut / noiseIn), -8.0);
  double spIn = rms(ref, 2 * kRate + kRate / 10, 3 * kRate), spOut = rms(v, 2 * kRate + kRate / 10, 3 * kRate);
  EXPECT_NEAR(linToDb(spOut / spIn), 0.0, 1.0);
}

TEST(AudioDsp, NormalizerHitsTargetWithoutClipping) {
  // quiet "speech": 300 Hz bursts at -36 dBFS with pauses
  std::vector<int16_t> pcm(6 * kRate * 2);
  for (size_t i = 0; i < pcm.size() / 2; ++i) {
    bool on = (i / (kRate / 2)) % 2 == 0;
    auto s = static_cast<int16_t>(on ? 520 * std::sin(2 * kPi * 300 * i / kRate) : 0);
    pcm[i * 2] = s; pcm[i * 2 + 1] = s;
  }
  cleanupPcm16(pcm, 2, kRate);
  std::vector<float> f(pcm.size()); for (size_t i = 0; i < f.size(); ++i) f[i] = pcm[i] / 32768.0f;
  LoudnessMeter m(2, kRate); m.add(f.data(), f.size() / 2);
  EXPECT_NEAR(m.integratedLufs(), kTargetLufs, 1.5);
  int pk = 0; for (auto s : pcm) pk = std::max(pk, std::abs(int(s)));
  EXPECT_LE(pk, int(32767 * dbToLin(kCeilingDb)) + 1);
  // a hot signal is pulled under the -1 dBFS ceiling, never above +-32767
  std::vector<int16_t> hot(kRate * 2);
  for (size_t i = 0; i < hot.size(); ++i) hot[i] = static_cast<int16_t>(32000 * std::sin(2 * kPi * 150 * (i / 2) / kRate));
  cleanupPcm16(hot, 2, kRate, CleanupOptions{true, true, false});
  for (auto s : hot) ASSERT_LE(std::abs(int(s)), int(32767 * dbToLin(kCeilingDb)) + 1);
  EXPECT_DOUBLE_EQ(normalizeGain(-100), 1.0);
  EXPECT_NEAR(linToDb(normalizeGain(-26)), 10.0, 1e-9);
  EXPECT_NEAR(Limiter::kneeGainDb(-10, -1, 2), 0.0, 1e-12);
  EXPECT_NEAR(Limiter::kneeGainDb(5, -1, 2), -6.0, 1e-12);
}

TEST(AudioDsp, WaveformBarsNormalizedSilentVsLoud) {
  WaveformAnalyzer a(kRate, 10); EXPECT_EQ(a.bars(), kBarsMin);
  WaveformAnalyzer b(kRate, 99); EXPECT_EQ(b.bars(), kBarsMax);
  std::mt19937 rng(3); std::uniform_real_distribution<float> u(-0.7f, 0.7f);
  std::vector<float> v(2 * kRate, 0.0f);
  for (size_t i = kRate; i < v.size(); ++i) v[i] = u(rng);
  auto env = waveformEnvelope(v.data(), v.size(), kRate, 30, 28);
  ASSERT_EQ(env.size(), size_t(60 * 28));
  for (float x : env) { ASSERT_GE(x, 0.0f); ASSERT_LE(x, 1.0f); }
  double silent = 0, loud = 0;
  for (int f = 2; f < 25; ++f) for (int k = 0; k < 28; ++k) silent += env[f * 28 + k];
  for (int f = 40; f < 60; ++f) for (int k = 0; k < 28; ++k) loud += env[f * 28 + k];
  EXPECT_EQ(silent, 0.0);
  EXPECT_GT(loud / (20 * 28), 0.5);
  cc_audio* w = cc_waveform_create(kRate, 32);
  std::vector<float> bars(32, -1);
  cc_waveform_frame(w, v.data() + kRate, size_t(cc_waveform_window(w)), bars.data());
  for (float x : bars) EXPECT_GT(x, 0.0f);
  cc_audio_free(w);
}

TEST(AudioDsp, NativeResampleMixFadeLimiter) {
  // 96 kHz stereo ramp resampled to 44.1 kHz stays continuous and shorter.
  constexpr int srcRate = 96000, dstRate = 44100, srcFrames = 9600;
  std::vector<int16_t> src(static_cast<size_t>(srcFrames) * 2);
  for (int i = 0; i < srcFrames; ++i) {
    src[static_cast<size_t>(i * 2)] = static_cast<int16_t>(i % 2000);
    src[static_cast<size_t>(i * 2 + 1)] = static_cast<int16_t>(-(i % 2000));
  }
  LinearResampler rs;
  rs.reset(srcRate, 2, dstRate, 2, 1.0);
  rs.pushI16(src.data(), srcFrames, 2);
  std::vector<float> out(8000 * 2);
  const int got = rs.pullFloat(out.data(), 8000);
  EXPECT_GT(got, 4000);
  EXPECT_LT(got, 5000);
  for (int i = 0; i < got * 2; ++i) ASSERT_TRUE(std::isfinite(out[static_cast<size_t>(i)]));

  std::vector<float> clip(8, 0.25f), voice(8, 0.10f), music(8, 0.05f), mixed(8);
  mixStereoF32(clip.data(), voice.data(), music.data(), mixed.data(), 4, 1.f, 0.5f, 2.f);
  EXPECT_NEAR(mixed[0], 0.25f + 0.05f + 0.10f, 1e-6);

  EXPECT_NEAR(fadeGainAt(0.0, 2.0, 0.5, 0.5), 0.0, 1e-12);
  EXPECT_NEAR(fadeGainAt(0.25, 2.0, 0.5, 0.5), 0.5, 1e-12);
  EXPECT_NEAR(fadeGainAt(1.0, 2.0, 0.5, 0.5), 1.0, 1e-12);
  EXPECT_NEAR(fadeGainAt(1.75, 2.0, 0.5, 0.5), 0.5, 1e-12);
  EXPECT_FLOAT_EQ(softLimitSample(0.5f), 0.5f);
  EXPECT_LT(std::fabs(softLimitSample(1.4f)), 1.0f);
  EXPECT_GT(std::fabs(softLimitSample(1.4f)), 0.8f);

  std::vector<float> hot(8, 1.2f);
  std::vector<int16_t> pcm(8);
  processAudioBlockF32(hot.data(), pcm.data(), 4, 2, 1.f, 0.0, 1.0, 0.0, 0.0);
  for (auto s : pcm) EXPECT_LE(std::abs(int(s)), 32767);

  double pos = 0;
  std::vector<int16_t> dst(2000 * 2);
  const int n = resampleLinearI16(src.data(), srcFrames, 2, srcRate, dst.data(), 2000, 2, dstRate, 1.0, &pos);
  EXPECT_GT(n, 0);
  EXPECT_GT(pos, 0.0);
}

TEST(AudioDsp, CApiHandlesAreSafe) {
  cc_audio* c = cc_cleaner_create(2, kRate); cc_audio* l = cc_limiter_create(2, kRate, -1); cc_audio* m = cc_loudness_create(2, kRate);
  cc_audio* d = cc_ducker_create(kRate, -18);
  auto v = sine(500, 1.0, 0.9, 2);
  cc_cleaner_process(c, v.data(), v.size() / 2);
  cc_loudness_add(m, v.data(), v.size() / 2);
  EXPECT_GT(cc_loudness_lufs(m), -20.0);
  cc_limiter_process(l, v.data(), v.size() / 2);
  for (float x : v) ASSERT_LE(std::abs(x), float(dbToLin(-1)) + 1e-6f);
  std::vector<float> g(v.size() / 2);
  cc_ducker_process(d, v.data(), 2, g.size(), g.data());
  EXPECT_NEAR(g.back(), dbToLin(-18), 0.01);
  cc_wsola_push(c, v.data(), 10);  // wrong handle kind: ignored
  EXPECT_EQ(cc_wsola_pull(c, v.data(), 10), 0u);
  for (auto* h : {c, l, m, d}) cc_audio_free(h);
  cc_audio_free(nullptr);
}
