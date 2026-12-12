#pragma once
#include <cstdint>
#include <optional>
#include <stdexcept>
#include <string>
#include <nlohmann/json.hpp>

namespace cc {
using Json = nlohmann::ordered_json;

struct Error : std::runtime_error {
  int status;
  Error(int s, const std::string& m) : std::runtime_error(m), status(s) {}
};

std::optional<std::string> normalizeHex(const Json& v);
std::string createId(const std::string& prefix);
std::string nowIso();
std::string localDate();
// TS-compatible number: integral values serialize as integers.
Json num(double v);
uint64_t fnv1a(const std::string& s, uint64_t seed = 1469598103934665603ull);
}  // namespace cc
