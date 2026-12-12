#pragma once
#include <mutex>
#include <string>
#include "common/util.hpp"
struct sqlite3;

namespace cc {
// Local-first SQLite store: designs, unified templates (all formats), preferences, media refs.
class Store {
 public:
  explicit Store(const std::string& path);
  ~Store();
  Store(const Store&) = delete;
  Store& operator=(const Store&) = delete;
  void putDesign(const Json& doc);
  std::optional<Json> getDesign(const std::string& id);
  Json listDesigns();
  void deleteDesign(const std::string& id);
  void putTemplate(const Json& tmpl);
  Json listTemplates(const std::string& kind);  // "" = all three formats
  void deleteTemplate(const std::string& id);
  void setPref(const std::string& key, const Json& v);
  std::optional<Json> getPref(const std::string& key);
  void registerAsset(const std::string& id, const std::string& contentType, const std::string& localPath);
  Json syncPending();  // never contains local-only (video) media
  void markSynced(const std::string& entity, const std::string& id);
  static bool isLocalOnly(const std::string& contentType) { return contentType.rfind("video/", 0) == 0; }
 private:
  void exec(const char* sql);
  sqlite3* db_ = nullptr;
  std::mutex m_;
};
}  // namespace cc
