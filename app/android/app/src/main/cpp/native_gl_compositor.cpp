#include "native_gl_compositor.hpp"

#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <android/log.h>

#include <cstring>

#define ALOG(...) __android_log_print(ANDROID_LOG_INFO, "ChameleonExport", __VA_ARGS__)

namespace cc {
namespace {

unsigned compileShader(GLenum type, const char* src) {
  const unsigned s = glCreateShader(type);
  glShaderSource(s, 1, &src, nullptr);
  glCompileShader(s);
  int ok = 0;
  glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    char log[512];
    glGetShaderInfoLog(s, 512, nullptr, log);
    ALOG("shader compile failed: %s", log);
    glDeleteShader(s);
    return 0;
  }
  return s;
}

const char* kVsOes =
    "attribute vec2 aPos; attribute vec2 aUv; uniform mat4 uSt; varying vec2 vUv;"
    "void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = (uSt * vec4(aUv,0.0,1.0)).xy; }";
const char* kFsOes =
    "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vUv;"
    "uniform samplerExternalOES uTex; void main(){ gl_FragColor = texture2D(uTex, vUv); }";
const char* kVsOverlay = "attribute vec2 aPos; attribute vec2 aUv; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = aUv; }";
const char* kFsOverlay =
    "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha;"
    "void main(){ gl_FragColor = texture2D(uTex, vUv) * uAlpha; }";
const char* kVsBlur = "attribute vec2 aPos; attribute vec2 aUv; varying vec2 vRaw; void main(){ gl_Position = vec4(aPos,0.0,1.0); vRaw = aUv; }";
const char* kFsBlur =
    "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vRaw; uniform mat4 uSt; uniform vec2 uR;"
    "uniform samplerExternalOES uTex;"
    "vec4 tap(vec2 o){ vec2 p = clamp(vRaw + o, 0.0, 1.0); return texture2D(uTex, (uSt * vec4(p,0.0,1.0)).xy); }"
    "void main(){ vec4 c = tap(vec2(0.0)); for (int i = 0; i < 12; i++) { float a = float(i) * 0.5235988; vec2 d = vec2(cos(a), sin(a));"
    " c += tap(d * uR * 0.5); c += tap(d * uR); } gl_FragColor = vec4(c.rgb / 25.0 * 0.65, 1.0); }";

}  // namespace

void NativeGlCompositor::cache(GlProg& p, const char* vs, const char* fs) {
  const unsigned v = compileShader(GL_VERTEX_SHADER, vs);
  const unsigned f = compileShader(GL_FRAGMENT_SHADER, fs);
  if (!v || !f) return;
  p.id = glCreateProgram();
  glAttachShader(p.id, v);
  glAttachShader(p.id, f);
  glLinkProgram(p.id);
  glDeleteShader(v);
  glDeleteShader(f);
  int ok = 0;
  glGetProgramiv(p.id, GL_LINK_STATUS, &ok);
  if (!ok) {
    glDeleteProgram(p.id);
    p.id = 0;
    return;
  }
  p.aPos = glGetAttribLocation(p.id, "aPos");
  p.aUv = glGetAttribLocation(p.id, "aUv");
  p.uTex = glGetUniformLocation(p.id, "uTex");
  p.uSt = glGetUniformLocation(p.id, "uSt");
  p.uAlpha = glGetUniformLocation(p.id, "uAlpha");
  p.uR = glGetUniformLocation(p.id, "uR");
}

bool NativeGlCompositor::compile() {
  cache(video_, kVsOes, kFsOes);
  cache(overlay_, kVsOverlay, kFsOverlay);
  cache(blur_, kVsBlur, kFsBlur);
  return video_.id && overlay_.id && blur_.id;
}

bool NativeGlCompositor::init() {
  release();
  ready_ = compile();
  ALOG("gl compositor init %s", ready_ ? "ok" : "failed");
  return ready_;
}

void NativeGlCompositor::release() {
  if (video_.id) glDeleteProgram(video_.id);
  if (overlay_.id) glDeleteProgram(overlay_.id);
  if (blur_.id) glDeleteProgram(blur_.id);
  video_ = overlay_ = blur_ = {};
  ready_ = false;
}

void NativeGlCompositor::quad(const GlProg& p, const float* pos8, const float* uv8) {
  if (p.aPos >= 0) {
    glEnableVertexAttribArray(static_cast<unsigned>(p.aPos));
    glVertexAttribPointer(static_cast<unsigned>(p.aPos), 2, GL_FLOAT, GL_FALSE, 0, pos8);
  }
  if (p.aUv >= 0) {
    glEnableVertexAttribArray(static_cast<unsigned>(p.aUv));
    glVertexAttribPointer(static_cast<unsigned>(p.aUv), 2, GL_FLOAT, GL_FALSE, 0, uv8);
  }
  glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

void NativeGlCompositor::drawOes(unsigned oesTex, const float* st16, const float* pos8, const float* uv8, bool blend) {
  if (!ready_ || !oesTex || !st16 || !pos8 || !uv8) return;
  if (blend) {
    glEnable(GL_BLEND);
    glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
  } else {
    glDisable(GL_BLEND);
  }
  glUseProgram(video_.id);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTex);
  if (video_.uTex >= 0) glUniform1i(video_.uTex, 0);
  if (video_.uSt >= 0) glUniformMatrix4fv(video_.uSt, 1, GL_FALSE, st16);
  quad(video_, pos8, uv8);
}

void NativeGlCompositor::drawBlur(unsigned oesTex, const float* st16, const float* pos8, const float* uv8, float rx, float ry) {
  if (!ready_ || !oesTex) return;
  glDisable(GL_BLEND);
  glUseProgram(blur_.id);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTex);
  if (blur_.uTex >= 0) glUniform1i(blur_.uTex, 0);
  if (blur_.uSt >= 0) glUniformMatrix4fv(blur_.uSt, 1, GL_FALSE, st16);
  if (blur_.uR >= 0) glUniform2f(blur_.uR, rx, ry);
  quad(blur_, pos8, uv8);
}

void NativeGlCompositor::drawLayer(unsigned tex, float alpha, const float* pos8, const float* uv8) {
  if (!ready_ || !tex || alpha <= 0.f || !pos8 || !uv8) return;
  glEnable(GL_BLEND);
  glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
  glUseProgram(overlay_.id);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, tex);
  if (overlay_.uTex >= 0) glUniform1i(overlay_.uTex, 0);
  if (overlay_.uAlpha >= 0) glUniform1f(overlay_.uAlpha, alpha);
  quad(overlay_, pos8, uv8);
}

void NativeGlCompositor::drawTicker(unsigned tex, float u0, float u1, float topNdc) {
  const float pos[8] = {-1.f, -1.f, 1.f, -1.f, -1.f, topNdc, 1.f, topNdc};
  const float uv[8] = {u0, 1.f, u1, 1.f, u0, 0.f, u1, 0.f};
  glBindTexture(GL_TEXTURE_2D, tex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_REPEAT);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  drawLayer(tex, 1.f, pos, uv);
}

void NativeGlCompositor::drawWaveform(unsigned tex, float botNdc, float topNdc) {
  const float pos[8] = {-1.f, botNdc, 1.f, botNdc, -1.f, topNdc, 1.f, topNdc};
  const float uv[8] = {0.f, 1.f, 1.f, 1.f, 0.f, 0.f, 1.f, 0.f};
  drawLayer(tex, 1.f, pos, uv);
}

NativeGlCompositor& glCompositor() {
  static NativeGlCompositor g;
  return g;
}

}  // namespace cc
