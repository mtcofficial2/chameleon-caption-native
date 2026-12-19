/*
 * chameleon_core.h - stable C ABI of the Chameleon Caption Studio native engine.
 *
 * Ownership rules:
 *  - char* results are heap strings owned by the CALLER: release with cc_string_free().
 *  - const char* arguments are borrowed for the duration of the call only.
 *  - Opaque handles are released only with their matching *_free / *_close function.
 *  - Pixel buffers passed as uint8_t* dst are caller-owned; the core never keeps them.
 *  - On failure a function returns NULL or a non-zero cc_status and stores a
 *    thread-local message readable with cc_last_error().
 * Thread safety: every handle carries its own mutex, so it may be used from any
 * thread (e.g. a Dart background isolate). Callbacks run on core worker threads.
 */
#ifndef CHAMELEON_CORE_H
#define CHAMELEON_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#if defined(_WIN32)
#  if defined(CHAMELEON_CORE_BUILD)
#    define CC_API __declspec(dllexport)
#  else
#    define CC_API __declspec(dllimport)
#  endif
#else
#  define CC_API __attribute__((visibility("default")))
#endif
#define CC_ABI_VERSION 1

typedef enum cc_status {
  CC_OK = 0, CC_ERR_INVALID_ARGUMENT = 1, CC_ERR_PARSE = 2, CC_ERR_IO = 3,
  CC_ERR_UNSUPPORTED = 4, CC_ERR_CANCELLED = 5, CC_ERR_NOT_FOUND = 6, CC_ERR_INTERNAL = 7
} cc_status;
typedef enum cc_kind { CC_KIND_CAPTION_CARD = 0, CC_KIND_PHOTO_GRAPHIC = 1, CC_KIND_VIDEO = 2 } cc_kind;

typedef struct cc_document cc_document;
typedef struct cc_renderer cc_renderer;
typedef struct cc_store cc_store;
typedef struct cc_export_job cc_export_job;
typedef void (*cc_progress_fn)(void* user, double fraction);
typedef void (*cc_done_fn)(void* user, int32_t status, const char* message);
typedef struct cc_video_info { double duration_s; int32_t width; int32_t height; double fps; int32_t has_audio; int32_t rotation; } cc_video_info;

/* library */
CC_API uint32_t cc_abi_version(void);
CC_API const char* cc_version_string(void);
CC_API char* cc_last_error(void);
CC_API void cc_string_free(char* s);
/* fonts */
CC_API char* cc_fonts_catalog_json(void);
CC_API cc_status cc_fonts_register(const char* token, const char* file_path);              /* weight 400 */
/* Load a TrueType font from memory (bytes are copied). token = catalog id ("sans", "serif",
   "figtree", ...); weight 100..900. Call once per face at startup. */
CC_API cc_status cc_fonts_register_bytes(const char* token, int32_t weight, const uint8_t* data, size_t len);
CC_API int32_t cc_text_backend(void);
/* document: DesignDocument v1, .chameleon.json compatible */
CC_API cc_document* cc_document_new(cc_kind kind);
CC_API cc_document* cc_document_from_json(const char* json);
CC_API cc_document* cc_document_from_template_json(const char* template_json);
CC_API char* cc_document_to_json(const cc_document* doc);
CC_API char* cc_document_to_file_json(const cc_document* doc);
CC_API void cc_document_free(cc_document* doc);
CC_API uint64_t cc_document_revision(const cc_document* doc);
CC_API char* cc_document_get(const cc_document* doc, const char* json_pointer);
CC_API cc_status cc_document_set(cc_document* doc, const char* json_pointer, const char* json_value);
CC_API void cc_document_begin_group(cc_document* doc);
CC_API void cc_document_end_group(cc_document* doc);
CC_API int32_t cc_document_can_undo(const cc_document* doc);
CC_API int32_t cc_document_can_redo(const cc_document* doc);
CC_API cc_status cc_document_undo(cc_document* doc);
CC_API cc_status cc_document_redo(cc_document* doc);
CC_API cc_status cc_document_apply_template(cc_document* doc, const char* template_json);
CC_API char* cc_document_make_template(const cc_document* doc, const char* name);
CC_API void cc_document_set_today(cc_document* doc, const char* iso_date);
/* layout */
CC_API char* cc_layout_json(const cc_document* doc);
/* Multi-ratio export: validated document JSON of a copy at another aspect ratio ("9/16", "4/5", "1/1"),
   caption clamped inside the new frame. Caller frees. Text cards come back unchanged. */
CC_API char* cc_document_retarget_json(const cc_document* doc, const char* aspect);
CC_API char* cc_snap_caption_json(const cc_document* doc, double x, double y, double card_w, double card_h);
/* render */
CC_API cc_renderer* cc_renderer_new(uint32_t pool_buffers);
CC_API void cc_renderer_free(cc_renderer* r);
CC_API cc_status cc_renderer_set_asset(cc_renderer* r, const char* asset_id, const char* file_path);
CC_API cc_status cc_render_png(cc_renderer* r, const cc_document* doc, const char* out_path, cc_progress_fn progress, void* user);
CC_API cc_status cc_render_preview_rgba(cc_renderer* r, const cc_document* doc, uint32_t max_w, uint32_t max_h,
                                        uint8_t* dst, uint32_t dst_stride, uint32_t* out_w, uint32_t* out_h);
/* v2.5.2: exact-size overlay for MP4 export. Always writes req_w x req_h (never a 1 px truncated preview fit). */
CC_API cc_status cc_render_exact_rgba(cc_renderer* r, const cc_document* doc, uint32_t req_w, uint32_t req_h,
                                      uint8_t* dst, uint32_t dst_stride, uint32_t* out_w, uint32_t* out_h);
/* v2.5.4: clipped exact overlay. dst is clip_w x clip_h premultiplied RGBA, pixel-identical to the same window of cc_render_exact_rgba. */
CC_API cc_status cc_render_exact_rgba_rect(cc_renderer* r, const cc_document* doc, uint32_t req_w, uint32_t req_h,
                                          uint32_t x, uint32_t y, uint32_t clip_w, uint32_t clip_h,
                                          uint8_t* dst, uint32_t dst_stride);
/* v2.5.4: dirty windows after a caption-motion state change. out_xywh holds up to 2 rects (x,y,w,h). Returns the count (0 = unchanged). */
CC_API int32_t cc_overlay_dirty_rects(const cc_document* doc, uint64_t prev_key, double anim_ms,
                                      uint32_t req_w, uint32_t req_h, int32_t* out_xywh);
/* v2.5.2: background / photo only, no caption card. */
CC_API cc_status cc_render_background_png(cc_renderer* r, const cc_document* doc, const char* out_path);
/* Split-layer preview for zero-lag dragging: renders the design ONCE into up to three frame-sized
 * premultiplied RGBA8 layers at the same scale as cc_render_preview_rgba. Compositing base, card and
 * top (source-over, in that order) reproduces the full preview. base = background + chrome drawn
 * under the caption; card = caption card (shadow, fills, quote image, text), transparent elsewhere;
 * top = chrome drawn over the caption. Any destination may be NULL to skip that layer. */
CC_API cc_status cc_render_layers_rgba(cc_renderer* r, const cc_document* doc, uint32_t max_w, uint32_t max_h,
                                       uint8_t* base, uint8_t* card, uint8_t* top, uint32_t dst_stride, uint32_t* out_w, uint32_t* out_h);
CC_API uint64_t cc_renderer_overlay_rasterizations(const cc_renderer* r);
/* v2.2.2: live-preview playhead (edit-timeline ms) for timed stickers; < 0 shows every sticker. Affects the preview
 * and layer renders only, never cc_render_png. */
CC_API void cc_document_set_time_ms(cc_document* doc, double ms);
/* v2.5.2: caption-card animation clock (ms) for the BREAKING pill blink and publisher typing. < 0 falls back to the sticker playhead, then to a settled poster frame. */
CC_API void cc_document_set_anim_ms(cc_document* doc, double ms);
/* v2.5.3: packed discrete caption-motion state (pill blink + typed chars + caret) at [anim_ms]. */
CC_API uint64_t cc_overlay_anim_state_key(const cc_document* doc, double anim_ms);
/* v2.2.2: renders only the stickers whose ids are in ids_json (a JSON array; NULL = all) on a transparent frame at the
 * PNG export scale (a timed sticker layer for the MP4 exporters). */
/* v2.2.3: branded intro / outro stinger card PNG; opts_json {width,height,kind,title,subtitle,accent,logoPath}. */
CC_API cc_status cc_render_stinger_png(const char* opts_json, const char* out_path);
CC_API cc_status cc_render_stickers_png(cc_renderer* r, const cc_document* doc, const char* ids_json, const char* out_path);
/* Non-blocking preview: request snapshots the document and returns immediately; a renderer-owned
   worker thread renders the latest request only (latest-wins, no backlog). cc_preview_copy copies
   the newest finished frame into dst if its sequence number is greater than last_seq and returns 1. */
CC_API cc_status cc_preview_request(cc_renderer* r, const cc_document* doc, uint32_t max_w, uint32_t max_h);
CC_API int32_t cc_preview_copy(cc_renderer* r, uint64_t last_seq, uint8_t* dst, size_t dst_capacity,
                               uint32_t* out_w, uint32_t* out_h, uint64_t* out_seq, double* out_render_ms);
/* video: on-device only */
CC_API int32_t cc_video_available(void);
CC_API char* cc_video_plan_json(const cc_document* doc, int32_t src_w, int32_t src_h, double src_duration);
CC_API cc_status cc_video_probe(const char* path, cc_video_info* out);
CC_API cc_export_job* cc_video_export_start(cc_renderer* r, const cc_document* doc, const char* src_path, const char* dst_path,
                                            cc_progress_fn progress, cc_done_fn done, void* user);
CC_API void cc_export_job_cancel(cc_export_job* job);
CC_API int32_t cc_export_job_wait(cc_export_job* job);
CC_API void cc_export_job_free(cc_export_job* job);
/* storage: SQLite, local-first */
CC_API cc_store* cc_store_open(const char* path);
CC_API void cc_store_close(cc_store* s);
CC_API cc_status cc_store_put_design(cc_store* s, const char* document_json);
CC_API char* cc_store_get_design(cc_store* s, const char* id);
CC_API char* cc_store_list_designs_json(cc_store* s);
CC_API cc_status cc_store_delete_design(cc_store* s, const char* id);
CC_API cc_status cc_store_put_template(cc_store* s, const char* template_json);
CC_API char* cc_store_list_templates_json(cc_store* s, const char* kind_or_null);
CC_API cc_status cc_store_delete_template(cc_store* s, const char* id);
CC_API cc_status cc_store_set_pref(cc_store* s, const char* key, const char* json_value);
CC_API char* cc_store_get_pref(cc_store* s, const char* key);
CC_API cc_status cc_store_register_asset(cc_store* s, const char* id, const char* content_type, const char* local_path);
CC_API char* cc_store_sync_pending_json(cc_store* s);
CC_API cc_status cc_store_mark_synced(cc_store* s, const char* entity, const char* id);
/* Wave 2 Phase D: on-device audio DSP (interleaved float PCM -1..1). Every handle is released with cc_audio_free. */
typedef struct cc_audio cc_audio;
CC_API void cc_audio_free(cc_audio* h);
CC_API cc_audio* cc_wsola_create(int32_t channels, int32_t rate, double speed);
CC_API void cc_wsola_push(cc_audio* h, const float* pcm, size_t frames);
CC_API void cc_wsola_finish(cc_audio* h);
CC_API size_t cc_wsola_pull(cc_audio* h, float* out, size_t max_frames);
CC_API cc_audio* cc_cleaner_create(int32_t channels, int32_t rate);          /* 80 Hz high-pass + adaptive denoiser */
CC_API void cc_cleaner_process(cc_audio* h, float* pcm, size_t frames);
CC_API cc_audio* cc_loudness_create(int32_t channels, int32_t rate);
CC_API void cc_loudness_add(cc_audio* h, const float* pcm, size_t frames);
CC_API double cc_loudness_lufs(cc_audio* h);
CC_API double cc_audio_normalize_gain(double measured_lufs, double target_lufs);
CC_API cc_audio* cc_limiter_create(int32_t channels, int32_t rate, double ceiling_db);
CC_API void cc_limiter_process(cc_audio* h, float* pcm, size_t frames);
CC_API cc_audio* cc_ducker_create(int32_t rate, double duck_db);
CC_API void cc_ducker_process(cc_audio* h, const float* speech, int32_t channels, size_t frames, float* gains);
CC_API cc_audio* cc_waveform_create(int32_t rate, int32_t bars);
CC_API void cc_waveform_frame(cc_audio* h, const float* mono, size_t n, float* out_bars);
CC_API int32_t cc_waveform_window(cc_audio* h);
/* v2.6.0: lossless RGBA crop, dominant palette, and a fast waveform envelope. */
CC_API int32_t cc_crop_rgba(const uint8_t* src, int32_t src_w, int32_t src_h, int32_t x, int32_t y, int32_t w, int32_t h, uint8_t* dst);
CC_API char* cc_extract_palette_json(const uint8_t* rgba, int32_t width, int32_t height, int32_t count);
CC_API int32_t cc_waveform_envelope_f32(const float* mono, int32_t frames, int32_t rate, int32_t fps, int32_t bars, float* out, int32_t out_cap);

#ifdef __cplusplus
}
#endif
#endif
