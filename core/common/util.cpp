#include "common/util.hpp"
#include <chrono>
#include <cstdio>
#include <cmath>
#include <ctime>
#include <random>
#include <cctype>

namespace cc {
std::optional<std::string> normalizeHex(const Json& v) {
  if (!v.is_string()) return std::nullopt;
  std::string s = v.get<std::string>();
  size_t b = s.find_first_not_of(" \t\n\r"), e = s.find_last_not_of(" \t\n\r");
  if (b == std::string::npos) return std::nullopt;
  s = s.substr(b, e - b + 1);
  if (!s.empty() && s[0] == '#') s.erase(0, 1);
  auto hex = [](const std::string& x) { for (char c : x) if (!std::isxdigit(static_cast<unsigned char>(c))) return false; return true; };
  if (s.size() == 3 && hex(s)) s = std::string{s[0], s[0], s[1], s[1], s[2], s[2]};
  if (s.size() != 6 || !hex(s)) return std::nullopt;
  for (auto& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return "#" + s;
}

std::string createId(const std::string& prefix) {
  static thread_local std::mt19937_64 rng{std::random_device{}() ^ static_cast<uint64_t>(std::chrono::steady_clock::now().time_since_epoch().count())};
  uint64_t a = rng(), b = rng();
  char buf[64];
  std::snprintf(buf, sizeof buf, "%08x-%04x-4%03x-%04x-%012llx", static_cast<unsigned>(a >> 32), static_cast<unsigned>((a >> 16) & 0xffff),
                static_cast<unsigned>(a & 0xfff), static_cast<unsigned>(0x8000 | (b >> 50 & 0x3fff)), static_cast<unsigned long long>(b & 0xffffffffffffull));
  return prefix + "_" + buf;
}

static std::tm toTm(std::time_t t, bool utc) {
  std::tm out{};
#if defined(_WIN32)
  utc ? gmtime_s(&out, &t) : localtime_s(&out, &t);
#else
  utc ? gmtime_r(&t, &out) : localtime_r(&t, &out);
#endif
  return out;
}

std::string nowIso() {
  auto now = std::chrono::system_clock::now();
  auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()).count() % 1000;
  std::tm tm = toTm(std::chrono::system_clock::to_time_t(now), true);
  char buf[40];
  std::snprintf(buf, sizeof buf, "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec, static_cast<int>(ms));
  return buf;
}

std::string localDate() {
  std::tm tm = toTm(std::time(nullptr), false);
  char buf[16];
  std::snprintf(buf, sizeof buf, "%04d-%02d-%02d", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday);
  return buf;
}

Json num(double v) {
  if (std::isfinite(v) && std::floor(v) == v && std::fabs(v) < 9.0e15) return Json(static_cast<int64_t>(v));
  return Json(v);
}

uint64_t fnv1a(const std::string& s, uint64_t h) {
  for (unsigned char c : s) { h ^= c; h *= 1099511628211ull; }
  return h;
}
}  // namespace cc
