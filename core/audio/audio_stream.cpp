#include "audio/audio_stream.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

#include "audio/audio_dsp.hpp"

namespace cc::audio {

void mixChunk(const float* clip, const float* voice, const float* music, float* out, int frames,
              float clipGain, float voiceGain, float musicGain) {
  mixStereoF32(clip, voice, music, out, frames, clipGain, voiceGain, musicGain);
}

void finishChunk(const float* in, int16_t* out, int frames, float gain, double t0, double totalSec,
                 double fadeIn, double fadeOut) {
  processAudioBlockF32(in, out, frames, 2, gain, t0, totalSec, fadeIn, fadeOut);
}

void packI16le(const int16_t* pcm, int frames, uint8_t* dst) {
  if (!pcm || !dst || frames <= 0) return;
  for (int i = 0; i < frames * 2; ++i) {
    const uint16_t s = static_cast<uint16_t>(pcm[i]);
    dst[i * 2] = static_cast<uint8_t>(s & 0xff);
    dst[i * 2 + 1] = static_cast<uint8_t>((s >> 8) & 0xff);
  }
}

std::vector<float> barsFromMono(const float* mono, size_t frames, int rate, int fps, int bars) {
  if (!mono || frames == 0 || rate <= 0) return {};
  return waveformEnvelope(mono, frames, rate, fps, bars);
}

std::vector<float> barsFromStereo(const float* stereo, size_t frames, int rate, int fps, int bars) {
  if (!stereo || frames == 0) return {};
  std::vector<float> mono(frames);
  for (size_t i = 0; i < frames; ++i) mono[i] = 0.5f * (stereo[i * 2] + stereo[i * 2 + 1]);
  return barsFromMono(mono.data(), frames, rate, fps, bars);
}

int firstKeptFrame(int64_t ptsUs, int64_t startUs, int sampleRate, int frames) {
  if (frames <= 0 || sampleRate <= 0 || ptsUs >= startUs) return 0;
  const double frameUs = 1e6 / sampleRate;
  int drop = static_cast<int>(std::ceil((startUs - ptsUs) / frameUs));
  return std::clamp(drop, 0, frames);
}

void appendKeptStereo(std::vector<float>& dst, const float* stereo, int frames, int64_t ptsUs, int sampleRate,
                      int64_t startUs, int64_t endUs) {
  if (!stereo || frames <= 0 || sampleRate <= 0) return;
  const double frameUs = 1e6 / std::max(1, sampleRate);
  for (int i = 0; i < frames; ++i) {
    const int64_t t = ptsUs + static_cast<int64_t>(std::llround(i * frameUs));
    if (t < startUs) continue;
    if (endUs > 0 && t > endUs) break;
    dst.push_back(stereo[i * 2]);
    dst.push_back(stereo[i * 2 + 1]);
  }
}

std::vector<float> insertFreezeSilence(const std::vector<float>& clipStereo,
                                       const std::vector<std::pair<int64_t, int64_t>>& freezes, int rate) {
  if (freezes.empty()) return clipStereo;
  std::vector<float> frozen;
  size_t src = 0;
  const size_t clipFrames = clipStereo.size() / 2;
  auto take = [&](size_t n) {
    const size_t have = std::min(n, clipFrames > src ? clipFrames - src : 0);
    frozen.insert(frozen.end(), clipStereo.begin() + static_cast<std::ptrdiff_t>(src * 2),
                  clipStereo.begin() + static_cast<std::ptrdiff_t>((src + have) * 2));
    if (have < n) frozen.resize(frozen.size() + (n - have) * 2, 0.f);
    src += have;
  };
  size_t cursor = 0;
  auto sorted = freezes;
  std::sort(sorted.begin(), sorted.end());
  for (const auto& fz : sorted) {
    const size_t at = static_cast<size_t>(std::max<int64_t>(0, fz.first) * rate / 1000000);
    if (at > cursor) take(at - cursor);
    frozen.resize(frozen.size() + static_cast<size_t>(std::max<int64_t>(0, fz.second) * rate / 1000000) * 2, 0.f);
    cursor = at;
  }
  if (src < clipFrames) take(clipFrames - src);
  return frozen;
}

size_t mixVoiceWindow(std::vector<float>& bus, const std::vector<float>& voiceStereo, int64_t startOutUs, int64_t inUs,
                      int64_t outUs, float volume, int rate) {
  if (bus.empty() || voiceStereo.empty() || rate <= 0) return 0;
  const size_t start = static_cast<size_t>(std::max<int64_t>(0, startOutUs) * rate / 1000000);
  const size_t skip = static_cast<size_t>(std::max<int64_t>(0, inUs) * rate / 1000000);
  size_t n = voiceStereo.size() / 2;
  if (skip >= n) return 0;
  n -= skip;
  if (outUs > inUs) {
    const size_t win = static_cast<size_t>((outUs - inUs) * rate / 1000000);
    n = std::min(n, win);
  }
  const size_t busFrames = bus.size() / 2;
  size_t wrote = 0;
  for (size_t i = 0; i < n && start + i < busFrames; ++i) {
    bus[(start + i) * 2] += voiceStereo[(skip + i) * 2] * volume;
    bus[(start + i) * 2 + 1] += voiceStereo[(skip + i) * 2 + 1] * volume;
    ++wrote;
  }
  return wrote;
}

MixResult mixDecoded(const MixRequest& req, const std::vector<float>& clipStereo, const std::vector<float>& voiceStereo,
                     const std::vector<float>& musicStereo) {
  MixResult r;
  const size_t frames = clipStereo.size() / 2;
  if (frames == 0) {
    r.error = "empty clip";
    return r;
  }
  const double totalSec = static_cast<double>(frames) / kMixRate;
  std::vector<float> mixed(frames * 2);
  std::vector<int16_t> pcm(frames * 2);
  const float* voice = voiceStereo.size() >= frames * 2 ? voiceStereo.data() : nullptr;
  const float* music = musicStereo.size() >= frames * 2 ? musicStereo.data() : nullptr;
  mixChunk(clipStereo.data(), voice, music, mixed.data(), static_cast<int>(frames),
           static_cast<float>(req.clipVolume), 1.f, static_cast<float>(req.bgVolume));
  finishChunk(mixed.data(), pcm.data(), static_cast<int>(frames), 1.f, 0.0, totalSec, req.fadeIn, req.fadeOut);
  if (req.waveform) r.bars = barsFromStereo(mixed.data(), frames, kMixRate);
  r.ok = true;
  r.packets.push_back(AacPacket{});  // host tests inspect bars / mix; AAC encode is Android-only
  r.packets[0].data.resize(pcm.size() * 2);
  packI16le(pcm.data(), static_cast<int>(frames), r.packets[0].data.data());
  return r;
}

}  // namespace cc::audio
