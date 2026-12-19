#include "audio/audio_stream.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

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
