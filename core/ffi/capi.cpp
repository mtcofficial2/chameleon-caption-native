#include "chameleon_core.h"
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include "document/history.hpp"
#include "layout/layout.hpp"
#include "render/renderer.hpp"
#include "render/caption_motion.hpp"
#include "storage/store.hpp"
#include "video/video.hpp"

using namespace cc;
struct cc_document {
  EditableDocument ed;
  mutable std::mutex m;
  double timeMs = -1;
  double animMs = -1;
  Json snap;
  uint64_t snapRev = 0;
  double snapTime = -2, snapAnim = -2;
  bool snapValid = false;
  explicit cc_document(Json d) : ed(std::move(d)) {}
};
static const Json& renderSnapshotRef(cc_document* d) {
  const uint64_t rev = d->ed.revision();
  if (d->snapValid && d->snapRev == rev && d->snapTime == d->timeMs && d->snapAnim == d->animMs) return d->snap;
  d->snap = d->timeMs >= 0 ? timeFilteredDoc(d->ed.json(), d->timeMs) : d->ed.json();
  double anim = d->animMs >= 0 ? d->animMs : d->timeMs;
  if (anim >= 0) d->snap["_animMs"] = anim;
  d->snapRev = rev;
  d->snapTime = d->timeMs;
  d->snapAnim = d->animMs;
  d->snapValid = true;
  return d->snap;
}
static Json renderSnapshot(cc_document* d) { return renderSnapshotRef(d); }
struct cc_renderer {
  Renderer r;
  // latest-wins preview worker
  std::mutex pm; std::condition_variable pcv; std::thread worker; bool stop = false, pending = false;
  Json reqDoc; std::string reqToday; uint32_t reqW = 0, reqH = 0;
  std::vector<uint8_t> frame; uint32_t fw = 0, fh = 0; uint64_t seq = 0; double ms = 0;
  explicit cc_renderer(size_t n) : r(n) {}
  ~cc_renderer() { { std::lock_guard<std::mutex> l(pm); stop = true; } pcv.notify_all(); if (worker.joinable()) worker.join(); }
  void loop() {
    for (;;) {
      Json doc; std::string today; uint32_t mw, mh;
      { std::unique_lock<std::mutex> l(pm); pcv.wait(l, [&] { return stop || pending; }); if (stop) return; doc = std::move(reqDoc); today = reqToday; mw = reqW; mh = reqH; pending = false; }
      auto t0 = std::chrono::steady_clock::now();
      try {
        std::lock_guard<std::mutex> rl(r.mutex());
        Layout L = computeLayout(doc, defaultShaper());
        float scale = std::min(mw / L.frameW, mh / std::max(1.f, L.frameH));
        int w = std::max(1, int(L.frameW * scale)), h = std::max(1, int(L.frameH * scale));
        auto lease = r.pool().acquire(w, h);
        r.renderFull(doc, today, scale, *lease);
        double dt = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        std::lock_guard<std::mutex> l(pm);
        const bool same = fw == static_cast<uint32_t>(lease->w) && fh == static_cast<uint32_t>(lease->h) &&
                          frame.size() == lease->px.size() &&
                          (frame.empty() || std::memcmp(frame.data(), lease->px.data(), frame.size()) == 0);
        ms = dt;
        if (!same) {
          frame.assign(lease->px.begin(), lease->px.end()); fw = lease->w; fh = lease->h; ++seq;  // unchanged pixels keep the previous sequence
        }
      } catch (...) {}
    }
  }
};
struct cc_store { Store s; explicit cc_store(const std::string& p) : s(p) {} };
struct cc_export_job { std::thread t; std::atomic<bool> cancel{false}; std::atomic<int> status{-1}; };

namespace {
thread_local std::string g_err;
char* dup(const std::string& s) { char* p = static_cast<char*>(std::malloc(s.size() + 1)); if (p) std::memcpy(p, s.c_str(), s.size() + 1); return p; }
template <class F> auto guard(F&& f, decltype(f()) onError) -> decltype(f()) {
  try { g_err.clear(); return f(); }
  catch (const Error& e) { g_err = e.what(); }
  catch (const std::exception& e) { g_err = e.what(); }
  catch (...) { g_err = "unknown error"; }
  return onError;
}
cc_status statusOf() { return CC_ERR_INTERNAL; }
template <class F> cc_status run(F&& f) {
  try { g_err.clear(); f(); return CC_OK; }
  catch (const Error& e) { g_err = e.what(); return static_cast<cc_status>(e.status); }
  catch (const std::exception& e) { g_err = e.what(); return statusOf(); }
}
Json parse(const char* s) { if (!s) throw Error(1, "null json"); Json j = Json::parse(s, nullptr, false); if (j.is_discarded()) throw Error(2, "invalid JSON"); return j; }
}  // namespace

extern "C" {
uint32_t cc_abi_version(void) { return CC_ABI_VERSION; }
const char* cc_version_string(void) { return "chameleon-core 1.0.0"; }
char* cc_last_error(void) { return g_err.empty() ? nullptr : dup(g_err); }
void cc_string_free(char* s) { std::free(s); }

char* cc_fonts_catalog_json(void) {
  Json a = Json::array();
  for (auto& f : fontCatalog()) a.push_back({{"id", f.id}, {"name", f.name}, {"group", f.group}});
  return dup(a.dump());
}
cc_status cc_fonts_register(const char* token, const char* path) {
  return run([&] { if (!token || !path || !(isFontToken(token) || std::string(token) == "emoji")) throw Error(1, "unknown font token"); if (!registerFontFile(token, 400, path)) throw Error(3, "font unreadable"); });
}
cc_status cc_fonts_register_bytes(const char* token, int32_t weight, const uint8_t* data, size_t len) {
  return run([&] { if (!token || !(isFontToken(token) || std::string(token) == "emoji") || !data || !len) throw Error(1, "bad font argument"); if (!registerFontBytes(token, weight, data, len)) throw Error(2, "not a TrueType font"); });
}
int32_t cc_text_backend(void) { return defaultShaper().backendId(); }

cc_document* cc_document_new(cc_kind kind) {
  return guard([&]() -> cc_document* { auto d = new cc_document(createDocument(static_cast<Kind>(kind), localDate())); return d; }, nullptr);
}
cc_document* cc_document_from_json(const char* json) {
  return guard([&]() -> cc_document* {
    if (!json) throw Error(1, "null json");
    auto p = parseDesignFile(json);
    if (!p.ok) throw Error(2, p.error);
    return new cc_document(p.doc);
  }, nullptr);
}
cc_document* cc_document_from_template_json(const char* t) {
  return guard([&]() -> cc_document* { auto v = validateDesign(projectFromTemplate(parse(t))); if (!v.ok) throw Error(2, v.error); return new cc_document(v.doc); }, nullptr);
}
char* cc_document_to_json(const cc_document* d) { return guard([&]() -> char* { std::lock_guard<std::mutex> l(d->m); return dup(d->ed.json().dump()); }, nullptr); }
char* cc_document_to_file_json(const cc_document* d) { return guard([&]() -> char* { std::lock_guard<std::mutex> l(d->m); return dup(designFile(d->ed.json()).dump(2)); }, nullptr); }
void cc_document_free(cc_document* d) { delete d; }
uint64_t cc_document_revision(const cc_document* d) { std::lock_guard<std::mutex> l(d->m); return d->ed.revision(); }
char* cc_document_get(const cc_document* d, const char* ptr) {
  return guard([&]() -> char* { std::lock_guard<std::mutex> l(d->m); auto p = Json::json_pointer(ptr ? ptr : ""); if (!d->ed.json().contains(p)) throw Error(6, "no such path"); return dup(d->ed.json()[p].dump()); }, nullptr);
}
cc_status cc_document_set(cc_document* d, const char* ptr, const char* value) {
  return run([&] { if (!d || !ptr) throw Error(1, "null argument"); std::lock_guard<std::mutex> l(d->m); d->ed.set(ptr, parse(value)); });
}
void cc_document_begin_group(cc_document* d) { std::lock_guard<std::mutex> l(d->m); d->ed.beginGroup(); }
void cc_document_end_group(cc_document* d) { std::lock_guard<std::mutex> l(d->m); d->ed.endGroup(); }
int32_t cc_document_can_undo(const cc_document* d) { std::lock_guard<std::mutex> l(d->m); return d->ed.canUndo(); }
int32_t cc_document_can_redo(const cc_document* d) { std::lock_guard<std::mutex> l(d->m); return d->ed.canRedo(); }
cc_status cc_document_undo(cc_document* d) { return run([&] { std::lock_guard<std::mutex> l(d->m); if (!d->ed.undo()) throw Error(6, "nothing to undo"); }); }
cc_status cc_document_redo(cc_document* d) { return run([&] { std::lock_guard<std::mutex> l(d->m); if (!d->ed.redo()) throw Error(6, "nothing to redo"); }); }
cc_status cc_document_apply_template(cc_document* d, const char* t) {
  // v2.1.9: {"convertKind": "video" | "photo-graphic" | "caption-card"} switches the project's media type in place, keeping its design
  return run([&] {
    std::lock_guard<std::mutex> l(d->m);
    Json tj = parse(t);
    if (tj.is_object() && tj.contains("convertKind") && tj["convertKind"].is_string()) d->ed.replace(convertKind(d->ed.json(), tj["convertKind"].get<std::string>()), true);
    else d->ed.replace(applyTemplate(d->ed.json(), tj), true);
  });
}
char* cc_document_make_template(const cc_document* d, const char* name) {
  return guard([&]() -> char* { std::lock_guard<std::mutex> l(d->m); return dup(makeTemplate(d->ed.json(), name ? name : "Template").dump()); }, nullptr);
}
void cc_document_set_today(cc_document* d, const char* iso) { std::lock_guard<std::mutex> l(d->m); d->ed.setToday(iso ? iso : ""); }

char* cc_layout_json(const cc_document* d) {
  return guard([&]() -> char* { std::lock_guard<std::mutex> l(d->m); return dup(layoutToJsonFor(d->ed.json(), computeLayout(d->ed.json(), defaultShaper()), defaultShaper()).dump()); }, nullptr);
}
char* cc_document_retarget_json(const cc_document* d, const char* aspect) {
  return guard([&]() -> char* {
    if (!d || !aspect) throw Error(1, "null argument");
    std::string a = aspect;
    if (a != "9/16" && a != "4/5" && a != "1/1" && a != "3/4" && a != "16/9") throw Error(1, "unsupported aspect ratio");
    std::lock_guard<std::mutex> l(d->m);
    return dup(retargetAspect(d->ed.json(), a, defaultShaper()).dump());
  }, nullptr);
}
char* cc_snap_caption_json(const cc_document* d, double x, double y, double cw, double ch) {
  return guard([&]() -> char* {
    std::lock_guard<std::mutex> l(d->m);
    const Json& j = d->ed.json();
    double fw = j["canvas"]["width"].get<double>(), fh = j["canvas"]["height"].is_number() ? j["canvas"]["height"].get<double>() : ch;
    auto r = snapCaption(x, y, cw, ch, fw, fh, j.contains("video") ? j["video"]["frame"].get<std::string>() : "newsroom");
    return dup(Json{{"x", r.x}, {"y", r.y}, {"guides", r.guides}}.dump());
  }, nullptr);
}

cc_renderer* cc_renderer_new(uint32_t n) { return guard([&]() -> cc_renderer* { return new cc_renderer(n); }, nullptr); }
void cc_renderer_free(cc_renderer* r) { delete r; }
cc_status cc_renderer_set_asset(cc_renderer* r, const char* id, const char* path) { return run([&] { if (!r || !id || !path) throw Error(1, "null argument"); r->r.setAsset(id, path); }); }
cc_status cc_render_png(cc_renderer* r, const cc_document* d, const char* out, cc_progress_fn progress, void* user) {
  return run([&] {
    if (!r || !d || !out) throw Error(1, "null argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = d->ed.json(); today = d->ed.today(); }
    if (progress) progress(user, 0.0);
    std::lock_guard<std::mutex> l(r->r.mutex());
    if (!r->r.renderPng(doc, today, out)) throw Error(3, "could not write PNG");
    if (progress) progress(user, 1.0);
  });
}
cc_status cc_render_exact_rgba(cc_renderer* r, const cc_document* d, uint32_t reqW, uint32_t reqH, uint8_t* dst, uint32_t stride, uint32_t* ow, uint32_t* oh) {
  return run([&] {
    if (!r || !d || !dst || !ow || !oh || reqW == 0 || reqH == 0) throw Error(1, "bad argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = renderSnapshotRef(const_cast<cc_document*>(d)); today = d->ed.today(); }
    std::lock_guard<std::mutex> l(r->r.mutex());
    auto lease = r->r.pool().acquire(static_cast<int>(reqW), static_cast<int>(reqH));
    r->r.renderExact(doc, today, static_cast<int>(reqW), static_cast<int>(reqH), *lease);
    if (lease->w != static_cast<int>(reqW) || lease->h != static_cast<int>(reqH)) throw Error(7, "exact overlay size mismatch");
    if (stride < reqW * 4) throw Error(1, "stride too small");
    for (uint32_t y = 0; y < reqH; ++y) std::memcpy(dst + size_t(y) * stride, lease->row(static_cast<int>(y)), size_t(reqW) * 4);
    *ow = reqW; *oh = reqH;
  });
}
cc_status cc_render_exact_rgba_rect(cc_renderer* r, const cc_document* d, uint32_t reqW, uint32_t reqH, uint32_t x, uint32_t y, uint32_t clipW, uint32_t clipH, uint8_t* dst, uint32_t stride) {
  return run([&] {
    if (!r || !d || !dst || reqW == 0 || reqH == 0 || clipW == 0 || clipH == 0) throw Error(1, "bad argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = renderSnapshotRef(const_cast<cc_document*>(d)); today = d->ed.today(); }
    std::lock_guard<std::mutex> l(r->r.mutex());
    Bitmap clip;
    r->r.renderExactRect(doc, today, static_cast<int>(reqW), static_cast<int>(reqH), static_cast<int>(x), static_cast<int>(y), static_cast<int>(clipW), static_cast<int>(clipH), clip);
    if (clip.w != static_cast<int>(clipW) || clip.h != static_cast<int>(clipH)) throw Error(7, "exact overlay clip size mismatch");
    if (stride < clipW * 4) throw Error(1, "stride too small");
    for (uint32_t row = 0; row < clipH; ++row) std::memcpy(dst + size_t(row) * stride, clip.row(static_cast<int>(row)), size_t(clipW) * 4);
  });
}
int32_t cc_overlay_dirty_rects(const cc_document* d, uint64_t prev_key, double anim_ms, uint32_t req_w, uint32_t req_h, int32_t* out_xywh) {
  if (!d || !out_xywh || req_w == 0 || req_h == 0) return 0;
  OverlayDirtyRect rects[2];
  int n = 0;
  {
    std::lock_guard<std::mutex> l(d->m);
    n = overlayDirtyRects(d->ed.json(), prev_key, anim_ms, static_cast<int>(req_w), static_cast<int>(req_h), rects);
  }
  for (int i = 0; i < n; ++i) {
    out_xywh[i * 4 + 0] = rects[i].x; out_xywh[i * 4 + 1] = rects[i].y;
    out_xywh[i * 4 + 2] = rects[i].w; out_xywh[i * 4 + 3] = rects[i].h;
  }
  return n;
}
cc_status cc_render_background_png(cc_renderer* r, const cc_document* d, const char* out) {
  return run([&] {
    if (!r || !d || !out) throw Error(1, "null argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = d->ed.json(); today = d->ed.today(); }
    std::lock_guard<std::mutex> l(r->r.mutex());
    if (!r->r.renderBackgroundPng(doc, today, out)) throw Error(3, "could not write PNG");
  });
}
cc_status cc_render_preview_rgba(cc_renderer* r, const cc_document* d, uint32_t maxW, uint32_t maxH, uint8_t* dst, uint32_t stride, uint32_t* ow, uint32_t* oh) {
  return run([&] {
    if (!r || !d || !dst || !ow || !oh || maxW == 0 || maxH == 0) throw Error(1, "bad argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = renderSnapshot(const_cast<cc_document*>(d)); today = d->ed.today(); }
    std::lock_guard<std::mutex> l(r->r.mutex());
    Layout L = computeLayout(doc, defaultShaper());
    float scale = std::min(maxW / L.frameW, maxH / std::max(1.f, L.frameH));
    int w = std::max(1, int(L.frameW * scale)), h = std::max(1, int(L.frameH * scale));
    auto lease = r->r.pool().acquire(w, h);
    r->r.renderFull(doc, today, scale, *lease);
    if (stride < uint32_t(lease->w) * 4) throw Error(1, "stride too small");
    for (int y = 0; y < lease->h; ++y) std::memcpy(dst + size_t(y) * stride, lease->row(y), size_t(lease->w) * 4);
    *ow = lease->w; *oh = lease->h;
  });
}
cc_status cc_render_layers_rgba(cc_renderer* r, const cc_document* d, uint32_t maxW, uint32_t maxH, uint8_t* base, uint8_t* card, uint8_t* top, uint32_t stride, uint32_t* ow, uint32_t* oh) {
  return run([&] {
    if (!r || !d || !ow || !oh || maxW == 0 || maxH == 0) throw Error(1, "bad argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = renderSnapshot(const_cast<cc_document*>(d)); today = d->ed.today(); }
    std::lock_guard<std::mutex> l(r->r.mutex());
    Layout L = computeLayout(doc, defaultShaper());
    float scale = std::min(maxW / L.frameW, maxH / std::max(1.f, L.frameH));
    int w = std::max(1, int(L.frameW * scale)), h = std::max(1, int(L.frameH * scale));
    struct Out { uint8_t* dst; unsigned layers; } outs[] = {{base, kLayerBackground | kLayerChromeUnder}, {card, kLayerCard}, {top, kLayerChromeOver}};
    auto lease = r->r.pool().acquire(w, h);
    for (auto& o : outs) {
      if (!o.dst) continue;
      r->r.renderLayer(doc, today, scale, o.layers, *lease);  // sized exactly like renderFull's output
      if (stride < uint32_t(lease->w) * 4) throw Error(1, "stride too small");
      for (int y = 0; y < lease->h; ++y) std::memcpy(o.dst + size_t(y) * stride, lease->row(y), size_t(lease->w) * 4);
    }
    *ow = lease->w; *oh = lease->h;
  });
}
void cc_document_set_time_ms(cc_document* d, double ms) { if (!d) return; std::lock_guard<std::mutex> l(d->m); d->timeMs = ms; }
void cc_document_set_anim_ms(cc_document* d, double ms) { if (!d) return; std::lock_guard<std::mutex> l(d->m); d->animMs = ms; }
uint64_t cc_overlay_anim_state_key(const cc_document* d, double anim_ms) {
  if (!d) return 0;
  std::lock_guard<std::mutex> l(d->m);
  Json live = d->ed.json();
  if (anim_ms >= 0) live["_animMs"] = anim_ms;
  return overlayAnimStateKey(live);
}
cc_status cc_render_stickers_png(cc_renderer* r, const cc_document* d, const char* ids_json, const char* out) {
  return run([&] {
    if (!r || !d || !out) throw Error(1, "null argument");
    Json doc; { std::lock_guard<std::mutex> l(d->m); doc = d->ed.json(); }
    Json ids = ids_json ? parse(ids_json) : Json();
    std::lock_guard<std::mutex> l(r->r.mutex());
    if (!r->r.renderStickersPng(doc, ids, out)) throw Error(3, "could not write PNG");
  });
}
cc_status cc_render_stinger_png(const char* opts_json, const char* out) {
  return run([&] {
    if (!opts_json || !out) throw Error(1, "null argument");
    Json o = parse(opts_json);
    if (!o.is_object()) throw Error(1, "bad options");
    Renderer r(2);
    if (!r.renderStingerPng(o, out)) throw Error(3, "could not write PNG");
  });
}
uint64_t cc_renderer_overlay_rasterizations(const cc_renderer* r) { return r->r.overlayRasterizations(); }
cc_status cc_preview_request(cc_renderer* r, const cc_document* d, uint32_t mw, uint32_t mh) {
  return run([&] {
    if (!r || !d || !mw || !mh) throw Error(1, "bad argument");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = renderSnapshot(const_cast<cc_document*>(d)); today = d->ed.today(); }
    { std::lock_guard<std::mutex> l(r->pm); r->reqDoc = std::move(doc); r->reqToday = today; r->reqW = mw; r->reqH = mh; r->pending = true;
      if (!r->worker.joinable()) r->worker = std::thread([r] { r->loop(); }); }
    r->pcv.notify_one();
  });
}
int32_t cc_preview_copy(cc_renderer* r, uint64_t last, uint8_t* dst, size_t cap, uint32_t* ow, uint32_t* oh, uint64_t* oseq, double* oms) {
  if (!r) return 0;
  std::lock_guard<std::mutex> l(r->pm);
  if (r->seq <= last || r->frame.empty() || !dst || cap < r->frame.size()) return 0;
  std::memcpy(dst, r->frame.data(), r->frame.size());
  if (ow) *ow = r->fw; if (oh) *oh = r->fh; if (oseq) *oseq = r->seq; if (oms) *oms = r->ms;
  return 1;
}

int32_t cc_video_available(void) { return ffmpegAvailable(); }
char* cc_video_plan_json(const cc_document* d, int32_t w, int32_t h, double dur) {
  return guard([&]() -> char* {
    std::lock_guard<std::mutex> l(d->m);
    auto p = planExport(d->ed.json(), w, h, dur);
    return dup(Json{{"width", p.width}, {"height", p.height}, {"limitedBySource", p.limitedBySource}, {"trimStart", p.trimStart}, {"trimEnd", p.trimEnd},
                    {"trimLimited", p.trimLimited}, {"bitrate", p.bitrate}, {"fps", p.fps}}.dump());
  }, nullptr);
}
cc_status cc_video_probe(const char* path, cc_video_info* out) {
  return run([&] {
    if (!path || !out) throw Error(1, "null argument");
    if (!ffmpegAvailable()) throw Error(4, "video engine not built into this binary");
    bool audio = false; int rot = 0;
    if (!probeVideo(path, out->duration_s, out->width, out->height, out->fps, audio, rot)) throw Error(3, "cannot open video");
    out->has_audio = audio; out->rotation = rot;
  });
}
cc_export_job* cc_video_export_start(cc_renderer* r, const cc_document* d, const char* src, const char* dst, cc_progress_fn progress, cc_done_fn done, void* user) {
  return guard([&]() -> cc_export_job* {
    if (!r || !d || !src || !dst) throw Error(1, "null argument");
    if (!ffmpegAvailable()) throw Error(4, "video engine not built into this binary");
    Json doc; std::string today;
    { std::lock_guard<std::mutex> l(d->m); doc = d->ed.json(); today = d->ed.today(); }
    auto job = new cc_export_job();
    job->t = std::thread([=, s = std::string(src), o = std::string(dst)] {
      double dur = 0, fps = 30; int w = 0, h = 0, rot = 0; bool audio = false;
      probeVideo(s, dur, w, h, fps, audio, rot);
      auto plan = planExport(doc, w, h, dur);
      int status = 7; std::string msg = "export failed";
      auto source = openFfmpegSource(s, plan.width, plan.height, doc["canvas"]["background"]);
      auto sink = openFfmpegSink(o, s, plan.width, plan.height, plan.bitrate, plan.fps, plan.trimStart, plan.trimEnd);
      if (source && sink) {
        std::shared_ptr<const Bitmap> ov;
        const float ovScale = plan.width / doc["canvas"]["width"].get<float>();
        {
          std::lock_guard<std::mutex> l(r->r.mutex());
          ov = r->r.overlay(doc, today, ovScale);
        }
        std::function<std::shared_ptr<const Bitmap>(double)> overlayAt;
        if (captionMotionActive(doc)) {
          overlayAt = [&, ovScale](double pts) {
            Json live = doc;
            live["_animMs"] = std::max(0.0, (pts - plan.trimStart) * 1000.0);
            std::lock_guard<std::mutex> l(r->r.mutex());
            return r->r.overlay(live, today, ovScale);
          };
        }
        status = runPipeline(*source, *sink, *ov, r->r.pool(), plan.width, plan.height, plan.trimStart, plan.trimEnd, job->cancel,
                             [&](double f) { if (progress) progress(user, f); }, nullptr, overlayAt);
        msg = status == 0 ? "ok" : status == 5 ? "cancelled" : "encode failed";
      }
      job->status = status;
      if (done) done(user, status, msg.c_str());
    });
    return job;
  }, nullptr);
}
void cc_export_job_cancel(cc_export_job* j) { if (j) j->cancel = true; }
int32_t cc_export_job_wait(cc_export_job* j) { if (!j) return CC_ERR_INVALID_ARGUMENT; if (j->t.joinable()) j->t.join(); return j->status; }
void cc_export_job_free(cc_export_job* j) { if (!j) return; j->cancel = true; if (j->t.joinable()) j->t.join(); delete j; }

cc_store* cc_store_open(const char* path) { return guard([&]() -> cc_store* { if (!path) throw Error(1, "null path"); return new cc_store(path); }, nullptr); }
void cc_store_close(cc_store* s) { delete s; }
cc_status cc_store_put_design(cc_store* s, const char* json) {
  return run([&] { auto v = validateDesign(parse(json)); if (!v.ok) throw Error(2, v.error); s->s.putDesign(v.doc); });
}
char* cc_store_get_design(cc_store* s, const char* id) {
  return guard([&]() -> char* { auto d = s->s.getDesign(id ? id : ""); if (!d) throw Error(6, "not found"); return dup(d->dump()); }, nullptr);
}
char* cc_store_list_designs_json(cc_store* s) { return guard([&]() -> char* { return dup(s->s.listDesigns().dump()); }, nullptr); }
cc_status cc_store_delete_design(cc_store* s, const char* id) { return run([&] { s->s.deleteDesign(id ? id : ""); }); }
cc_status cc_store_put_template(cc_store* s, const char* json) {
  return run([&] {
    Json t = parse(json);
    if (!t.contains("document")) throw Error(2, "template has no document");
    auto v = validateDesign(t["document"]); if (!v.ok) throw Error(2, v.error);
    t["document"] = v.doc; t["kind"] = v.doc["kind"];
    s->s.putTemplate(t);
  });
}
char* cc_store_list_templates_json(cc_store* s, const char* kind) { return guard([&]() -> char* { return dup(s->s.listTemplates(kind ? kind : "").dump()); }, nullptr); }
cc_status cc_store_delete_template(cc_store* s, const char* id) { return run([&] { s->s.deleteTemplate(id ? id : ""); }); }
cc_status cc_store_set_pref(cc_store* s, const char* k, const char* v) { return run([&] { s->s.setPref(k ? k : "", parse(v)); }); }
char* cc_store_get_pref(cc_store* s, const char* k) { return guard([&]() -> char* { auto v = s->s.getPref(k ? k : ""); if (!v) throw Error(6, "not found"); return dup(v->dump()); }, nullptr); }
cc_status cc_store_register_asset(cc_store* s, const char* id, const char* ct, const char* p) {
  return run([&] { if (!id || !ct || !p) throw Error(1, "null argument"); s->s.registerAsset(id, ct, p); });
}
char* cc_store_sync_pending_json(cc_store* s) { return guard([&]() -> char* { return dup(s->s.syncPending().dump()); }, nullptr); }
cc_status cc_store_mark_synced(cc_store* s, const char* e, const char* id) { return run([&] { s->s.markSynced(e ? e : "", id ? id : ""); }); }
}

// ---------- Wave 2 Phase D: audio DSP C ABI ----------
#include "audio/audio_dsp.hpp"
#include "audio/audio_stream.hpp"
#include "common/image_ops.hpp"
#include "render/dynamic_overlay.hpp"
struct cc_audio { virtual ~cc_audio() = default; };
namespace {
struct AWsola : cc_audio { cc::audio::Wsola w; AWsola(int c, int r, double s) : w(c, r, s) {} };
struct AClean : cc_audio { cc::audio::HighPass hp; cc::audio::Denoiser dn; AClean(int c, int r) : hp(c, r), dn(c, r) {} };
struct ALoud : cc_audio { cc::audio::LoudnessMeter m; ALoud(int c, int r) : m(c, r) {} };
struct ALim : cc_audio { cc::audio::Limiter l; ALim(int c, int r, double d) : l(c, r, d) {} };
struct ADuck : cc_audio { cc::audio::Ducker d; ADuck(int r, double db) : d(r, db) {} };
struct AWave : cc_audio { cc::audio::WaveformAnalyzer w; AWave(int r, int b) : w(r, b) {} };
template <class T> T* as(cc_audio* h) { return dynamic_cast<T*>(h); }
}
extern "C" {
void cc_audio_free(cc_audio* h) { delete h; }
cc_audio* cc_wsola_create(int32_t c, int32_t r, double s) { try { return new AWsola(c, r, s); } catch (...) { return nullptr; } }
void cc_wsola_push(cc_audio* h, const float* p, size_t n) { if (auto* x = as<AWsola>(h)) x->w.push(p, n); }
void cc_wsola_finish(cc_audio* h) { if (auto* x = as<AWsola>(h)) x->w.finish(); }
size_t cc_wsola_pull(cc_audio* h, float* o, size_t n) { auto* x = as<AWsola>(h); return x ? x->w.pull(o, n) : 0; }
cc_audio* cc_cleaner_create(int32_t c, int32_t r) { try { return new AClean(c, r); } catch (...) { return nullptr; } }
void cc_cleaner_process(cc_audio* h, float* p, size_t n) { if (auto* x = as<AClean>(h)) { x->hp.process(p, n); x->dn.process(p, n); } }
cc_audio* cc_loudness_create(int32_t c, int32_t r) { try { return new ALoud(c, r); } catch (...) { return nullptr; } }
void cc_loudness_add(cc_audio* h, const float* p, size_t n) { if (auto* x = as<ALoud>(h)) x->m.add(p, n); }
double cc_loudness_lufs(cc_audio* h) { auto* x = as<ALoud>(h); return x ? x->m.integratedLufs() : -100; }
double cc_audio_normalize_gain(double m, double t) { return cc::audio::normalizeGain(m, t); }
cc_audio* cc_limiter_create(int32_t c, int32_t r, double d) { try { return new ALim(c, r, d); } catch (...) { return nullptr; } }
void cc_limiter_process(cc_audio* h, float* p, size_t n) { if (auto* x = as<ALim>(h)) x->l.process(p, n); }
cc_audio* cc_ducker_create(int32_t r, double db) { try { return new ADuck(r, db); } catch (...) { return nullptr; } }
void cc_ducker_process(cc_audio* h, const float* s, int32_t c, size_t n, float* g) { if (auto* x = as<ADuck>(h)) x->d.process(s, c, n, g); }
cc_audio* cc_waveform_create(int32_t r, int32_t b) { try { return new AWave(r, b); } catch (...) { return nullptr; } }
void cc_waveform_frame(cc_audio* h, const float* m, size_t n, float* o) { if (auto* x = as<AWave>(h)) x->w.frame(m, n, o); }
int32_t cc_waveform_window(cc_audio* h) { auto* x = as<AWave>(h); return x ? x->w.window() : 0; }
int32_t cc_crop_rgba(const uint8_t* src, int32_t src_w, int32_t src_h, int32_t x, int32_t y, int32_t w, int32_t h, uint8_t* dst) {
  return cc::cropRgba(src, src_w, src_h, x, y, w, h, dst) ? 0 : 1;
}
char* cc_extract_palette_json(const uint8_t* rgba, int32_t width, int32_t height, int32_t count) {
  auto cols = cc::extractPalette(rgba, width, height, count > 0 ? count : 5);
  std::string j = "[";
  for (size_t i = 0; i < cols.size(); ++i) {
    if (i) j += ",";
    j += "\"" + cols[i] + "\"";
  }
  j += "]";
  char* out = static_cast<char*>(std::malloc(j.size() + 1));
  if (!out) return nullptr;
  std::memcpy(out, j.c_str(), j.size() + 1);
  return out;
}
int32_t cc_waveform_envelope_f32(const float* mono, int32_t frames, int32_t rate, int32_t fps, int32_t bars, float* out, int32_t out_cap) {
  auto env = cc::audio::barsFromMono(mono, frames > 0 ? static_cast<size_t>(frames) : 0, rate, fps > 0 ? fps : 30, bars > 0 ? bars : 28);
  const int n = static_cast<int>(std::min(env.size(), static_cast<size_t>(std::max(0, out_cap))));
  if (out && n > 0) std::memcpy(out, env.data(), static_cast<size_t>(n) * sizeof(float));
  return n;
}
}
