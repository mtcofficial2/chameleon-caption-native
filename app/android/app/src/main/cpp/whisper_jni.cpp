// On-device speech-to-text for Auto-caption: whisper.cpp (CPU, NEON) on 16 kHz mono PCM decoded
// straight from the video file by WhisperPlugin.kt. No microphone, no network, no cloud.
#include <jni.h>
#include <android/log.h>
#include <whisper.h>
#include <algorithm>
#include <atomic>
#include <string>
#include <thread>
#include <vector>
#include "subtitle/cue_chunker.hpp"

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "ChameleonWhisper", __VA_ARGS__)

namespace {
std::atomic<bool> g_cancel{false};

struct ProgressCtx {
  JNIEnv* env;
  jobject cb;
  jmethodID onProgress;
  int last = -1;
};

void onProgress(whisper_context*, whisper_state*, int progress, void* user) {
  auto* p = static_cast<ProgressCtx*>(user);
  if (!p || !p->cb || !p->onProgress || progress == p->last) return;
  p->last = progress;
  p->env->CallVoidMethod(p->cb, p->onProgress, static_cast<jint>(progress));
  if (p->env->ExceptionCheck()) p->env->ExceptionClear();
}

bool abortCb(void*) { return g_cancel.load(std::memory_order_relaxed); }
bool encoderBeginCb(whisper_context*, whisper_state*, void*) { return !g_cancel.load(std::memory_order_relaxed); }

std::string str(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* c = env->GetStringUTFChars(s, nullptr);
  std::string out(c ? c : "");
  if (c) env->ReleaseStringUTFChars(s, c);
  return out;
}

int threadCount() {
  // Mobile big cores: more threads than this only fights the little cores and thermals.
  unsigned hw = std::thread::hardware_concurrency();
  return static_cast<int>(std::clamp<unsigned>(hw == 0 ? 4 : hw, 1, 4));
}
}  // namespace

extern "C" JNIEXPORT void JNICALL
Java_com_chameleon_chameleon_1studio_WhisperNative_nativeCancel(JNIEnv*, jclass) {
  g_cancel.store(true);
}

// Returns a JSON array of {startMs, endMs, text} cues, "" when cancelled, or "ERROR:<message>".
extern "C" JNIEXPORT jstring JNICALL
Java_com_chameleon_chameleon_1studio_WhisperNative_nativeTranscribePcm(JNIEnv* env, jclass, jstring jModel, jfloatArray jPcm,
                                                                         jstring jLang, jobject progressCb) {
  g_cancel.store(false);
  const std::string model = str(env, jModel);
  std::string lang = str(env, jLang);
  if (lang.empty()) lang = "auto";

  const jsize n = jPcm ? env->GetArrayLength(jPcm) : 0;
  if (n <= 0) return env->NewStringUTF("ERROR:No audio to transcribe.");
  std::vector<float> pcm(static_cast<size_t>(n));
  env->GetFloatArrayRegion(jPcm, 0, n, pcm.data());

  whisper_context_params cp = whisper_context_default_params();
  cp.use_gpu = false;
  cp.flash_attn = false;
  whisper_context* ctx = whisper_init_from_file_with_params(model.c_str(), cp);
  if (!ctx) return env->NewStringUTF("ERROR:Could not load the speech model. Delete it and download again.");

  ProgressCtx pc{env, progressCb, nullptr};
  if (progressCb) {
    jclass k = env->GetObjectClass(progressCb);
    pc.onProgress = env->GetMethodID(k, "onProgress", "(I)V");
    env->DeleteLocalRef(k);
    if (env->ExceptionCheck()) { env->ExceptionClear(); pc.onProgress = nullptr; }
  }

  whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
  p.n_threads = threadCount();
  p.language = lang.c_str();
  p.detect_language = false;  // "auto" detects inside whisper_full and then transcribes
  p.translate = false;
  p.no_context = true;
  p.token_timestamps = true;   // word-level timing for short, exact cues
  p.suppress_blank = true;
  p.suppress_nst = true;       // drop [Music]/(applause) style tokens
  p.print_progress = false; p.print_realtime = false; p.print_special = false; p.print_timestamps = false;
  p.progress_callback = onProgress;
  p.progress_callback_user_data = &pc;
  p.abort_callback = abortCb;
  p.abort_callback_user_data = nullptr;
  p.encoder_begin_callback = encoderBeginCb;
  p.encoder_begin_callback_user_data = nullptr;

  LOGI("transcribing %d samples (%.1f s), lang=%s, threads=%d", int(n), n / 16000.0, lang.c_str(), p.n_threads);
  const int rc = whisper_full(ctx, p, pcm.data(), static_cast<int>(pcm.size()));
  if (g_cancel.load()) { whisper_free(ctx); return env->NewStringUTF(""); }
  if (rc != 0) { whisper_free(ctx); return env->NewStringUTF("ERROR:Transcription failed on this device."); }

  const whisper_token eot = whisper_token_eot(ctx);
  std::vector<cc::TimedToken> all;
  const int segs = whisper_full_n_segments(ctx);
  for (int s = 0; s < segs; ++s) {
    const int64_t s0 = whisper_full_get_segment_t0(ctx, s) * 10, s1 = whisper_full_get_segment_t1(ctx, s) * 10;
    std::vector<cc::TimedToken> toks;
    const int nt = whisper_full_n_tokens(ctx, s);
    for (int t = 0; t < nt; ++t) {
      const whisper_token_data d = whisper_full_get_token_data(ctx, s, t);
      if (d.id >= eot) continue;  // special / timestamp tokens
      const char* txt = whisper_full_get_token_text(ctx, s, t);
      if (!txt || !*txt) continue;
      toks.push_back({d.t0 * 10, d.t1 * 10, txt});
    }
    cc::repairTokenTimes(toks, s0, s1);
    all.insert(all.end(), toks.begin(), toks.end());
  }
  whisper_free(ctx);
  const auto cues = cc::chunkWords(cc::mergeTokensToWords(all));
  LOGI("%d segments -> %d cues", segs, int(cues.size()));
  return env->NewStringUTF(cc::chunksToJson(cues).c_str());
}
