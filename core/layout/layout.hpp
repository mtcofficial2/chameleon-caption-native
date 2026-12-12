#pragma once
#include "document/document.hpp"
#include "layout/shaper.hpp"

namespace cc {
struct LineBox { std::string text; float width = 0; };
struct BlockLayout {
  std::string id, role, align, color, fill, family;
  int weight = 400;
  float x = 0, y = 0, w = 0, h = 0, fontSize = 0, lineHeight = 0, padX = 0, padTop = 0, tracking = 0;
  bool insideCard = true;
  std::vector<LineBox> lines;
  // Optional quote screenshot (video headline): rect relative to the block's top-left, in frame units.
  bool hasQuote = false;
  float quoteX = 0, quoteY = 0, quoteW = 0, quoteH = 0, quoteRadius = 0;
};
struct Layout {
  float frameW = 0, frameH = 0, cardX = 0, cardY = 0, cardW = 0, cardH = 0, radius = 0;
  bool quote = false;  // a quote screenshot sits inside the headline block
  // Where the card's top-left may go when dragged (frame units); the same clamp computeLayout applies.
  float minCardX = 0, maxCardX = 0, minCardY = 0, maxCardY = 0;
  std::vector<BlockLayout> blocks;
};
struct SnapResult { double x, y; std::vector<std::string> guides; };

Layout computeLayout(const Json& doc, TextShaper& shaper);
Json layoutToJson(const Layout& l);
std::vector<LineBox> wrapText(TextShaper& s, const std::string& text, const std::string& family, int weight, float size, float tracking, float maxW);
SnapResult snapCaption(double x, double y, double cardW, double cardH, double frameW, double frameH, const std::string& frame);
double headerBottom(double w, double h, const std::string& frame);
}  // namespace cc
