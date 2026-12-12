#include "layout/shaper.hpp"
#include <cmath>
#include <fstream>
#include <map>
#include <mutex>
#include <unordered_map>
#include "document/document.hpp"
#define STB_TRUETYPE_IMPLEMENTATION
#define STBTT_STATIC
#include "stb_truetype.h"

namespace cc {
std::vector<uint32_t> decodeUtf8(const std::string& s) {
  std::vector<uint32_t> out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size();) {
    unsigned char c = static_cast<unsigned char>(s[i]);
    uint32_t cp; int n;
    if (c < 0x80) { cp = c; n = 1; } else if ((c >> 5) == 6) { cp = c & 0x1f; n = 2; } else if ((c >> 4) == 14) { cp = c & 0x0f; n = 3; } else { cp = c & 0x07; n = 4; }
    for (int k = 1; k < n && i + k < s.size(); ++k) cp = (cp << 6) | (static_cast<unsigned char>(s[i + k]) & 0x3f);
    out.push_back(cp);
    i += n;
  }
  return out;
}
std::string encodeUtf8(const std::vector<uint32_t>& cps, size_t from, size_t to) {
  std::string o;
  for (size_t i = from; i < to && i < cps.size(); ++i) {
    uint32_t c = cps[i];
    if (c < 0x80) o += static_cast<char>(c);
    else if (c < 0x800) { o += static_cast<char>(0xC0 | (c >> 6)); o += static_cast<char>(0x80 | (c & 0x3f)); }
    else if (c < 0x10000) { o += static_cast<char>(0xE0 | (c >> 12)); o += static_cast<char>(0x80 | ((c >> 6) & 0x3f)); o += static_cast<char>(0x80 | (c & 0x3f)); }
    else { o += static_cast<char>(0xF0 | (c >> 18)); o += static_cast<char>(0x80 | ((c >> 12) & 0x3f)); o += static_cast<char>(0x80 | ((c >> 6) & 0x3f)); o += static_cast<char>(0x80 | (c & 0x3f)); }
  }
  return o;
}

namespace {
float unitWidth(uint32_t c) {
  if (c == ' ') return 0.28f;
  if (c == 'i' || c == 'l' || c == 'j' || c == '.' || c == ',' || c == '\'' || c == '!' || c == '|' || c == ':' || c == ';') return 0.26f;
  if (c == 'm' || c == 'w' || c == 'M' || c == 'W') return 0.82f;
  if (c >= 'A' && c <= 'Z') return 0.66f;
  if (c >= '0' && c <= '9') return 0.56f;
  if (c < 0x80) return 0.52f;
  return 0.9f;
}

class MetricShaper : public TextShaper {
 public:
  GlyphRun shape(const std::string& utf8, const std::string& family, int weight, float size, float trackingEm) override {
    GlyphRun r;
    r.codepoints = decodeUtf8(utf8);
    float wf = 1.0f + (static_cast<float>(weight) - 400.f) / 2500.f;
    float ff = family == "oswald" || family == "shoulders" ? 0.82f : 1.0f;
    for (uint32_t c : r.codepoints) { float a = unitWidth(c) * wf * ff * size + trackingEm * size; r.advances.push_back(a); r.width += a; }
    return r;
  }
  std::shared_ptr<const GlyphMask> rasterize(uint32_t cp, const std::string&, int weight, float size) override {
    auto m = std::make_shared<GlyphMask>();
    if (cp == ' ') return m;
    m->w = std::max(1, static_cast<int>(unitWidth(cp) * size * 0.8f));
    m->h = std::max(1, static_cast<int>(size * 0.6f));
    m->left = static_cast<int>(size * 0.04f);
    m->top = m->h;
    m->coverage.assign(static_cast<size_t>(m->w) * m->h, static_cast<uint8_t>(std::min(255, 150 + weight / 8)));
    return m;
  }
  float ascent(const std::string&, int, float size) override { return size * 0.8f; }
  int backendId() const override { return 0; }
};

struct Face {
  int weight;
  std::shared_ptr<std::vector<uint8_t>> data;
  stbtt_fontinfo info;
  float ascentUnits = 0, unitsPerEmScale = 0;
};

class StbShaper : public TextShaper {
 public:
  bool add(const std::string& token, int weight, const uint8_t* bytes, size_t len) {
    auto data = std::make_shared<std::vector<uint8_t>>(bytes, bytes + len);
    auto f = std::make_unique<Face>();
    f->weight = weight;
    f->data = data;
    int off = stbtt_GetFontOffsetForIndex(data->data(), 0);
    if (off < 0 || !stbtt_InitFont(&f->info, data->data(), off)) return false;
    int asc, desc, gap;
    stbtt_GetFontVMetrics(&f->info, &asc, &desc, &gap);
    f->ascentUnits = static_cast<float>(asc);
    f->unitsPerEmScale = stbtt_ScaleForMappingEmToPixels(&f->info, 1.0f);
    std::lock_guard<std::mutex> l(m_);
    auto& v = faces_[token];
    for (auto it = v.begin(); it != v.end(); ++it) if ((*it)->weight == weight) { v.erase(it); break; }
    v.push_back(std::move(f));
    glyphs_.clear();
    ++count_;
    return true;
  }
  size_t count() { std::lock_guard<std::mutex> l(m_); return count_; }

  GlyphRun shape(const std::string& utf8, const std::string& family, int weight, float size, float trackingEm) override {
    GlyphRun r;
    r.codepoints = decodeUtf8(utf8);
    std::lock_guard<std::mutex> l(m_);
    Face* base = pick(family, weight);
    r.advances.reserve(r.codepoints.size());
    for (size_t i = 0; i < r.codepoints.size(); ++i) {
      uint32_t cp = r.codepoints[i];
      if (invisible(cp)) { r.advances.push_back(0); continue; }
      Face* f = cover(base, cp, weight);
      float scale = f->unitsPerEmScale * size;
      int adv, lsb;
      stbtt_GetCodepointHMetrics(&f->info, static_cast<int>(cp), &adv, &lsb);
      float a = adv * scale + trackingEm * size;
      if (i + 1 < r.codepoints.size() && f == base) a += stbtt_GetCodepointKernAdvance(&f->info, static_cast<int>(cp), static_cast<int>(r.codepoints[i + 1])) * scale;
      r.advances.push_back(a);
      r.width += a;
    }
    return r;
  }

  std::shared_ptr<const GlyphMask> rasterize(uint32_t cp, const std::string& family, int weight, float size) override {
    std::lock_guard<std::mutex> l(m_);
    if (invisible(cp)) return std::make_shared<GlyphMask>();
    Face* f = cover(pick(family, weight), cp, weight);
    uint64_t key = (reinterpret_cast<uintptr_t>(f) * 1315423911ull) ^ (static_cast<uint64_t>(std::lround(size * 4)) << 32) ^ cp;
    if (auto it = glyphs_.find(key); it != glyphs_.end()) return it->second;
    auto m = std::make_shared<GlyphMask>();
    float scale = f->unitsPerEmScale * size;
    int x0, y0, x1, y1;
    stbtt_GetCodepointBitmapBox(&f->info, static_cast<int>(cp), scale, scale, &x0, &y0, &x1, &y1);
    m->w = std::max(0, x1 - x0); m->h = std::max(0, y1 - y0); m->left = x0; m->top = -y0;
    if (m->w > 0 && m->h > 0) {
      m->coverage.resize(static_cast<size_t>(m->w) * m->h);
      stbtt_MakeCodepointBitmap(&f->info, m->coverage.data(), m->w, m->h, m->w, scale, scale, static_cast<int>(cp));
    }
    if (glyphs_.size() >= kMaxGlyphs) glyphs_.clear();  // bounded cache
    glyphs_[key] = m;
    return m;
  }
  float ascent(const std::string& family, int weight, float size) override {
    std::lock_guard<std::mutex> l(m_);
    Face* f = pick(family, weight);
    return f->ascentUnits * f->unitsPerEmScale * size;
  }
  int backendId() const override { return 2; }
  static constexpr size_t kMaxGlyphs = 4096;

 private:
  // Variation selectors, ZWJ and skin-tone modifiers have no glyph of their own.
  static bool invisible(uint32_t cp) { return cp == 0xFE0F || cp == 0xFE0E || cp == 0x200D || (cp >= 0x1F3FB && cp <= 0x1F3FF); }
  // Per-codepoint fallback: the chosen face, then the bundled emoji face, then any face that has the glyph.
  Face* cover(Face* f, uint32_t cp, int weight) {
    if (cp < 0x80 || stbtt_FindGlyphIndex(&f->info, static_cast<int>(cp)) != 0) return f;
    if (auto it = faces_.find("emoji"); it != faces_.end())
      for (auto& e : it->second) if (stbtt_FindGlyphIndex(&e->info, static_cast<int>(cp)) != 0) return e.get();
    for (auto& [name, list] : faces_) {
      Face* best = nullptr;
      for (auto& g : list) if (stbtt_FindGlyphIndex(&g->info, static_cast<int>(cp)) != 0 && (!best || std::abs(g->weight - weight) < std::abs(best->weight - weight))) best = g.get();
      if (best) return best;
    }
    return f;
  }
  Face* pick(const std::string& family, int weight) {
    auto it = faces_.find(family);
    if (it == faces_.end()) {
      std::string group = "Sans";
      for (auto& c : fontCatalog()) if (family == c.id) group = c.group;
      it = faces_.find(group == "Serif" || family == "serif" ? "serif" : "sans");
      if (it == faces_.end()) it = faces_.begin();
    }
    Face* best = nullptr;
    for (auto& f : it->second) if (!best || std::abs(f->weight - weight) < std::abs(best->weight - weight)) best = f.get();
    return best;
  }
  std::map<std::string, std::vector<std::unique_ptr<Face>>> faces_;
  std::unordered_map<uint64_t, std::shared_ptr<const GlyphMask>> glyphs_;
  size_t count_ = 0;
  std::mutex m_;
};
MetricShaper& metric() { static MetricShaper s; return s; }
StbShaper& stb() { static StbShaper s; return s; }
}  // namespace

TextShaper& defaultShaper() { return stb().count() > 0 ? static_cast<TextShaper&>(stb()) : metric(); }
size_t registeredFontCount() { return stb().count(); }
bool registerFontBytes(const std::string& token, int weight, const uint8_t* data, size_t len) { return data && len > 0 && stb().add(token, weight, data, len); }
bool registerFontFile(const std::string& token, int weight, const std::string& path) {
  std::ifstream f(path, std::ios::binary);
  if (!f) return false;
  std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
  return registerFontBytes(token, weight, bytes.data(), bytes.size());
}
}  // namespace cc
