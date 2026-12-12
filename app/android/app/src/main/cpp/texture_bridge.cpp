// JNI glue: renders the C++ preview straight into a Flutter SurfaceTexture via ANativeWindow
// (no pixel arrays over method channels). Hardware decode/encode uses FFmpeg's MediaCodec wrappers in the core.
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <jni.h>
#include "chameleon_core.h"

extern "C" JNIEXPORT jint JNICALL
Java_com_chameleon_chameleon_1studio_ChameleonTexturePlugin_nativeRender(JNIEnv* env, jclass, jobject surface, jlong renderer, jlong doc, jint maxW, jint maxH) {
  ANativeWindow* win = ANativeWindow_fromSurface(env, surface);
  if (!win) return -1;
  ANativeWindow_setBuffersGeometry(win, maxW, maxH, WINDOW_FORMAT_RGBA_8888);
  ANativeWindow_Buffer buf;
  int rc = -2;
  if (ANativeWindow_lock(win, &buf, nullptr) == 0) {
    uint32_t w = 0, h = 0;
    rc = cc_render_preview_rgba(reinterpret_cast<cc_renderer*>(renderer), reinterpret_cast<cc_document*>(doc), static_cast<uint32_t>(buf.width),
                                static_cast<uint32_t>(buf.height), static_cast<uint8_t*>(buf.bits), static_cast<uint32_t>(buf.stride) * 4, &w, &h);
    ANativeWindow_unlockAndPost(win);
  }
  ANativeWindow_release(win);
  return rc;
}
