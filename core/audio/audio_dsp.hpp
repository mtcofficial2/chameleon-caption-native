#pragma once
// Wave 2 Phase D: 100% on-device audio DSP (no external APIs). Interleaved float PCM in -1..1.
// - Wsola: pitch-preserving time-scale modification (0.5x..2.0x), streaming.
// - HighPass (80 Hz rumble), Denoiser (adaptive noise-floor soft gate), LoudnessMeter (BS.1770-style K-weighted LUFS),
//   Limiter (soft-knee, instant attack, -1 dBFS ceiling), Ducker (speech RMS envelope -> music gain), WaveformAnalyzer.
#include <cstddef>
#include <cstdint>
#include <vector>

namespace cc::audio {

constexpr double kSpeedMin = 0.5, kSpeedMax = 2.0;
constexpr double kTargetLufs = -16.0, kCeilingDb = -1.0;
constexpr int kBarsMin = 24, kBarsMax = 32;

double dbToLin(double db);
double linToDb(double lin);

class Wsola {
 public:
  Wsola(int channels, int sampleRate, double speed);
  void push(const float* interleaved, size_t frames);
  void finish();
  size_t pull(float* out, size_t maxFrames);
  size_t available() const { return (out_.size() - outRead_) / static_cast<size_t>(ch_); }
  int frameLength() const { return n_; }
  double speed() const { return speed_; }

 private:
  float x(int64_t abs, int c) const;
  void process();
  int ch_, rate_;
  double speed_;
  int n_, hs_, tol_;
  bool bypass_;
  std::vector<float> win_, in_, tail_, out_;
  int64_t inStart_ = 0, inFrames_ = 0, k_ = 0, prevPos_ = 0;
  size_t outRead_ = 0;
  bool finished_ = false, drained_ = false;
};

std::vector<float> timeStretch(const float* pcm, size_t frames, int channels, int rate, double speed);
std::vector<int16_t> timeStretch16(const int16_t* pcm, size_t frames, int channels, int rate, double speed);

struct Biquad {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
  static Biquad highPass(int rate, double fc, double q);
  static Biquad highShelf(int rate, double fc, double q, double gainDb);
};

class BiquadChain {
 public:
  BiquadChain(int channels, std::vector<Biquad> stages);
  void process(float* buf, size_t frames);
  double tick(double v, int c, size_t stage);
 private:
  int ch_;
  std::vector<Biquad> st_;
  std::vector<double> z_;  // 2 per stage per channel
};

class HighPass : public BiquadChain {
 public:
  HighPass(int channels, int rate, double fc = 80.0) : BiquadChain(channels, {Biquad::highPass(rate, fc, 0.70710678)}) {}
};

class Denoiser {
 public:
  Denoiser(int channels, int rate, double reductionDb = -18.0);
  void process(float* buf, size_t frames);
  double floorDb() const { return floorDb_; }
 private:
  int ch_, rate_, warm_ = 0;
  double red_, env_ = 0, floorDb_ = -200, gainDb_ = 0, aEnv_, aFloorFall_, riseDbPerSample_, aOpen_, aClose_;
};

class LoudnessMeter {
 public:
  LoudnessMeter(int channels, int rate);
  void add(const float* buf, size_t frames);
  double integratedLufs() const;  // -100 when silent
 private:
  int ch_, rate_;
  BiquadChain kw_;
  size_t sub_, subN_ = 0;
  double subSum_ = 0;
  std::vector<double> subs_;  // 100 ms mean squares
};

double normalizeGain(double measuredLufs, double targetLufs = kTargetLufs, double maxBoostDb = 24, double maxCutDb = -18);

class Limiter {
 public:
  Limiter(int channels, int rate, double ceilingDb = kCeilingDb, double kneeDb = 2.0, double releaseMs = 80.0);
  void process(float* buf, size_t frames);
  static double kneeGainDb(double levelDb, double thresholdDb, double kneeDb);
 private:
  int ch_;
  double ceil_, ceilDb_, knee_, g_ = 1, aRel_;
};

class Ducker {
 public:
  Ducker(int rate, double duckDb = -12, double attackMs = 40, double releaseMs = 250, double thresholdDb = -40, double holdMs = 150);
  void process(const float* speech, int channels, size_t frames, float* gains);
  double gain() const { return g_; }
 private:
  double duck_, thr_, aAtt_, aRel_, aEnv_, env_ = 0, g_ = 1;
  int64_t hold_, holdLeft_ = 0;
};

class WaveformAnalyzer {
 public:
  WaveformAnalyzer(int rate, int bars = 28);
  int bars() const { return bars_; }
  int window() const { return win_; }
  void frame(const float* mono, size_t n, float* outBars);
 private:
  int rate_, bars_, win_;
  std::vector<float> hann_, prev_;
  std::vector<int> edges_;
};

std::vector<float> waveformEnvelope(const float* mono, size_t frames, int rate, double fps, int bars);

struct CleanupOptions { bool highPass = true, denoise = true, normalize = true; double targetLufs = kTargetLufs, ceilingDb = kCeilingDb; };
void cleanupPcm16(std::vector<int16_t>& pcm, int channels, int rate, const CleanupOptions& o = {});

// v2.5.5 export hot path: streaming linear PCM resample, multi-track mix, gain/fade ramps, tanh soft limiter.
// Operates on interleaved int16 or float; designed for -O3 auto-vectorization.
struct LinearResampler {
  int srcRate = 44100, srcCh = 2, dstRate = 44100, dstCh = 2;
  double speed = 1.0;
  double pos = 0.0;
  std::vector<float> src;  // interleaved dstCh frames held for interpolation
  int srcFrames = 0;
  void reset(int inRate, int inCh, int outRate, int outCh, double playSpeed);
  void pushFloat(const float* interleaved, int frames);
  void pushI16(const int16_t* interleaved, int frames, int channels);
  int pullFloat(float* out, int maxFrames);
  int pullI16(int16_t* out, int maxFrames);
  bool needsMore() const;
};

// Linear resample of a contiguous source block. Returns frames written. `pos` is the fractional
// source-frame cursor and is advanced in place so successive blocks stay continuous.
int resampleLinearF32(const float* src, int srcFrames, int channels, double srcRate, float* dst, int dstFrames,
                      double dstRate, double speed, double* pos);
int resampleLinearI16(const int16_t* src, int srcFrames, int srcCh, double srcRate, int16_t* dst, int dstFrames,
                      int dstCh, double dstRate, double speed, double* pos);

double fadeGainAt(double t, double total, double fadeIn, double fadeOut);
float softLimitSample(float x);

// Mix clip + voiceover (+ optional music) into `out` (interleaved stereo float). Missing tracks are treated as silence.
void mixStereoF32(const float* clip, const float* voice, const float* music, float* out, int frames,
                  float clipGain, float voiceGain, float musicGain);
void mixStereoI16(const int16_t* clip, const int16_t* voice, const int16_t* music, int16_t* out, int frames,
                  float clipGain, float voiceGain, float musicGain);

// Gain + fade ramp + tanh soft limiter, writing interleaved stereo int16 PCM.
void processAudioBlockF32(const float* in, int16_t* out, int frames, int channels, float gain,
                          double t0, double totalSec, double fadeIn, double fadeOut);
void processAudioBlockI16(const int16_t* in, int16_t* out, int frames, int channels, float gain,
                          double t0, double totalSec, double fadeIn, double fadeOut);

}  // namespace cc::audio
