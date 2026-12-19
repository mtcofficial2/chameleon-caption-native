#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace cc {

// Lossless RGBA crop. src is tightly packed width*height*4. Returns false on bad args.
bool cropRgba(const uint8_t* src, int srcW, int srcH, int x, int y, int w, int h, uint8_t* dst);

// Dominant accent colours as #rrggbb, matching the Dart extractPalette heuristic.
std::vector<std::string> extractPalette(const uint8_t* rgba, int width, int height, int count = 5);

}  // namespace cc
