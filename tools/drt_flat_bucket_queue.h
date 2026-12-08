#pragma once

#include <algorithm>
#include <cstddef>
#include <map>
#include <utility>
#include <vector>

namespace drt {

// Ordered vector-backed bucket table for the small number of future
// wavefront costs observed in the selected TritonRoute worker. Each key maps
// to a FIFO vector, matching std::map<Key, std::vector<T>> semantics.
template <typename Key, typename T, std::size_t MaxRetainedBuckets = 16,
          std::size_t MaxRetainedItems = 8192>
class FlatVectorBuckets
{
 public:
  struct Bucket
  {
    Key first;
    std::vector<T> second;
  };

  using iterator = typename std::vector<Bucket>::iterator;
  using const_iterator = typename std::vector<Bucket>::const_iterator;

  FlatVectorBuckets()
  {
    active_.reserve(MaxRetainedBuckets);
    pool_.reserve(MaxRetainedBuckets);
  }

  bool empty() const { return active_.empty(); }
  iterator begin() { return active_.begin(); }
  const_iterator begin() const { return active_.begin(); }

  std::vector<T>& operator[](const Key& key)
  {
    auto position = lowerBound(key);
    if (position != active_.end() && !(key < position->first)) {
      return position->second;
    }
    std::vector<T> values;
    if (!pool_.empty()) {
      values = std::move(pool_.back());
      pool_.pop_back();
    }
    position = active_.insert(position, Bucket{key, std::move(values)});
    return position->second;
  }

  void erase(iterator position)
  {
    recycle(std::move(position->second));
    active_.erase(position);
  }

  void clear()
  {
    for (auto& bucket : active_) {
      recycle(std::move(bucket.second));
    }
    active_.clear();
  }

  std::size_t size() const { return active_.size(); }
  std::size_t pooledBuckets() const { return pool_.size(); }

 private:
  iterator lowerBound(const Key& key)
  {
    return std::lower_bound(active_.begin(), active_.end(), key,
                            [](const Bucket& bucket, const Key& value) {
                              return bucket.first < value;
                            });
  }

  void recycle(std::vector<T> values)
  {
    values.clear();
    if (values.capacity() > MaxRetainedItems) {
      std::vector<T>().swap(values);
    }
    if (pool_.size() < MaxRetainedBuckets) {
      pool_.push_back(std::move(values));
    }
  }

  std::vector<Bucket> active_;
  std::vector<std::vector<T>> pool_;
};

}  // namespace drt

namespace drt {

// A/B switch with one binary: the disabled branch uses the original ordered
// map and the enabled branch uses the contiguous ordered table.
template <typename Key, typename T, std::size_t MaxRetainedBuckets = 16,
          std::size_t MaxRetainedItems = 8192>
class TogglePendingBuckets
{
 public:
  explicit TogglePendingBuckets(bool use_flat) : use_flat_(use_flat) {}

  bool empty() const { return use_flat_ ? flat_.empty() : map_.empty(); }

  void push(const Key& key, const T& value)
  {
    if (use_flat_) {
      flat_[key].push_back(value);
    } else {
      map_[key].push_back(value);
    }
  }

  const Key& firstKey() const
  {
    return use_flat_ ? flat_.begin()->first : map_.begin()->first;
  }

  void takeFirstInto(std::vector<T>& output)
  {
    output.clear();
    if (use_flat_) {
      auto first = flat_.begin();
      output.swap(first->second);
      flat_.erase(first);
    } else {
      auto first = map_.begin();
      output.swap(first->second);
      map_.erase(first);
    }
  }

  void clear()
  {
    flat_.clear();
    map_.clear();
  }

 private:
  bool use_flat_;
  std::map<Key, std::vector<T>> map_;
  FlatVectorBuckets<Key, T, MaxRetainedBuckets, MaxRetainedItems> flat_;
};

}  // namespace drt
