#pragma once
#include <list>
#include <mutex>
#include <unordered_map>
#include <vector>
#include <cstdint>

namespace cc {
// Byte-budgeted LRU for filmstrip thumbnails: never grows beyond budgetBytes.
template <class K>
class ByteLru {
 public:
  explicit ByteLru(size_t budgetBytes) : budget_(budgetBytes) {}
  bool get(const K& k, std::vector<uint8_t>& out) {
    std::lock_guard<std::mutex> l(m_);
    auto it = map_.find(k);
    if (it == map_.end()) return false;
    list_.splice(list_.begin(), list_, it->second);
    out = it->second->second;
    return true;
  }
  void put(const K& k, std::vector<uint8_t> v) {
    std::lock_guard<std::mutex> l(m_);
    if (v.size() > budget_) return;
    if (auto it = map_.find(k); it != map_.end()) { used_ -= it->second->second.size(); list_.erase(it->second); map_.erase(it); }
    used_ += v.size();
    list_.emplace_front(k, std::move(v));
    map_[k] = list_.begin();
    while (used_ > budget_) { used_ -= list_.back().second.size(); map_.erase(list_.back().first); list_.pop_back(); }
  }
  size_t usedBytes() const { std::lock_guard<std::mutex> l(m_); return used_; }
  size_t size() const { std::lock_guard<std::mutex> l(m_); return map_.size(); }
 private:
  size_t budget_, used_ = 0;
  std::list<std::pair<K, std::vector<uint8_t>>> list_;
  std::unordered_map<K, typename std::list<std::pair<K, std::vector<uint8_t>>>::iterator> map_;
  mutable std::mutex m_;
};
}  // namespace cc
