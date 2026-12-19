// JNI: re-raster the C++ caption overlay at a timeline time so MP4 export stays frame-accurate
// when the BREAKING pill blink or publisher typing is active.
#include <jni.h>
#include <string>
#include <vector>
#include "chameleon_core.h"

namespace {
std::string jstr(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* c = env->GetStringUTFChars(s, nullptr);
  std::string out = c ? c : "";
  if (c) env->ReleaseStringUTFChars(s, c);
  return out;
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

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_OverlayRaster_nativeClose(JNIEnv*, jclass, jlong renderer, jlong doc) {
  if (renderer) cc_renderer_free(reinterpret_cast<cc_renderer*>(renderer));
  if (doc) cc_document_free(reinterpret_cast<cc_document*>(doc));
}
