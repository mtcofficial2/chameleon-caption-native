// JNI shim over the Wave 2 Phase D C ABI (audio DSP compiled into libchameleon_core.so).
#include <jni.h>
#include <algorithm>
#include <cstddef>
#include "chameleon_core.h"
#define F(n) Java_com_chameleon_chameleon_1studio_AudioDsp_##n
#define H(h) reinterpret_cast<cc_audio*>(h)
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
}
