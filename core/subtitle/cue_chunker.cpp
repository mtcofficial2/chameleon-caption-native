#include "subtitle/cue_chunker.hpp"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cctype>

namespace cc {
namespace {
std::string trim(const std::string& s) {
  size_t a = 0, b = s.size();
  while (a < b && std::isspace(static_cast<unsigned char>(s[a]))) ++a;
  while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1]))) --b;
  return s.substr(a, b - a);
}
bool isNonSpeech(const std::string& w) {
  if (w.size() < 2) return false;
  return (w.front() == '[' && w.back() == ']') || (w.front() == '(' && w.back() == ')') || (w.front() == '*' && w.back() == '*');
}
bool endsSentence(const std::string& w) {
  if (w.empty()) return false;
  char c = w.back();
  return c == '.' || c == '?' || c == '!';
}
// Counts UTF-8 code points so wrapping works for non-Latin text too.
int u8len(const std::string& s) {
  int n = 0;
  for (unsigned char c : s) n += (c & 0xC0) != 0x80;
  return n;
}
}  // namespace

std::vector<TimedToken> mergeTokensToWords(const std::vector<TimedToken>& tokens) {
  std::vector<TimedToken> words;
  bool open = false;
  for (const auto& t : tokens) {
    if (t.text.empty()) continue;
    const bool startsWord = std::isspace(static_cast<unsigned char>(t.text.front())) || !open;
    if (startsWord) {
      words.push_back({t.t0Ms, t.t1Ms, trim(t.text)});
      open = true;
    } else {
      words.back().text += t.text;
      words.back().t1Ms = std::max(words.back().t1Ms, t.t1Ms);
    }
  }
  std::vector<TimedToken> out;
  for (auto& w : words) {
    w.text = trim(w.text);
    if (w.text.empty() || isNonSpeech(w.text)) continue;
    out.push_back(std::move(w));
  }
  return out;
}

void repairTokenTimes(std::vector<TimedToken>& tokens, int64_t segT0Ms, int64_t segT1Ms) {
  if (tokens.empty()) return;
  if (segT1Ms < segT0Ms) segT1Ms = segT0Ms;
  bool bad = false;
  int64_t prev = segT0Ms;
  for (const auto& t : tokens) {
    if (t.t0Ms < segT0Ms - 50 || t.t1Ms > segT1Ms + 50 || t.t1Ms < t.t0Ms || t.t0Ms < prev - 50) { bad = true; break; }
    prev = t.t0Ms;
  }
  if (!bad) {
    for (auto& t : tokens) { t.t0Ms = std::clamp(t.t0Ms, segT0Ms, segT1Ms); t.t1Ms = std::clamp(t.t1Ms, t.t0Ms, segT1Ms); }
    return;
  }
  size_t total = 0;
  for (const auto& t : tokens) total += std::max<size_t>(1, t.text.size());
  const double span = double(segT1Ms - segT0Ms);
  size_t acc = 0;
  for (auto& t : tokens) {
    t.t0Ms = segT0Ms + int64_t(span * double(acc) / double(total));
    acc += std::max<size_t>(1, t.text.size());
    t.t1Ms = segT0Ms + int64_t(span * double(acc) / double(total));
  }
}

std::string wrapTwoLines(const std::string& text, int lineChars) {
  if (u8len(text) <= lineChars) return text;
  const size_t mid = text.size() / 2;
  size_t best = std::string::npos;
  for (size_t i = 0; i < text.size(); ++i)
    if (text[i] == ' ' && (best == std::string::npos || (i > mid ? i - mid : mid - i) < (best > mid ? best - mid : mid - best))) best = i;
  if (best == std::string::npos) return text;
  return text.substr(0, best) + "\n" + text.substr(best + 1);
}

std::vector<SubtitleChunk> chunkWords(const std::vector<TimedToken>& words, const ChunkOptions& opt) {
  std::vector<SubtitleChunk> out;
  std::vector<const TimedToken*> cur;
  int chars = 0;
  auto flush = [&] {
    if (cur.empty()) return;
    SubtitleChunk c;
    c.startMs = cur.front()->t0Ms;
    c.endMs = std::max(cur.back()->t1Ms, c.startMs);
    std::string t;
    for (auto* w : cur) { if (!t.empty()) t += ' '; t += w->text; }
    c.text = wrapTwoLines(t, opt.lineChars);
    for (auto* w : cur) c.words.push_back(*w);
    out.push_back(std::move(c));
    cur.clear();
    chars = 0;
  };
  for (const auto& w : words) {
    if (!cur.empty()) {
      const int addChars = chars + 1 + u8len(w.text);
      const bool tooMany = int(cur.size()) >= opt.maxWords || addChars > opt.maxChars;
      const bool tooLong = w.t1Ms - cur.front()->t0Ms > opt.maxDurMs;
      const bool pause = w.t0Ms - cur.back()->t1Ms >= opt.gapBreakMs;
      const bool sentence = endsSentence(cur.back()->text) && cur.size() >= 3;
      if (tooMany || tooLong || pause || sentence) flush();
    }
    chars += (cur.empty() ? 0 : 1) + u8len(w.text);
    cur.push_back(&w);
  }
  flush();
  // Ordered, non-overlapping, readable minimum duration.
  for (size_t i = 0; i < out.size(); ++i) {
    if (i > 0 && out[i].startMs < out[i - 1].endMs) out[i].startMs = out[i - 1].endMs;
    if (out[i].endMs < out[i].startMs) out[i].endMs = out[i].startMs;
    if (out[i].endMs - out[i].startMs < opt.minDurMs) {
      int64_t want = out[i].startMs + opt.minDurMs;
      if (i + 1 < out.size()) want = std::min(want, std::max(out[i].endMs, out[i + 1].startMs));
      out[i].endMs = want;
    }
  }
  out.erase(std::remove_if(out.begin(), out.end(), [](const SubtitleChunk& c) { return c.endMs <= c.startMs || c.text.empty(); }), out.end());
  // Keep every word's real whisper timing, clamped inside its (possibly adjusted) cue and monotonic.
  for (auto& c : out) {
    int64_t prev = c.startMs;
    for (auto& w : c.words) {
      w.t0Ms = std::clamp(w.t0Ms, prev, c.endMs);
      w.t1Ms = std::clamp(w.t1Ms, w.t0Ms, c.endMs);
      prev = w.t0Ms;
    }
    if (!c.words.empty()) c.words.back().t1Ms = c.endMs;
  }
  return out;
}

std::vector<TimedToken> interpolateWords(const std::string& text, int64_t startMs, int64_t endMs) {
  std::vector<TimedToken> words;
  std::string cur;
  for (char ch : text + " ") {
    if (std::isspace(static_cast<unsigned char>(ch))) { if (!cur.empty()) words.push_back({0, 0, cur}); cur.clear(); }
    else cur += ch;
  }
  if (endMs < startMs) endMs = startMs;
  size_t total = 0;
  for (const auto& w : words) total += static_cast<size_t>(std::max(1, u8len(w.text)));
  const double span = double(endMs - startMs);
  size_t acc = 0;
  for (auto& w : words) {
    w.t0Ms = startMs + int64_t(span * double(acc) / double(total));
    acc += static_cast<size_t>(std::max(1, u8len(w.text)));
    w.t1Ms = startMs + int64_t(span * double(acc) / double(total));
  }
  return words;
}

std::string chunksToJson(const std::vector<SubtitleChunk>& chunks) {
  nlohmann::json a = nlohmann::json::array();
  for (const auto& c : chunks) {
    nlohmann::json o = {{"startMs", c.startMs}, {"endMs", c.endMs}, {"text", c.text}};
    if (!c.words.empty()) {
      nlohmann::json ws = nlohmann::json::array();
      for (const auto& w : c.words) ws.push_back({{"text", w.text}, {"startMs", w.t0Ms}, {"endMs", w.t1Ms}});
      o["words"] = std::move(ws);
    }
    a.push_back(std::move(o));
  }
  return a.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
}

}  // namespace cc
