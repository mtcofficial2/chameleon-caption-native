#include "video/video.hpp"
#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <deque>

namespace cc {
static int evenDown(double v) { int f = static_cast<int>(std::floor(v + 1e-4)); return std::max(2, f - (f % 2)); }

int64_t exportBitrate(int w, int h) {
  double ratio = (std::max(2, w) * 1.0 * std::max(2, h)) / (1080.0 * 1920.0);
  int64_t scaled = std::llround(10000000 * ratio);
  if (std::min(w, h) >= 1000) return std::max<int64_t>(8000000, std::min<int64_t>(10000000, scaled));
  return std::max<int64_t>(6000000, scaled);
}

VideoPlan planExport(const Json& doc, int srcW, int srcH, double srcDuration) {
  std::string aspect = doc["canvas"]["aspectRatio"].is_string() ? doc["canvas"]["aspectRatio"].get<std::string>() : "9/16";
  if (aspect != "9/16" && aspect != "4/5" && aspect != "1/1") aspect = "9/16";
  const Json& v = doc.contains("video") ? doc["video"] : Json::object();
  int shortEdge = v.value("exportQuality", "1080") == "720" ? 720 : 1080;
  // Captions always export on the 1080 (or 720) canvas so type stays sharp. A smaller source is fitted
  // into that canvas; the source picture itself is not claimed as a native 1080p upscale.
  bool limited = srcW > 0 && srcH > 0 && std::min(srcW, srcH) < shortEdge;
  int w = evenDown(std::min(shortEdge, 1080));
  int h = heightForAspect(aspect, w);
  if (h % 2) h -= 1;
  if (std::max(w, h) > 1920) { double s = 1920.0 / std::max(w, h); w = evenDown(w * s); h = heightForAspect(aspect, w); if (h % 2) h -= 1; }
  double dur = srcDuration > 0 ? srcDuration : v.value("sourceDuration", 0.0);
  Trim t = clampTrim(v.value("trimStart", 0.0), v.value("trimEnd", 0.0), dur);
  return {w, std::max(2, h), limited, t.start, t.end, t.limited, exportBitrate(w, h), 30};
}

int runPipeline(FrameSource& src, FrameSink& sink, const Bitmap& overlay, BitmapPool& pool, int w, int h, double trimStart, double trimEnd,
                std::atomic<bool>& cancel, const std::function<void(double)>& progress, PipelineStats* stats,
                const std::function<std::shared_ptr<const Bitmap>(double pts)>& overlayAt) {
  std::mutex m; std::condition_variable cv;
  std::deque<std::pair<BitmapPool::Lease, double>> q;
  bool done = false, failed = false;
  std::thread decoder([&] {
    while (!cancel) {
      auto lease = pool.acquire(w, h);  // blocks: bounds frames in flight
      double pts = 0;
      if (!src.next(*lease, pts)) break;
      if (pts < trimStart) continue;
      if (trimEnd > trimStart && pts >= trimEnd) break;
      std::lock_guard<std::mutex> l(m);
      q.emplace_back(std::move(lease), pts);
      cv.notify_one();
    }
    std::lock_guard<std::mutex> l(m); done = true; cv.notify_one();
  });
  size_t frames = 0;
  double span = std::max(1e-6, (trimEnd > trimStart ? trimEnd : src.duration()) - trimStart);
  for (;;) {
    std::unique_lock<std::mutex> l(m);
    cv.wait(l, [&] { return !q.empty() || done; });
    if (q.empty() && done) break;
    auto item = std::move(q.front()); q.pop_front();
    l.unlock();
    if (cancel) continue;
    if (overlayAt) {
      auto live = overlayAt(item.second);
      composite(*item.first, live ? *live : overlay);
    } else {
      composite(*item.first, overlay);  // overlay bitmap reused for every frame
    }
    if (!sink.write(*item.first, item.second - trimStart)) { failed = true; cancel = true; continue; }
    ++frames;
    if (progress) progress(std::min(1.0, (item.second - trimStart) / span));
  }
  decoder.join();
  if (stats) { stats->frames = frames; stats->peakInFlight = pool.peakInFlight(); stats->allocatedBuffers = pool.allocated(); }
  if (failed) return 7;
  if (cancel) return 5;
  if (!sink.finish()) return 7;
  if (progress) progress(1.0);
  return 0;
}
}  // namespace cc
