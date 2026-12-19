// JNI shim over the Wave 2 Phase D C ABI (audio DSP compiled into libchameleon_core.so).
#include <jni.h>
#include <algorithm>
#include <cstddef>
#include "chameleon_core.h"
#include "audio/audio_dsp.hpp"
#define F(n) Java_com_chameleon_chameleon_1studio_AudioDsp_##n
#define H(h) reinterpret_cast<cc_audio*>(h)
#define R(h) reinterpret_cast<cc::audio::LinearResampler*>(h)
namespace {
struct Arr {
  JNIEnv* e; jfloatArray a; float* p;
  Arr(JNIEnv* env, jfloatArray arr) : e(env), a(arr), p(arr ? static_cast<float*>(env->GetPrimitiveArrayCritical(arr, nullptr)) : nullptr) {}
  ~Arr() { if (p) e->ReleasePrimitiveArrayCritical(a, p, 0); }
  size_t len() const { return a ? static_cast<size_t>(e->GetArrayLength(a)) : 0; }
};
size_t fit(jint frames, size_t len, int ch) { return frames <= 0 ? 0 : std::min(static_cast<size_t>(frames), len / static_cast<size_t>(ch > 0 ? ch : 1)); }
}
extern "C" {
JNIEXPORT void JNICALL F(free)(JNIEnv*, jclass, jlong h) { cc_audio_free(H(h)); }
JNIEXPORT jlong JNICALL F(wsolaCreate)(JNIEnv*, jclass, jint ch, jint rate, jdouble sp) { return reinterpret_cast<jlong>(cc_wsola_create(ch, rate, sp)); }
JNIEXPORT void JNICALL F(wsolaPush)(JNIEnv* e, jclass, jlong h, jfloatArray b, jint ch, jint n) { size_t len = e->GetArrayLength(b); Arr a(e, b); cc_wsola_push(H(h), a.p, fit(n, len, ch)); }
JNIEXPORT void JNICALL F(wsolaFinish)(JNIEnv*, jclass, jlong h) { cc_wsola_finish(H(h)); }
JNIEXPORT jint JNICALL F(wsolaPull)(JNIEnv* e, jclass, jlong h, jfloatArray b, jint ch, jint n) { size_t len = e->GetArrayLength(b); Arr a(e, b); return static_cast<jint>(cc_wsola_pull(H(h), a.p, fit(n, len, ch))); }
JNIEXPORT jlong JNICALL F(cleanerCreate)(JNIEnv*, jclass, jint ch, jint rate) { return reinterpret_cast<jlong>(cc_cleaner_create(ch, rate)); }
JNIEXPORT void JNICALL F(cleanerProcess)(JNIEnv* e, jclass, jlong h, jfloatArray b, jint ch, jint n) { size_t len = e->GetArrayLength(b); Arr a(e, b); cc_cleaner_process(H(h), a.p, fit(n, len, ch)); }
JNIEXPORT jlong JNICALL F(loudnessCreate)(JNIEnv*, jclass, jint ch, jint rate) { return reinterpret_cast<jlong>(cc_loudness_create(ch, rate)); }
JNIEXPORT void JNICALL F(loudnessAdd)(JNIEnv* e, jclass, jlong h, jfloatArray b, jint ch, jint n) { size_t len = e->GetArrayLength(b); Arr a(e, b); cc_loudness_add(H(h), a.p, fit(n, len, ch)); }
JNIEXPORT jdouble JNICALL F(loudnessLufs)(JNIEnv*, jclass, jlong h) { return cc_loudness_lufs(H(h)); }
JNIEXPORT jdouble JNICALL F(normalizeGain)(JNIEnv*, jclass, jdouble m, jdouble t) { return cc_audio_normalize_gain(m, t); }
JNIEXPORT jlong JNICALL F(limiterCreate)(JNIEnv*, jclass, jint ch, jint rate, jdouble c) { return reinterpret_cast<jlong>(cc_limiter_create(ch, rate, c)); }
JNIEXPORT void JNICALL F(limiterProcess)(JNIEnv* e, jclass, jlong h, jfloatArray b, jint ch, jint n) { size_t len = e->GetArrayLength(b); Arr a(e, b); cc_limiter_process(H(h), a.p, fit(n, len, ch)); }
JNIEXPORT jlong JNICALL F(duckerCreate)(JNIEnv*, jclass, jint rate, jdouble db) { return reinterpret_cast<jlong>(cc_ducker_create(rate, db)); }
JNIEXPORT void JNICALL F(duckerProcess)(JNIEnv* e, jclass, jlong h, jfloatArray s, jint ch, jint n, jfloatArray g) {
  size_t ls = e->GetArrayLength(s), lg = e->GetArrayLength(g);
  size_t m = std::min(fit(n, ls, ch), lg);
  Arr a(e, s); Arr b(e, g); cc_ducker_process(H(h), a.p, ch, m, b.p);
}
JNIEXPORT jlong JNICALL F(waveformCreate)(JNIEnv*, jclass, jint rate, jint bars) { return reinterpret_cast<jlong>(cc_waveform_create(rate, bars)); }
JNIEXPORT jint JNICALL F(waveformWindow)(JNIEnv*, jclass, jlong h) { return cc_waveform_window(H(h)); }
JNIEXPORT void JNICALL F(waveformFrame)(JNIEnv* e, jclass, jlong h, jfloatArray m, jint n, jfloatArray out) {
  size_t lm = e->GetArrayLength(m);
  Arr a(e, m); Arr b(e, out); cc_waveform_frame(H(h), a.p, std::min(static_cast<size_t>(n < 0 ? 0 : n), lm), b.p);
}

JNIEXPORT jlong JNICALL F(resampleCreate)(JNIEnv*, jclass, jint srcRate, jint srcCh, jint dstRate, jint dstCh, jdouble speed) {
  auto* r = new cc::audio::LinearResampler();
  r->reset(srcRate, srcCh, dstRate, dstCh, speed);
  return reinterpret_cast<jlong>(r);
}
JNIEXPORT void JNICALL F(resampleFree)(JNIEnv*, jclass, jlong h) { delete R(h); }
JNIEXPORT void JNICALL F(resamplePushI16)(JNIEnv* e, jclass, jlong h, jshortArray buf, jint frames, jint channels) {
  if (!h || !buf || frames <= 0) return;
  auto* p = static_cast<jshort*>(e->GetPrimitiveArrayCritical(buf, nullptr));
  if (p) { R(h)->pushI16(reinterpret_cast<const int16_t*>(p), frames, channels); e->ReleasePrimitiveArrayCritical(buf, p, JNI_ABORT); }
}
JNIEXPORT void JNICALL F(resamplePushF32)(JNIEnv* e, jclass, jlong h, jfloatArray buf, jint frames) {
  if (!h || !buf || frames <= 0) return;
  Arr a(e, buf); R(h)->pushFloat(a.p, frames);
}
JNIEXPORT jint JNICALL F(resamplePullF32)(JNIEnv* e, jclass, jlong h, jfloatArray out, jint maxFrames) {
  if (!h || !out || maxFrames <= 0) return 0;
  Arr a(e, out); return R(h)->pullFloat(a.p, maxFrames);
}
JNIEXPORT jboolean JNICALL F(resampleNeedsMore)(JNIEnv*, jclass, jlong h) { return h && R(h)->needsMore() ? JNI_TRUE : JNI_FALSE; }

JNIEXPORT jint JNICALL F(nativeResampleMixPcm)(JNIEnv* e, jclass, jshortArray src, jint srcFrames, jint srcCh, jint srcRate,
                                              jshortArray dst, jint dstFrames, jint dstCh, jint dstRate, jdouble speed, jdoubleArray posArr) {
  if (!src || !dst || !posArr) return 0;
  auto* s = e->GetShortArrayElements(src, nullptr);
  auto* d = e->GetShortArrayElements(dst, nullptr);
  auto* p = e->GetDoubleArrayElements(posArr, nullptr);
  int n = 0;
  if (s && d && p) n = cc::audio::resampleLinearI16(reinterpret_cast<const int16_t*>(s), srcFrames, srcCh, srcRate,
                                                    reinterpret_cast<int16_t*>(d), dstFrames, dstCh, dstRate, speed, p);
  if (p) e->ReleaseDoubleArrayElements(posArr, p, 0);
  if (d) e->ReleaseShortArrayElements(dst, d, 0);
  if (s) e->ReleaseShortArrayElements(src, s, JNI_ABORT);
  return n;
}

JNIEXPORT void JNICALL F(nativeProcessAudioBlock)(JNIEnv* e, jclass, jfloatArray in, jshortArray out, jint frames, jint channels,
                                                jfloat gain, jdouble t0, jdouble totalSec, jdouble fadeIn, jdouble fadeOut) {
  if (!in || !out || frames <= 0) return;
  auto* a = e->GetFloatArrayElements(in, nullptr);
  auto* o = e->GetShortArrayElements(out, nullptr);
  if (a && o) cc::audio::processAudioBlockF32(a, reinterpret_cast<int16_t*>(o), frames, channels, gain, t0, totalSec, fadeIn, fadeOut);
  if (o) e->ReleaseShortArrayElements(out, o, 0);
  if (a) e->ReleaseFloatArrayElements(in, a, JNI_ABORT);
}

JNIEXPORT void JNICALL F(nativeMixStereoF32)(JNIEnv* e, jclass, jfloatArray clip, jfloatArray voice, jfloatArray music, jfloatArray out,
                                           jint frames, jfloat clipGain, jfloat voiceGain, jfloat musicGain) {
  if (!out || frames <= 0) return;
  auto* c = clip ? e->GetFloatArrayElements(clip, nullptr) : nullptr;
  auto* v = voice ? e->GetFloatArrayElements(voice, nullptr) : nullptr;
  auto* m = music ? e->GetFloatArrayElements(music, nullptr) : nullptr;
  auto* o = e->GetFloatArrayElements(out, nullptr);
  if (o) cc::audio::mixStereoF32(c, v, m, o, frames, clipGain, voiceGain, musicGain);
  if (o) e->ReleaseFloatArrayElements(out, o, 0);
  if (m) e->ReleaseFloatArrayElements(music, m, JNI_ABORT);
  if (v) e->ReleaseFloatArrayElements(voice, v, JNI_ABORT);
  if (c) e->ReleaseFloatArrayElements(clip, c, JNI_ABORT);
}
}
