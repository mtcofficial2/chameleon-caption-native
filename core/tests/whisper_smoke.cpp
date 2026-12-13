// Proves the vendored whisper.cpp compiles and links on desktop (CI catches upstream/compile breaks).
#include <whisper.h>
#include <cstdio>
#include <cstring>
int main() {
  whisper_context_params cp = whisper_context_default_params();
  cp.use_gpu = false;
  whisper_full_params fp = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
  const char* info = whisper_print_system_info();
  std::printf("whisper.cpp | %s\n", info);
  // Loading a missing model must fail cleanly (no crash): the app relies on this for bad downloads.
  whisper_context* ctx = whisper_init_from_file_with_params("/nonexistent/ggml-tiny-q5_1.bin", cp);
  if (ctx) return 1;
  return (fp.n_threads > 0 && whisper_lang_id("en") == 0 && std::strlen(info) > 0) ? 0 : 2;
}
