#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace cc {

constexpr double kTickerH = 0.058;
constexpr double kTickerGap = 1.2;
constexpr double kWaveSpan = 0.84;
constexpr float kWaveMinLevel = 0.06f;

double tickerSpeedPx(const std::string& speed, int w);
double tickerOffset(double seconds, double speedPx, double loopPx);
double tickerLoopPx(double textWidthPx, int barH);

// UV window that scrolls a looping ticker strip. u0/u1 are in 0..1 of the strip texture.
void tickerUv(double offsetPx, double loopPx, int viewW, float& u0, float& u1);

struct WaveRect {
  float l = 0, t = 0, r = 0, b = 0;
};

int waveformStripH(double heightFrac, int frameH);
int waveformStripTop(double yPos, double heightFrac, int frameH);

// GPU-ready bar rectangles in strip pixel space (origin top-left).
std::vector<WaveRect> waveformBars(const float* levels, int bands, int frame, int w, int stripH, const std::string& style);

// Raster a waveform strip into premultiplied RGBA (w x stripH).
void rasterWaveform(const float* levels, int bands, int frame, int w, int stripH, const std::string& style,
                    uint32_t argb, uint8_t* dst);

// Raster a looping ticker strip once. dst is loopW x barH RGBA; the label badge is NOT baked in.
int tickerBarH(int frameH);
int tickerLoopWidth(const std::string& text, int barH);
void rasterTickerLoop(const std::string& text, int barH, uint32_t bg, uint32_t fg, uint8_t* dst, int dstW,
                      double* loopPxOut);
// Stationary left badge. Returns badge width in pixels; dst is badgeW x barH.
int tickerLabelWidth(const std::string& label, int barH);
void rasterTickerLabel(const std::string& label, int barH, uint32_t bg, uint32_t fg, uint8_t* dst, int dstW);
// Legacy helper: frame-sized strip (tests / fallback). Prefer rasterTickerLoop + rasterTickerLabel.
void rasterTickerStrip(const std::string& text, const std::string& label, int w, int barH, uint32_t bg, uint32_t fg,
                       uint8_t* dst, double* loopPxOut);

// Dirty rect of a subtitle cue change, full-frame overlay.
void subtitleDirtyRect(int w, int h, double subY, double subSize, int* x, int* y, int* dw, int* dh);

}  // namespace cc
