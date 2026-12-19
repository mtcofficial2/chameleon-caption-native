#include "audio/audio_stream.hpp"

#ifdef __ANDROID__

#include <android/log.h>
#include <fcntl.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <media/NdkMediaFormat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

#include "audio/audio_dsp.hpp"

#define ALOG(...) __android_log_print(ANDROID_LOG_INFO, "ChameleonExport", __VA_ARGS__)

namespace cc::audio {
namespace {

bool cancelled(const MixRequest& req) { return req.cancelled && req.cancelled(); }

int findAudioTrack(AMediaExtractor* ex) {
  const size_t n = AMediaExtractor_getTrackCount(ex);
  for (size_t i = 0; i < n; ++i) {
    AMediaFormat* f = AMediaExtractor_getTrackFormat(ex, i);
    const char* mime = nullptr;
    AMediaFormat_getString(f, AMEDIAFORMAT_KEY_MIME, &mime);
    const bool audio = mime && std::strncmp(mime, "audio/", 6) == 0;
    AMediaFormat_delete(f);
    if (audio) return static_cast<int>(i);
  }
  return -1;
}

// Decode [startUs, endUs] of the first audio track to 44.1 kHz stereo float. Empty on failure.
std::vector<float> decodeRange(const std::string& path, int64_t startUs, int64_t endUs, double speed, bool loop,
                               const std::function<bool()>& cancel) {
  std::vector<float> out;
  if (path.empty()) return out;
  const int fd = ::open(path.c_str(), O_RDONLY);
  if (fd < 0) return out;
  const off_t len = ::lseek(fd, 0, SEEK_END);
  ::lseek(fd, 0, SEEK_SET);
  AMediaExtractor* ex = AMediaExtractor_new();
  if (AMediaExtractor_setDataSourceFd(ex, fd, 0, len > 0 ? len : 0) != AMEDIA_OK) {
    AMediaExtractor_delete(ex);
    ::close(fd);
    return out;
  }
  const int track = findAudioTrack(ex);
  if (track < 0) {
    AMediaExtractor_delete(ex);
    ::close(fd);
    return out;
  }
  AMediaExtractor_selectTrack(ex, track);
  AMediaFormat* fmt = AMediaExtractor_getTrackFormat(ex, track);
  const char* mime = nullptr;
  AMediaFormat_getString(fmt, AMEDIAFORMAT_KEY_MIME, &mime);
  int32_t srcRate = 44100, srcCh = 2;
  AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, &srcRate);
  AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, &srcCh);
  AMediaCodec* dec = mime ? AMediaCodec_createDecoderByType(mime) : nullptr;
  if (!dec || AMediaCodec_configure(dec, fmt, nullptr, nullptr, 0) != AMEDIA_OK) {
    if (dec) AMediaCodec_delete(dec);
    AMediaFormat_delete(fmt);
    AMediaExtractor_delete(ex);
    ::close(fd);
    return out;
  }
  AMediaFormat_delete(fmt);
  AMediaCodec_start(dec);
  if (startUs > 0) AMediaExtractor_seekTo(ex, startUs, AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC);

  LinearResampler rs;
  rs.reset(srcRate, 2, kMixRate, 2, speed > 0 ? speed : 1.0);
  bool inDone = false, outDone = false;
  int pcmFloat = 0;
  std::vector<float> pull(4096 * 2);
  while (!outDone) {
    if (cancel && cancel()) break;
    if (!inDone) {
      const ssize_t ix = AMediaCodec_dequeueInputBuffer(dec, 2000);
      if (ix >= 0) {
        size_t cap = 0;
        uint8_t* buf = AMediaCodec_getInputBuffer(dec, static_cast<size_t>(ix), &cap);
        const ssize_t n = buf ? AMediaExtractor_readSampleData(ex, buf, cap) : -1;
        const int64_t t = AMediaExtractor_getSampleTime(ex);
        if (n < 0 || (endUs > 0 && t > endUs)) {
          if (loop && n < 0) {
            AMediaExtractor_seekTo(ex, 0, AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC);
            AMediaCodec_queueInputBuffer(dec, static_cast<size_t>(ix), 0, 0, 0, 0);
          } else {
            AMediaCodec_queueInputBuffer(dec, static_cast<size_t>(ix), 0, 0, 0, AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM);
            inDone = true;
          }
        } else {
          AMediaCodec_queueInputBuffer(dec, static_cast<size_t>(ix), 0, static_cast<size_t>(n), t, 0);
          AMediaExtractor_advance(ex);
        }
      }
    }
    AMediaCodecBufferInfo info{};
    const ssize_t ox = AMediaCodec_dequeueOutputBuffer(dec, &info, 2000);
    if (ox == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
      AMediaFormat* of = AMediaCodec_getOutputFormat(dec);
      AMediaFormat_getInt32(of, AMEDIAFORMAT_KEY_SAMPLE_RATE, &srcRate);
      AMediaFormat_getInt32(of, AMEDIAFORMAT_KEY_CHANNEL_COUNT, &srcCh);
      int32_t enc = 2;
      if (AMediaFormat_getInt32(of, "pcm-encoding", &enc) && enc == 4) pcmFloat = 1;  // ENCODING_PCM_FLOAT
      AMediaFormat_delete(of);
      rs.reset(srcRate, 2, kMixRate, 2, speed > 0 ? speed : 1.0);
    } else if (ox >= 0) {
      size_t cap = 0;
      uint8_t* buf = AMediaCodec_getOutputBuffer(dec, static_cast<size_t>(ox), &cap);
      if (buf && info.size > 0) {
        const uint8_t* p = buf + info.offset;
        if (pcmFloat) {
          const int frames = info.size / (4 * std::max(1, srcCh));
          std::vector<float> tmp(static_cast<size_t>(frames) * 2);
          const float* f = reinterpret_cast<const float*>(p);
          for (int i = 0; i < frames; ++i) {
            tmp[static_cast<size_t>(i) * 2] = f[i * srcCh];
            tmp[static_cast<size_t>(i) * 2 + 1] = srcCh > 1 ? f[i * srcCh + 1] : f[i * srcCh];
          }
          rs.pushFloat(tmp.data(), frames);
        } else {
          const int frames = info.size / (2 * std::max(1, srcCh));
          std::vector<int16_t> tmp(static_cast<size_t>(frames) * 2);
          const int16_t* s = reinterpret_cast<const int16_t*>(p);
          for (int i = 0; i < frames; ++i) {
            tmp[static_cast<size_t>(i) * 2] = s[i * srcCh];
            tmp[static_cast<size_t>(i) * 2 + 1] = srcCh > 1 ? s[i * srcCh + 1] : s[i * srcCh];
          }
          rs.pushI16(tmp.data(), frames, 2);
        }
        int got = 0;
        while ((got = rs.pullFloat(pull.data(), 4096)) > 0) {
          out.insert(out.end(), pull.begin(), pull.begin() + got * 2);
        }
      }
      AMediaCodec_releaseOutputBuffer(dec, static_cast<size_t>(ox), false);
      if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) outDone = true;
    }
  }
  int got = 0;
  while ((got = rs.pullFloat(pull.data(), 4096)) > 0) out.insert(out.end(), pull.begin(), pull.begin() + got * 2);
  AMediaCodec_stop(dec);
  AMediaCodec_delete(dec);
  AMediaExtractor_delete(ex);
  ::close(fd);
  return out;
}

void appendSilence(std::vector<float>& dst, size_t frames) { dst.resize(dst.size() + frames * 2, 0.f); }

bool encodeAac(const std::vector<int16_t>& pcm, MixResult& r, const std::function<bool()>& cancel) {
  AMediaFormat* fmt = AMediaFormat_new();
  AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, "audio/mp4a-latm");
  AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, kMixRate);
  AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, 2);
  AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_BIT_RATE, 160000);
  AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_AAC_PROFILE, 2);  // AACObjectLC
  AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_MAX_INPUT_SIZE, 16384);
  AMediaCodec* enc = AMediaCodec_createEncoderByType("audio/mp4a-latm");
  if (!enc || AMediaCodec_configure(enc, fmt, nullptr, nullptr, AMEDIACODEC_CONFIGURE_FLAG_ENCODE) != AMEDIA_OK) {
    if (enc) AMediaCodec_delete(enc);
    AMediaFormat_delete(fmt);
    r.error = "aac encoder";
    return false;
  }
  AMediaFormat_delete(fmt);
  AMediaCodec_start(enc);
  const size_t frames = pcm.size() / 2;
  size_t fed = 0;
  bool inEos = false, outEos = false;
  auto drain = [&](bool eos) {
    int idle = 0;
    while (!outEos) {
      AMediaCodecBufferInfo info{};
      const ssize_t ix = AMediaCodec_dequeueOutputBuffer(enc, &info, eos ? 10000 : 0);
      if (ix == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
        if (eos && ++idle < 500) continue;
        return;
      }
      if (ix == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
        AMediaFormat* of = AMediaCodec_getOutputFormat(enc);
        void* csd = nullptr;
        size_t csdN = 0;
        if (AMediaFormat_getBuffer(of, "csd-0", &csd, &csdN) && csd && csdN) {
          r.csd0.assign(static_cast<uint8_t*>(csd), static_cast<uint8_t*>(csd) + csdN);
        }
        AMediaFormat_delete(of);
        continue;
      }
      if (ix < 0) continue;
      size_t cap = 0;
      uint8_t* buf = AMediaCodec_getOutputBuffer(enc, static_cast<size_t>(ix), &cap);
      if (buf && info.size > 0 && !(info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG)) {
        AacPacket p;
        p.data.assign(buf + info.offset, buf + info.offset + info.size);
        p.ptsUs = info.presentationTimeUs;
        p.flags = info.flags & ~AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM;
        r.packets.push_back(std::move(p));
      }
      AMediaCodec_releaseOutputBuffer(enc, static_cast<size_t>(ix), false);
      if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) {
        outEos = true;
        return;
      }
    }
  };
  while (!outEos) {
    if (cancel && cancel()) {
      AMediaCodec_stop(enc);
      AMediaCodec_delete(enc);
      r.error = "cancelled";
      return false;
    }
    if (!inEos) {
      const ssize_t ix = AMediaCodec_dequeueInputBuffer(enc, 2000);
      if (ix >= 0) {
        size_t cap = 0;
        uint8_t* buf = AMediaCodec_getInputBuffer(enc, static_cast<size_t>(ix), &cap);
        const size_t remain = (frames - fed) * 4;
        const size_t n = std::min(cap, remain);
        if (n > 0 && buf) std::memcpy(buf, reinterpret_cast<const uint8_t*>(pcm.data() + fed * 2), n);
        const bool last = fed + n / 4 >= frames;
        AMediaCodec_queueInputBuffer(enc, static_cast<size_t>(ix), 0, n, static_cast<uint64_t>(fed) * 1000000ull / kMixRate,
                                     last ? AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM : 0);
        fed += n / 4;
        if (last) inEos = true;
      }
    }
    drain(inEos);
  }
  AMediaCodec_stop(enc);
  AMediaCodec_delete(enc);
  return !r.packets.empty();
}

}  // namespace

MixResult mixNative(const MixRequest& req) {
  MixResult r;
  if (req.segments.empty()) {
    r.error = "no segments";
    return r;
  }
  std::vector<float> clip;
  for (const auto& seg : req.segments) {
    if (cancelled(req)) {
      r.error = "cancelled";
      return r;
    }
    const int64_t frames = std::llround((seg.endUs - seg.startUs) / (req.speed > 0 ? req.speed : 1.0) / 1e6 * kMixRate);
    auto pcm = decodeRange(seg.path, seg.startUs, seg.endUs, 1.0, false, req.cancelled);
    if (req.speed != 1.0 && !pcm.empty()) {
      pcm = timeStretch(pcm.data(), pcm.size() / 2, 2, kMixRate, req.speed);
    }
    const size_t want = static_cast<size_t>(std::max<int64_t>(0, frames));
    if (pcm.size() < want * 2) pcm.resize(want * 2, 0.f);
    if (pcm.size() > want * 2) pcm.resize(want * 2);
    const float g = static_cast<float>(req.clipVolume * std::clamp(seg.volume, 0.0, 2.0));
    for (float& s : pcm) s *= g;
    clip.insert(clip.end(), pcm.begin(), pcm.end());
  }
  // freeze holds: insert silence in the clip bus
  if (!req.freezes.empty()) {
    std::vector<float> frozen;
    size_t src = 0;
    const size_t clipFrames = clip.size() / 2;
    auto take = [&](size_t n) {
      const size_t have = std::min(n, clipFrames > src ? clipFrames - src : 0);
      frozen.insert(frozen.end(), clip.begin() + static_cast<std::ptrdiff_t>(src * 2),
                    clip.begin() + static_cast<std::ptrdiff_t>((src + have) * 2));
      if (have < n) appendSilence(frozen, n - have);
      src += have;
    };
    size_t cursor = 0;
    auto sorted = req.freezes;
    std::sort(sorted.begin(), sorted.end());
    for (const auto& fz : sorted) {
      const size_t at = static_cast<size_t>(std::max<int64_t>(0, fz.first) * kMixRate / 1000000);
      if (at > cursor) take(at - cursor);
      appendSilence(frozen, static_cast<size_t>(std::max<int64_t>(0, fz.second) * kMixRate / 1000000));
      cursor = at;
    }
    if (src < clipFrames) take(clipFrames - src);
    clip.swap(frozen);
  }

  const size_t totalFrames = clip.size() / 2;
  std::vector<float> voice(totalFrames * 2, 0.f);
  for (const auto& v : req.voices) {
    auto pcm = decodeRange(v.path, v.inUs, v.outUs > v.inUs ? v.outUs : 0, 1.0, false, req.cancelled);
    const size_t start = static_cast<size_t>(std::max<int64_t>(0, v.startOutUs) * kMixRate / 1000000);
    const size_t n = pcm.size() / 2;
    for (size_t i = 0; i < n && start + i < totalFrames; ++i) {
      voice[(start + i) * 2] += pcm[i * 2] * static_cast<float>(v.volume);
      voice[(start + i) * 2 + 1] += pcm[i * 2 + 1] * static_cast<float>(v.volume);
    }
    if (v.originalVolume < 0.999) {
      const size_t play = v.durationUs > 0 ? static_cast<size_t>(v.durationUs * kMixRate / 1000000) : n;
      for (size_t i = 0; i < play && start + i < totalFrames; ++i) {
        clip[(start + i) * 2] *= static_cast<float>(v.originalVolume);
        clip[(start + i) * 2 + 1] *= static_cast<float>(v.originalVolume);
      }
    }
  }

  std::vector<float> music;
  if (!req.bgPath.empty() && req.bgVolume > 0) {
    music = decodeRange(req.bgPath, 0, 0, 1.0, true, req.cancelled);
    if (music.size() < totalFrames * 2) {
      std::vector<float> looped;
      looped.reserve(totalFrames * 2);
      while (looped.size() < totalFrames * 2 && !music.empty()) {
        const size_t need = totalFrames * 2 - looped.size();
        looped.insert(looped.end(), music.begin(), music.begin() + static_cast<std::ptrdiff_t>(std::min(need, music.size())));
      }
      music.swap(looped);
    }
    if (music.size() > totalFrames * 2) music.resize(totalFrames * 2);
  }

  if (req.cleanup && !clip.empty()) {
    HighPass hp(2, kMixRate);
    Denoiser dn(2, kMixRate);
    hp.process(clip.data(), totalFrames);
    dn.process(clip.data(), totalFrames);
    LoudnessMeter meter(2, kMixRate);
    meter.add(clip.data(), totalFrames);
    const float ng = static_cast<float>(normalizeGain(meter.integratedLufs()));
    for (float& s : clip) s *= ng;
    Limiter lim(2, kMixRate);
    lim.process(clip.data(), totalFrames);
  }

  std::vector<float> mixed(totalFrames * 2);
  std::vector<float> gains(totalFrames, 1.f);
  if (req.autoDuck && !music.empty()) {
    Ducker d(kMixRate, req.duckDb);
    d.process(clip.data(), 2, totalFrames, gains.data());
  }
  mixChunk(clip.data(), voice.data(), music.empty() ? nullptr : music.data(), mixed.data(), static_cast<int>(totalFrames), 1.f,
           1.f, static_cast<float>(req.bgVolume));
  if (req.autoDuck && !music.empty()) {
    // mixChunk already added music * bgVolume; re-apply duck on the music contribution
    for (size_t i = 0; i < totalFrames; ++i) {
      const float duck = gains[i];
      mixed[i * 2] -= music[i * 2] * static_cast<float>(req.bgVolume) * (1.f - duck);
      mixed[i * 2 + 1] -= music[i * 2 + 1] * static_cast<float>(req.bgVolume) * (1.f - duck);
    }
  }

  std::vector<int16_t> pcm(totalFrames * 2);
  const double totalSec = static_cast<double>(totalFrames) / kMixRate;
  finishChunk(mixed.data(), pcm.data(), static_cast<int>(totalFrames), 1.f, 0.0, totalSec, req.fadeIn, req.fadeOut);
  if (req.waveform) r.bars = barsFromStereo(mixed.data(), totalFrames, kMixRate);
  if (!encodeAac(pcm, r, req.cancelled)) {
    if (r.error.empty()) r.error = "aac encode failed";
    return r;
  }
  r.ok = true;
  ALOG("native audio mix frames=%zu packets=%zu bars=%zu", totalFrames, r.packets.size(), r.bars.size());
  return r;
}

std::vector<float> waveformNative(const std::string& path, int64_t startUs, int64_t endUs, int fps) {
  auto pcm = decodeRange(path, startUs, endUs, 1.0, false, {});
  return barsFromStereo(pcm.data(), pcm.size() / 2, kMixRate, fps);
}

}  // namespace cc::audio

#endif  // __ANDROID__
