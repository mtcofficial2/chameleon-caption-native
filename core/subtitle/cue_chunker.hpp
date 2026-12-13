#pragma once
// Turns whisper.cpp token timings into readable subtitle cues (pure C++, unit tested on desktop,
// used by the Android JNI transcriber). Times are milliseconds on the edited timeline.
#include <cstdint>
#include <string>
#include <vector>

namespace cc {

struct TimedToken {
  int64_t t0Ms = 0, t1Ms = 0;
  std::string text;  // whisper token text; a leading space starts a new word
  bool operator==(const TimedToken&) const = default;
};

struct SubtitleChunk {
  int64_t startMs = 0, endMs = 0;
  std::string text;  // 1-2 lines, joined with '\n'
  std::vector<TimedToken> words;  // per-word timings inside [startMs, endMs] (karaoke / pop highlight)
  bool operator==(const SubtitleChunk&) const = default;
};

struct ChunkOptions {
  int maxWords = 7;          // ~5-8 words reads comfortably on a phone
  int maxChars = 42;         // two lines of ~21 characters
  int lineChars = 22;        // wrap to a second line past this
  int64_t maxDurMs = 4500;   // never hold one cue longer than this
  int64_t gapBreakMs = 700;  // a pause this long starts a new cue
  int64_t minDurMs = 600;    // stretch very short cues (without overlapping the next)
};

// Merges sub-word tokens into words, dropping non-speech markers such as [BLANK_AUDIO] or (music).
std::vector<TimedToken> mergeTokensToWords(const std::vector<TimedToken>& tokens);
// Fills missing/invalid token times by spreading [segT0, segT1] across tokens by character count.
void repairTokenTimes(std::vector<TimedToken>& tokens, int64_t segT0Ms, int64_t segT1Ms);
// Groups words into ordered, non-overlapping cues.
std::vector<SubtitleChunk> chunkWords(const std::vector<TimedToken>& words, const ChunkOptions& opt = {});
// Breaks long text onto two balanced lines at a space.
std::string wrapTwoLines(const std::string& text, int lineChars);
// Spreads [startMs, endMs] across the whitespace-separated words of text, proportional to character length.
std::vector<TimedToken> interpolateWords(const std::string& text, int64_t startMs, int64_t endMs);
// JSON array of {"startMs":..,"endMs":..,"text":"..","words":[{"text","startMs","endMs"}]} ("words" only when known).
std::string chunksToJson(const std::vector<SubtitleChunk>& chunks);

}  // namespace cc
