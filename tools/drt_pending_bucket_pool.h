#pragma once

#include <cstddef>
#include <map>
#include <utility>
#include <vector>

namespace drt {

// Recycle std::map nodes and their mapped vector storage between repeated
// searches. The map remains ordered and each bucket keeps its insertion order.
template <typename Key, typename T, std::size_t MaxNodes = 256,
          std::size_t MaxRetainedItems = 8192>
class RecycledVectorBuckets
{
 public:
  using Map = std::map<Key, std::vector<T>>;
  using iterator = typename Map::iterator;
  using const_iterator = typename Map::const_iterator;

  explicit RecycledVectorBuckets(bool enabled) : enabled_(enabled)
  {
    if (enabled_) {
      pool_.reserve(MaxNodes);
    }
  }

  bool empty() const { return active_.empty(); }
  iterator begin() { return active_.begin(); }
  const_iterator begin() const { return active_.begin(); }

  std::vector<T>& get(const Key& key)
  {
    auto found = active_.find(key);
    if (found != active_.end()) {
      return found->second;
    }
    if (!enabled_ || pool_.empty()) {
      return active_[key];
    }
    auto node = std::move(pool_.back());
    pool_.pop_back();
    node.key() = key;
    node.mapped().clear();
    return active_.insert(std::move(node)).position->second;
  }

  void recycle(iterator position)
  {
    if (!enabled_) {
      active_.erase(position);
      return;
    }
    auto node = active_.extract(position);
    recycleNode(std::move(node));
  }

  void clear()
  {
    if (!enabled_) {
      active_.clear();
      return;
    }
    while (!active_.empty()) {
      recycle(active_.begin());
    }
  }

  std::size_t pooledNodes() const { return pool_.size(); }

 private:
  using Node = typename Map::node_type;

  void recycleNode(Node node)
  {
    node.mapped().clear();
    if (node.mapped().capacity() > MaxRetainedItems) {
      std::vector<T>().swap(node.mapped());
    }
    if (pool_.size() < MaxNodes) {
      pool_.push_back(std::move(node));
    }
  }

  bool enabled_;
  Map active_;
  std::vector<Node> pool_;
};

}  // namespace drt
