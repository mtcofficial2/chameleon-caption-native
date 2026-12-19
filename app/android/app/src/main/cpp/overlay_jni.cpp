// JNI: re-raster the C++ caption overlay at a timeline time so MP4 export stays frame-accurate
// when the BREAKING pill blink or publisher typing is active.
#include <jni.h>
#include <GLES2/gl2.h>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>
#include "chameleon_core.h"
#include "render/overlay_export.hpp"

namespace {
std::string jstr(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* c = env->GetStringUTFChars(s, nullptr);
  std::string out = c ? c : "";
  if (c) env->ReleaseStringUTFChars(s, c);
  return out;
}

struct Session {
  cc_document* doc = nullptr;
  cc::OverlayExportCache cache;
};

std::mutex gMu;
std::unordered_map<cc_renderer*, Session> gSessions;

Session* sessionOf(jlong renderer) {
  auto* r = reinterpret_cast<cc_renderer*>(renderer);
  if (!r) return nullptr;
  auto it = gSessions.find(r);
  return it == gSessions.end() ? nullptr : &it->second;
}
}  // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeOpen(JNIEnv* env, jclass, jstring json) {
  std::string j = jstr(env, json);
  cc_document* d = cc_document_from_json(j.c_str());
  return reinterpret_cast<jlong>(d);
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeRenderer(JNIEnv*, jclass) {
  return reinterpret_cast<jlong>(cc_renderer_new(2));
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeBind(JNIEnv*, jclass, jlong renderer, jlong doc) {
  if (!renderer) return;
  std::lock_guard<std::mutex> l(gMu);
  auto* r = reinterpret_cast<cc_renderer*>(renderer);
  Session& s = gSessions[r];
  s.doc = reinterpret_cast<cc_document*>(doc);
  s.cache.reset();
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeAsset(JNIEnv* env, jclass, jlong renderer, jstring id, jstring path) {
  if (!renderer) return;
  std::string i = jstr(env, id), p = jstr(env, path);
  cc_renderer_set_asset(reinterpret_cast<cc_renderer*>(renderer), i.c_str(), p.c_str());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeAnimState(JNIEnv*, jclass, jlong doc, jdouble timeMs) {
  if (!doc) return 0;
  return static_cast<jlong>(cc_overlay_anim_state_key(reinterpret_cast<cc_document*>(doc), timeMs));
}

extern "C" JNIEXPORT jint JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeMotionFlags(JNIEnv*, jclass, jlong doc) {
  if (!doc) return 0;
  char* json = cc_document_to_json(reinterpret_cast<cc_document*>(doc));
  if (!json) return 0;
  std::string s = json;
  cc_string_free(json);
  jint flags = 0;
  if (s.find("\"cardMotion\":\"breakingNews\"") != std::string::npos || s.find("\"cardMotion\": \"breakingNews\"") != std::string::npos) flags |= 1;
  if (s.find("\"publisherTyping\":\"typing\"") != std::string::npos || s.find("\"publisherTyping\": \"typing\"") != std::string::npos ||
      s.find("\"publisherTyping\":true") != std::string::npos || s.find("\"publisherTyping\": true") != std::string::npos)
    flags |= 2;
  return flags;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeRender(JNIEnv* env, jclass, jlong renderer, jlong doc, jint w, jint h, jdouble timeMs) {
  if (!renderer || !doc || w <= 0 || h <= 0) return nullptr;
  // Caption motion uses the animation clock only. set_time_ms would filter stickers / privacy boxes
  // and double-draw or hide them during export.
  cc_document_set_anim_ms(reinterpret_cast<cc_document*>(doc), timeMs);
  std::vector<uint8_t> buf(static_cast<size_t>(w) * static_cast<size_t>(h) * 4);
  uint32_t ow = 0, oh = 0;
  cc_status rc = cc_render_exact_rgba(reinterpret_cast<cc_renderer*>(renderer), reinterpret_cast<cc_document*>(doc),
                                      static_cast<uint32_t>(w), static_cast<uint32_t>(h), buf.data(), static_cast<uint32_t>(w) * 4, &ow, &oh);
  if (rc != CC_OK || ow == 0 || oh == 0) return nullptr;
  const jsize nbytes = static_cast<jsize>(ow * oh * 4);
  jbyteArray out = env->NewByteArray(nbytes);
  if (!out) return nullptr;
  env->SetByteArrayRegion(out, 0, nbytes, reinterpret_cast<jbyte*>(buf.data()));
  return out;
}

// Called on the GL export thread. Returns true when the texture was uploaded.
extern "C" JNIEXPORT jboolean JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeUpdateOverlayTexture(JNIEnv*, jclass, jlong handle, jint texId, jdouble animMs, jint reqW, jint reqH) {
  if (!handle || texId == 0 || reqW <= 0 || reqH <= 0) return JNI_FALSE;
  cc::OverlayUpload up;
  {
    std::lock_guard<std::mutex> l(gMu);
    Session* s = sessionOf(handle);
    if (!s || !s->doc) return JNI_FALSE;
    up = s->cache.prepare(reinterpret_cast<cc_renderer*>(handle), s->doc, animMs, reqW, reqH, static_cast<unsigned>(texId));
  }
  if (up.kind == cc::OverlayUpload::Skip) return JNI_FALSE;
  glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(texId));
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  if (up.kind == cc::OverlayUpload::Full) {
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, reqW, reqH, 0, GL_RGBA, GL_UNSIGNED_BYTE, up.full.data());
    return JNI_TRUE;
  }
  for (const auto& p : up.patches) {
    if (p.w <= 0 || p.h <= 0 || p.rgba.empty()) continue;
    glTexSubImage2D(GL_TEXTURE_2D, 0, p.x, p.y, p.w, p.h, GL_RGBA, GL_UNSIGNED_BYTE, p.rgba.data());
  }
  return JNI_TRUE;
}

extern "C" JNIEXPORT jobjectArray JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeRenderLayers(JNIEnv* env, jclass, jlong renderer, jlong doc, jint w, jint h) {
  if (!renderer || !doc || w <= 0 || h <= 0) return nullptr;
  const uint32_t stride = static_cast<uint32_t>(w) * 4;
  std::vector<uint8_t> base(static_cast<size_t>(stride) * h), card(base.size()), top(base.size());
  uint32_t ow = 0, oh = 0;
  cc_status rc = cc_render_layers_rgba(reinterpret_cast<cc_renderer*>(renderer), reinterpret_cast<cc_document*>(doc),
                                       static_cast<uint32_t>(w), static_cast<uint32_t>(h), base.data(), card.data(), top.data(),
                                       stride, &ow, &oh);
  if (rc != CC_OK || ow == 0 || oh == 0) return nullptr;
  jclass cls = env->FindClass("[B");
  jobjectArray out = env->NewObjectArray(3, cls, nullptr);
  const jsize n = static_cast<jsize>(ow * oh * 4);
  auto put = [&](int i, const std::vector<uint8_t>& src) {
    jbyteArray a = env->NewByteArray(n);
    env->SetByteArrayRegion(a, 0, n, reinterpret_cast<const jbyte*>(src.data()));
    env->SetObjectArrayElement(out, i, a);
    env->DeleteLocalRef(a);
  };
  put(0, base);
  put(1, card);
  put(2, top);
  return out;
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeClose(JNIEnv*, jclass, jlong renderer, jlong doc) {
  if (renderer) {
    std::lock_guard<std::mutex> l(gMu);
    gSessions.erase(reinterpret_cast<cc_renderer*>(renderer));
    cc_renderer_free(reinterpret_cast<cc_renderer*>(renderer));
  }
  if (doc) cc_document_free(reinterpret_cast<cc_document*>(doc));
}
