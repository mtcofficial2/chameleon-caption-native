#pragma once
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace cc::audio {

constexpr int kMixRate = 44100;
constexpr int kWaveBars = 28;
constexpr int kWaveFps = 30;

struct MixSegment {
  std::string path;
  int64_t startUs = 0;
  int64_t endUs = 0;
  double volume = 1.0;
};

struct MixVoice {
  std::string path;
  int64_t startOutUs = 0;
  int64_t durationUs = 0;
  double volume = 1.0;
  double originalVolume = 1.0;
  int64_t inUs = 0;
  int64_t outUs = 0;
};

struct MixRequest {
  std::vector<MixSegment> segments;
  double speed = 1.0;
  double clipVolume = 1.0;
  double fadeIn = 0.0;
  double fadeOut = 0.0;
  std::string bgPath;
  double bgVolume = 0.25;
  std::vector<std::pair<int64_t, int64_t>> freezes;  // output us of un-frozen edit, hold us
  std::vector<MixVoice> voices;
  bool autoDuck = false;
  double duckDb = -12.0;
  bool cleanup = false;
  bool waveform = false;
  std::function<bool()> cancelled;
};

struct AacPacket {
  std::vector<uint8_t> data;
  int64_t ptsUs = 0;
  int flags = 0;
};

struct MixResult {
  int sampleRate = kMixRate;
  int channels = 2;
  std::vector<uint8_t> csd0;
  std::vector<AacPacket> packets;
  std::vector<float> bars;
  bool ok = false;
  std::string error;
};

// In-memory mix of already-decoded 44.1 kHz stereo float tracks. No temp files.
void mixChunk(const float* clip, const float* voice, const float* music, float* out, int frames,
              float clipGain, float voiceGain, float musicGain);

// Gain + fade + tanh soft limiter, writing interleaved stereo int16.
void finishChunk(const float* in, int16_t* out, int frames, float gain, double t0, double totalSec,
                 double fadeIn, double fadeOut);

// Pack interleaved int16 stereo into little-endian bytes.
void packI16le(const int16_t* pcm, int frames, uint8_t* dst);

// RMS waveform bars (frames x kWaveBars) from mono float PCM.
std::vector<float> barsFromMono(const float* mono, size_t frames, int rate, int fps = kWaveFps, int bars = kWaveBars);

// Fast RMS envelope of interleaved stereo float, used when the clip audio is otherwise untouched.
std::vector<float> barsFromStereo(const float* stereo, size_t frames, int rate, int fps = kWaveFps, int bars = kWaveBars);

// Host-side mix of synthetic / already-decoded tracks (unit tests). Android decode lives in native_audio.cpp.
MixResult mixDecoded(const MixRequest& req, const std::vector<float>& clipStereo, const std::vector<float>& voiceStereo,
                     const std::vector<float>& musicStereo);

// Drop decoded PCM whose presentation time is strictly before trim start (seek lands on the previous sync frame).
int firstKeptFrame(int64_t ptsUs, int64_t startUs, int sampleRate, int frames);
void appendKeptStereo(std::vector<float>& dst, const float* stereo, int frames, int64_t ptsUs, int sampleRate,
                      int64_t startUs, int64_t endUs);

// Insert silence holds so clip audio pauses with freeze frames. freezes are (atUs, holdUs) on the un-frozen edit.
std::vector<float> insertFreezeSilence(const std::vector<float>& clipStereo, const std::vector<std::pair<int64_t, int64_t>>& freezes,
                                       int rate = kMixRate);

// Copy a voiceover window [inUs, outUs) onto the output bus at startOutUs. Returns frames written.
size_t mixVoiceWindow(std::vector<float>& bus, const std::vector<float>& voiceStereo, int64_t startOutUs, int64_t inUs,
                      int64_t outUs, float volume, int rate = kMixRate);

#ifdef __ANDROID__
MixResult mixNative(const MixRequest& req);
std::vector<float> waveformNative(const std::string& path, int64_t startUs, int64_t endUs, int fps = kWaveFps);
#endif

}  // namespace cc::audio
