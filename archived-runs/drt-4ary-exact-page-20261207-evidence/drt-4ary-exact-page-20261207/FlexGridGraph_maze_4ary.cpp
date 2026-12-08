// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2019-2025, The OpenROAD Authors

#include <algorithm>
#include <bit>
#include <bitset>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <iterator>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <type_traits>
#include <vector>
#include <utility>

#include "db/drObj/drPin.h"
#include "db/tech/frLayer.h"
#include "dr/FlexDR.h"
#include "dr/FlexGridGraph.h"
#include "dr/FlexMazeTypes.h"
#include "dr/FlexWavefront.h"
#include "dr/WatermarkCost.h"
#include "drt-global.h"
#include "frBaseTypes.h"
#include "odb/dbTypes.h"
#include "odb/geom.h"

using odb::dbTechLayerDir;

namespace drt {
const int debugMazeIter = std::numeric_limits<int>::max();

namespace {
struct TargetDistances
{
  frCoord x, y, z;
};

frCoord distanceToTargetAxis(frCoord coordinate, frCoord lower, frCoord upper)
{
  return std::max({lower - coordinate, coordinate - upper, 0});
}

frCoord targetGeometricEstimate(TargetDistances distance, frDirEnum dir)
{
  int bends = 0;
  if (dir != frDirEnum::UNKNOWN) {
    bends = (distance.x != 0) + (distance.y != 0) + (distance.z != 0);
    if (dir == frDirEnum::E || dir == frDirEnum::W) {
      bends -= distance.x != 0;
    } else if (dir == frDirEnum::N || dir == frDirEnum::S) {
      bends -= distance.y != 0;
    } else if (dir == frDirEnum::U || dir == frDirEnum::D) {
      bends -= distance.z != 0;
    }
  }
  return distance.x + distance.y + distance.z + bends;
}

unsigned targetSetHeuristicMode()
{
  static const unsigned mode = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_SET_HEURISTIC");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return mode;
}

bool useTargetSetHeuristic()
{
  return targetSetHeuristicMode() != 0;
}

unsigned targetGeometryMode()
{
  static const unsigned enabled = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_GEOMETRY");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return enabled;
}

bool useGoalDistanceTieBreak()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_GOAL_TIEBREAK");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

bool verifyTargetGeometry()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_VERIFY_TARGET_GEOMETRY");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

struct TargetGeometry
{
  TargetDistances lower{}, upper{};
  frTechObject* tech = nullptr;
  frMIdx rule_layer = -1;
  bool along_x = false;
  bool lower_unavailable = false;
  bool upper_unavailable = false;
  bool verify = false;
  unsigned checks = 0;
  // These entries cannot outlive one attempt. A pin change may change both
  // the gap and the layer used by the predicate.
  std::vector<int8_t> forbidden;
  std::vector<TargetDistances> points;
  struct TreeNode
  {
    TargetDistances lower{}, upper{};
    unsigned begin = 0, end = 0;
    int left = -1, right = -1;
  };
  std::vector<TreeNode> tree;

  void buildTargetTree()
  {
    tree.clear();
    std::sort(points.begin(), points.end(), [](const auto& a, const auto& b) {
      if (a.x != b.x) return a.x < b.x;
      if (a.y != b.y) return a.y < b.y;
      return a.z < b.z;
    });
    if (points.empty()) return;
    auto build = [&](auto&& self, unsigned begin, unsigned end) -> int {
      TreeNode node;
      node.begin = begin;
      node.end = end;
      node.lower = {std::numeric_limits<frCoord>::max(),
                    std::numeric_limits<frCoord>::max(),
                    std::numeric_limits<frCoord>::max()};
      node.upper = {std::numeric_limits<frCoord>::lowest(),
                    std::numeric_limits<frCoord>::lowest(),
                    std::numeric_limits<frCoord>::lowest()};
      for (unsigned i = begin; i < end; ++i) {
        const auto& p = points[i];
        node.lower = {std::min(node.lower.x, p.x),
                      std::min(node.lower.y, p.y),
                      std::min(node.lower.z, p.z)};
        node.upper = {std::max(node.upper.x, p.x),
                      std::max(node.upper.y, p.y),
                      std::max(node.upper.z, p.z)};
      }
      const int index = static_cast<int>(tree.size());
      tree.push_back(node);
      if (end - begin <= 4) return index;
      const unsigned middle = begin + (end - begin) / 2;
      const int left = self(self, begin, middle);
      const int right = self(self, middle, end);
      tree[index].left = left;
      tree[index].right = right;
      return index;
    };
    build(build, 0, points.size());
  }

  frCoord targetSetEstimate(frCoord x, frCoord y, frCoord z, frDirEnum dir) const
  {
    if (tree.empty()) return std::numeric_limits<frCoord>::max();
    frCoord best = std::numeric_limits<frCoord>::max();
    const auto bound = [&](const TreeNode& node) {
      return targetGeometricEstimate(
          {distanceToTargetAxis(x, node.lower.x, node.upper.x),
           distanceToTargetAxis(y, node.lower.y, node.upper.y),
           distanceToTargetAxis(z, node.lower.z, node.upper.z)}, dir);
    };
    auto query = [&](auto&& self, int index) -> void {
      const auto& node = tree[index];
      if (bound(node) >= best) return;
      if (node.left < 0) {
        for (unsigned i = node.begin; i < node.end; ++i) {
          const auto& p = points[i];
          best = std::min(best, targetGeometricEstimate(
              {std::abs(x - p.x), std::abs(y - p.y), std::abs(z - p.z)}, dir));
        }
        return;
      }
      const auto left_bound = bound(tree[node.left]);
      const auto right_bound = bound(tree[node.right]);
      if (left_bound <= right_bound) {
        self(self, node.left);
        self(self, node.right);
      } else {
        self(self, node.right);
        self(self, node.left);
      }
    };
    query(query, 0);
    return best;
  }


  bool isForbidden(frMIdx x, frMIdx y, frMIdx z,
                   frCoord physical_x, frCoord physical_y)
  {
    if (z != rule_layer) {
      return false;
    }
    const auto index = along_x ? x : y;
    auto* entry = forbidden.empty() ? nullptr : &forbidden[index];
    if (entry && *entry >= 0) {
      return *entry != 0;
    }
    const auto gap = along_x ? std::abs(physical_x - lower.x)
                             : std::abs(physical_y - lower.y);
    const bool blocked = gap
        && (lower_unavailable || tech->isVia2ViaForbiddenLen(
                rule_layer - 1, false, false, along_x, gap))
        && (upper_unavailable || tech->isVia2ViaForbiddenLen(
                rule_layer + 1, true, true, along_x, gap));
    if (entry) {
      *entry = blocked;
    }
    return blocked;
  }
};

thread_local TargetGeometry* active_target_geometry = nullptr;

class ScopedTargetGeometry
{
 public:
  explicit ScopedTargetGeometry(TargetGeometry* geometry)
      : previous_(active_target_geometry)
  {
    active_target_geometry = geometry;
  }

  ~ScopedTargetGeometry()
  {
    if (active_target_geometry && active_target_geometry->verify) {
      std::fprintf(stderr, "HW2_DRT_TARGET_GEOMETRY checked=%u\n",
                   active_target_geometry->checks);
    }
    active_target_geometry = previous_;
  }

 private:
  TargetGeometry* previous_;
};

bool useGuideCorridorFirst()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_GUIDE_CORRIDOR_FIRST");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

thread_local bool active_guide_corridor = false;

class ScopedGuideCorridor
{
 public:
  explicit ScopedGuideCorridor(bool active) : previous_(active_guide_corridor)
  {
    active_guide_corridor = active;
  }
  ~ScopedGuideCorridor() { active_guide_corridor = previous_; }

 private:
  bool previous_;
};

unsigned heuristicWeightNumerator()
{
  static const unsigned numerator = [] {
    const char* value = std::getenv("HW2_DRT_HEURISTIC_NUMERATOR");
    if (value && value[0] >= '3' && value[0] <= '8' && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 2u;
  }();
  return numerator;
}

unsigned frontierSlackQuarters()
{
  static const unsigned slack = [] {
    const char* value = std::getenv("HW2_DRT_FRONTIER_SLACK");
    if (value && value[0] >= '1' && value[0] <= '4' && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return slack;
}

bool traceMazeSearch()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_TRACE_PATHS");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

void emitMazePath(const std::vector<FlexMazeIdx>& path, bool found,
                  unsigned long long expanded)
{
  uint64_t digest = 14695981039346656037ULL;
  for (const auto& point : path) {
    for (int coordinate : {point.x(), point.y(), point.z()}) {
      digest = (digest ^ static_cast<uint32_t>(coordinate)) * 1099511628211ULL;
    }
  }
  std::fprintf(stderr, "HW2_MAZE_TRACE found=%d expanded=%llu points=%zu path=%016llx\n",
               found, expanded, path.size(), static_cast<unsigned long long>(digest));
}
}  // namespace


namespace {
unsigned memoSlotBits()
{
  static const unsigned bits = [] {
    const char* mode = std::getenv("HW2_DRT_WAVEFRONT_MEMO");
    if (mode && mode[0] != '\0' && mode[1] == '\0') {
      if (mode[0] >= '1' && mode[0] <= '3') {
        return 12u + 2u * static_cast<unsigned>(mode[0] - '1');
      }
      if (mode[0] == '4' || mode[0] == '5') {
        return mode[0] == '4' ? 8u : 10u;
      }
    }
    return 0u;
  }();
  return bits;
}

bool useCompactWavefront()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_COMPACT_WAVEFRONT");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return DIRBITSIZE == 3 && WAVEFRONTBUFFERSIZE == 2 && enabled;
}

// Debug ids and automatic taper pointers are never live on the compact path.
// Preserve all remaining data and the exact legacy tie-breaking order.
class CompactWavefrontState
{
 public:
  explicit CompactWavefrontState(const FlexWavefrontGrid& state)
      : priority_((uint64_t{~state.getCost()} << 32)
                  | (static_cast<uint32_t>(state.getDistance()) ^ 0x7fffffffU)),
        coords_(uint64_t{static_cast<unsigned>(state.x())} << 32
                | uint64_t{static_cast<unsigned>(state.y())} << 16
                | uint64_t{static_cast<unsigned>(state.z())} << 8
                | (static_cast<unsigned>(state.isPrevViaUp()) << 6)
                | state.getBackTraceBuffer().to_ullong()),
        path_cost_(state.getPathCost()),
        turn_(state.getTLength())
  {
    state.getVLength(via_x_, via_y_);
  }

  bool operator==(const CompactWavefrontState&) const = default;

  bool operator<(const CompactWavefrontState& other) const
  {
    if (priority_ != other.priority_) {
      return priority_ < other.priority_;
    }
    if (z() != other.z()) {
      return z() < other.z();
    }
    if (path_cost_ != other.path_cost_) {
      return path_cost_ < other.path_cost_;
    }
    if ((coords_ >> 16) != (other.coords_ >> 16)) {
      return (coords_ >> 16) > (other.coords_ >> 16);
    }
    if ((coords_ & 7) != (other.coords_ & 7)) {
      return (coords_ & 7) > (other.coords_ & 7);
    }
    if ((coords_ & 64) != (other.coords_ & 64)) {
      return (coords_ & 64) > (other.coords_ & 64);
    }
    if (turn_ != other.turn_) {
      return turn_ > other.turn_;
    }
    if (via_x_ != other.via_x_) {
      return via_x_ > other.via_x_;
    }
    if (via_y_ != other.via_y_) {
      return via_y_ > other.via_y_;
    }
    return (coords_ & 63) > (other.coords_ & 63);
  }

  frCost getCost() const { return ~static_cast<uint32_t>(priority_ >> 32); }
  frMIdx x() const { return static_cast<frMIdx>(coords_ >> 32); }
  frMIdx y() const { return (coords_ >> 16) & 0xffffU; }
  frMIdx z() const { return (coords_ >> 8) & 0xffU; }

  FlexWavefrontGrid unpack() const
  {
    const auto distance = std::bit_cast<int32_t>(static_cast<uint32_t>(priority_)
                                                 ^ 0x7fffffffU);
    return FlexWavefrontGrid(x(), y(), z(), via_x_, via_y_, (coords_ & 64) != 0,
                             turn_, distance, path_cost_, getCost(),
                             std::bitset<WAVEFRONTBITSIZE>(coords_ & 63));
  }

 private:
  uint64_t priority_;
  uint64_t coords_;
  frCost path_cost_;
  frCoord turn_, via_x_, via_y_;
};
static_assert(sizeof(CompactWavefrontState) == 32);

bool useCompactMemo()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_COMPACT_MEMO");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return DIRBITSIZE == 3 && WAVEFRONTBUFFERSIZE == 2 && enabled;
}

template <typename State>
class WavefrontMemo
{
 public:
  explicit WavefrontMemo(unsigned bits) : slots_(1u << bits), shift_(64 - bits) {}

  void beginSearch(bool trace)
  {
    if (++generation_ == 0) {
      for (auto& slot : slots_) {
        slot.generation = 0;
      }
      ++generation_;
    }
    trace_ = trace;
    hits_ = 0;
  }

  bool alreadyQueued(const FlexWavefrontGrid& state)
  {
    auto key = uint64_t{static_cast<uint32_t>(state.x())} * 0xd1342543de82ef95ULL
               + uint64_t{static_cast<uint32_t>(state.y())} * 0xc6bc279692b5cc83ULL
               + uint64_t{static_cast<uint32_t>(state.z())} * 0x9e3779b97f4a7c15ULL
               + uint64_t{state.getCost()} * 0x94d049bb133111ebULL;
    key ^= state.getBackTraceBuffer().to_ullong();
    key = (key ^ (key >> 31)) * 0xbf58476d1ce4e5b9ULL;
    auto& slot = slots_[key >> shift_];
    const State key_state(state);
    const bool equal = slot.generation == generation_ && [&] {
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        return *slot.state == key_state;
      } else {
        return !(*slot.state < state) && !(state < *slot.state);
      }
    }();
    if (equal) {
      if (trace_) {
        ++hits_;
      }
      return true;
    }
    slot.state = key_state;
    slot.generation = generation_;
    return false;
  }

  unsigned long long hits() const { return hits_; }

 private:
  struct Slot
  {
    std::optional<State> state;
    uint32_t generation = 0;
  };
  std::vector<Slot> slots_;
  unsigned shift_;
  uint32_t generation_ = 0;
  unsigned long long hits_ = 0;
  bool trace_ = false;
};

thread_local WavefrontMemo<FlexWavefrontGrid>* active_wavefront_memo = nullptr;
thread_local WavefrontMemo<CompactWavefrontState>* active_compact_memo = nullptr;

class ScopedWavefrontMemo
{
 public:
  explicit ScopedWavefrontMemo(bool eligible, bool trace, bool compact)
      : previous_(active_wavefront_memo), previous_compact_(active_compact_memo), trace_(trace)
  {
    active_wavefront_memo = nullptr;
    active_compact_memo = nullptr;
    const unsigned bits = memoSlotBits();
    if (eligible && bits) {
      if (compact) {
        thread_local WavefrontMemo<CompactWavefrontState> storage(bits);
        storage.beginSearch(trace);
        active_compact_memo = &storage;
      } else {
        thread_local WavefrontMemo<FlexWavefrontGrid> storage(bits);
        storage.beginSearch(trace);
        active_wavefront_memo = &storage;
      }
    }
  }

  ~ScopedWavefrontMemo()
  {
    if (trace_ && active_wavefront_memo) {
      std::fprintf(stderr, "HW2_DRT_WAVEFRONT_MEMO hits=%llu\n",
                   active_wavefront_memo->hits());
    }
    if (trace_ && active_compact_memo) {
      std::fprintf(stderr, "HW2_DRT_WAVEFRONT_MEMO hits=%llu\n", active_compact_memo->hits());
      std::fprintf(stderr, "HW2_DRT_COMPACT_MEMO entry_bytes=%zu\n", sizeof(CompactWavefrontState));
    }
    active_wavefront_memo = previous_;
    active_compact_memo = previous_compact_;
  }

 private:
  WavefrontMemo<FlexWavefrontGrid>* previous_;
  WavefrontMemo<CompactWavefrontState>* previous_compact_;
  bool trace_;
};

bool unseenWavefront(const FlexWavefrontGrid& state)
{
  if (active_compact_memo) {
    return !active_compact_memo->alreadyQueued(state);
  }
  return !active_wavefront_memo || !active_wavefront_memo->alreadyQueued(state);
}
}  // namespace


namespace {
unsigned wavefrontBucketShift()
{
  static const unsigned value = [] {
    const char* mode = std::getenv("HW2_DRT_BUCKET_QUEUE");
    if (mode && mode[0] >= '1' && mode[0] <= '3' && mode[1] == '\0') {
      return 10u + 2u * static_cast<unsigned>(mode[0] - '1');
    }
    return 0u;
  }();
  return value;
}


bool useDirectFrontier()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_DIRECT_FRONTIER");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

bool useExactCostPage()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_EXACT_COST_PAGE");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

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
    pushHeap4(bin);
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
          makeHeap4(bin);
        }
      }
    }
  }

  const State& top() const { return bins_[first_].front(); }

  void pop()
  {
    auto& bin = bins_[first_];
    popHeap4(bin);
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
  static void siftDown4(std::vector<State>& heap, std::size_t hole,
                        std::size_t count)
  {
    while (true) {
      const auto first = 4 * hole + 1;
      if (first >= count) {
        return;
      }
      auto best = first;
      const auto end = std::min(count, first + 4);
      for (auto child = first + 1; child < end; ++child) {
        if (heap[best] < heap[child]) {
          best = child;
        }
      }
      if (!(heap[hole] < heap[best])) {
        return;
      }
      std::swap(heap[hole], heap[best]);
      hole = best;
    }
  }

  static void pushHeap4(std::vector<State>& heap)
  {
    State value = std::move(heap.back());
    auto child = heap.size() - 1;
    while (child > 0) {
      const auto parent = (child - 1) / 4;
      if (!(heap[parent] < value)) {
        break;
      }
      heap[child] = std::move(heap[parent]);
      child = parent;
    }
    heap[child] = std::move(value);
  }

  static void popHeap4(std::vector<State>& heap)
  {
    if (heap.size() < 2) {
      return;
    }
    State result = std::move(heap.front());
    State value = std::move(heap.back());
    const auto count = heap.size() - 1;
    siftDown4(heap, 0, count);
    auto hole = std::size_t{0};
    while (true) {
      const auto first = 4 * hole + 1;
      if (first >= count) {
        break;
      }
      auto best = first;
      const auto end = std::min(count, first + 4);
      for (auto child = first + 1; child < end; ++child) {
        if (heap[best] < heap[child]) {
          best = child;
        }
      }
      if (!(value < heap[best])) {
        break;
      }
      heap[hole] = std::move(heap[best]);
      hole = best;
    }
    heap[hole] = std::move(value);
    heap.back() = std::move(result);
  }

  static void makeHeap4(std::vector<State>& heap)
  {
    if (heap.size() < 2) {
      return;
    }
    for (auto start = (heap.size() - 2) / 4 + 1; start > 0; --start) {
      siftDown4(heap, start - 1, heap.size());
    }
  }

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

template <typename State>
class BufferedWavefront
{
 public:
  explicit BufferedWavefront(unsigned shift)
      : shift_(shift), direct_frontier_(useDirectFrontier())
  {
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (shift_ == 12 && useExactCostPage()) {
        exact_page_ = std::make_unique<ExactCostPage<State, 12>>();
      }
    }
  }

  void reset(bool trace)
  {
    active_bucket_ = 0;
    if (exact_page_) {
      exact_page_->clear();
    }
    heap_.clear();
    pending_.clear();
    trace_ = trace;
    batches_ = 0;
    buffered_ = 0;
    stale_ = 0;
    direct_count_ = 0;
    direct_.reset();
    direct_is_top_ = false;
  }

  void push(const FlexWavefrontGrid& state)
  {
    if (!direct_frontier_) {
      pushBuffered(State(state));
      return;
    }
    State next(state);
    if (!direct_) {
      direct_ = std::move(next);
    } else if (*direct_ < next) {
      pushBuffered(*direct_);
      *direct_ = std::move(next);
    } else {
      pushBuffered(next);
    }
  }

 private:
  void pushBuffered(const State& state)
  {
    const auto bucket = state.getCost() >> shift_;
    if (bucket > active_bucket_) {
      pending_[bucket].emplace_back(state);
      if (trace_) {
        ++buffered_;
      }
    } else if (exact_page_ && bucket == active_bucket_) {
      exact_page_->push(state);
    } else {
      // A late state below the active page outranks all of its bins.
      heap_.emplace_back(state);
      std::push_heap(heap_.begin(), heap_.end());
    }
  }

  bool emptyActive() const
  {
    return heap_.empty() && (!exact_page_ || exact_page_->empty());
  }

  const State& activeTop() const
  {
    return heap_.empty() ? exact_page_->top() : heap_.front();
  }

 public:
  template <typename IsClosed>
  bool prepareTop(IsClosed is_closed)
  {
    static const bool filter_closed = [] {
      const char* value = std::getenv("HW2_DRT_BUCKET_STALE");
      return value && value[0] == '1' && value[1] == '\0';
    }();
    if (direct_ && is_closed(*direct_)) {
      direct_.reset();
    }
    while (emptyActive() && !pending_.empty()) {
      auto batch = pending_.begin();
      // Each buffered bucket has strictly greater cost than all lower buckets.
      if (direct_ && (direct_->getCost() >> shift_) < batch->first) {
        break;
      }
      active_bucket_ = batch->first;
      heap_.swap(batch->second);
      pending_.erase(batch);
      if (filter_closed) {
        // A committed predecessor is never made unknown within an attempt.
        // Search would discard these states after the pop anyway.
        const auto removed = std::erase_if(heap_, is_closed);
        if (trace_) {
          stale_ += removed;
        }
      }
      if (exact_page_) {
        exact_page_->load(heap_);
        heap_.clear();
      } else {
        std::make_heap(heap_.begin(), heap_.end());
      }
      if (trace_) {
        ++batches_;
      }
    }
    // The same comparison decides between the active heap and the surviving
    // child. Fully tied states expand identically on this eligible queue.
    direct_is_top_ = direct_ && (emptyActive() || !(*direct_ < activeTop()));
    if (!direct_is_top_ && direct_) {
      pushBuffered(*direct_);
      direct_.reset();
    }
    return direct_is_top_ || !emptyActive();
  }

  const State& top() const { return direct_is_top_ ? *direct_ : activeTop(); }

  void pop()
  {
    if (direct_is_top_) {
      direct_.reset();
      direct_is_top_ = false;
      if (trace_) {
        ++direct_count_;
      }
      return;
    }
    if (heap_.empty()) {
      exact_page_->pop();
    } else {
      std::pop_heap(heap_.begin(), heap_.end());
      heap_.pop_back();
    }
  }

  void finish()
  {
    if (trace_) {
      std::fprintf(stderr, "HW2_DRT_BUCKET_QUEUE buffered=%llu batches=%llu\n",
                   buffered_, batches_);
      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\n", stale_);
      if (exact_page_) {
        std::fputs("HW2_DRT_EXACT_COST_PAGE width=4096\n", stderr);
      }
      if (direct_frontier_) {
        std::fprintf(stderr, "HW2_DRT_DIRECT_FRONTIER popped=%llu\n", direct_count_);
      }
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        std::fprintf(stderr, "HW2_DRT_COMPACT_WAVEFRONT entry_bytes=%zu\n", sizeof(State));
      }
    }
    direct_.reset();
    pending_.clear();
    heap_.clear();
  }

 private:
  const unsigned shift_;
  const bool direct_frontier_;
  std::optional<State> direct_;
  bool direct_is_top_ = false;
  unsigned long long direct_count_ = 0;
  frCost active_bucket_ = 0;
  std::unique_ptr<ExactCostPage<State, 12>> exact_page_;
  std::vector<State> heap_;
  std::map<frCost, std::vector<State>> pending_;
  unsigned long long batches_ = 0;
  unsigned long long buffered_ = 0;
  unsigned long long stale_ = 0;
  bool trace_ = false;
};

thread_local BufferedWavefront<FlexWavefrontGrid>* active_buffered_wavefront = nullptr;
thread_local BufferedWavefront<CompactWavefrontState>* active_compact_wavefront = nullptr;

class ScopedBufferedWavefront
{
 public:
  explicit ScopedBufferedWavefront(bool eligible, bool trace, bool compact)
      : previous_(active_buffered_wavefront), previous_compact_(active_compact_wavefront)
  {
    active_buffered_wavefront = nullptr;
    active_compact_wavefront = nullptr;
    const unsigned shift = wavefrontBucketShift();
    if (eligible && shift) {
      if (compact) {
        thread_local BufferedWavefront<CompactWavefrontState> storage(shift);
        storage.reset(trace);
        active_compact_wavefront = &storage;
      } else {
        thread_local BufferedWavefront<FlexWavefrontGrid> storage(shift);
        storage.reset(trace);
        active_buffered_wavefront = &storage;
      }
    }
  }

  ~ScopedBufferedWavefront()
  {
    if (active_buffered_wavefront) {
      active_buffered_wavefront->finish();
    }
    active_buffered_wavefront = previous_;
    if (active_compact_wavefront) {
      active_compact_wavefront->finish();
    }
    active_compact_wavefront = previous_compact_;
  }

 private:
  BufferedWavefront<FlexWavefrontGrid>* previous_;
  BufferedWavefront<CompactWavefrontState>* previous_compact_;
};

void queueWavefrontState(FlexWavefront& original, const FlexWavefrontGrid& state)
{
  if (active_compact_wavefront) {
    active_compact_wavefront->push(state);
  } else if (active_buffered_wavefront) {
    active_buffered_wavefront->push(state);
  } else {
    original.push(state);
  }
}
}  // namespace


namespace {
struct RuleMemoKey
{
  int layer;
  frCoord length;
  unsigned char kind;
  unsigned char flags;
  bool operator==(const RuleMemoKey&) const = default;
};

struct RuleMemoEntry
{
  RuleMemoKey key{};
  uint32_t generation = 0;
  bool value = false;
};

class RuleMemo
{
 public:
  void begin(bool trace)
  {
    trace_ = trace;
    requests_ = 0;
    hits_ = 0;
    if (++generation_ == 0) {
      for (auto& entry : entries_) {
        entry.generation = 0;
      }
      ++generation_;
    }
  }

  template <class Fn>
  bool query(const RuleMemoKey& key, Fn&& compute)
  {
    ++requests_;
    const auto raw = (static_cast<uint64_t>(static_cast<uint32_t>(key.layer))
                      * 0x9e3779b97f4a7c15ULL)
                     ^ (static_cast<uint64_t>(static_cast<uint32_t>(key.length))
                        * 0xd1342543de82ef95ULL)
                     ^ (static_cast<uint64_t>(key.kind) << 8) ^ key.flags;
    auto& entry = entries_[raw & (entries_.size() - 1)];
    if (entry.generation == generation_ && entry.key == key) {
      ++hits_;
      return entry.value;
    }
    const bool value = compute();
    entry = RuleMemoEntry{key, generation_, value};
    return value;
  }

  void report() const
  {
    if (trace_) {
      std::fprintf(stderr, "HW2_DRT_RULE_MEMO requests=%llu hits=%llu\\n",
                   requests_, hits_);
    }
  }

 private:
  std::vector<RuleMemoEntry> entries_ = std::vector<RuleMemoEntry>(1u << 12);
  uint32_t generation_ = 0;
  unsigned long long requests_ = 0;
  unsigned long long hits_ = 0;
  bool trace_ = false;
};

thread_local RuleMemo* active_rule_memo = nullptr;

class ScopedRuleMemo
{
 public:
  explicit ScopedRuleMemo(bool trace)
      : previous_(active_rule_memo)
  {
    static const bool enabled = [] {
      const char* value = std::getenv("HW2_DRT_RULE_MEMO");
      return value && value[0] == '1' && value[1] == '\0';
    }();
    active_rule_memo = nullptr;
    if (enabled) {
      thread_local RuleMemo storage;
      storage.begin(trace);
      active_rule_memo = &storage;
    }
  }
  ~ScopedRuleMemo()
  {
    if (active_rule_memo) {
      active_rule_memo->report();
    }
    active_rule_memo = previous_;
  }

 private:
  RuleMemo* previous_;
};

template <class Fn>
bool queryRuleMemo(unsigned char kind,
                   int layer,
                   frCoord length,
                   unsigned char flags,
                   Fn&& compute)
{
  if (!active_rule_memo) {
    return compute();
  }
  return active_rule_memo->query(
      RuleMemoKey{layer, length, kind, flags}, std::forward<Fn>(compute));
}

struct Degree2Profile
{
  unsigned long long popped = 0;
  unsigned long long degree2 = 0;
  unsigned long long straight_degree2 = 0;
};

thread_local Degree2Profile* active_degree2_profile = nullptr;

class ScopedDegree2Profile
{
 public:
  explicit ScopedDegree2Profile(bool trace) : previous_(active_degree2_profile)
  {
    static const bool enabled = [] {
      const char* value = std::getenv("HW2_DRT_PROFILE_DEGREE2");
      return value && value[0] == '1' && value[1] == '\0';
    }();
    active_degree2_profile = nullptr;
    if (enabled) {
      stats_ = Degree2Profile{};
      active_degree2_profile = &stats_;
      trace_ = trace;
    }
  }
  ~ScopedDegree2Profile()
  {
    if (active_degree2_profile && trace_) {
      std::fprintf(stderr,
                   "HW2_DRT_DEGREE2 popped=%llu degree2=%llu straight=%llu\\n",
                   stats_.popped, stats_.degree2, stats_.straight_degree2);
    }
    active_degree2_profile = previous_;
  }

 private:
  Degree2Profile stats_{};
  Degree2Profile* previous_;
  bool trace_ = false;
};

struct EdgeMemoEntry
{
  uint64_t key = 0;
  uint32_t generation = 0;
  frCost estimate = 0;
  frCost base_cost = 0;
  bool ready = false;
};

class EdgeMemo
{
 public:
  explicit EdgeMemo(unsigned bits) : entries_(1u << bits), shift_(64 - bits) {}

  void begin(bool trace)
  {
    trace_ = trace;
    hits_ = 0;
    requests_ = 0;
    if (++generation_ == 0) {
      for (auto& entry : entries_) {
        entry.generation = 0;
      }
      ++generation_;
    }
  }

  EdgeMemoEntry& lookup(frMIdx node, frDirEnum dir)
  {
    const auto key = (uint64_t{static_cast<uint32_t>(node)} << DIRBITSIZE)
                     | static_cast<unsigned>(dir);
    const auto index = ((key ^ (key >> 11)) * 0x9e3779b97f4a7c15ULL) >> shift_;
    auto& entry = entries_[index];
    if (entry.generation != generation_ || entry.key != key) {
      entry = EdgeMemoEntry{key, generation_, 0, 0, false};
    }
    if (trace_) {
      ++requests_;
      hits_ += entry.ready;
    }
    return entry;
  }

  void report() const
  {
    if (trace_) {
      std::fprintf(stderr, "HW2_DRT_EDGE_MEMO requests=%llu hits=%llu\n", requests_, hits_);
    }
  }

 private:
  std::vector<EdgeMemoEntry> entries_;
  const unsigned shift_;
  uint32_t generation_ = 0;
  unsigned long long requests_ = 0;
  unsigned long long hits_ = 0;
  bool trace_ = false;
};

thread_local EdgeMemo* active_edge_memo = nullptr;
thread_local EdgeMemoEntry* active_edge_terms = nullptr;

unsigned edgeMemoBits()
{
  static const unsigned bits = [] {
    const char* mode = std::getenv("HW2_DRT_EDGE_MEMO");
    if (mode && (mode[0] == '1' || mode[0] == '2') && mode[1] == '\0') {
      return mode[0] == '1' ? 14u : 17u;
    }
    return 0u;
  }();
  return bits;
}

class ScopedEdgeMemo
{
 public:
  explicit ScopedEdgeMemo(bool eligible, bool trace)
      : previous_(active_edge_memo), previous_terms_(active_edge_terms)
  {
    active_edge_memo = nullptr;
    active_edge_terms = nullptr;
    const unsigned bits = edgeMemoBits();
    if (eligible && bits) {
      thread_local EdgeMemo storage(bits);
      storage.begin(trace);
      active_edge_memo = &storage;
    }
  }

  ~ScopedEdgeMemo()
  {
    if (active_edge_memo) {
      active_edge_memo->report();
    }
    active_edge_memo = previous_;
    active_edge_terms = previous_terms_;
  }

 private:
  EdgeMemo* previous_;
  EdgeMemoEntry* previous_terms_;
};
}  // namespace


namespace {
unsigned dominanceSlotBits()
{
  static const unsigned bits = [] {
    const char* mode = std::getenv("HW2_DRT_STATE_DOMINANCE");
    if (mode && (mode[0] == '1' || mode[0] == '2') && mode[1] == '\0') {
      return mode[0] == '1' ? 12u : 14u;
    }
    return 0u;
  }();
  return bits;
}

struct HistoryState
{
  frMIdx x, y, z;
  frCoord via_x, via_y, turn_length;
  unsigned long long trace_buffer;
  bool prev_via_up;

  bool operator==(const HistoryState&) const = default;
};

class ExpandedStateMemo
{
 public:
  explicit ExpandedStateMemo(unsigned bits) : slots_(1u << bits), shift_(64 - bits) {}

  void begin()
  {
    pruned = 0;
    strictly_worse = 0;
    abandoned = false;
    if (++generation_ == 0) {
      for (auto& slot : slots_) {
        slot.generation = 0;
      }
      ++generation_;
    }
  }

  bool dominated(const FlexWavefrontGrid& state, bool trace)
  {
    frCoord vx, vy;
    state.getVLength(vx, vy);
    const HistoryState history{state.x(), state.y(), state.z(), vx, vy,
                               state.getTLength(), state.getBackTraceBuffer().to_ullong(),
                               state.isPrevViaUp()};
    auto key = uint64_t{static_cast<uint32_t>(history.x)} * 0xd1342543de82ef95ULL
               + uint64_t{static_cast<uint32_t>(history.y)} * 0xc6bc279692b5cc83ULL
               + uint64_t{static_cast<uint32_t>(history.z)} * 0x9e3779b97f4a7c15ULL;
    key ^= history.trace_buffer;
    key = (key ^ (key >> 31)) * 0xbf58476d1ce4e5b9ULL;
    Slot& slot = slots_[key >> shift_];
    if (slot.generation == generation_ && slot.history == history
        && slot.cost <= state.getPathCost()) {
      if (trace) {
        ++pruned;
        strictly_worse += slot.cost < state.getPathCost();
      }
      return true;
    }
    slot = {history, state.getPathCost(), generation_};
    return false;
  }

  unsigned long long pruned = 0;
  unsigned long long strictly_worse = 0;
  bool abandoned = false;

 private:
  struct Slot
  {
    HistoryState history{};
    frCost cost = 0;
    uint32_t generation = 0;
  };
  std::vector<Slot> slots_;
  const unsigned shift_;
  uint32_t generation_ = 0;
};

class OptionalDominance
{
 public:
  explicit OptionalDominance(frCost limit, bool trace) : trace_(trace)
  {
    if (limit) {
      thread_local ExpandedStateMemo storage(dominanceSlotBits());
      storage.begin();
      memo = &storage;
    }
  }

  ~OptionalDominance()
  {
    if (trace_ && memo) {
      std::fprintf(stderr, "HW2_DRT_DOMINANCE pruned=%llu strict=%llu abandoned=%d\n",
                   memo->pruned, memo->strictly_worse, memo->abandoned);
    }
  }

  ExpandedStateMemo* memo = nullptr;

 private:
  bool trace_;
};
}  // namespace


namespace {
bool useIntegerTraceback()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_INTEGER_TRACEBACK");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return DIRBITSIZE == 3 && WAVEFRONTBUFFERSIZE == 2 && enabled;
}
}  // namespace

void FlexGridGraph::printExpansion(const FlexWavefrontGrid& currGrid,
                                   const std::string& keyword)
{
  auto dir = currGrid.getLastDir();
  auto gridX = currGrid.x();
  auto gridY = currGrid.y();
  auto gridZ = currGrid.z();
  dir = (frDirEnum) (OPPOSITEDIR - (int) dir);
  bool gridCost = hasGridCost(gridX, gridY, gridZ, dir);
  bool apCost = hasApCost(gridX, gridY, gridZ, dir);
  bool drcCost = hasRouteShapeCostAdj(gridX, gridY, gridZ, dir, false);
  bool markerCost = hasMarkerCostAdj(gridX, gridY, gridZ, dir);
  bool shapeCost = hasFixedShapeCostAdj(gridX, gridY, gridZ, dir, false);
  bool blockCost = isBlocked(gridX, gridY, gridZ, dir);
  bool guideCost = hasGuide(gridX, gridY, gridZ, dir);
  frCoord edgeLength = getEdgeLength(gridX, gridY, gridZ, dir);
  odb::Point pt;
  getPoint(pt, currGrid.x(), currGrid.y());
  dump_file_ << fmt::format(
      "{} {} pt {} cost {} pathCost {} lastDir {} estCost {} gridX {} gridY "
      "{} ",
      keyword,
      currGrid.z(),
      pt,
      currGrid.getCost(),
      currGrid.getPathCost(),
      currGrid.getLastDir(),
      currGrid.getCost() - currGrid.getPathCost(),
      gridX,
      gridY);
  dump_file_ << fmt::format(
      "gridCost {} apCost {} drcCost {} markerCost {} shapeCost {} blockCost "
      "{} "
      "guideCost {} edgeLength {} ",
      gridCost,
      apCost,
      drcCost,
      markerCost,
      shapeCost,
      blockCost,
      guideCost,
      edgeLength);
  dump_file_ << fmt::format(
      "id {} parent_id {}\n", currGrid.getId(), currGrid.getParentId());
  dump_file_.flush();
}
void FlexGridGraph::expand(FlexWavefrontGrid& currGrid,
                           const frDirEnum& dir,
                           const FlexMazeIdx& dstMazeIdx1,
                           const FlexMazeIdx& dstMazeIdx2,
                           const odb::Point& centerPt,
                           bool route_with_jumpers,
                           ParentTraceback* parent_trace,
                           const EdgeView* edge_view)
{
  if (active_guide_corridor
      && !hasGuide(currGrid.x(), currGrid.y(), currGrid.z(), dir)) {
    return;
  }
  frCost nextEstCost, nextPathCost;
  int gridX = currGrid.x();
  int gridY = currGrid.y();
  int gridZ = currGrid.z();

  if constexpr (WAVEFRONTBUFFERSIZE == 2) {
    static const bool early_tail_rejection = [] {
      const char* enabled = std::getenv("HW2_DRT_EARLY_TAIL_REJECTION");
      return enabled && enabled[0] == '1' && enabled[1] == '\0';
    }();
    if (early_tail_rejection && !debug_
        && drWorker_->getDRIter() < debugMazeIter) {
      const auto oldest_dir = static_cast<frDirEnum>(
          currGrid.getBackTraceBuffer().to_ulong() >> DIRBITSIZE);
      if (oldest_dir != frDirEnum::UNKNOWN) {
        // Reversing the new step returns to the current node. Reversing
        // its last step reaches the same tail as getTailIdx on the child.
        frMIdx tail_x = gridX, tail_y = gridY, tail_z = gridZ;
        getPrevGrid(tail_x, tail_y, tail_z, currGrid.getLastDir());
        const auto committed = getPrevAstarNodeDir({tail_x, tail_y, tail_z});
        if (committed != frDirEnum::UNKNOWN && committed != oldest_dir) {
          return;
        }
      }
    }
  }

  if (edge_view) {
    gridX = edge_view->destination.x();
    gridY = edge_view->destination.y();
    gridZ = edge_view->destination.z();
  } else {
    getNextGrid(gridX, gridY, gridZ, dir);
  }

  const auto step_length = [&] {
    return edge_view ? edge_view->length
                     : getEdgeLength(currGrid.x(), currGrid.y(), currGrid.z(), dir);
  };
  FlexMazeIdx nextIdx(gridX, gridY, gridZ);
  // get cost
  EdgeMemoEntry* terms = active_edge_memo
                           ? &active_edge_memo->lookup(
                               getIdx(currGrid.x(), currGrid.y(), currGrid.z()), dir)
                           : nullptr;
  if (terms && terms->ready) {
    nextEstCost = terms->estimate;
  } else {
    nextEstCost = getEstCost({currGrid.x(), currGrid.y(), currGrid.z()},
                             dstMazeIdx1, dstMazeIdx2, dir, edge_view);
    if (terms) {
      terms->estimate = nextEstCost;
    }
  }
  // The history-dependent penalties remain in getNextPathCost. Only the
  // static costs for this edge and the current target are shared.
  if (terms) {
    active_edge_terms = terms;
  }
  nextPathCost = getNextPathCost(currGrid, dir, route_with_jumpers, edge_view);
  if (terms) {
    active_edge_terms = nullptr;
  }
  odb::Point currPt;
  getPoint(currPt, gridX, gridY);
  frCoord currDist = odb::Point::manhattanDistance(currPt, centerPt);
  if (useGoalDistanceTieBreak()) {
    currDist = distanceToTargetAxis(currPt.x(), xCoords_[dstMazeIdx1.x()],
                                    xCoords_[dstMazeIdx2.x()])
               + distanceToTargetAxis(currPt.y(), yCoords_[dstMazeIdx1.y()],
                                      yCoords_[dstMazeIdx2.y()]);
  }

  // vlength calculation
  frCoord currVLengthX = 0;
  frCoord currVLengthY = 0;
  currGrid.getVLength(currVLengthX, currVLengthY);
  auto nextVLengthX = currVLengthX;
  auto nextVLengthY = currVLengthY;
  bool nextIsPrevViaUp = currGrid.isPrevViaUp();
  if (dir == frDirEnum::U || dir == frDirEnum::D) {
    nextVLengthX = 0;
    nextVLengthY = 0;
    nextIsPrevViaUp
        = (dir == frDirEnum::D);  // up via if current path goes down
  } else {
    if (currVLengthX != std::numeric_limits<frCoord>::max()
        && currVLengthY != std::numeric_limits<frCoord>::max()) {
      if (dir == frDirEnum::W || dir == frDirEnum::E) {
        nextVLengthX
            += step_length();
      } else {
        nextVLengthY
            += step_length();
      }
    }
  }

  // tlength calculation
  auto currTLength = currGrid.getTLength();
  auto nextTLength = currTLength;
  // if there was a turn, then add tlength
  if (currTLength != std::numeric_limits<frCoord>::max()) {
    nextTLength += step_length();
  }
  // if current is a turn, then reset tlength
  if (currGrid.getLastDir() != frDirEnum::UNKNOWN
      && currGrid.getLastDir() != dir) {
    nextTLength = step_length();
  }
  // if current is a via, then reset tlength
  if (dir == frDirEnum::U || dir == frDirEnum::D) {
    nextTLength = std::numeric_limits<frCoord>::max();
  }

  const bool integer_traceback = useIntegerTraceback() && !debug_;
  const auto previous_buffer = currGrid.getBackTraceBuffer();
  const auto previous_bits = integer_traceback ? previous_buffer.to_ulong() : 0;
  const auto child_traceback = integer_traceback
      ? std::bitset<WAVEFRONTBITSIZE>((previous_bits << DIRBITSIZE)
                                        | static_cast<unsigned>(dir))
      : previous_buffer;
  FlexWavefrontGrid nextWavefrontGrid(
      gridX,
      gridY,
      gridZ,
      nextVLengthX,
      nextVLengthY,
      nextIsPrevViaUp,
      nextTLength,
      currDist,
      nextPathCost,
      (wrong_way_watermark_multiplier_ != 1.0f
       || (heuristicWeightNumerator() > 2 && !debug_ && !graphics_
           && drWorker_->getDRIter() < debugMazeIter))
          ? addWatermarkCosts(nextPathCost, nextEstCost)
          : nextPathCost + nextEstCost,
      child_traceback);
  if (dir == frDirEnum::U || dir == frDirEnum::D) {
    nextWavefrontGrid.resetLength();
    if (dir == frDirEnum::U) {
      nextWavefrontGrid.setPrevViaUp(false);
    } else {
      nextWavefrontGrid.setPrevViaUp(true);
    }
  }
  if (currGrid.getSrcTaperBox()
      && currGrid.getSrcTaperBox()->contains(nextWavefrontGrid.x(),
                                             nextWavefrontGrid.y(),
                                             nextWavefrontGrid.z())) {
    nextWavefrontGrid.setSrcTaperBox(currGrid.getSrcTaperBox());
  }
  static const bool long_edge_fast_forward = [] {
    const char* value = std::getenv("HW2_DRT_LONG_EDGE");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  static thread_local unsigned long_edge_depth = 0;
  const auto fast_forward_corridor = [&](FlexWavefrontGrid& state) {
    if (!long_edge_fast_forward || ndr_ || debug_ || graphics_
        || wrong_way_watermark_multiplier_ != 1.0f
        || drWorker_->getDRIter() >= debugMazeIter || long_edge_depth >= 64
        || isDst(state.x(), state.y(), state.z())
        || isSrc(state.x(), state.y(), state.z())) {
      return false;
    }
    const auto dir = state.getLastDir();
    if (dir == frDirEnum::UNKNOWN || dir == frDirEnum::U || dir == frDirEnum::D) {
      return false;
    }
    const auto reverse_dir = static_cast<frDirEnum>(
        OPPOSITEDIR - static_cast<int>(dir));
    if (!hasEdge(state.x(), state.y(), state.z(), dir)
        || !hasEdge(state.x(), state.y(), state.z(), reverse_dir)) {
      return false;
    }
    for (const auto candidate : frDirEnumAll) {
      if (candidate != dir && candidate != reverse_dir
          && hasEdge(state.x(), state.y(), state.z(), candidate)) {
        return false;
      }
    }
    if (state.getCost() > frontier_limit_) {
      return true;
    }
    if (!unseenWavefront(state)) {
      return true;
    }
    ++long_edge_depth;
    expandWavefront(state, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);
    --long_edge_depth;
    return true;
  };
  // update wavefront buffer
  const auto tailDir = integer_traceback
                           ? static_cast<frDirEnum>(previous_bits >> DIRBITSIZE)
                           : nextWavefrontGrid.shiftAddBuffer(dir);
  // non-buffer enablement is faster for ripup all
  // commit grid prev direction if needed
  FlexMazeIdx tailIdx;
  if (!integer_traceback) {
    tailIdx = getTailIdx(nextIdx, nextWavefrontGrid);
  }
  if (tailDir != frDirEnum::UNKNOWN) {
    if (parent_trace) {
      tailIdx = parent_trace->tail;
    } else if (integer_traceback) {
      auto tail_x = currGrid.x(), tail_y = currGrid.y(), tail_z = currGrid.z();
      getPrevGrid(tail_x, tail_y, tail_z, currGrid.getLastDir());
      tailIdx.set(tail_x, tail_y, tail_z);
    }
    if (parent_trace || getPrevAstarNodeDir(tailIdx) == frDirEnum::UNKNOWN
        || getPrevAstarNodeDir(tailIdx) == tailDir) {
      if (!parent_trace || !parent_trace->committed) {
        setPrevAstarNodeDir(tailIdx.x(), tailIdx.y(), tailIdx.z(), tailDir);
        if (parent_trace) {
          parent_trace->committed = true;
        }
      }
      if (debug_) {
        nextWavefrontGrid.setId(curr_id_++);
        nextWavefrontGrid.setParentId(currGrid.getId());
        printExpansion(nextWavefrontGrid, "Pushing");
      }
      // Commit the predecessor even if this candidate has a score above
      // the frontier limit. The unbounded search commits at insertion.
      if (nextWavefrontGrid.getCost() <= frontier_limit_) {
        if (!fast_forward_corridor(nextWavefrontGrid)
            && unseenWavefront(nextWavefrontGrid)) {
          queueWavefrontState(wavefront_, nextWavefrontGrid);
        }
      }
    }
  } else {
    // add to wavefront
    if (debug_) {
      nextWavefrontGrid.setId(curr_id_++);
      nextWavefrontGrid.setParentId(currGrid.getId());
      printExpansion(nextWavefrontGrid, "Pushing");
    }
    if (nextWavefrontGrid.getCost() <= frontier_limit_) {
        if (!fast_forward_corridor(nextWavefrontGrid)
            && unseenWavefront(nextWavefrontGrid)) {
          queueWavefrontState(wavefront_, nextWavefrontGrid);
        }
      }
  }
  if (drWorker_->getDRIter() >= debugMazeIter) {
    std::cout << "Creating " << nextWavefrontGrid.x() << " "
              << nextWavefrontGrid.y() << " " << nextWavefrontGrid.z()
              << " coords: " << xCoords_[nextWavefrontGrid.x()] << " "
              << yCoords_[nextWavefrontGrid.y()] << " cost "
              << nextWavefrontGrid.getCost() << " g "
              << nextWavefrontGrid.getPathCost() << "\n";
  }
}

void FlexGridGraph::expandWavefront(FlexWavefrontGrid& currGrid,
                                    const FlexMazeIdx& dstMazeIdx1,
                                    const FlexMazeIdx& dstMazeIdx2,
                                    const odb::Point& centerPt,
                                    bool route_with_jumpers)
{
  if (active_degree2_profile) {
    auto& profile = *active_degree2_profile;
    ++profile.popped;
    unsigned degree = 0;
    for (const auto dir : frDirEnumAll) {
      degree += hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), dir);
    }
    if (degree == 2) {
      ++profile.degree2;
      const auto last = currGrid.getLastDir();
      if (last != frDirEnum::UNKNOWN) {
        const auto reverse_dir = static_cast<frDirEnum>(
            OPPOSITEDIR - static_cast<int>(last));
        if (hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), last)
            && hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), reverse_dir)) {
          ++profile.straight_degree2;
        }
      }
    }
  }
  static const bool indexed_neighbors = [] {
    const char* mode = std::getenv("HW2_DRT_INDEXED_NEIGHBORS");
    return mode && mode[0] == '1' && mode[1] == '\0';
  }();
  if (indexed_neighbors && !ndr_ && !debug_ && !graphics_) {
    const auto x = currGrid.x(), y = currGrid.y(), z = currGrid.z();
    static const bool shared_parent_commit = [] {
      const char* mode = std::getenv("HW2_DRT_SHARED_PARENT_COMMIT");
      return mode && mode[0] == '1' && mode[1] == '\0';
    }();
    ParentTraceback parent_trace;
    ParentTraceback* shared = nullptr;
    if (shared_parent_commit && useIntegerTraceback()
        && drWorker_->getDRIter() < debugMazeIter) {
      const auto direction = static_cast<frDirEnum>(
          currGrid.getBackTraceBuffer().to_ulong() >> DIRBITSIZE);
      if (direction != frDirEnum::UNKNOWN) {
        auto tx = x, ty = y, tz = z;
        getPrevGrid(tx, ty, tz, currGrid.getLastDir());
        parent_trace.tail.set(tx, ty, tz);
        const auto previous = getPrevAstarNodeDir(parent_trace.tail);
        if (previous != frDirEnum::UNKNOWN && previous != direction) {
          return;
        }
        parent_trace.committed = previous == direction;
        // An unknown tail is still written inside the first eligible child.
        // Later children cannot commit a different direction for this tail.
        shared = &parent_trace;
      }
    }
    static const bool reuse_edge = [] {
      const char* mode = std::getenv("HW2_DRT_REUSE_EDGE_VIEW");
      return mode && mode[0] == '1' && mode[1] == '\0';
    }();
    const auto source = getIdx(x, y, z);
    const auto immediate_reversal = static_cast<frDirEnum>(
        OPPOSITEDIR - static_cast<int>(currGrid.getLastDir()));
    static const bool planar_strides = [] {
      const char* mode = std::getenv("HW2_DRT_PLANAR_STRIDES");
      return mode && mode[0] == '1' && mode[1] == '\0';
    }();
    if (planar_strides && reuse_edge
        && nodes_.size() <= static_cast<std::size_t>(std::numeric_limits<frMIdx>::max())) {
      if (traceMazeSearch()) {
        thread_local bool reported = false;
        if (!reported) {
          std::fputs("HW2_DRT_PLANAR_STRIDES active=1\n", stderr);
          reported = true;
        }
      }
      const bool horizontal = getZDir(z) == odb::dbTechLayerDir::HORIZONTAL;
      const frMIdx x_count = xCoords_.size();
      const frMIdx y_count = yCoords_.size();
      const frMIdx z_count = zCoords_.size();
      const frMIdx x_stride = horizontal ? 1 : y_count;
      const frMIdx y_stride = horizontal ? x_count : 1;
      const auto expand_neighbor = [&]<frDirEnum Dir>(bool valid,
                                                      frMIdx nx,
                                                      frMIdx ny,
                                                      frMIdx nz,
                                                      frMIdx offset) {
        if (!valid || immediate_reversal == Dir) {
          return;
        }
        constexpr bool layer_change = Dir == frDirEnum::D || Dir == frDirEnum::U;
        constexpr bool positive
            = Dir == frDirEnum::E || Dir == frDirEnum::N || Dir == frDirEnum::U;
        const auto dest = layer_change ? getIdx(nx, ny, nz) : source + offset;
        const auto& canonical = nodes_[positive ? source : dest];
        constexpr bool x_axis = Dir == frDirEnum::E || Dir == frDirEnum::W;
        const bool connected = layer_change ? canonical.hasUpEdge
                               : x_axis ? canonical.hasEastEdge : canonical.hasNorthEdge;
        if (!connected || srcs_[dest]) {
          return;
        }
        const auto bits = static_cast<std::size_t>(dest) * 3;
        const bool has_predecessor
            = prev_dir_bytes_.empty()
                  ? (prevDirs_[bits] || prevDirs_[bits + 1] || prevDirs_[bits + 2])
                  : prev_dir_bytes_[dest] != 0;
        if (has_predecessor) {
          return;
        }
        // The canonical edge length is the high coordinate minus the low
        // coordinate even when we are travelling in the negative direction.
        frCoord length;
        if constexpr (layer_change) {
          length = positive ? zHeights_[nz] - zHeights_[z] : zHeights_[z] - zHeights_[nz];
        } else if constexpr (x_axis) {
          length = positive ? xCoords_[nx] - xCoords_[x] : xCoords_[x] - xCoords_[nx];
        } else {
          length = positive ? yCoords_[ny] - yCoords_[y] : yCoords_[y] - yCoords_[ny];
        }
        const EdgeView view{{nx, ny, nz}, source, dest, length};
        expand(currGrid, Dir, dstMazeIdx1, dstMazeIdx2, centerPt,
               route_with_jumpers, shared, &view);
      };
      // Same enumeration order as frDirEnumAll, including side effects of
      // earlier neighbors on the predecessor test for subsequent neighbors.
      expand_neighbor.operator()<frDirEnum::D>(z > 0, x, y, z - 1, 0);
      expand_neighbor.operator()<frDirEnum::S>(y > 0, x, y - 1, z, -y_stride);
      expand_neighbor.operator()<frDirEnum::W>(x > 0, x - 1, y, z, -x_stride);
      expand_neighbor.operator()<frDirEnum::E>(x + 1 < x_count, x + 1, y, z, x_stride);
      expand_neighbor.operator()<frDirEnum::N>(y + 1 < y_count, x, y + 1, z, y_stride);
      expand_neighbor.operator()<frDirEnum::U>(z + 1 < z_count, x, y, z + 1, 0);
      return;
    }
    for (const auto dir : frDirEnumAll) {
      if (dir == immediate_reversal) {
        continue;
      }
      auto next_x = x, next_y = y, next_z = z;
      getNextGrid(next_x, next_y, next_z, dir);
      if (!isValid(next_x, next_y, next_z)) {
        continue;
      }
      const auto dest = getIdx(next_x, next_y, next_z);
      const bool positive
          = dir == frDirEnum::E || dir == frDirEnum::N || dir == frDirEnum::U;
      const auto& canonical = nodes_[positive ? source : dest];
      const auto axis = positive ? dir : static_cast<frDirEnum>(OPPOSITEDIR - static_cast<int>(dir));
      const bool connected = axis == frDirEnum::E ? canonical.hasEastEdge
                             : axis == frDirEnum::N ? canonical.hasNorthEdge
                                                   : canonical.hasUpEdge;
      if (!connected || srcs_[dest]) {
        continue;
      }
      const auto bits = static_cast<std::size_t>(dest) * 3;
      const bool has_predecessor
          = prev_dir_bytes_.empty()
                ? (prevDirs_[bits] || prevDirs_[bits + 1] || prevDirs_[bits + 2])
                : prev_dir_bytes_[dest] != 0;
      if (!has_predecessor) {
        if (reuse_edge) {
          const EdgeView view{{next_x, next_y, next_z}, source, dest,
                              getEdgeLength(x, y, z, dir)};
          expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
                 route_with_jumpers, shared, &view);
        } else {
          expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
                 route_with_jumpers, shared);
        }
      }
    }
    return;
  }
  for (const auto dir : frDirEnumAll) {
    if (isExpandable(currGrid, dir)) {
      expand(currGrid,
             dir,
             dstMazeIdx1,
             dstMazeIdx2,
             centerPt,
             route_with_jumpers);
    }
  }
}

frCost FlexGridGraph::getEstCost(const FlexMazeIdx& src,
                                 const FlexMazeIdx& dstMazeIdx1,
                                 const FlexMazeIdx& dstMazeIdx2,
                                 const frDirEnum& dir,
                                 const EdgeView* edge_view) const
{
  int gridX = src.x();
  int gridY = src.y();
  int gridZ = src.z();
  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);
  if (edge_view) {
    gridX = edge_view->destination.x();
    gridY = edge_view->destination.y();
    gridZ = edge_view->destination.z();
  } else {
    getNextGrid(gridX, gridY, gridZ, dir);
  }
  frCost target_estimate = 0;
  if (auto* target = active_target_geometry) {
    const auto x = xCoords_[gridX], y = yCoords_[gridY];
    const auto z = getZHeight(gridZ);
    if (targetSetHeuristicMode() == 2 && !target->tree.empty()) {
      target_estimate = target->targetSetEstimate(x, y, z, dir);
    } else if (useTargetSetHeuristic() && !target->points.empty()) {
      frCost best = std::numeric_limits<frCost>::max();
      for (const auto& point : target->points) {
        const TargetDistances point_distance{std::abs(x - point.x),
                                             std::abs(y - point.y),
                                             std::abs(z - point.z)};
        const auto estimate = static_cast<frCost>(
            targetGeometricEstimate(point_distance, dir));
        best = std::min(best, estimate);
      }
      target_estimate = best;
    } else {
      const TargetDistances distances{
          distanceToTargetAxis(x, target->lower.x, target->upper.x),
          distanceToTargetAxis(y, target->lower.y, target->upper.y),
          distanceToTargetAxis(z, target->lower.z, target->upper.z)};
      target_estimate = targetGeometricEstimate(distances, dir);
    }
    if (target->isForbidden(gridX, gridY, gridZ, x, y)) {
      const frCoord penalty = drWorker_->getDRIter() >= 3
                                  ? 2 * ggMarkerCost_ * edgeLength
                                  : 2 * ggDRCCost_ * edgeLength;
      target_estimate += penalty;
    }
    if (!target->verify) {
      return target_estimate;
    }
  }
  // bend cost
  int bendCnt = 0;
  int forbiddenPenalty = 0;
  odb::Point srcPoint, dstPoint1, dstPoint2;
  getPoint(srcPoint, gridX, gridY);
  getPoint(dstPoint1, dstMazeIdx1.x(), dstMazeIdx1.y());
  getPoint(dstPoint2, dstMazeIdx2.x(), dstMazeIdx2.y());
  frCoord minCostX = std::max(
      {dstPoint1.x() - srcPoint.x(), srcPoint.x() - dstPoint2.x(), 0});
  frCoord minCostY = std::max(
      {dstPoint1.y() - srcPoint.y(), srcPoint.y() - dstPoint2.y(), 0});
  frCoord minCostZ = std::max({getZHeight(dstMazeIdx1.z()) - getZHeight(gridZ),
                               getZHeight(gridZ) - getZHeight(dstMazeIdx2.z()),
                               0});

  bendCnt += (minCostX && dir != frDirEnum::UNKNOWN && dir != frDirEnum::E
              && dir != frDirEnum::W)
                 ? 1
                 : 0;
  bendCnt += (minCostY && dir != frDirEnum::UNKNOWN && dir != frDirEnum::S
              && dir != frDirEnum::N)
                 ? 1
                 : 0;
  bendCnt += (minCostZ && dir != frDirEnum::UNKNOWN && dir != frDirEnum::U
              && dir != frDirEnum::D)
                 ? 1
                 : 0;

  // If we are on the destination layer we will have to wrong way jog or
  // via up/down or down/up so add the cheapest of those to the estimate
  if (src.z() == dstMazeIdx1.z() && dstMazeIdx1.z() == dstMazeIdx2.z()) {
  }

  odb::Point nextPoint;
  getPoint(nextPoint, gridX, gridY);
  // avoid propagating to location that will cause forbidden via spacing to
  // boundary pin
  bool isForbidden = false;
  if (dstMazeIdx1.z() == dstMazeIdx2.z() && gridZ == dstMazeIdx1.z()) {
    auto layerNum = (gridZ + 1) * 2;
    auto layer = getTech()->getLayer(layerNum);
    if (!router_cfg_->USENONPREFTRACKS || layer->isUnidirectional()) {
      bool isH = layer->isHorizontal();
      if (isH && dstMazeIdx1.y() == dstMazeIdx2.y()) {
        auto gap = abs(nextPoint.y() - dstPoint1.y());
        if (gap
            && (layerNum - 2 < router_cfg_->BOTTOM_ROUTING_LAYER
                || queryRuleMemo(1, gridZ - 1, gap, ((static_cast<unsigned char>(false) ? 1 : 0) | (static_cast<unsigned char>(false) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(
                    gridZ - 1, false, false, false, gap, ndr_); }))
            && (layerNum + 2 > getTech()->getTopLayerNum()
                || queryRuleMemo(1, gridZ + 1, gap, ((static_cast<unsigned char>(true) ? 1 : 0) | (static_cast<unsigned char>(true) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(
                    gridZ + 1, true, true, false, gap, ndr_); }))) {
          isForbidden = true;
        }
      } else if (!isH && dstMazeIdx1.x() == dstMazeIdx2.x()) {
        auto gap = abs(nextPoint.x() - dstPoint1.x());
        if (gap
            && (layerNum - 2 < router_cfg_->BOTTOM_ROUTING_LAYER
                || queryRuleMemo(1, gridZ - 1, gap, ((static_cast<unsigned char>(false) ? 1 : 0) | (static_cast<unsigned char>(false) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(
                    gridZ - 1, false, false, true, gap, ndr_); }))
            && (layerNum + 2 > getTech()->getTopLayerNum()
                || queryRuleMemo(1, gridZ + 1, gap, ((static_cast<unsigned char>(true) ? 1 : 0) | (static_cast<unsigned char>(true) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(
                    gridZ + 1, true, true, true, gap, ndr_); }))) {
          isForbidden = true;
        }
      }
    }
  }
  if (isForbidden) {
    if (drWorker_->getDRIter() >= 3) {
      forbiddenPenalty = 2 * ggMarkerCost_ * edgeLength;
    } else {
      forbiddenPenalty = 2 * ggDRCCost_ * edgeLength;
    }
  }
  const unsigned numerator = heuristicWeightNumerator();
  if (numerator > 2 && !debug_ && !graphics_
      && drWorker_->getDRIter() < debugMazeIter) {
    // Use weights between 1.5 and 4 for an opt-in search-order experiment.
    // Scale only the distance estimate; preserve the via penalty itself.
    const uint64_t distance = static_cast<uint64_t>(minCostX) + minCostY + minCostZ;
    return saturateWatermarkCost(distance * numerator / 2 + bendCnt
                                 + std::max(forbiddenPenalty, 0));
  }
  const auto estimate = static_cast<frCost>(
      minCostX + minCostY + minCostZ + bendCnt + forbiddenPenalty);
  if (auto* target = active_target_geometry) {
    ++target->checks;
    if (estimate != target_estimate) {
      std::fprintf(stderr, "Target geometry mismatch (%d,%d,%d): %u != %u\n",
                   gridX, gridY, gridZ, target_estimate, estimate);
      std::abort();
    }
  }
  return estimate;
}

frDirEnum FlexGridGraph::getLastDir(
    const std::bitset<WAVEFRONTBITSIZE>& buffer) const
{
  auto currDirVal = buffer.to_ulong() & 0b111u;
  return static_cast<frDirEnum>(currDirVal);
}

void FlexGridGraph::getNextGrid(frMIdx& gridX,
                                frMIdx& gridY,
                                frMIdx& gridZ,
                                const frDirEnum dir) const
{
  switch (dir) {
    case frDirEnum::E:
      ++gridX;
      break;
    case frDirEnum::S:
      --gridY;
      break;
    case frDirEnum::W:
      --gridX;
      break;
    case frDirEnum::N:
      ++gridY;
      break;
    case frDirEnum::U:
      ++gridZ;
      break;
    case frDirEnum::D:
      --gridZ;
      break;
    case frDirEnum::UNKNOWN:
      break;
  }
}

void FlexGridGraph::getPrevGrid(frMIdx& gridX,
                                frMIdx& gridY,
                                frMIdx& gridZ,
                                const frDirEnum dir) const
{
  switch (dir) {
    case frDirEnum::E:
      --gridX;
      break;
    case frDirEnum::S:
      ++gridY;
      break;
    case frDirEnum::W:
      ++gridX;
      break;
    case frDirEnum::N:
      --gridY;
      break;
    case frDirEnum::U:
      --gridZ;
      break;
    case frDirEnum::D:
      ++gridZ;
      break;
    case frDirEnum::UNKNOWN:
      break;
  }
}

frCost FlexGridGraph::getNextPathCost(const FlexWavefrontGrid& currGrid,
                                      const frDirEnum& dir,
                                      bool route_with_jumpers,
                                      const EdgeView* edge_view) const
{
  // One test per expansion decides which arithmetic the whole step uses.
  if (wrong_way_watermark_multiplier_ != 1.0f) {
    return getNextPathCostImpl<true>(currGrid, dir, route_with_jumpers, edge_view);
  }
  return getNextPathCostImpl<false>(currGrid, dir, route_with_jumpers, edge_view);
}

template <bool kWatermark>
frCost FlexGridGraph::getNextPathCostImpl(const FlexWavefrontGrid& currGrid,
                                          const frDirEnum& dir,
                                          bool route_with_jumpers,
                                          const EdgeView* edge_view) const
{
  // The ordinary path keeps the router's 32-bit unsigned arithmetic exactly;
  // the watermark path widens so a saturated edge cannot wrap the total.
  using Cost = std::conditional_t<kWatermark, uint64_t, frCost>;
  frMIdx gridX = currGrid.x();
  frMIdx gridY = currGrid.y();
  frMIdx gridZ = currGrid.z();
  Cost nextPathCost = currGrid.getPathCost();
  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);
  // bending cost
  auto currDir = currGrid.getLastDir();
  auto lNum = getLayerNum(currGrid.z());
  auto layer = getTech()->getLayer(lNum);

  if (currDir != dir && currDir != frDirEnum::UNKNOWN) {
    // original
    ++nextPathCost;
  }

  // via2viaForbiddenLen enablement
  if (dir == frDirEnum::U || dir == frDirEnum::D) {
    frCoord currVLengthX = 0;
    frCoord currVLengthY = 0;
    currGrid.getVLength(currVLengthX, currVLengthY);
    bool isCurrViaUp = (dir == frDirEnum::U);
    bool isForbiddenVia2Via = false;
    // check only y
    if (currVLengthX == 0 && currVLengthY > 0) {
      isForbiddenVia2Via
          = queryRuleMemo(1, gridZ, currVLengthY, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                             !(currGrid.isPrevViaUp()),
                                             !isCurrViaUp,
                                             false,
                                             currVLengthY,
                                             ndr_); });
      // check only x
    } else if (currVLengthX > 0 && currVLengthY == 0) {
      isForbiddenVia2Via
          = queryRuleMemo(1, gridZ, currVLengthX, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                             !(currGrid.isPrevViaUp()),
                                             !isCurrViaUp,
                                             true,
                                             currVLengthX,
                                             ndr_); });
      // check both x and y
    } else {
      if (queryRuleMemo(2, gridZ, currVLengthY, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaPRL(gridZ,
                                  !(currGrid.isPrevViaUp()),
                                  !isCurrViaUp,
                                  false,
                                  currVLengthY); })
          || queryRuleMemo(2, gridZ, currVLengthX, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaPRL(gridZ,
                                     !(currGrid.isPrevViaUp()),
                                     !isCurrViaUp,
                                     true,
                                     currVLengthX); })) {
        isForbiddenVia2Via
            = queryRuleMemo(1, gridZ, currVLengthY, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                               !(currGrid.isPrevViaUp()),
                                               !isCurrViaUp,
                                               false,
                                               currVLengthY,
                                               ndr_); })
              || queryRuleMemo(1, gridZ, currVLengthX, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                                  !(currGrid.isPrevViaUp()),
                                                  !isCurrViaUp,
                                                  true,
                                                  currVLengthX,
                                                  ndr_); });
      } else {
        isForbiddenVia2Via
            = queryRuleMemo(1, gridZ, currVLengthY, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(false) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                               !(currGrid.isPrevViaUp()),
                                               !isCurrViaUp,
                                               false,
                                               currVLengthY,
                                               ndr_); })
              && queryRuleMemo(1, gridZ, currVLengthX, ((static_cast<unsigned char>(!(currGrid.isPrevViaUp())) ? 1 : 0) | (static_cast<unsigned char>(!isCurrViaUp) ? 2 : 0) | (static_cast<unsigned char>(true) ? 4 : 0)), [&] { return getTech()->isVia2ViaForbiddenLen(gridZ,
                                                  !(currGrid.isPrevViaUp()),
                                                  !isCurrViaUp,
                                                  true,
                                                  currVLengthX,
                                                  ndr_); });
      }
    }

    if (isForbiddenVia2Via) {
      if (drWorker_) {
        if (drWorker_->getDRIter() >= debugMazeIter) {
          std::cout << "isForbiddenVia2Via\n";
        }
        if (drWorker_->getDRIter() >= 3) {
          nextPathCost += Cost{2} * ggMarkerCost_ * edgeLength;
        } else {
          nextPathCost += Cost{2} * ggDRCCost_ * edgeLength;
        }
      }
    }
  }

  // via2turn forbidden len enablement
  frCoord tLength = std::numeric_limits<frCoord>::max();
  frCoord tLengthDummy = 0;
  bool isTLengthViaUp = false;
  bool isForbiddenTLen = false;
  if (currDir != frDirEnum::UNKNOWN && currDir != dir) {
    // next dir is a via
    if (dir == frDirEnum::U || dir == frDirEnum::D) {
      isTLengthViaUp = (dir == frDirEnum::U);
      // if there was a turn before
      if (currDir == frDirEnum::W || currDir == frDirEnum::E) {
        tLength = currGrid.getTLength();
        if (queryRuleMemo(3, gridZ, tLength, ((static_cast<unsigned char>(!isTLengthViaUp) ? 1 : 0) | (static_cast<unsigned char>(true) ? 2 : 0)), [&] { return getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, true, tLength, ndr_); })) {
          isForbiddenTLen = true;
        }
      } else if (currDir == frDirEnum::S || currDir == frDirEnum::N) {
        tLength = currGrid.getTLength();
        if (queryRuleMemo(3, gridZ, tLength, ((static_cast<unsigned char>(!isTLengthViaUp) ? 1 : 0) | (static_cast<unsigned char>(false) ? 2 : 0)), [&] { return getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, false, tLength, ndr_); })) {
          isForbiddenTLen = true;
        }
      }
      // curr is a planar turn
    } else {
      isTLengthViaUp = currGrid.isPrevViaUp();
      if (currDir == frDirEnum::W || currDir == frDirEnum::E) {
        currGrid.getVLength(tLength, tLengthDummy);
        if (queryRuleMemo(3, gridZ, tLength, ((static_cast<unsigned char>(!isTLengthViaUp) ? 1 : 0) | (static_cast<unsigned char>(true) ? 2 : 0)), [&] { return getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, true, tLength, ndr_); })) {
          isForbiddenTLen = true;
        }
      } else if (currDir == frDirEnum::S || currDir == frDirEnum::N) {
        currGrid.getVLength(tLengthDummy, tLength);
        if (queryRuleMemo(3, gridZ, tLength, ((static_cast<unsigned char>(!isTLengthViaUp) ? 1 : 0) | (static_cast<unsigned char>(false) ? 2 : 0)), [&] { return getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, false, tLength, ndr_); })) {
          isForbiddenTLen = true;
        }
      }
    }
    if (isForbiddenTLen) {
      if (drWorker_) {
        if (drWorker_->getDRIter() >= debugMazeIter) {
          std::cout << "isForbiddenTLen\n";
        }
        if (drWorker_->getDRIter() >= 3) {
          nextPathCost += Cost{2} * ggDRCCost_ * edgeLength;
        } else {
          nextPathCost += Cost{2} * ggMarkerCost_ * edgeLength;
        }
      }
    }
  }
  if (active_edge_terms && active_edge_terms->ready) {
    nextPathCost += active_edge_terms->base_cost;
  } else {
    const auto base = getCostsImpl<kWatermark>(gridX, gridY, gridZ, dir, layer,
                                               useNDRCosts(currGrid), route_with_jumpers, edge_view);
    if (active_edge_terms) {
      active_edge_terms->base_cost = base;
      active_edge_terms->ready = true;
    }
    nextPathCost += base;
  }

  if constexpr (kWatermark) {
    // A saturated watermark edge must not wrap when added to the path.
    return saturateWatermarkCost(nextPathCost);
  } else {
    return nextPathCost;
  }
}

frCost FlexGridGraph::getCosts(frMIdx gridX,
                               frMIdx gridY,
                               frMIdx gridZ,
                               frDirEnum dir,
                               frLayer* layer,
                               bool considerNDR,
                               bool route_with_jumpers) const
{
  if (wrong_way_watermark_multiplier_ != 1.0f) {
    return getCostsImpl<true>(
        gridX, gridY, gridZ, dir, layer, considerNDR, route_with_jumpers);
  }
  return getCostsImpl<false>(
      gridX, gridY, gridZ, dir, layer, considerNDR, route_with_jumpers);
}

template <bool kWatermark>
frCost FlexGridGraph::getCostsImpl(frMIdx gridX,
                                   frMIdx gridY,
                                   frMIdx gridZ,
                                   frDirEnum dir,
                                   frLayer* layer,
                                   bool considerNDR,
                                   bool route_with_jumpers,
                                   const EdgeView* edge_view) const
{
  bool gridCost, apCost, drcCost, markerCost, shapeCost, blockCost, guideCost;
  static const bool group_edge_loads = [] {
    const char* value = std::getenv("HW2_DRT_GROUP_EDGE_LOADS");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  if (group_edge_loads && !debug_ && !graphics_ && dir != frDirEnum::UNKNOWN) {
    // E/N/U store edge flags at the source. W/S/D use the opposite edge
    // stored at the destination. A guide lookup always uses the destination.
    frMIdx next_x = gridX, next_y = gridY, next_z = gridZ;
    if (!edge_view) {
      getNextGrid(next_x, next_y, next_z, dir);
    }
    const auto next_idx = edge_view ? edge_view->dest_index : getIdx(next_x, next_y, next_z);
    const Node& dst = nodes_[next_idx];
    const bool positive
        = dir == frDirEnum::E || dir == frDirEnum::N || dir == frDirEnum::U;
    const Node& edge = positive
        ? nodes_[edge_view ? edge_view->source_index : getIdx(gridX, gridY, gridZ)]
        : dst;
    guideCost = guides_[next_idx];
    if (dir == frDirEnum::E || dir == frDirEnum::W) {
      gridCost = edge.hasGridCostEast;
      apCost = edge.hasApCostEast;
      blockCost = edge.isBlockedEast;
      shapeCost = dst.fixedShapeCostPlanarHorz
                  || (considerNDR && dst.fixedShapeCostPlanarHorzNDR);
    } else if (dir == frDirEnum::N || dir == frDirEnum::S) {
      gridCost = edge.hasGridCostNorth;
      apCost = edge.hasApCostNorth;
      blockCost = edge.isBlockedNorth;
      shapeCost = dst.fixedShapeCostPlanarVert
                  || (considerNDR && dst.fixedShapeCostPlanarVertNDR);
    } else {
      gridCost = edge.hasGridCostUp;
      apCost = edge.hasApCostUp;
      blockCost = edge.isBlockedUp;
      shapeCost = !edge.overrideShapeCostVia
                  && (edge.fixedShapeCostVia
                      || (considerNDR && edge.fixedShapeCostViaNDR));
    }
    if (dir == frDirEnum::U || dir == frDirEnum::D) {
      drcCost = edge.routeShapeCostVia || (considerNDR && edge.routeShapeCostViaNDR);
      markerCost = edge.markerCostVia;
    } else {
      drcCost = dst.routeShapeCostPlanar || (considerNDR && dst.routeShapeCostPlanarNDR);
      markerCost = dst.markerCostPlanar;
    }
  } else {
    gridCost = hasGridCost(gridX, gridY, gridZ, dir);
    apCost = hasApCost(gridX, gridY, gridZ, dir);
    drcCost = hasRouteShapeCostAdj(gridX, gridY, gridZ, dir, considerNDR);
    markerCost = hasMarkerCostAdj(gridX, gridY, gridZ, dir);
    shapeCost = hasFixedShapeCostAdj(gridX, gridY, gridZ, dir, considerNDR);
    blockCost = isBlocked(gridX, gridY, gridZ, dir);
    guideCost = hasGuide(gridX, gridY, gridZ, dir);
  }
  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);

  // increase cost when a net has jumper
  frUInt4 jumper_cost = route_with_jumpers ? 10 : 1;

  if constexpr (!kWatermark) {
    // temporarily disable guideCost
    return (edge_view ? edge_view->length : getEdgeLength(gridX, gridY, gridZ, dir))
           + (gridCost || apCost ? router_cfg_->GRIDCOST * edgeLength : 0)
           + (drcCost ? ggDRCCost_ * edgeLength : 0)
           + (markerCost ? ggMarkerCost_ * edgeLength : 0)
           + (shapeCost ? ggFixedShapeCost_ * edgeLength : 0)
           + (blockCost ? router_cfg_->BLOCKCOST * layer->getMinWidth() * 20
                        : 0)
           + (!guideCost ? (router_cfg_->GUIDECOST * jumper_cost) * edgeLength
                         : 0);
  } else {
    // Routing watermark: the net being routed pays an inflated grid cost for
    // every edge that runs against its layer's preferred direction, which is
    // exactly the wiring the detector measures.  That includes the jogs the
    // grid adds to reach an access point that has no track of its own: a jog
    // that is the only way to a pin costs every path the same and changes
    // nothing, and where an access with preferred-direction wiring exists the
    // tagged net takes it.  Preferred-direction edges keep their ordinary
    // cost even when they are off-track or on a worker border, so the mark
    // does not depend on the worker tiling.
    uint64_t gridCostVal = (gridCost || apCost)
                               ? uint64_t{router_cfg_->GRIDCOST} * edgeLength
                               : 0;
    if (isWrongWayEdge(gridZ, dir)) {
      gridCostVal
          = scaledWatermarkCost(uint64_t{router_cfg_->GRIDCOST} * edgeLength,
                                wrong_way_watermark_multiplier_);
    }
    const uint64_t cost
        = static_cast<uint64_t>(edgeLength) + gridCostVal
          + (drcCost ? uint64_t{ggDRCCost_} * edgeLength : 0)
          + (markerCost ? uint64_t{ggMarkerCost_} * edgeLength : 0)
          + (shapeCost ? uint64_t{ggFixedShapeCost_} * edgeLength : 0)
          + (blockCost
                 ? uint64_t{router_cfg_->BLOCKCOST} * layer->getMinWidth() * 20
                 : 0)
          + (!guideCost
                 ? uint64_t{router_cfg_->GUIDECOST} * jumper_cost * edgeLength
                 : 0);
    return saturateWatermarkCost(cost);
  }
}

bool FlexGridGraph::useNDRCosts(const FlexWavefrontGrid& p) const
{
  if (ndr_) {
    if (p.getSrcTaperBox()
        && p.getSrcTaperBox()->contains(p.x(), p.y(), p.z())) {
      return false;
    }
    if (dstTaperBox_ && dstTaperBox_->contains(p.x(), p.y(), p.z())) {
      return false;
    }
    return true;
  }
  return false;
}

frMIdx FlexGridGraph::getLowerBoundIndex(const frVector<frCoord>& tracks,
                                         frCoord v) const
{
  return std::ranges::lower_bound(tracks, v) - tracks.begin();
}

frMIdx FlexGridGraph::getUpperBoundIndex(const frVector<frCoord>& tracks,
                                         frCoord v) const
{
  auto it = std::ranges::upper_bound(tracks, v);
  if (it == tracks.end()) {
    it = std::prev(it);
  }
  return it - tracks.begin();
}

FlexMazeIdx FlexGridGraph::getTailIdx(const FlexMazeIdx& currIdx,
                                      const FlexWavefrontGrid& currGrid) const
{
  int gridX = currIdx.x();
  int gridY = currIdx.y();
  int gridZ = currIdx.z();
  auto backTraceBuffer = currGrid.getBackTraceBuffer();
  for (int i = 0; i < WAVEFRONTBUFFERSIZE; ++i) {
    int currDirVal
        = backTraceBuffer.to_ulong()
          - ((backTraceBuffer.to_ulong() >> DIRBITSIZE) << DIRBITSIZE);
    frDirEnum currDir = static_cast<frDirEnum>(currDirVal);
    backTraceBuffer >>= DIRBITSIZE;
    getPrevGrid(gridX, gridY, gridZ, currDir);
  }
  return FlexMazeIdx(gridX, gridY, gridZ);
}

bool FlexGridGraph::isExpandable(const FlexWavefrontGrid& currGrid,
                                 frDirEnum dir) const
{
  frMIdx gridX = currGrid.x();
  frMIdx gridY = currGrid.y();
  frMIdx gridZ = currGrid.z();
  bool hg = hasEdge(gridX, gridY, gridZ, dir);
  reverse(gridX, gridY, gridZ, dir);
  if (!hg || isSrc(gridX, gridY, gridZ)
      || (getPrevAstarNodeDir({gridX, gridY, gridZ}) != frDirEnum::UNKNOWN)
      ||  // comment out for non-buffer enablement
      currGrid.getLastDir() == dir) {
    return false;
  }
  if (ndr_) {
    frCoord halfWidth
        = (frCoord) getTech()->getLayer(getLayerNum(currGrid.z()))->getWidth()
          / 2;
    if (ndr_->getWidth(currGrid.z()) > 2 * halfWidth
        && !isSrc(currGrid.x(), currGrid.y(), currGrid.z())) {
      halfWidth = ndr_->getWidth(currGrid.z()) / 2;
      // if the expansion goes parallel to a die border and the wire goes out of
      // the die box, forbid expansion
      if (dir == frDirEnum::N || dir == frDirEnum::S) {
        if (xCoords_[currGrid.x()] - halfWidth < dieBox_.xMin()
            || xCoords_[currGrid.x()] + halfWidth > dieBox_.xMax()) {
          return false;
        }
      } else if (dir == frDirEnum::E || dir == frDirEnum::W) {
        if (yCoords_[currGrid.y()] - halfWidth < dieBox_.yMin()
            || yCoords_[currGrid.y()] + halfWidth > dieBox_.yMax()) {
          return false;
        }
      }
    }
  }

  return true;
}

void FlexGridGraph::traceBackPath(const FlexWavefrontGrid& currGrid,
                                  std::vector<FlexMazeIdx>& path,
                                  std::vector<FlexMazeIdx>& root,
                                  FlexMazeIdx& ccMazeIdx1,
                                  FlexMazeIdx& ccMazeIdx2) const
{
  frDirEnum prevDir = frDirEnum::UNKNOWN, currDir = frDirEnum::UNKNOWN;
  int currX = currGrid.x(), currY = currGrid.y(), currZ = currGrid.z();
  // pop content in buffer
  auto backTraceBuffer = currGrid.getBackTraceBuffer();
  const bool integer_traceback = useIntegerTraceback() && !debug_;
  auto traceback_bits = integer_traceback ? backTraceBuffer.to_ulong() : 0;
  constexpr unsigned direction_mask = (1u << DIRBITSIZE) - 1;
  for (int i = 0; i < WAVEFRONTBUFFERSIZE; ++i) {
    // current grid is src
    if (isSrc(currX, currY, currZ)) {
      break;
    }
    // get last direction
    if (integer_traceback) {
      currDir = static_cast<frDirEnum>(traceback_bits & direction_mask);
      traceback_bits >>= DIRBITSIZE;
    } else {
      currDir = getLastDir(backTraceBuffer);
      backTraceBuffer >>= DIRBITSIZE;
    }
    if (currDir == frDirEnum::UNKNOWN) {
      std::cout << "Warning: unexpected direction in tracBackPath\n";
      break;
    }
    root.emplace_back(currX, currY, currZ);
    // push point to path
    if (currDir != prevDir) {
      path.emplace_back(currX, currY, currZ);
    }
    getPrevGrid(currX, currY, currZ, currDir);
    prevDir = currDir;
  }
  // trace back according to grid prev dir
  while (!isSrc(currX, currY, currZ)) {
    // get last direction
    currDir = getPrevAstarNodeDir({currX, currY, currZ});
    root.emplace_back(currX, currY, currZ);
    if (currDir == frDirEnum::UNKNOWN) {
      std::cout << "Warning: unexpected direction in tracBackPath\n";
      break;
    }
    if (currDir != prevDir) {
      path.emplace_back(currX, currY, currZ);
    }
    getPrevGrid(currX, currY, currZ, currDir);
    prevDir = currDir;
  }
  // add final path to src, only add when path exists; no path exists (src =
  // dst)
  if (!path.empty()) {
    path.emplace_back(currX, currY, currZ);
  }
  for (auto& mi : path) {
    ccMazeIdx1.set(std::min(ccMazeIdx1.x(), mi.x()),
                   std::min(ccMazeIdx1.y(), mi.y()),
                   std::min(ccMazeIdx1.z(), mi.z()));
    ccMazeIdx2.set(std::max(ccMazeIdx2.x(), mi.x()),
                   std::max(ccMazeIdx2.y(), mi.y()),
                   std::max(ccMazeIdx2.z(), mi.z()));
  }
}

bool FlexGridGraph::search(std::vector<FlexMazeIdx>& connComps,
                           drPin* nextPin,
                           std::vector<FlexMazeIdx>& path,
                           FlexMazeIdx& ccMazeIdx1,
                           FlexMazeIdx& ccMazeIdx2,
                           const odb::Point& centerPt,
                           std::map<FlexMazeIdx, frBox3D*>& mazeIdx2TaperBox,
                           bool route_with_jumpers)
{
  if (debug_) {
    dump_file_.open("expansions.dump");
  }
  curr_id_ = 1;
  if (drWorker_->getDRIter() >= debugMazeIter) {
    std::cout << "INIT search: target pin " << nextPin->getName()
              << "\nsource points:\n";
    for (auto& idx : connComps) {
      std::cout << idx.x() << " " << idx.y() << " " << idx.z()
                << " coords: " << xCoords_[idx.x()] << " " << yCoords_[idx.y()]
                << "\n";
    }
  }
  // prep nextPinBox
  frMIdx xDim, yDim, zDim;
  getDim(xDim, yDim, zDim);
  FlexMazeIdx dstMazeIdx1(xDim - 1, yDim - 1, zDim - 1);
  FlexMazeIdx dstMazeIdx2(0, 0, 0);
  for (auto& ap : nextPin->getAccessPatterns()) {
    FlexMazeIdx mi = ap->getMazeIdx();
    dstMazeIdx1.set(std::min(dstMazeIdx1.x(), mi.x()),
                    std::min(dstMazeIdx1.y(), mi.y()),
                    std::min(dstMazeIdx1.z(), mi.z()));
    dstMazeIdx2.set(std::max(dstMazeIdx2.x(), mi.x()),
                    std::max(dstMazeIdx2.y(), mi.y()),
                    std::max(dstMazeIdx2.z(), mi.z()));
  }

  const bool trace = traceMazeSearch();
  unsigned long long expanded = 0;
  const auto attempt = [&](unsigned slack, frCost dominance_limit,
                           bool guide_only) {
    const ScopedGuideCorridor guide_scope(guide_only);
    TargetGeometry target;
    const auto target_mode = targetGeometryMode();
    const bool enable_target = target_mode && !ndr_ && !debug_ && !graphics_
        && heuristicWeightNumerator() == 2
        && drWorker_->getDRIter() < debugMazeIter
        && isValid(dstMazeIdx1.x(), dstMazeIdx1.y(), dstMazeIdx1.z())
        && isValid(dstMazeIdx2.x(), dstMazeIdx2.y(), dstMazeIdx2.z());
    if (enable_target) {
      target.lower = {xCoords_[dstMazeIdx1.x()], yCoords_[dstMazeIdx1.y()],
                      getZHeight(dstMazeIdx1.z())};
      target.upper = {xCoords_[dstMazeIdx2.x()], yCoords_[dstMazeIdx2.y()],
                      getZHeight(dstMazeIdx2.z())};
      target.verify = verifyTargetGeometry();
      if (useTargetSetHeuristic()) {
        target.points.reserve(nextPin->getAccessPatterns().size());
        for (const auto& ap : nextPin->getAccessPatterns()) {
          const auto mi = ap->getMazeIdx();
          if (isValid(mi.x(), mi.y(), mi.z())) {
            target.points.push_back({xCoords_[mi.x()], yCoords_[mi.y()],
                                     getZHeight(mi.z())});
          }
        }
        if (targetSetHeuristicMode() == 2) {
          target.buildTargetTree();
        }
      }
      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {
        const auto z = dstMazeIdx1.z();
        const auto layer_num = (z + 1) * 2;
        auto* tech = getTech();
        const auto* layer = tech->getLayer(layer_num);
        const bool along_x = !layer->isHorizontal();
        const bool one_track = along_x ? dstMazeIdx1.x() == dstMazeIdx2.x()
                                       : dstMazeIdx1.y() == dstMazeIdx2.y();
        if (one_track
            && (!router_cfg_->USENONPREFTRACKS || layer->isUnidirectional())) {
          target.tech = tech;
          target.rule_layer = z;
          target.along_x = along_x;
          target.lower_unavailable = layer_num - 2 < router_cfg_->BOTTOM_ROUTING_LAYER;
          target.upper_unavailable = layer_num + 2 > tech->getTopLayerNum();
          if (target_mode == 2) {
            target.forbidden.assign(along_x ? xDim : yDim, -1);
          }
        }
      }
    }
    const ScopedTargetGeometry target_scope(enable_target ? &target : nullptr);
    const OptionalDominance dominance(dominance_limit, trace);
    // Without NDR or graphics the queue comparison fully identifies an
    // expansion. Predecessor writes remain in their original location before
    // the insertion filter and the memo begins fresh for every retry.
    const bool compact_queue = useCompactWavefront();
    const bool compact_memo = useCompactMemo();
    const bool can_pack = (compact_queue || compact_memo)
        && xDim <= 65536 && yDim <= 65536 && zDim <= 256
        && std::ranges::all_of(connComps, [&](const FlexMazeIdx& seed) {
             return isValid(seed.x(), seed.y(), seed.z());
           });
    const ScopedWavefrontMemo memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace, compact_memo && can_pack);
    const ScopedBufferedWavefront buffered(
        !slack && !ndr_ && !debug_ && !graphics_
        && drWorker_->getDRIter() < debugMazeIter, trace,
        compact_queue && can_pack);
    const ScopedDegree2Profile degree2_profile(trace);
    const ScopedRuleMemo rule_memo(trace);
    const ScopedEdgeMemo edge_memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace);
    expanded = 0;
    wavefront_.cleanup();
    // init wavefront
    odb::Point currPt;
    for (auto& idx : connComps) {
      if (isDst(idx.x(), idx.y(), idx.z())) {
        path.emplace_back(idx.x(), idx.y(), idx.z());
        if (trace) {
          emitMazePath(path, true, expanded);
        }
        return true;
      }
      getPoint(currPt, idx.x(), idx.y());
      frCoord currDist = odb::Point::manhattanDistance(currPt, centerPt);
    if (useGoalDistanceTieBreak()) {
      currDist = distanceToTargetAxis(currPt.x(), xCoords_[dstMazeIdx1.x()],
                                      xCoords_[dstMazeIdx2.x()])
                 + distanceToTargetAxis(currPt.y(), yCoords_[dstMazeIdx1.y()],
                                        yCoords_[dstMazeIdx2.y()]);
    }
      FlexWavefrontGrid currGrid(
          idx.x(),
          idx.y(),
          idx.z(),
          std::numeric_limits<frCoord>::max(),
          std::numeric_limits<frCoord>::max(),
          true,
          std::numeric_limits<frCoord>::max(),
          currDist,
          0,
          getEstCost(idx, dstMazeIdx1, dstMazeIdx2, frDirEnum::UNKNOWN));
      if (ndr_ && router_cfg_->AUTO_TAPER_NDR_NETS) {
        auto it = mazeIdx2TaperBox.find(idx);
        if (it != mazeIdx2TaperBox.end()) {
          currGrid.setSrcTaperBox(it->second);
        }
      }
      if (debug_) {
        currGrid.setId(curr_id_++);
        printExpansion(currGrid, "Pushing");
      }
      queueWavefrontState(wavefront_, currGrid);
    }
    if (slack && !wavefront_.empty()) {
      const uint64_t seed_cost = wavefront_.top().getCost();
      frontier_limit_ = saturateWatermarkCost(seed_cost + seed_cost * slack / 4 + 1000);
    }
    const auto has_committed_predecessor = [&](const auto& state) {
      return getPrevAstarNodeDir({state.x(), state.y(), state.z()}) != frDirEnum::UNKNOWN;
    };
    const auto has_candidate = [&] {
      if (active_compact_wavefront) {
        return active_compact_wavefront->prepareTop(has_committed_predecessor);
      }
      if (active_buffered_wavefront) {
        return active_buffered_wavefront->prepareTop(has_committed_predecessor);
      }
      return !wavefront_.empty() && wavefront_.top().getCost() <= frontier_limit_;
    };
    while (has_candidate()) {
      auto currGrid = active_compact_wavefront ? active_compact_wavefront->top().unpack()
                      : active_buffered_wavefront ? active_buffered_wavefront->top()
                                                   : wavefront_.top();
      if (debug_) {
        printExpansion(currGrid, "Popping");
      }
      if (active_compact_wavefront) {
        active_compact_wavefront->pop();
      } else if (active_buffered_wavefront) {
        active_buffered_wavefront->pop();
      } else {
        wavefront_.pop();
      }
      if (dominance_limit && currGrid.getCost() > dominance_limit) {
        dominance.memo->abandoned = true;
        return false;
      }
      if (getPrevAstarNodeDir({currGrid.x(), currGrid.y(), currGrid.z()})
          != frDirEnum::UNKNOWN) {
        continue;
      }
      if (graphics_) {
        graphics_->searchNode(this, currGrid);
      }
      if (drWorker_->getDRIter() >= debugMazeIter) {
        std::cout << "Expanding " << currGrid.x() << " " << currGrid.y() << " "
                  << currGrid.z() << " coords: " << xCoords_[currGrid.x()] << " "
                  << yCoords_[currGrid.y()] << " cost " << currGrid.getCost()
                  << " g " << currGrid.getPathCost() << "\n";
      }
      if (isDst(currGrid.x(), currGrid.y(), currGrid.z())) {
        traceBackPath(currGrid, path, connComps, ccMazeIdx1, ccMazeIdx2);
        if (trace) {
          emitMazePath(path, true, expanded);
        }
        return true;
      }
      if (dominance.memo && dominance.memo->dominated(currGrid, trace)) {
        continue;
      }
      if (trace) {
        ++expanded;
      }
      // expand and update wavefront
      expandWavefront(
          currGrid, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);
    }
    if (trace && !slack && !dominance_limit) {
      emitMazePath(path, false, expanded);
    }
    return false;
  };
  const bool try_guide_first = useGuideCorridorFirst() && !ndr_ && !debug_
      && !graphics_ && wrong_way_watermark_multiplier_ == 1.0f
      && heuristicWeightNumerator() == 2
      && drWorker_->getDRIter() < debugMazeIter;
  if (try_guide_first) {
    const bool found = attempt(0, 0, true);
    if (trace) {
      std::fprintf(stderr, "HW2_DRT_GUIDE_CORRIDOR found=%d expanded=%llu\n",
                   found, expanded);
    }
    if (found) {
      return true;
    }
    resetPrevNodeDir();
  }
  // An attempt only pops priorities below a profitable and overflow-safe
  // cap. Bound one step and one estimate by geometry spans and maximum rule
  // multipliers. If a higher priority is reached, start from clean state.
  const auto dominanceLimit = [&]() -> frCost {
    constexpr uint64_t cap = std::numeric_limits<frCoord>::max();
    if (xCoords_.empty() || yCoords_.empty() || zHeights_.empty()
        || !std::ranges::is_sorted(zHeights_)) {
      return 0;
    }
    const auto x_span = uint64_t(int64_t{xCoords_.back()} - xCoords_.front());
    const auto y_span = uint64_t(int64_t{yCoords_.back()} - yCoords_.front());
    const auto z_span = uint64_t(int64_t{zHeights_.back()} - zHeights_.front());
    const auto span = std::max({x_span, y_span, z_span});
    if (span > cap) {
      return 0;
    }
    uint64_t max_width = 0;
    for (const auto layer_number : zCoords_) {
      const auto width = uint64_t(getTech()->getLayer(layer_number)->getMinWidth());
      max_width = std::max(max_width, width);
    }
    const uint64_t max_rule = std::max(ggDRCCost_, ggMarkerCost_);
    const uint64_t length_multiplier
        = 1 + uint64_t{router_cfg_->GRIDCOST} + ggDRCCost_ + ggMarkerCost_
          + ggFixedShapeCost_ + 10 * uint64_t{router_cfg_->GUIDECOST} + 4 * max_rule;
    const uint64_t blockage_multiplier = 20 * uint64_t{router_cfg_->BLOCKCOST};
    if (length_multiplier > cap || span > cap / length_multiplier
        || (blockage_multiplier && max_width > cap / blockage_multiplier)) {
      return 0;
    }
    const auto max_step = 1 + span * length_multiplier + max_width * blockage_multiplier;
    const auto max_estimate = x_span + y_span + z_span + 3 + 2 * max_rule * span;
    return max_step + max_estimate < cap ? static_cast<frCost>(cap - max_step - max_estimate) : 0;
  };
  if (dominanceSlotBits() && !ndr_ && !debug_ && !graphics_
      && wrong_way_watermark_multiplier_ == 1.0f
      && heuristicWeightNumerator() == 2 && !frontierSlackQuarters()
      && drWorker_->getDRIter() < debugMazeIter) {
    const auto limit = dominanceLimit();
    if (limit) {
      if (attempt(0, limit, false)) {
        return true;
      }
      resetPrevNodeDir();
    }
  }
  const unsigned slack = frontierSlackQuarters();
  // The heap comparator omits the taper pointer. With no NDR or graphics,
  // keys tied in every compared field have identical search behavior.
  if (slack && !ndr_ && !debug_ && !graphics_
      && heuristicWeightNumerator() == 2
      && drWorker_->getDRIter() < debugMazeIter) {
    const bool found = attempt(slack, 0, false);
    frontier_limit_ = std::numeric_limits<frCost>::max();
    if (trace) {
      std::fprintf(stderr, "HW2_DRT_FRONTIER_BOUNDED found=%d expanded=%llu\n", found, expanded);
    }
    if (found) {
      return true;
    }
    // An unsuccessful search has not touched the path or connected component.
    // Re-run without a limit and with the same clean predecessor state.
    resetPrevNodeDir();
  }
  return attempt(0, 0, false);
}

}  // namespace drt
