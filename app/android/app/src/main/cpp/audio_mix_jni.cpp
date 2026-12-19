#include <jni.h>

#include <string>
#include <vector>

#include "audio/audio_stream.hpp"

namespace {
std::string jstr(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* c = env->GetStringUTFChars(s, nullptr);
  std::string out = c ? c : "";
  if (c) env->ReleaseStringUTFChars(s, c);
  return out;
}
}  // namespace

extern "C" JNIEXPORT jobjectArray JNICALL
Java_com_chameleon_chameleon_1studio_NativeAudio_nativeMix(JNIEnv* env, jclass, jobjectArray paths, jlongArray starts,
                                                        jlongArray ends, jdoubleArray volumes, jdouble speed, jdouble clipVolume,
                                                        jdouble fadeIn, jdouble fadeOut, jstring bgPath, jdouble bgVolume,
                                                        jboolean waveform, jboolean cleanup, jboolean autoDuck, jdouble duckDb,
                                                        jobjectArray voPaths, jlongArray voStarts, jlongArray voDurs,
                                                        jdoubleArray voVols, jdoubleArray voOrig,
                                                        jlongArray voIns, jlongArray voOuts,
                                                        jlongArray freezeAt, jlongArray freezeHold) {
#ifdef __ANDROID__
  cc::audio::MixRequest req;
  req.speed = speed;
  req.clipVolume = clipVolume;
  req.fadeIn = fadeIn;
  req.fadeOut = fadeOut;
  req.bgPath = jstr(env, bgPath);
  req.bgVolume = bgVolume;
  req.waveform = waveform == JNI_TRUE;
  req.cleanup = cleanup == JNI_TRUE;
  req.autoDuck = autoDuck == JNI_TRUE;
  req.duckDb = duckDb;
  const jsize n = paths ? env->GetArrayLength(paths) : 0;
  auto* st = starts ? env->GetLongArrayElements(starts, nullptr) : nullptr;
  auto* en = ends ? env->GetLongArrayElements(ends, nullptr) : nullptr;
  auto* vo = volumes ? env->GetDoubleArrayElements(volumes, nullptr) : nullptr;
  for (jsize i = 0; i < n; ++i) {
    auto js = static_cast<jstring>(env->GetObjectArrayElement(paths, i));
    cc::audio::MixSegment s;
    s.path = jstr(env, js);
    s.startUs = st ? st[i] : 0;
    s.endUs = en ? en[i] : 0;
    s.volume = vo ? vo[i] : 1.0;
    req.segments.push_back(std::move(s));
    if (js) env->DeleteLocalRef(js);
  }
  if (st) env->ReleaseLongArrayElements(starts, st, JNI_ABORT);
  if (en) env->ReleaseLongArrayElements(ends, en, JNI_ABORT);
  if (vo) env->ReleaseDoubleArrayElements(volumes, vo, JNI_ABORT);
  const jsize vn = voPaths ? env->GetArrayLength(voPaths) : 0;
  auto* vs = voStarts ? env->GetLongArrayElements(voStarts, nullptr) : nullptr;
  auto* vd = voDurs ? env->GetLongArrayElements(voDurs, nullptr) : nullptr;
  auto* vv = voVols ? env->GetDoubleArrayElements(voVols, nullptr) : nullptr;
  auto* vg = voOrig ? env->GetDoubleArrayElements(voOrig, nullptr) : nullptr;
  auto* vi = voIns ? env->GetLongArrayElements(voIns, nullptr) : nullptr;
  auto* vx = voOuts ? env->GetLongArrayElements(voOuts, nullptr) : nullptr;
  for (jsize i = 0; i < vn; ++i) {
    auto js = static_cast<jstring>(env->GetObjectArrayElement(voPaths, i));
    cc::audio::MixVoice v;
    v.path = jstr(env, js);
    v.startOutUs = vs ? vs[i] : 0;
    v.durationUs = vd ? vd[i] : 0;
    v.volume = vv ? vv[i] : 1.0;
    v.originalVolume = vg ? vg[i] : 1.0;
    v.inUs = vi ? vi[i] : 0;
    v.outUs = vx ? vx[i] : 0;
    req.voices.push_back(std::move(v));
    if (js) env->DeleteLocalRef(js);
  }
  if (vs) env->ReleaseLongArrayElements(voStarts, vs, JNI_ABORT);
  if (vd) env->ReleaseLongArrayElements(voDurs, vd, JNI_ABORT);
  if (vv) env->ReleaseDoubleArrayElements(voVols, vv, JNI_ABORT);
  if (vg) env->ReleaseDoubleArrayElements(voOrig, vg, JNI_ABORT);
  if (vi) env->ReleaseLongArrayElements(voIns, vi, JNI_ABORT);
  if (vx) env->ReleaseLongArrayElements(voOuts, vx, JNI_ABORT);
  const jsize fn = freezeAt ? env->GetArrayLength(freezeAt) : 0;
  auto* fa = freezeAt ? env->GetLongArrayElements(freezeAt, nullptr) : nullptr;
  auto* fh = freezeHold ? env->GetLongArrayElements(freezeHold, nullptr) : nullptr;
  for (jsize i = 0; i < fn; ++i) req.freezes.emplace_back(fa ? fa[i] : 0, fh ? fh[i] : 0);
  if (fa) env->ReleaseLongArrayElements(freezeAt, fa, JNI_ABORT);
  if (fh) env->ReleaseLongArrayElements(freezeHold, fh, JNI_ABORT);

  auto r = cc::audio::mixNative(req);
  if (!r.ok) return nullptr;
  jclass pktCls = env->FindClass("[B");
  jobjectArray packets = env->NewObjectArray(static_cast<jsize>(r.packets.size()), pktCls, nullptr);
  jlongArray pts = env->NewLongArray(static_cast<jsize>(r.packets.size()));
  jintArray flags = env->NewIntArray(static_cast<jsize>(r.packets.size()));
  std::vector<jlong> ptsv(r.packets.size());
  std::vector<jint> flv(r.packets.size());
  for (size_t i = 0; i < r.packets.size(); ++i) {
    jbyteArray b = env->NewByteArray(static_cast<jsize>(r.packets[i].data.size()));
    if (!r.packets[i].data.empty())
      env->SetByteArrayRegion(b, 0, static_cast<jsize>(r.packets[i].data.size()),
                              reinterpret_cast<const jbyte*>(r.packets[i].data.data()));
    env->SetObjectArrayElement(packets, static_cast<jsize>(i), b);
    env->DeleteLocalRef(b);
    ptsv[i] = r.packets[i].ptsUs;
    flv[i] = r.packets[i].flags;
  }
  if (!ptsv.empty()) env->SetLongArrayRegion(pts, 0, static_cast<jsize>(ptsv.size()), ptsv.data());
  if (!flv.empty()) env->SetIntArrayRegion(flags, 0, static_cast<jsize>(flv.size()), flv.data());
  jfloatArray bars = env->NewFloatArray(static_cast<jsize>(r.bars.size()));
  if (!r.bars.empty()) env->SetFloatArrayRegion(bars, 0, static_cast<jsize>(r.bars.size()), r.bars.data());
  jbyteArray csd = env->NewByteArray(static_cast<jsize>(r.csd0.size()));
  if (!r.csd0.empty()) env->SetByteArrayRegion(csd, 0, static_cast<jsize>(r.csd0.size()), reinterpret_cast<const jbyte*>(r.csd0.data()));
  jclass objCls = env->FindClass("java/lang/Object");
  jobjectArray out = env->NewObjectArray(5, objCls, nullptr);
  env->SetObjectArrayElement(out, 0, packets);
  env->SetObjectArrayElement(out, 1, pts);
  env->SetObjectArrayElement(out, 2, flags);
  env->SetObjectArrayElement(out, 3, bars);
  env->SetObjectArrayElement(out, 4, csd);
  return out;
#else
  (void)env;
  (void)paths;
  (void)starts;
  (void)ends;
  (void)volumes;
  (void)speed;
  (void)clipVolume;
  (void)fadeIn;
  (void)fadeOut;
  (void)bgPath;
  (void)bgVolume;
  (void)waveform;
  (void)cleanup;
  (void)autoDuck;
  (void)duckDb;
  (void)voPaths;
  (void)voStarts;
  (void)voDurs;
  (void)voVols;
  (void)voOrig;
  (void)voIns;
  (void)voOuts;
  (void)freezeAt;
  (void)freezeHold;
  return nullptr;
#endif
}

extern "C" JNIEXPORT jfloatArray JNICALL
Java_com_chameleon_chameleon_1studio_NativeAudio_nativeWaveform(JNIEnv* env, jclass, jstring path, jlong startUs, jlong endUs,
                                                             jint fps) {
#ifdef __ANDROID__
  auto bars = cc::audio::waveformNative(jstr(env, path), startUs, endUs, fps > 0 ? fps : 30);
  jfloatArray out = env->NewFloatArray(static_cast<jsize>(bars.size()));
  if (out && !bars.empty()) env->SetFloatArrayRegion(out, 0, static_cast<jsize>(bars.size()), bars.data());
  return out;
#else
  (void)env;
  (void)path;
  (void)startUs;
  (void)endUs;
  (void)fps;
  return nullptr;
#endif
}

extern "C" JNIEXPORT jfloatArray JNICALL
Java_com_chameleon_chameleon_1studio_NativeAudio_nativeEnvelope(JNIEnv* env, jclass, jfloatArray mono, jint frames, jint rate,
                                                             jint fps) {
  if (!mono || frames <= 0) return nullptr;
  auto* p = env->GetFloatArrayElements(mono, nullptr);
  auto bars = cc::audio::barsFromMono(p, static_cast<size_t>(frames), rate, fps > 0 ? fps : 15, 28);
  if (p) env->ReleaseFloatArrayElements(mono, p, JNI_ABORT);
  jfloatArray out = env->NewFloatArray(static_cast<jsize>(bars.size()));
  if (out && !bars.empty()) env->SetFloatArrayRegion(out, 0, static_cast<jsize>(bars.size()), bars.data());
  return out;
}
