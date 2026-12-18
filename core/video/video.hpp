#pragma once
#include <atomic>
#include <functional>
#include <memory>
#include <thread>
#include "document/document.hpp"
#include "render/renderer.hpp"

namespace cc {
struct VideoPlan { int width, height; bool limitedBySource; double trimStart, trimEnd; bool trimLimited; int64_t bitrate; int fps; };
VideoPlan planExport(const Json& doc, int srcW, int srcH, double srcDuration);
int64_t exportBitrate(int w, int h);

// Frame source/sink interfaces: the phone build plugs FFmpeg demux + MediaCodec /
// VideoToolbox decode and encode in here; tests plug synthetic sources.
struct FrameSource { virtual ~FrameSource() = default; virtual bool next(Bitmap& rgba, double& pts) = 0; virtual double duration() const = 0; };
struct FrameSink { virtual ~FrameSink() = default; virtual bool write(const Bitmap& rgba, double pts) = 0; virtual bool finish() = 0; };

struct PipelineStats { size_t frames = 0, peakInFlight = 0, allocatedBuffers = 0; };
// Two-stage streaming pipeline: decode thread -> bounded pool (2..4 frames) -> composite+encode.
// Returns 0 ok, 5 cancelled, 7 failure.
int runPipeline(FrameSource& src, FrameSink& sink, const Bitmap& overlay, BitmapPool& pool, int w, int h,
                double trimStart, double trimEnd, std::atomic<bool>& cancel, const std::function<void(double)>& progress, PipelineStats* stats,
                const std::function<std::shared_ptr<const Bitmap>(double pts)>& overlayAt = nullptr);

bool ffmpegAvailable();
bool probeVideo(const std::string& path, double& dur, int& w, int& h, double& fps, bool& audio, int& rotation);
std::unique_ptr<FrameSource> openFfmpegSource(const std::string& path, int outW, int outH, const Json& background);
std::unique_ptr<FrameSink> openFfmpegSink(const std::string& path, const std::string& srcPath, int w, int h, int64_t bitrate, int fps, double trimStart, double trimEnd);
}  // namespace cc
