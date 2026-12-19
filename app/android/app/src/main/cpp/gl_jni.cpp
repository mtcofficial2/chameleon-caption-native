#include <jni.h>
#include <GLES2/gl2.h>

#include <vector>

#include "native_gl_compositor.hpp"
#include "render/dynamic_overlay.hpp"

namespace {
float* critF(JNIEnv* e, jfloatArray a) { return a ? static_cast<float*>(e->GetPrimitiveArrayCritical(a, nullptr)) : nullptr; }
void relF(JNIEnv* e, jfloatArray a, float* p) {
  if (p) e->ReleasePrimitiveArrayCritical(a, p, JNI_ABORT);
}
}  // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeInit(JNIEnv*, jclass) {
  return cc::glCompositor().init() ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeRelease(JNIEnv*, jclass) { cc::glCompositor().release(); }

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeDrawOes(JNIEnv* e, jclass, jint tex, jfloatArray st, jfloatArray pos,
                                                         jfloatArray uv, jboolean blend) {
  float* s = critF(e, st);
  float* p = critF(e, pos);
  float* u = critF(e, uv);
  cc::glCompositor().drawOes(static_cast<unsigned>(tex), s, p, u, blend == JNI_TRUE);
  relF(e, uv, u);
  relF(e, pos, p);
  relF(e, st, s);
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeDrawBlur(JNIEnv* e, jclass, jint tex, jfloatArray st, jfloatArray pos,
                                                          jfloatArray uv, jfloat rx, jfloat ry) {
  float* s = critF(e, st);
  float* p = critF(e, pos);
  float* u = critF(e, uv);
  cc::glCompositor().drawBlur(static_cast<unsigned>(tex), s, p, u, rx, ry);
  relF(e, uv, u);
  relF(e, pos, p);
  relF(e, st, s);
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeDrawLayer(JNIEnv* e, jclass, jint tex, jfloat alpha, jfloatArray pos,
                                                           jfloatArray uv) {
  float* p = critF(e, pos);
  float* u = critF(e, uv);
  cc::glCompositor().drawLayer(static_cast<unsigned>(tex), alpha, p, u);
  relF(e, uv, u);
  relF(e, pos, p);
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeDrawTicker(JNIEnv*, jclass, jint tex, jfloat u0, jfloat u1, jfloat top) {
  cc::glCompositor().drawTicker(static_cast<unsigned>(tex), u0, u1, top);
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeDrawWaveform(JNIEnv*, jclass, jint tex, jfloat bot, jfloat top) {
  cc::glCompositor().drawWaveform(static_cast<unsigned>(tex), bot, top);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeRasterWaveform(JNIEnv* e, jclass, jfloatArray levels, jint bands, jint frame,
                                                                jint w, jint stripH, jstring style, jint argb) {
  if (w <= 0 || stripH <= 0) return nullptr;
  const char* st = style ? e->GetStringUTFChars(style, nullptr) : "bars";
  float* lv = levels ? static_cast<float*>(e->GetPrimitiveArrayCritical(levels, nullptr)) : nullptr;
  const jsize n = w * stripH * 4;
  jbyteArray out = e->NewByteArray(n);
  if (out) {
    std::vector<uint8_t> buf(static_cast<size_t>(n));
    cc::rasterWaveform(lv, bands, frame, w, stripH, st ? st : "bars", static_cast<uint32_t>(argb), buf.data());
    e->SetByteArrayRegion(out, 0, n, reinterpret_cast<jbyte*>(buf.data()));
  }
  if (lv) e->ReleasePrimitiveArrayCritical(levels, lv, JNI_ABORT);
  if (style && st) e->ReleaseStringUTFChars(style, st);
  return out;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeRasterTicker(JNIEnv* e, jclass, jstring text, jstring label, jint w, jint barH,
                                                              jint bg, jint fg, jdoubleArray loopOut) {
  if (w <= 0 || barH <= 0) return nullptr;
  const char* t = text ? e->GetStringUTFChars(text, nullptr) : "";
  const char* l = label ? e->GetStringUTFChars(label, nullptr) : "";
  const jsize n = w * barH * 4;
  jbyteArray out = e->NewByteArray(n);
  double loop = 0;
  if (out) {
    std::vector<uint8_t> buf(static_cast<size_t>(n));
    cc::rasterTickerStrip(t ? t : "", l ? l : "", w, barH, static_cast<uint32_t>(bg), static_cast<uint32_t>(fg), buf.data(), &loop);
    e->SetByteArrayRegion(out, 0, n, reinterpret_cast<jbyte*>(buf.data()));
  }
  if (loopOut && e->GetArrayLength(loopOut) > 0) e->SetDoubleArrayRegion(loopOut, 0, 1, &loop);
  if (label && l) e->ReleaseStringUTFChars(label, l);
  if (text && t) e->ReleaseStringUTFChars(text, t);
  return out;
}

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeTickerUv(JNIEnv* e, jclass, jdouble offset, jdouble loop, jint viewW,
                                                          jfloatArray outUv) {
  float u0 = 0, u1 = 1;
  cc::tickerUv(offset, loop, viewW, u0, u1);
  if (outUv && e->GetArrayLength(outUv) >= 2) {
    jfloat uv[2] = {u0, u1};
    e->SetFloatArrayRegion(outUv, 0, 2, uv);
  }
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_chameleon_chameleon_1studio_NativeGl_nativeUploadRgba(JNIEnv* e, jclass, jint tex, jbyteArray rgba, jint w, jint h,
                                                            jint x, jint y, jint dw, jint dh, jboolean full) {
  if (!tex || !rgba || w <= 0 || h <= 0) return JNI_FALSE;
  auto* p = static_cast<jbyte*>(e->GetPrimitiveArrayCritical(rgba, nullptr));
  if (!p) return JNI_FALSE;
  glBindTexture(GL_TEXTURE_2D, static_cast<unsigned>(tex));
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  if (full == JNI_TRUE) {
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, p);
  } else {
    glTexSubImage2D(GL_TEXTURE_2D, 0, x, y, dw, dh, GL_RGBA, GL_UNSIGNED_BYTE, p);
  }
  e->ReleasePrimitiveArrayCritical(rgba, p, JNI_ABORT);
  return JNI_TRUE;
}
