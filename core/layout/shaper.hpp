#pragma once
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace cc {
struct GlyphRun { std::vector<uint32_t> codepoints; std::vector<float> advances; float width = 0; };
struct GlyphMask { int w = 0, h = 0, left = 0, top = 0; std::vector<uint8_t> coverage; };

// Text backend. With fonts registered, real TrueType outlines are rasterized by stb_truetype
// (anti-aliased, glyph cache). With no fonts (headless unit tests) a deterministic metric
// backend is used.
class TextShaper {
 public:
  virtual ~TextShaper() = default;
  virtual GlyphRun shape(const std::string& utf8, const std::string& family, int weight, float size, float trackingEm) = 0;
  virtual std::shared_ptr<const GlyphMask> rasterize(uint32_t cp, const std::string& family, int weight, float size) = 0;
  virtual float ascent(const std::string& family, int weight, float size) = 0;
  virtual int backendId() const = 0;
};

TextShaper& defaultShaper();
bool registerFontFile(const std::string& token, int weight, const std::string& path);
bool registerFontBytes(const std::string& token, int weight, const uint8_t* data, size_t len);
size_t registeredFontCount();
std::vector<uint32_t> decodeUtf8(const std::string& s);
std::string encodeUtf8(const std::vector<uint32_t>& cps, size_t from, size_t to);
}  // namespace cc
