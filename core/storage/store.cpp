#include "storage/store.hpp"
#include <sqlite3.h>

namespace cc {
namespace {
struct Stmt {
  sqlite3_stmt* s = nullptr;
  Stmt(sqlite3* db, const char* sql) { if (sqlite3_prepare_v2(db, sql, -1, &s, nullptr) != SQLITE_OK) throw Error(3, sqlite3_errmsg(db)); }
  ~Stmt() { sqlite3_finalize(s); }
  Stmt& bind(int i, const std::string& v) { sqlite3_bind_text(s, i, v.c_str(), static_cast<int>(v.size()), SQLITE_TRANSIENT); return *this; }
  Stmt& bind(int i, int64_t v) { sqlite3_bind_int64(s, i, v); return *this; }
  bool step() { int r = sqlite3_step(s); if (r == SQLITE_ROW) return true; if (r == SQLITE_DONE) return false; throw Error(3, sqlite3_errmsg(sqlite3_db_handle(s))); }
  std::string text(int c) { auto p = sqlite3_column_text(s, c); return p ? reinterpret_cast<const char*>(p) : ""; }
};
}  // namespace

Store::Store(const std::string& path) {
  if (sqlite3_open_v2(path.c_str(), &db_, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nullptr) != SQLITE_OK) {
    std::string e = db_ ? sqlite3_errmsg(db_) : "open failed";
    sqlite3_close(db_);
    throw Error(3, e);
  }
  exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA cache_size=-2000;");  // ~2 MB page cache
  exec(R"SQL(
    CREATE TABLE IF NOT EXISTS designs(id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, document TEXT NOT NULL, updated_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE IF NOT EXISTS templates(id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, template TEXT NOT NULL, updated_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE IF NOT EXISTS assets(id TEXT PRIMARY KEY, content_type TEXT NOT NULL, local_path TEXT NOT NULL, local_only INTEGER NOT NULL, created_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE IF NOT EXISTS preferences(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS deletions(entity TEXT NOT NULL, id TEXT NOT NULL, deleted_at TEXT NOT NULL, PRIMARY KEY(entity, id));
    CREATE INDEX IF NOT EXISTS designs_updated ON designs(updated_at DESC);
    PRAGMA user_version=1;
  )SQL");
}
Store::~Store() { sqlite3_close(db_); }
void Store::exec(const char* sql) {
  char* err = nullptr;
  if (sqlite3_exec(db_, sql, nullptr, nullptr, &err) != SQLITE_OK) { std::string e = err ? err : "sql error"; sqlite3_free(err); throw Error(3, e); }
}

void Store::putDesign(const Json& d) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "INSERT INTO designs(id,kind,name,document,updated_at,dirty) VALUES(?,?,?,?,?,1) ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,name=excluded.name,document=excluded.document,updated_at=excluded.updated_at,dirty=1")
      .bind(1, d.at("id").get<std::string>()).bind(2, d.at("kind").get<std::string>()).bind(3, d.at("name").get<std::string>()).bind(4, d.dump()).bind(5, d.at("updatedAt").get<std::string>()).step();
}
std::optional<Json> Store::getDesign(const std::string& id) {
  std::lock_guard<std::mutex> l(m_);
  Stmt s(db_, "SELECT document FROM designs WHERE id=?");
  s.bind(1, id);
  if (!s.step()) return std::nullopt;
  return Json::parse(s.text(0));
}
Json Store::listDesigns() {
  std::lock_guard<std::mutex> l(m_);
  Stmt s(db_, "SELECT id,name,kind,updated_at FROM designs ORDER BY updated_at DESC");
  Json out = Json::array();
  while (s.step()) out.push_back({{"id", s.text(0)}, {"name", s.text(1)}, {"kind", s.text(2)}, {"updatedAt", s.text(3)}});
  return out;
}
void Store::deleteDesign(const std::string& id) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "DELETE FROM designs WHERE id=?").bind(1, id).step();
  Stmt(db_, "INSERT OR REPLACE INTO deletions(entity,id,deleted_at) VALUES('projects',?,?)").bind(1, id).bind(2, nowIso()).step();
}
void Store::putTemplate(const Json& t) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "INSERT INTO templates(id,kind,name,template,updated_at,dirty) VALUES(?,?,?,?,?,1) ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,name=excluded.name,template=excluded.template,updated_at=excluded.updated_at,dirty=1")
      .bind(1, t.at("id").get<std::string>()).bind(2, t.at("kind").get<std::string>()).bind(3, t.at("name").get<std::string>()).bind(4, t.dump()).bind(5, t.at("updatedAt").get<std::string>()).step();
}
Json Store::listTemplates(const std::string& kind) {
  std::lock_guard<std::mutex> l(m_);
  Stmt s(db_, kind.empty() ? "SELECT template FROM templates ORDER BY kind, name" : "SELECT template FROM templates WHERE kind=? ORDER BY name");
  if (!kind.empty()) s.bind(1, kind);
  Json out = Json::array();
  while (s.step()) out.push_back(Json::parse(s.text(0)));
  return out;
}
void Store::deleteTemplate(const std::string& id) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "DELETE FROM templates WHERE id=?").bind(1, id).step();
  Stmt(db_, "INSERT OR REPLACE INTO deletions(entity,id,deleted_at) VALUES('templates',?,?)").bind(1, id).bind(2, nowIso()).step();
}
void Store::setPref(const std::string& k, const Json& v) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "INSERT OR REPLACE INTO preferences(key,value,updated_at) VALUES(?,?,?)").bind(1, k).bind(2, v.dump()).bind(3, nowIso()).step();
}
std::optional<Json> Store::getPref(const std::string& k) {
  std::lock_guard<std::mutex> l(m_);
  Stmt s(db_, "SELECT value FROM preferences WHERE key=?");
  s.bind(1, k);
  if (!s.step()) return std::nullopt;
  return Json::parse(s.text(0));
}
void Store::registerAsset(const std::string& id, const std::string& ct, const std::string& path) {
  std::lock_guard<std::mutex> l(m_);
  Stmt(db_, "INSERT OR REPLACE INTO assets(id,content_type,local_path,local_only,created_at,dirty) VALUES(?,?,?,?,?,?)")
      .bind(1, id).bind(2, ct).bind(3, path).bind(4, int64_t(isLocalOnly(ct))).bind(5, nowIso()).bind(6, int64_t(!isLocalOnly(ct))).step();
}
Json Store::syncPending() {
  std::lock_guard<std::mutex> l(m_);
  Json out;
  Json d = Json::array(), t = Json::array(), a = Json::array(), del = Json::array();
  { Stmt s(db_, "SELECT id FROM designs WHERE dirty=1"); while (s.step()) d.push_back(s.text(0)); }
  { Stmt s(db_, "SELECT id FROM templates WHERE dirty=1"); while (s.step()) t.push_back(s.text(0)); }
  { Stmt s(db_, "SELECT id,content_type FROM assets WHERE dirty=1 AND local_only=0"); while (s.step()) a.push_back({{"id", s.text(0)}, {"contentType", s.text(1)}}); }
  { Stmt s(db_, "SELECT entity,id FROM deletions"); while (s.step()) del.push_back({{"entity", s.text(0)}, {"id", s.text(1)}}); }
  out["projects"] = d; out["templates"] = t; out["assets"] = a; out["deletions"] = del;
  return out;
}
void Store::markSynced(const std::string& entity, const std::string& id) {
  std::lock_guard<std::mutex> l(m_);
  const char* sql = entity == "projects" ? "UPDATE designs SET dirty=0 WHERE id=?" : entity == "templates" ? "UPDATE templates SET dirty=0 WHERE id=?"
                  : entity == "assets" ? "UPDATE assets SET dirty=0 WHERE id=?" : "DELETE FROM deletions WHERE id=?";
  Stmt(db_, sql).bind(1, id).step();
}
}  // namespace cc
