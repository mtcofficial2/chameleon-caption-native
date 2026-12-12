#include "document/history.hpp"

namespace cc {
void EditableDocument::applyRaw(const Json::json_pointer& p, const Json& v) {
  Json next = doc_;
  if (v.is_discarded()) next.at(p.parent_pointer()).erase(p.back());
  else next[p] = v;
  auto r = validateDesign(next);
  if (!r.ok) throw Error(1, "Edit rejected: " + r.error);
  doc_ = std::move(r.doc);
  ++revision_;
}

void EditableDocument::set(const std::string& pointer, const Json& value) {
  Json::json_pointer p;
  try { p = Json::json_pointer(pointer); } catch (const std::exception& e) { throw Error(1, std::string("Bad pointer: ") + e.what()); }
  if (p.empty()) throw Error(1, "Cannot replace the whole document with set()");
  for (auto& k : {"/id", "/schemaVersion", "/createdAt"}) if (pointer == k) throw Error(1, std::string(k) + " is read-only");
  Json before = doc_.contains(p) ? doc_[p] : Json(Json::value_t::discarded);
  applyRaw(p, value);
  Json after = doc_.contains(p) ? doc_[p] : Json(Json::value_t::discarded);
  if (before == after) return;
  SetCommand sc{p, before, after};
  if (groupDepth_ > 0) {
    for (auto& s : group_.sets) if (s.ptr == p) { s.after = after; return; }  // coalesce drags
    group_.sets.push_back(std::move(sc));
  } else {
    push(Command{{std::move(sc)}});
  }
}

void EditableDocument::beginGroup() { if (groupDepth_++ == 0) group_ = Command{}; }
void EditableDocument::endGroup() {
  if (groupDepth_ == 0) return;
  if (--groupDepth_ == 0 && !group_.sets.empty()) push(std::move(group_));
}

void EditableDocument::push(Command c) {
  undo_.push_back(std::move(c));
  if (undo_.size() > kMaxHistory) undo_.pop_front();
  redo_.clear();
}

bool EditableDocument::undo() {
  if (undo_.empty()) return false;
  Command c = std::move(undo_.back());
  undo_.pop_back();
  for (auto it = c.sets.rbegin(); it != c.sets.rend(); ++it) {
    if (it->ptr.empty()) { doc_ = it->before; ++revision_; }
    else applyRaw(it->ptr, it->before);
  }
  redo_.push_back(std::move(c));
  return true;
}

bool EditableDocument::redo() {
  if (redo_.empty()) return false;
  Command c = std::move(redo_.back());
  redo_.pop_back();
  for (auto& s : c.sets) {
    if (s.ptr.empty()) { doc_ = s.after; ++revision_; }
    else applyRaw(s.ptr, s.after);
  }
  undo_.push_back(std::move(c));
  return true;
}

void EditableDocument::replace(Json doc, bool undoable) {
  auto r = validateDesign(doc);
  if (!r.ok) throw Error(2, r.error);
  if (undoable) push(Command{{SetCommand{Json::json_pointer(), doc_, r.doc}}});
  doc_ = std::move(r.doc);
  ++revision_;
}
}  // namespace cc
