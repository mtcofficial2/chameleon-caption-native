#include "video/video.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
#if defined(CHAMELEON_HAS_FFMPEG)
extern "C" {
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
#include <libavutil/imgutils.h>
#include <libavutil/display.h>
}
#endif

namespace cc {
#if defined(CHAMELEON_HAS_FFMPEG)
bool ffmpegAvailable() { return true; }

bool probeVideo(const std::string& path, double& dur, int& w, int& h, double& fps, bool& audio, int& rotation) {
  AVFormatContext* fmt = nullptr;
  if (avformat_open_input(&fmt, path.c_str(), nullptr, nullptr) < 0) return false;
  bool ok = avformat_find_stream_info(fmt, nullptr) >= 0;
  int vi = ok ? av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0) : -1;
  if (vi >= 0) {
    AVStream* s = fmt->streams[vi];
    w = s->codecpar->width; h = s->codecpar->height;
    fps = s->avg_frame_rate.den ? av_q2d(s->avg_frame_rate) : 30;
    dur = fmt->duration > 0 ? fmt->duration / double(AV_TIME_BASE) : 0;
    audio = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0) >= 0;
    rotation = 0;
  }
  avformat_close_input(&fmt);
  return vi >= 0;
}

namespace {
// Demux + decode (hardware decoder first: h264_mediacodec on Android; VideoToolbox via
// hwaccel on iOS; software fallback for desktop tests) -> scaled RGBA at export size.
class FfSource : public FrameSource {
 public:
  bool open(const std::string& path, int W, int H, bool cover) {
    W_ = W; H_ = H; cover_ = cover;
    if (avformat_open_input(&fmt_, path.c_str(), nullptr, nullptr) < 0 || avformat_find_stream_info(fmt_, nullptr) < 0) return false;
    vi_ = av_find_best_stream(fmt_, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vi_ < 0) return false;
    AVStream* s = fmt_->streams[vi_];
    const AVCodec* dec = nullptr;
#if defined(__ANDROID__)
    if (s->codecpar->codec_id == AV_CODEC_ID_H264) dec = avcodec_find_decoder_by_name("h264_mediacodec");
#endif
    if (!dec) dec = avcodec_find_decoder(s->codecpar->codec_id);
    ctx_ = avcodec_alloc_context3(dec);
    avcodec_parameters_to_context(ctx_, s->codecpar);
    if (avcodec_open2(ctx_, dec, nullptr) < 0) return false;
    pkt_ = av_packet_alloc(); frame_ = av_frame_alloc();
    dur_ = fmt_->duration > 0 ? fmt_->duration / double(AV_TIME_BASE) : 0;
    return true;
  }
  ~FfSource() override { sws_freeContext(sws_); av_frame_free(&frame_); av_packet_free(&pkt_); avcodec_free_context(&ctx_); avformat_close_input(&fmt_); }
  double duration() const override { return dur_; }
  bool next(Bitmap& out, double& pts) override {
    for (;;) {
      int r = avcodec_receive_frame(ctx_, frame_);
      if (r == 0) { convert(out); pts = frame_->best_effort_timestamp * av_q2d(fmt_->streams[vi_]->time_base); return true; }
      if (r == AVERROR_EOF) return false;
      if (eof_) { avcodec_send_packet(ctx_, nullptr); continue; }
      if (av_read_frame(fmt_, pkt_) < 0) { eof_ = true; avcodec_send_packet(ctx_, nullptr); continue; }
      if (pkt_->stream_index == vi_) avcodec_send_packet(ctx_, pkt_);
      av_packet_unref(pkt_);
    }
  }
 private:
  void convert(Bitmap& out) {
    float s = cover_ ? std::max(W_ / float(frame_->width), H_ / float(frame_->height)) : std::min(W_ / float(frame_->width), H_ / float(frame_->height));
    int dw = std::max(2, int(frame_->width * s)), dh = std::max(2, int(frame_->height * s));
    sws_ = sws_getCachedContext(sws_, frame_->width, frame_->height, AVPixelFormat(frame_->format), dw, dh, AV_PIX_FMT_RGBA, SWS_BILINEAR, nullptr, nullptr, nullptr);
    // swscale's x86 SIMD paths (e.g. the AVX2/AVX-512 yuv2rgb converters in FFmpeg 6.x) write whole
    // 16/32-pixel vectors, so the last row may be stored past dw*4 bytes. A tightly packed dw*dh*4
    // buffer then overruns into the heap ("malloc(): corrupted top size" on CI). Give every row a
    // 64-byte-aligned stride and keep extra padding after the last row, as av_image_alloc would.
    stride_ = (dw * 4 + 63) & ~63;
    tmp_.assign(size_t(stride_) * dh + kSwsPad, 0);
    uint8_t* dst[4] = {tmp_.data(), nullptr, nullptr, nullptr}; int ls[4] = {stride_, 0, 0, 0};
    sws_scale(sws_, frame_->data, frame_->linesize, 0, frame_->height, dst, ls);
    int ox = (W_ - dw) / 2, oy = (H_ - dh) / 2;
    for (int y = 0; y < H_; ++y) {
      int sy = y - oy; uint8_t* row = out.row(y);
      for (int x = 0; x < W_; ++x) {
        int sx = x - ox;
        if (sx < 0 || sy < 0 || sx >= dw || sy >= dh) { row[x*4] = 16; row[x*4+1] = 18; row[x*4+2] = 22; row[x*4+3] = 255; continue; }
        std::memcpy(row + x * 4, tmp_.data() + size_t(sy) * stride_ + size_t(sx) * 4, 4);
      }
    }
  }
  AVFormatContext* fmt_ = nullptr; AVCodecContext* ctx_ = nullptr; AVPacket* pkt_ = nullptr; AVFrame* frame_ = nullptr; SwsContext* sws_ = nullptr;
  static constexpr size_t kSwsPad = 256;
  int vi_ = -1, W_ = 0, H_ = 0, stride_ = 0; bool cover_ = true, eof_ = false; double dur_ = 0; std::vector<uint8_t> tmp_;
};

// H.264 encode: h264_mediacodec (Android) / h264_videotoolbox (Apple) first, then software.
class FfSink : public FrameSink {
 public:
  bool open(const std::string& path, int W, int H, int64_t bitrate, int fps) {
    W_ = W; H_ = H;
    if (avformat_alloc_output_context2(&fmt_, nullptr, "mp4", path.c_str()) < 0) return false;
    const char* names[] = {
#if defined(__ANDROID__)
        "h264_mediacodec",
#elif defined(__APPLE__)
        "h264_videotoolbox",
#endif
        "libx264", "libopenh264", "h264_mf", "mpeg4"};
    for (auto n : names) {
      const AVCodec* c = avcodec_find_encoder_by_name(n);
      if (!c) continue;
      ctx_ = avcodec_alloc_context3(c);
      ctx_->width = W; ctx_->height = H; ctx_->time_base = {1, fps}; ctx_->framerate = {fps, 1};
      ctx_->pix_fmt = std::string(n) == "h264_mediacodec" || std::string(n) == "h264_videotoolbox" ? AV_PIX_FMT_NV12 : AV_PIX_FMT_YUV420P;
      ctx_->bit_rate = bitrate; ctx_->gop_size = fps * 2;
      if (fmt_->oformat->flags & AVFMT_GLOBALHEADER) ctx_->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
      if (avcodec_open2(ctx_, c, nullptr) == 0) { encoder_ = n; break; }
      avcodec_free_context(&ctx_);
    }
    if (!ctx_) return false;
    st_ = avformat_new_stream(fmt_, nullptr);
    avcodec_parameters_from_context(st_->codecpar, ctx_);
    st_->time_base = ctx_->time_base;
    if (!(fmt_->oformat->flags & AVFMT_NOFILE) && avio_open(&fmt_->pb, path.c_str(), AVIO_FLAG_WRITE) < 0) return false;
    if (avformat_write_header(fmt_, nullptr) < 0) return false;
    frame_ = av_frame_alloc(); frame_->format = ctx_->pix_fmt; frame_->width = W; frame_->height = H;
    if (av_frame_get_buffer(frame_, 0) < 0) return false;
    pkt_ = av_packet_alloc();
    sws_ = sws_getContext(W, H, AV_PIX_FMT_RGBA, W, H, ctx_->pix_fmt, SWS_BILINEAR, nullptr, nullptr, nullptr);
    return true;
  }
  ~FfSink() override { sws_freeContext(sws_); av_frame_free(&frame_); av_packet_free(&pkt_); avcodec_free_context(&ctx_); if (fmt_) { if (fmt_->pb) avio_closep(&fmt_->pb); avformat_free_context(fmt_); } }
  bool write(const Bitmap& rgba, double pts) override {
    if (av_frame_make_writable(frame_) < 0) return false;
    // Same SIMD rule on the input side: stage rows into an aligned, padded buffer so swscale's
    // vector loads never run off the end of the caller's tightly packed bitmap.
    const int rowBytes = rgba.w * 4, stride = (rowBytes + 63) & ~63;
    if (stage_.size() < size_t(stride) * H_ + 256) stage_.assign(size_t(stride) * H_ + 256, 0);
    for (int y = 0; y < H_ && y < rgba.h; ++y) std::memcpy(stage_.data() + size_t(y) * stride, rgba.px.data() + size_t(y) * rowBytes, size_t(rowBytes));
    const uint8_t* src[4] = {stage_.data(), nullptr, nullptr, nullptr}; int ls[4] = {stride, 0, 0, 0};
    sws_scale(sws_, src, ls, 0, H_, frame_->data, frame_->linesize);
    int64_t p = std::llround(pts * ctx_->time_base.den / ctx_->time_base.num);
    if (p <= last_) p = last_ + 1;
    last_ = p; frame_->pts = p;
    return drain(frame_);
  }
  bool finish() override { if (!drain(nullptr)) return false; return av_write_trailer(fmt_) == 0; }
  std::string encoder_;
 private:
  bool drain(AVFrame* f) {
    if (avcodec_send_frame(ctx_, f) < 0) return false;
    while (avcodec_receive_packet(ctx_, pkt_) == 0) {
      av_packet_rescale_ts(pkt_, ctx_->time_base, st_->time_base);
      pkt_->stream_index = st_->index;
      if (av_interleaved_write_frame(fmt_, pkt_) < 0) return false;
    }
    return true;
  }
  AVFormatContext* fmt_ = nullptr; AVCodecContext* ctx_ = nullptr; AVStream* st_ = nullptr; AVFrame* frame_ = nullptr; AVPacket* pkt_ = nullptr; SwsContext* sws_ = nullptr;
  int W_ = 0, H_ = 0; int64_t last_ = -1; std::vector<uint8_t> stage_;
};
}  // namespace

std::unique_ptr<FrameSource> openFfmpegSource(const std::string& path, int w, int h, const Json& bg) {
  auto s = std::make_unique<FfSource>();
  if (!s->open(path, w, h, bg.value("fit", "cover") == "cover")) return nullptr;
  return s;
}
std::unique_ptr<FrameSink> openFfmpegSink(const std::string& path, const std::string&, int w, int h, int64_t bitrate, int fps, double, double) {
  auto s = std::make_unique<FfSink>();
  if (!s->open(path, w, h, bitrate, fps)) return nullptr;
  return s;
}
#else
bool ffmpegAvailable() { return false; }
bool probeVideo(const std::string&, double&, int&, int&, double&, bool&, int&) { return false; }
std::unique_ptr<FrameSource> openFfmpegSource(const std::string&, int, int, const Json&) { return nullptr; }
std::unique_ptr<FrameSink> openFfmpegSink(const std::string&, const std::string&, int, int, int64_t, int, double, double) { return nullptr; }
#endif
}  // namespace cc
