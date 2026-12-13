#pragma once
#include <deque>
#include <mutex>
#include "document/document.hpp"

namespace cc {
// Command-based undo/redo. Each command stores only the JSON pointer and the
// before/after values it touched (not whole-document snapshots) to stay small.
struct SetCommand { Json::json_pointer ptr; Json before; Json after; };
struct Command { std::vector<SetCommand> sets; };

class EditableDocument {
 public:
  explicit EditableDocument(Json doc) : doc_(std::move(doc)) {}
  const Json& json() const { return doc_; }
  uint64_t revision() const { return revision_; }
  void set(const std::string& pointer, const Json& value);  // throws cc::Error
  void beginGroup();
  void endGroup();
  bool canUndo() const { return !undo_.empty(); }
  bool canRedo() const { return !redo_.empty(); }
  bool undo();
  bool redo();
  void replace(Json doc, bool undoable);  // template application etc.
  void setToday(std::string d) { today_ = std::move(d); }
  std::string today() const { return today_.empty() ? localDate() : today_; }
  static constexpr size_t kMaxHistory = 200;

 private:
  void applyRaw(const Json::json_pointer& p, const Json& v);
  void push(Command c);
  Json doc_;
  uint64_t revision_ = 1;
  std::deque<Command> undo_, redo_;
  int groupDepth_ = 0;
  Command group_;
  std::string today_;
};

// Unified templates (all three formats).
Json makeTemplate(const Json& doc, const std::string& name);
Json applyTemplate(const Json& doc, const Json& tmpl);
Json projectFromTemplate(const Json& tmpl);
Json convertKind(const Json& doc, const std::string& target);  // v2.1.9: photo <-> video <-> text card, design kept
}  // namespace cc
