// Exact integer cost pages for the standalone TritonRoute frontier experiment.
#pragma once

#include <algorithm>
#include <array>
#include <bit>
#include <cstddef>
#include <cstdint>
#include <map>
#include <type_traits>
#include <vector>

namespace drt_experiment {

template <typename State, unsigned Shift>
class ExactCostPage
{
  static_assert(Shift >= 6 && Shift <= 14);
  static constexpr unsigned size = 1u << Shift;
  static constexpr unsigned group_count = size / 4096 > 0 ? size / 4096 : 1;

 public:
  bool empty() const { return root_ == 0; }

  void clear()
  {
    auto root = root_;
    while (root) {
      const auto super = std::countr_zero(root);
      root &= root - 1;
      auto groups = group_words_[super];
      while (groups) {
        const auto group = 64 * super + std::countr_zero(groups);
        groups &= groups - 1;
        auto bins = occupied_[group];
        while (bins) {
          const auto offset = std::countr_zero(bins);
          bins &= bins - 1;
          bins_[64 * group + offset].clear();
        }
        occupied_[group] = 0;
      }
      group_words_[super] = 0;
    }
    root_ = 0;
    first_ = size;
  }

  void push(const State& state)
  {
    auto& bin = append(state);
    std::push_heap(bin.begin(), bin.end());
  }

  // Move a coarse bucket into the active page in linear time. Each exact
  // priority needs only a small heap for the original secondary keys.
  void load(const std::vector<State>& batch)
  {
    for (const auto& state : batch) {
      append(state);
    }
    auto root = root_;
    while (root) {
      const auto super = std::countr_zero(root);
      root &= root - 1;
      auto groups = group_words_[super];
      while (groups) {
        const auto group = 64 * super + std::countr_zero(groups);
        groups &= groups - 1;
        auto bins = occupied_[group];
        while (bins) {
          const auto offset = std::countr_zero(bins);
          bins &= bins - 1;
          auto& bin = bins_[64 * group + offset];
          std::make_heap(bin.begin(), bin.end());
        }
      }
    }
  }

  const State& top() const { return bins_[first_].front(); }

  void pop()
  {
    auto& bin = bins_[first_];
    std::pop_heap(bin.begin(), bin.end());
    bin.pop_back();
    if (bin.empty()) {
      const auto group = first_ >> 6;
      auto& occupied = occupied_[group];
      occupied &= ~(uint64_t{1} << (first_ & 63));
      if (occupied == 0) {
        const auto super = group >> 6;
        auto& groups = group_words_[super];
        groups &= ~(uint64_t{1} << (group & 63));
        if (groups == 0) {
          root_ &= ~(uint64_t{1} << super);
        }
      }
      if (root_) {
        const auto super = std::countr_zero(root_);
        const auto group = 64 * super + std::countr_zero(group_words_[super]);
        first_ = 64 * group + std::countr_zero(occupied_[group]);
      } else {
        first_ = size;
      }
    }
  }

 private:
  std::vector<State>& append(const State& state)
  {
    const unsigned index = state.getCost() & (size - 1);
    auto& bin = bins_[index];
    if (bin.empty()) {
      const auto group = index >> 6;
      if (occupied_[group] == 0) {
        const auto super = group >> 6;
        group_words_[super] |= uint64_t{1} << (group & 63);
        root_ |= uint64_t{1} << super;
      }
      occupied_[group] |= uint64_t{1} << (index & 63);
      first_ = std::min(first_, index);
    }
    bin.push_back(state);
    return bin;
  }

  std::array<std::vector<State>, size> bins_;
  std::array<uint64_t, size / 64> occupied_{};
  std::array<uint64_t, group_count> group_words_{};
  uint64_t root_ = 0;
  unsigned first_ = size;
};

// Reproduce OpenROAD's coarse waiting buckets. The candidate replaces the
// active coarse heap with exact bins. The heap holds any late additions with
// scores below the current page, so no monotonic-priority assumption is needed.
template <typename State, unsigned Shift, bool Exact>
class CostFrontier
{
 public:
  void clear()
  {
    range_ = 0;
    heap_.clear();
    waiting_.clear();
    if constexpr (Exact) {
      page_.clear();
    }
  }

  void push(const State& state)
  {
    const auto range = state.getCost() >> Shift;
    if (range > range_) {
      waiting_[range].push_back(state);
      return;
    }
    if constexpr (Exact) {
      if (range == range_) {
        page_.push(state);
        return;
      }
    }
    heap_.push_back(state);
    std::push_heap(heap_.begin(), heap_.end());
  }

  bool prepareTop()
  {
    if (!emptyActive()) {
      return true;
    }
    if (waiting_.empty()) {
      return false;
    }
    auto next = waiting_.begin();
    range_ = next->first;
    if constexpr (Exact) {
      page_.load(next->second);
    } else {
      heap_.swap(next->second);
      std::make_heap(heap_.begin(), heap_.end());
    }
    waiting_.erase(next);
    return true;
  }

  const State& top() const
  {
    if constexpr (Exact) {
      if (heap_.empty()) {
        return page_.top();
      }
    }
    return heap_.front();
  }

  void pop()
  {
    if constexpr (Exact) {
      if (heap_.empty()) {
        page_.pop();
        return;
      }
    }
    std::pop_heap(heap_.begin(), heap_.end());
    heap_.pop_back();
  }

 private:
  bool emptyActive() const
  {
    if constexpr (Exact) {
      return heap_.empty() && page_.empty();
    }
    return heap_.empty();
  }

  struct NoPage {};
  std::conditional_t<Exact, ExactCostPage<State, Shift>, NoPage> page_;
  uint32_t range_ = 0;
  std::vector<State> heap_;
  std::map<uint32_t, std::vector<State>> waiting_;
};

}  // namespace drt_experiment
