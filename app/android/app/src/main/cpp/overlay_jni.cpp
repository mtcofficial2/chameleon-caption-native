// JNI: keep the C++ caption overlay on a GLES texture for MP4 export.
// Uploads happen on the export GL thread: full glTexImage2D once, then dirty-rect glTexSubImage2D.
#include <jni.h>
#include <GLES2/gl2.h>
#include <string>
#include "chameleon_core.h"

namespace {
std::string jstr(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* c = env->GetStringUTFChars(s, nullptr);
  std::string out = c ? c : "";
  if (c) env->ReleaseStringUTFChars(s, c);
  return out;
}

struct ExportHandle {
  cc_renderer* renderer = nullptr;
  cc_document* doc = nullptr;
  cc_overlay_export* exp = nullptr;
};
}  // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeOpen(JNIEnv* env, jclass, jstring json) {
  std::string j = jstr(env, json);
  cc_document* d = cc_document_from_json(j.c_str());
  cc_renderer* r = cc_renderer_new(2);
  if (!d || !r) {
    if (r) cc_renderer_free(r);
    if (d) cc_document_free(d);
    return 0;
  }
  auto* h = new ExportHandle();
  h->renderer = r;
  h->doc = d;
  h->exp = cc_overlay_export_new(r, d);
  if (!h->exp) {
    cc_renderer_free(r);
    cc_document_free(d);
    delete h;
    return 0;
  }
  return reinterpret_cast<jlong>(h);
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeAsset(JNIEnv* env, jclass, jlong handle, jstring id, jstring path) {
  auto* h = reinterpret_cast<ExportHandle*>(handle);
  if (!h || !h->renderer) return;
  std::string i = jstr(env, id), p = jstr(env, path);
  cc_renderer_set_asset(h->renderer, i.c_str(), p.c_str());
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeUpdateOverlayTexture(
    JNIEnv*, jclass, jlong handle, jint texId, jdouble animMs, jint reqW, jint reqH) {
  auto* h = reinterpret_cast<ExportHandle*>(handle);
  if (!h || !h->exp || texId == 0 || reqW <= 0 || reqH <= 0) return JNI_FALSE;
  const int32_t kind = cc_overlay_export_prepare(h->exp, animMs, static_cast<uint32_t>(reqW), static_cast<uint32_t>(reqH));
  if (kind <= 0) return JNI_FALSE;
  glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(texId));
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  if (kind == 1) {
    uint32_t w = 0, ht = 0;
    const uint8_t* px = cc_overlay_export_full_rgba(h->exp, &w, &ht);
    if (!px || w == 0 || ht == 0) return JNI_FALSE;
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, static_cast<GLsizei>(w), static_cast<GLsizei>(ht), 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    return JNI_TRUE;
  }
  const int n = cc_overlay_export_dirty_count(h->exp);
  for (int i = 0; i < n; ++i) {
    int x = 0, y = 0, w = 0, ht = 0;
    if (!cc_overlay_export_dirty_rect(h->exp, i, &x, &y, &w, &ht) || w <= 0 || ht <= 0) continue;
    const uint8_t* px = cc_overlay_export_dirty_rgba(h->exp, i);
    if (!px) continue;
    glTexSubImage2D(GL_TEXTURE_2D, 0, x, y, w, ht, GL_RGBA, GL_UNSIGNED_BYTE, px);
  }
  return JNI_TRUE;
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeClose(JNIEnv*, jclass, jlong handle) {
  auto* h = reinterpret_cast<ExportHandle*>(handle);
  if (!h) return;
  if (h->exp) cc_overlay_export_free(h->exp);
  if (h->renderer) cc_renderer_free(h->renderer);
  if (h->doc) cc_document_free(h->doc);
  delete h;
}
