#include "audio/audio_dsp.hpp"

#include <algorithm>
#include <cmath>
#include <complex>
#include <limits>

namespace cc::audio {
namespace {
constexpr double kPi = 3.14159265358979323846;
double coef(double ms, int rate) { return 1.0 - std::exp(-1.0 / std::max(1e-9, ms * 0.001 * rate)); }
float toF(int16_t s) { return static_cast<float>(s) / 32768.0f; }
int16_t toS(float v) {
  if (!std::isfinite(v)) return 0;
  double d = std::round(static_cast<double>(v) * 32767.0);
  return static_cast<int16_t>(std::clamp(d, -32768.0, 32767.0));
}
}  // namespace

double dbToLin(double db) { return std::pow(10.0, db / 20.0); }
double linToDb(double lin) { return lin <= 1e-10 ? -200.0 : 20.0 * std::log10(lin); }

// ------------------------------------------------------------------ WSOLA
Wsola::Wsola(int channels, int sampleRate, double speed)
    : ch_(std::clamp(channels, 1, 8)), rate_(std::max(8000, sampleRate)), speed_(std::isfinite(speed) ? std::clamp(speed, kSpeedMin, kSpeedMax) : 1.0) {
  n_ = static_cast<int>(std::lround(rate_ * 0.030)) & ~1;
  hs_ = n_ / 2;
  tol_ = static_cast<int>(std::lround(rate_ * 0.008));
  bypass_ = std::abs(speed_ - 1.0) < 1e-9;
  win_.resize(static_cast<size_t>(n_));
  for (int i = 0; i < n_; ++i) win_[static_cast<size_t>(i)] = static_cast<float>(0.5 - 0.5 * std::cos(2 * kPi * i / n_));
  tail_.assign(static_cast<size_t>(hs_ * ch_), 0.0f);
}

float Wsola::x(int64_t abs, int c) const {
  int64_t i = abs - inStart_;
  if (i < 0 || (i + 1) * ch_ > static_cast<int64_t>(in_.size())) return 0.0f;
  return in_[static_cast<size_t>(i * ch_ + c)];
}

void Wsola::push(const float* p, size_t frames) {
  if (!p || frames == 0 || finished_) return;
  if (bypass_) { out_.insert(out_.end(), p, p + frames * ch_); return; }
  in_.insert(in_.end(), p, p + frames * ch_);
  inFrames_ += static_cast<int64_t>(frames);
  process();
}

void Wsola::finish() {
  if (finished_) return;
  finished_ = true;
  if (!bypass_) process();
}

void Wsola::process() {
  const double ha = hs_ * speed_;
  while (!drained_) {
    const int64_t nominal = static_cast<int64_t>(std::llround(static_cast<double>(k_) * ha));
    if (!finished_) {
      if (nominal + tol_ + n_ > inFrames_) break;
    } else if (nominal >= inFrames_) {
      out_.insert(out_.end(), tail_.begin(), tail_.end());
      drained_ = true;
      break;
    }
    int64_t pos = 0;
    if (k_ > 0) {
      const int64_t target = prevPos_ + hs_;
      const int64_t lo = std::max<int64_t>({nominal - tol_, inStart_, 0}), hi = nominal + tol_;
      auto score = [&](int64_t cand) {
        double cr = 0, e = 0;
        for (int m = 0; m < hs_; m += 2) {
          double a = 0, b = 0;
          for (int c = 0; c < ch_; ++c) { a += x(target + m, c); b += x(cand + m, c); }
          cr += a * b; e += b * b;
        }
        return cr / std::sqrt(e + 1e-9);
      };
      int64_t best = std::clamp(nominal, lo, std::max(lo, hi));
      double bs = -std::numeric_limits<double>::infinity();
      for (int64_t c = lo; c <= hi; c += 4) { double s = score(c); if (s > bs) { bs = s; best = c; } }
      int64_t b0 = best;
      for (int64_t c = std::max(lo, b0 - 3); c <= std::min(hi, b0 + 3); ++c) { double s = score(c); if (s > bs) { bs = s; best = c; } }
      pos = best;
    }
    for (int i = 0; i < hs_; ++i)
      for (int c = 0; c < ch_; ++c) {
        float v = k_ == 0 ? x(pos + i, c) : tail_[static_cast<size_t>(i * ch_ + c)] + win_[static_cast<size_t>(i)] * x(pos + i, c);
        out_.push_back(v);
      }
    for (int i = 0; i < hs_; ++i)
      for (int c = 0; c < ch_; ++c) tail_[static_cast<size_t>(i * ch_ + c)] = win_[static_cast<size_t>(hs_ + i)] * x(pos + hs_ + i, c);
    prevPos_ = pos;
    ++k_;
    const int64_t keepFrom = std::min<int64_t>(static_cast<int64_t>(std::llround(static_cast<double>(k_) * ha)) - tol_, pos + hs_);
    if (keepFrom > inStart_) {
      int64_t drop = std::min<int64_t>(keepFrom - inStart_, static_cast<int64_t>(in_.size() / ch_));
      in_.erase(in_.begin(), in_.begin() + drop * ch_);
      inStart_ += drop;
    }
  }
}

size_t Wsola::pull(float* out, size_t maxFrames) {
  size_t n = std::min(maxFrames, available());
  if (n == 0 || !out) return 0;
  std::copy_n(out_.begin() + static_cast<std::ptrdiff_t>(outRead_), n * ch_, out);
  outRead_ += n * ch_;
  if (outRead_ > (1u << 16) && outRead_ * 2 > out_.size()) { out_.erase(out_.begin(), out_.begin() + static_cast<std::ptrdiff_t>(outRead_)); outRead_ = 0; }
  return n;
}

std::vector<float> timeStretch(const float* pcm, size_t frames, int channels, int rate, double speed) {
  Wsola w(channels, rate, speed);
  const int ch = std::clamp(channels, 1, 8);
  const size_t target = static_cast<size_t>(std::llround(static_cast<double>(frames) / w.speed()));
  std::vector<float> out;
  out.reserve((target + 4096) * ch);
  std::vector<float> tmp(4096 * static_cast<size_t>(ch));
  for (size_t off = 0; off < frames; off += 4096) {
    w.push(pcm + off * ch, std::min<size_t>(4096, frames - off));
    size_t got;
    while ((got = w.pull(tmp.data(), 4096)) > 0) out.insert(out.end(), tmp.begin(), tmp.begin() + static_cast<std::ptrdiff_t>(got * ch));
  }
  w.finish();
  size_t got;
  while ((got = w.pull(tmp.data(), 4096)) > 0) out.insert(out.end(), tmp.begin(), tmp.begin() + static_cast<std::ptrdiff_t>(got * ch));
  out.resize(target * ch, 0.0f);
  return out;
}

std::vector<int16_t> timeStretch16(const int16_t* pcm, size_t frames, int channels, int rate, double speed) {
  const int ch = std::clamp(channels, 1, 8);
  std::vector<float> f(frames * ch);
  for (size_t i = 0; i < f.size(); ++i) f[i] = toF(pcm[i]);
  auto o = timeStretch(f.data(), frames, ch, rate, speed);
  std::vector<int16_t> r(o.size());
  for (size_t i = 0; i < o.size(); ++i) r[i] = toS(o[i]);
  return r;
}

// ------------------------------------------------------------------ filters
Biquad Biquad::highPass(int rate, double fc, double q) {
  double w = 2 * kPi * fc / rate, cw = std::cos(w), al = std::sin(w) / (2 * q), a0 = 1 + al;
  Biquad b; b.b0 = (1 + cw) / 2 / a0; b.b1 = -(1 + cw) / a0; b.b2 = (1 + cw) / 2 / a0; b.a1 = -2 * cw / a0; b.a2 = (1 - al) / a0;
  return b;
}
Biquad Biquad::highShelf(int rate, double fc, double q, double gainDb) {
  double A = std::pow(10.0, gainDb / 40), w = 2 * kPi * fc / rate, cw = std::cos(w), al = std::sin(w) / (2 * q), sa = 2 * std::sqrt(A) * al;
  double a0 = (A + 1) - (A - 1) * cw + sa;
  Biquad b;
  b.b0 = A * ((A + 1) + (A - 1) * cw + sa) / a0; b.b1 = -2 * A * ((A - 1) + (A + 1) * cw) / a0; b.b2 = A * ((A + 1) + (A - 1) * cw - sa) / a0;
  b.a1 = 2 * ((A - 1) - (A + 1) * cw) / a0; b.a2 = ((A + 1) - (A - 1) * cw - sa) / a0;
  return b;
}
BiquadChain::BiquadChain(int channels, std::vector<Biquad> stages) : ch_(std::clamp(channels, 1, 8)), st_(std::move(stages)), z_(st_.size() * 2 * ch_, 0.0) {}
double BiquadChain::tick(double v, int c, size_t s) {
  const Biquad& b = st_[s];
  double* z = &z_[(s * ch_ + c) * 2];
  double y = b.b0 * v + z[0];
  z[0] = b.b1 * v - b.a1 * y + z[1];
  z[1] = b.b2 * v - b.a2 * y;
  return y;
}
void BiquadChain::process(float* buf, size_t frames) {
  for (size_t f = 0; f < frames; ++f)
    for (int c = 0; c < ch_; ++c) {
      double v = buf[f * ch_ + c];
      for (size_t s = 0; s < st_.size(); ++s) v = tick(v, c, s);
      buf[f * ch_ + c] = static_cast<float>(v);
    }
}

// ------------------------------------------------------------------ denoiser (adaptive noise floor + soft expander)
Denoiser::Denoiser(int channels, int rate, double reductionDb)
    : ch_(std::clamp(channels, 1, 8)), rate_(std::max(8000, rate)), red_(std::min(0.0, reductionDb)) {
  aEnv_ = coef(10, rate_); aFloorFall_ = coef(60, rate_); riseDbPerSample_ = 6.0 / rate_;
  aOpen_ = coef(4, rate_); aClose_ = coef(120, rate_);
}
void Denoiser::process(float* buf, size_t frames) {
  for (size_t f = 0; f < frames; ++f) {
    double ms = 0;
    for (int c = 0; c < ch_; ++c) { double v = buf[f * ch_ + c]; ms += v * v; }
    env_ += (ms / ch_ - env_) * aEnv_;
    double lv = env_ <= 1e-12 ? -120.0 : 10 * std::log10(env_);
    if (warm_ < rate_ / 20) { ++warm_; floorDb_ = lv; }  // acquire the floor after 50 ms
    if (lv < floorDb_) floorDb_ += (lv - floorDb_) * aFloorFall_; else floorDb_ += riseDbPerSample_;
    floorDb_ = std::clamp(floorDb_, -96.0, -30.0);
    double over = lv - (floorDb_ + 9.0);  // gate opens ~9 dB above the noise floor
    double want = over >= 0 ? 0.0 : std::max(red_, over * 1.5);
    gainDb_ += (want - gainDb_) * (want > gainDb_ ? aOpen_ : aClose_);
    float g = static_cast<float>(dbToLin(gainDb_));
    for (int c = 0; c < ch_; ++c) buf[f * ch_ + c] *= g;
  }
}

// ------------------------------------------------------------------ loudness
LoudnessMeter::LoudnessMeter(int channels, int rate)
    : ch_(std::clamp(channels, 1, 8)), rate_(std::max(8000, rate)),
      kw_(ch_, {Biquad::highShelf(rate_, 1681.97, 0.7071752, 3.99984), Biquad::highPass(rate_, 38.1355, 0.5003270)}),
      sub_(static_cast<size_t>(rate_ / 10)) {}
void LoudnessMeter::add(const float* buf, size_t frames) {
  for (size_t f = 0; f < frames; ++f) {
    double s = 0;
    for (int c = 0; c < ch_; ++c) {
      double v = buf[f * ch_ + c];
      v = kw_.tick(kw_.tick(v, c, 0), c, 1);
      s += v * v;
    }
    subSum_ += s;
    if (++subN_ == sub_) { subs_.push_back(subSum_ / static_cast<double>(sub_)); subSum_ = 0; subN_ = 0; }
  }
}
double LoudnessMeter::integratedLufs() const {
  std::vector<double> blocks;  // 400 ms blocks, 75 % overlap
  for (size_t i = 0; i + 4 <= subs_.size(); ++i) blocks.push_back((subs_[i] + subs_[i + 1] + subs_[i + 2] + subs_[i + 3]) / 4);
  if (blocks.empty() && !subs_.empty()) { double t = 0; for (double s : subs_) t += s; blocks.push_back(t / static_cast<double>(subs_.size())); }
  auto lufs = [](double ms) { return ms <= 1e-12 ? -120.0 : -0.691 + 10 * std::log10(ms); };
  double sum = 0; size_t n = 0;
  for (double b : blocks) if (lufs(b) > -70) { sum += b; ++n; }
  if (n == 0) return -100;
  double rel = lufs(sum / static_cast<double>(n)) - 10;
  sum = 0; n = 0;
  for (double b : blocks) if (lufs(b) > -70 && lufs(b) > rel) { sum += b; ++n; }
  return n == 0 ? -100 : lufs(sum / static_cast<double>(n));
}
double normalizeGain(double measured, double target, double maxBoostDb, double maxCutDb) {
  if (!std::isfinite(measured) || measured <= -70) return 1.0;
  return dbToLin(std::clamp(target - measured, maxCutDb, maxBoostDb));
}

// ------------------------------------------------------------------ limiter
Limiter::Limiter(int channels, int rate, double ceilingDb, double kneeDb, double releaseMs)
    : ch_(std::clamp(channels, 1, 8)), ceil_(dbToLin(ceilingDb)), ceilDb_(ceilingDb), knee_(std::max(0.01, kneeDb)), aRel_(coef(releaseMs, std::max(8000, rate))) {}
double Limiter::kneeGainDb(double l, double t, double w) {
  if (l <= t - w / 2) return 0;
  if (l >= t + w / 2) return t - l;
  double d = l - t + w / 2;
  return -d * d / (2 * w);
}
void Limiter::process(float* buf, size_t frames) {
  for (size_t f = 0; f < frames; ++f) {
    double pk = 0;
    for (int c = 0; c < ch_; ++c) pk = std::max(pk, static_cast<double>(std::abs(buf[f * ch_ + c])));
    double want = dbToLin(kneeGainDb(linToDb(pk), ceilDb_, knee_));
    g_ = want < g_ ? want : g_ + (want - g_) * aRel_;
    for (int c = 0; c < ch_; ++c) {
      float v = static_cast<float>(buf[f * ch_ + c] * g_);
      if (!std::isfinite(v)) v = 0;
      buf[f * ch_ + c] = std::clamp(v, static_cast<float>(-ceil_), static_cast<float>(ceil_));
    }
  }
}

// ------------------------------------------------------------------ ducker
Ducker::Ducker(int rate, double duckDb, double attackMs, double releaseMs, double thresholdDb, double holdMs) {
  rate = std::max(8000, rate);
  duck_ = dbToLin(std::clamp(duckDb, -40.0, 0.0)); thr_ = thresholdDb;
  aAtt_ = coef(attackMs, rate); aRel_ = coef(releaseMs, rate); aEnv_ = coef(10, rate);
  hold_ = static_cast<int64_t>(holdMs * 0.001 * rate);
}
void Ducker::process(const float* speech, int channels, size_t frames, float* gains) {
  int ch = std::clamp(channels, 1, 8);
  for (size_t f = 0; f < frames; ++f) {
    double ms = 0;
    for (int c = 0; c < ch; ++c) { double v = speech ? speech[f * ch + c] : 0.0; ms += v * v; }
    env_ += (ms / ch - env_) * aEnv_;
    double lv = env_ <= 1e-12 ? -120.0 : 10 * std::log10(env_);
    bool active = lv > thr_;
    if (active) holdLeft_ = hold_; else if (holdLeft_ > 0) { --holdLeft_; active = true; }
    double t = active ? duck_ : 1.0;
    g_ += (t - g_) * (t < g_ ? aAtt_ : aRel_);
    if (gains) gains[f] = static_cast<float>(g_);
  }
}

// ------------------------------------------------------------------ waveform bars
namespace {
void fft(std::vector<std::complex<double>>& a) {
  const size_t n = a.size();
  for (size_t i = 1, j = 0; i < n; ++i) {
    size_t bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(a[i], a[j]);
  }
  for (size_t len = 2; len <= n; len <<= 1) {
    double ang = -2 * kPi / static_cast<double>(len);
    std::complex<double> wl(std::cos(ang), std::sin(ang));
    for (size_t i = 0; i < n; i += len) {
      std::complex<double> w(1);
      for (size_t j = 0; j < len / 2; ++j) { auto u = a[i + j], v = a[i + j + len / 2] * w; a[i + j] = u + v; a[i + j + len / 2] = u - v; w *= wl; }
    }
  }
}
}  // namespace

WaveformAnalyzer::WaveformAnalyzer(int rate, int bars) : rate_(std::max(8000, rate)), bars_(std::clamp(bars, kBarsMin, kBarsMax)) {
  win_ = rate_ >= 32000 ? 2048 : 1024;
  hann_.resize(static_cast<size_t>(win_));
  for (int i = 0; i < win_; ++i) hann_[static_cast<size_t>(i)] = static_cast<float>(0.5 - 0.5 * std::cos(2 * kPi * i / (win_ - 1)));
  prev_.assign(static_cast<size_t>(bars_), 0.0f);
  const double lo = 60, hi = std::min(12000.0, rate_ / 2.0 - 1);
  for (int b = 0; b <= bars_; ++b) {
    double fq = lo * std::pow(hi / lo, static_cast<double>(b) / bars_);
    edges_.push_back(std::clamp(static_cast<int>(std::lround(fq * win_ / rate_)), 1, win_ / 2 - 1));
  }
  for (int b = 1; b <= bars_; ++b) edges_[static_cast<size_t>(b)] = std::max(edges_[static_cast<size_t>(b)], edges_[static_cast<size_t>(b - 1)] + 1);
  for (auto& e : edges_) e = std::min(e, win_ / 2);
}
void WaveformAnalyzer::frame(const float* mono, size_t n, float* out) {
  std::vector<std::complex<double>> a(static_cast<size_t>(win_));
  size_t take = std::min(n, static_cast<size_t>(win_));
  size_t off = static_cast<size_t>(win_) - take;
  double wsum = 0;
  for (float h : hann_) wsum += h;
  for (size_t i = 0; i < take && mono; ++i) {
    float v = mono[n - take + i];
    a[off + i] = std::isfinite(v) ? v * hann_[off + i] : 0.0;
  }
  fft(a);
  for (int b = 0; b < bars_; ++b) {
    int e0 = edges_[static_cast<size_t>(b)], e1 = std::max(e0 + 1, edges_[static_cast<size_t>(b + 1)]);
    double p = 0;
    for (int k = e0; k < e1 && k < win_ / 2; ++k) p = std::max(p, std::abs(a[static_cast<size_t>(k)]) * 2 / wsum);
    double db = linToDb(p);
    float v = static_cast<float>(std::clamp((db + 60.0) / 54.0, 0.0, 1.0));
    float& pv = prev_[static_cast<size_t>(b)];
    pv = v > pv ? pv + (v - pv) * 0.65f : pv * 0.80f + v * 0.20f;
    if (pv < 1e-4f) pv = 0;
    if (out) out[b] = std::clamp(pv, 0.0f, 1.0f);
  }
}

std::vector<float> waveformEnvelope(const float* mono, size_t frames, int rate, double fps, int bars) {
  WaveformAnalyzer w(rate, bars);
  fps = std::isfinite(fps) ? std::clamp(fps, 1.0, 120.0) : 30.0;
  const int r = std::max(8000, rate);
  const size_t count = static_cast<size_t>(std::ceil(static_cast<double>(frames) / r * fps));
  std::vector<float> out(count * static_cast<size_t>(w.bars()));
  std::vector<float> buf(static_cast<size_t>(w.window()), 0.0f);
  for (size_t i = 0; i < count; ++i) {
    int64_t c = static_cast<int64_t>(std::llround(static_cast<double>(i) / fps * r));
    int64_t s0 = c - w.window() / 2;
    for (int k = 0; k < w.window(); ++k) {
      int64_t s = s0 + k;
      buf[static_cast<size_t>(k)] = (s >= 0 && s < static_cast<int64_t>(frames) && mono) ? mono[s] : 0.0f;
    }
    w.frame(buf.data(), buf.size(), out.data() + i * w.bars());
  }
  return out;
}

void cleanupPcm16(std::vector<int16_t>& pcm, int channels, int rate, const CleanupOptions& o) {
  const int ch = std::clamp(channels, 1, 8);
  const size_t frames = pcm.size() / ch;
  std::vector<float> f(frames * ch);
  for (size_t i = 0; i < f.size(); ++i) f[i] = toF(pcm[i]);
  if (o.highPass) HighPass(ch, rate).process(f.data(), frames);
  if (o.denoise) Denoiser(ch, rate).process(f.data(), frames);
  if (o.normalize) {
    LoudnessMeter m(ch, rate); m.add(f.data(), frames);
    float g = static_cast<float>(normalizeGain(m.integratedLufs(), o.targetLufs));
    for (auto& v : f) v *= g;
  }
  Limiter(ch, rate, o.ceilingDb).process(f.data(), frames);
  for (size_t i = 0; i < f.size(); ++i) pcm[i] = toS(f[i]);
}

}  // namespace cc::audio
