#pragma once
#include <cstdint>

namespace cc {

struct GlProg {
  unsigned id = 0;
  int aPos = -1, aUv = -1, uTex = -1, uSt = -1, uAlpha = -1, uR = -1;
};

class NativeGlCompositor {
 public:
  bool init();
  void release();
  bool ready() const { return ready_; }

  void drawOes(unsigned oesTex, const float* st16, const float* pos8, const float* uv8, bool blend);
  void drawBlur(unsigned oesTex, const float* st16, const float* pos8, const float* uv8, float rx, float ry);
  void drawLayer(unsigned tex, float alpha, const float* pos8, const float* uv8);
  void drawTicker(unsigned tex, float u0, float u1, float topNdc);
  void drawWaveform(unsigned tex, float botNdc, float topNdc);

 private:
  bool compile();
  void cache(GlProg& p, const char* vs, const char* fs);
  void quad(const GlProg& p, const float* pos8, const float* uv8);
  GlProg video_{}, overlay_{}, blur_{};
  bool ready_ = false;
};

NativeGlCompositor& glCompositor();

}  // namespace cc
