// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2019-2025, The OpenROAD Authors

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <bitset>
#include <chrono>
#include <cmath>
#include <queue>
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
// Diagnostic only: an on-demand reverse Dijkstra field for one recorded search.
struct SearchPotential {
  int nx=0, ny=0;
  std::vector<uint64_t> distance;
  frCost estimate(frMIdx x, frMIdx y, frMIdx z, frCost path, frCost original) const {
    const auto value=distance[(z*ny+y)*nx+x];
    const auto limit=std::numeric_limits<frCost>::max()-path;
    if (value>limit || original>limit) return original;
    return std::max(original,static_cast<frCost>(value));
  }
};
thread_local SearchPotential* diagnostic_potential=nullptr;
struct EdgeCostMultipliers
{
  void update(const std::array<frCost, 5>& weights)
  {
    multipliers[0] = 1;
    for (unsigned mask = 1; mask < multipliers.size(); ++mask) {
      multipliers[mask] = multipliers[mask & (mask - 1)]
                         + weights[std::countr_zero(mask)];
    }
  }

  frCost cost(frCost length, bool grid, bool drc, bool marker, bool shape,
              bool in_guide, frCost blockage) const
  {
    const unsigned mask = static_cast<unsigned>(grid)
                          | (static_cast<unsigned>(drc) << 1)
                          | (static_cast<unsigned>(marker) << 2)
                          | (static_cast<unsigned>(shape) << 3)
                          | (static_cast<unsigned>(!in_guide) << 4);
    // frCost operations take place modulo the same unsigned word size.
    return length * multipliers[mask] + blockage;
  }

 private:
  std::array<frCost, 32> multipliers{};
};

unsigned edgeCostTableMode()
{
  static const unsigned mode = [] {
    const char* value = std::getenv("HW2_DRT_EDGE_COST_TABLE");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return mode;
}

thread_local const EdgeCostMultipliers* active_edge_cost_table = nullptr;

class ScopedEdgeCostTable
{
 public:
  ScopedEdgeCostTable(unsigned mode, const std::array<frCost, 5>& weights)
      : previous_(active_edge_cost_table)
  {
    active_edge_cost_table = nullptr;
    if (mode != 0) {
      table_.emplace().update(weights);
      active_edge_cost_table = &*table_;
    }
  }

  ~ScopedEdgeCostTable() { active_edge_cost_table = previous_; }

 private:
  const EdgeCostMultipliers* previous_;
  std::optional<EdgeCostMultipliers> table_;
};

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

  CompactWavefrontState(frMIdx x, frMIdx y, frMIdx z,
                        frCoord via_x, frCoord via_y, bool previous_via_up,
                        frCoord turn, frCoord distance, frCost path,
                        frCost score, unsigned history)
      : priority_((uint64_t{~score} << 32)
                  | (static_cast<uint32_t>(distance) ^ 0x7fffffffU)),
        coords_(uint64_t{static_cast<unsigned>(x)} << 32
                | uint64_t{static_cast<unsigned>(y)} << 16
                | uint64_t{static_cast<unsigned>(z)} << 8
                | (static_cast<unsigned>(previous_via_up) << 6)
                | (history & 63u)),
        path_cost_(path),
        turn_(turn),
        via_x_(via_x),
        via_y_(via_y)
  {
  }

  unsigned history() const { return coords_ & 63u; }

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

unsigned compactChildMode()
{
  static const unsigned mode = [] {
    const char* value = std::getenv("HW2_DRT_COMPACT_CHILD");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return mode;
}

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
    return alreadyQueuedState(state, State(state), state.getBackTraceBuffer().to_ullong());
  }

  bool alreadyQueuedPacked(const State& state)
    requires std::is_same_v<State, CompactWavefrontState>
  {
    return alreadyQueuedState(state, state, state.history());
  }

 private:
  template <typename Query>
  bool alreadyQueuedState(const Query& state, const State& key_state, uint64_t history)
  {
    auto key = uint64_t{static_cast<uint32_t>(state.x())} * 0xd1342543de82ef95ULL
               + uint64_t{static_cast<uint32_t>(state.y())} * 0xc6bc279692b5cc83ULL
               + uint64_t{static_cast<uint32_t>(state.z())} * 0x9e3779b97f4a7c15ULL
               + uint64_t{state.getCost()} * 0x94d049bb133111ebULL;
    key ^= history;
    key = (key ^ (key >> 31)) * 0xbf58476d1ce4e5b9ULL;
    auto& slot = slots_[key >> shift_];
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

 public:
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



// This file format is shared with tools/drt_frontier_replay.cu. The capture
// stores every actual insertion and pop with the complete comparison key.
class FrontierCapture
{
 public:
  explicit FrontierCapture(const char* path) : file_(std::fopen(path, "wb"))
  {
    if (file_) {
      constexpr uint32_t header[] = {0x51545244u, 2u, sizeof(Event)};
      failed_ = std::fwrite(header, sizeof(header), 1, file_) != 1;
    }
  }

  ~FrontierCapture()
  {
    if (file_) {
      const uint32_t footer[] = {0, searches_, written_, empty_, outside_limit_};
      if (!failed_) {
        failed_ = std::fwrite(footer, sizeof(footer), 1, file_) != 1;
      }
      if (std::fclose(file_) != 0 || failed_) {
        std::fputs("HW2_DRT_FRONTIER_CAPTURE write_failed=1\n", stderr);
      }
    }
  }

  void reset()
  {
    events_.clear();
    skipped_ = false;
  }

  void append(uint32_t op, const CompactWavefrontState& state)
  {
    if (!file_ || failed_ || skipped_) {
      return;
    }
    const auto remaining = limit_ > used_ + sizeof(uint32_t) ? limit_ - used_ - sizeof(uint32_t) : 0;
    if (events_.size() >= remaining / sizeof(Event)) {
      skipped_ = true;
      events_.clear();
      return;
    }
    events_.push_back({op, 0u, state});
  }

  void finish()
  {
    ++searches_;
    if (skipped_) {
      ++outside_limit_;
    } else if (events_.empty()) {
      ++empty_;
    } else {
      const auto size = static_cast<uint32_t>(events_.size());
      failed_ = std::fwrite(&size, sizeof(size), 1, file_) != 1
                || std::fwrite(events_.data(), sizeof(Event), size, file_) != size;
      used_ += sizeof(size) + size * sizeof(Event);
      ++written_;
    }
  }

 private:
  struct Event
  {
    uint32_t op;
    uint32_t reserved;
    CompactWavefrontState state;
  };
  static_assert(sizeof(Event) == 40);
  static_assert(std::is_trivially_copyable_v<Event>);
  static constexpr std::size_t limit_ = 512u * 1024 * 1024;
  std::vector<Event> events_;
  std::size_t used_ = 0;
  uint32_t searches_ = 0;
  uint32_t written_ = 0;
  uint32_t empty_ = 0;
  uint32_t outside_limit_ = 0;
  std::FILE* file_;
  bool skipped_ = false;
  bool failed_ = false;
};

FrontierCapture* captureFrontier(bool direct_frontier)
{
  static const char* path = std::getenv("HW2_DRT_FRONTIER_CAPTURE");
  if (!path || path[0] == '\0' || direct_frontier) {
    return nullptr;
  }
  const char* stale = std::getenv("HW2_DRT_BUCKET_STALE");
  if (stale && stale[0] == '1' && stale[1] == '\0') {
    return nullptr;
  }
  static std::atomic_flag capture_owner = ATOMIC_FLAG_INIT;
  thread_local const bool owner = !capture_owner.test_and_set();
  if (!owner) {
    return nullptr;
  }
  static FrontierCapture capture(path);
  return &capture;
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
  static_assert(Shift >= 6 && Shift <= 12);
  static constexpr unsigned size = 1u << Shift;

 public:
  bool empty() const { return groups_ == 0; }

  void clear()
  {
    auto groups = groups_;
    while (groups) {
      const auto group = std::countr_zero(groups);
      groups &= groups - 1;
      auto bins = occupied_[group];
      while (bins) {
        const auto offset = std::countr_zero(bins);
        bins &= bins - 1;
        bins_[64 * group + offset].clear();
      }
      occupied_[group] = 0;
    }
    groups_ = 0;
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
    auto groups = groups_;
    while (groups) {
      const auto group = std::countr_zero(groups);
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
        groups_ &= ~(uint64_t{1} << group);
      }
      if (groups_) {
        const auto next_group = std::countr_zero(groups_);
        first_ = 64 * next_group + std::countr_zero(occupied_[next_group]);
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
      occupied_[group] |= uint64_t{1} << (index & 63);
      groups_ |= uint64_t{1} << group;
      first_ = std::min(first_, index);
    }
    bin.push_back(state);
    return bin;
  }

  std::array<std::vector<State>, size> bins_;
  std::array<uint64_t, size / 64> occupied_{};
  uint64_t groups_ = 0;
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
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      capture_ = captureFrontier(direct_frontier_);
      if (capture_) {
        capture_->reset();
      }
    }
  }

  void push(const FlexWavefrontGrid& state)
  {
    pushPacked(State(state));
  }

  void pushPacked(const State& entry)
  {
    if (!direct_frontier_) {
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        if (capture_) {
          capture_->append(0, entry);
        }
      }
      pushBuffered(entry);
      return;
    }
    if (!direct_) {
      direct_ = entry;
    } else if (*direct_ < entry) {
      pushBuffered(*direct_);
      *direct_ = entry;
    } else {
      pushBuffered(entry);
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
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (capture_) {
        capture_->append(1, top());
      }
    }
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
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (capture_) {
        capture_->finish();
      }
    }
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
  FrontierCapture* capture_ = nullptr;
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
  if (diagnostic_potential)
    nextEstCost=diagnostic_potential->estimate(gridX,gridY,gridZ,nextPathCost,nextEstCost);
  odb::Point currPt;
  getPoint(currPt, gridX, gridY);
  frCoord currDist = odb::Point::manhattanDistance(currPt, centerPt);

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
  const frCost total_cost
      = (wrong_way_watermark_multiplier_ != 1.0f
         || (heuristicWeightNumerator() > 2 && !debug_ && !graphics_
             && drWorker_->getDRIter() < debugMazeIter))
            ? addWatermarkCosts(nextPathCost, nextEstCost)
            : nextPathCost + nextEstCost;
  const auto packed_mode = compactChildMode();
  const auto oldest_dir = static_cast<frDirEnum>(previous_bits >> DIRBITSIZE);
  if (packed_mode && active_compact_wavefront && active_compact_memo
      && integer_traceback && edge_view && !currGrid.getSrcTaperBox()
      && (oldest_dir == frDirEnum::UNKNOWN || parent_trace)) {
    const auto history = static_cast<unsigned>((previous_bits << DIRBITSIZE)
                                                | static_cast<unsigned>(dir)) & 63u;
    const CompactWavefrontState child(gridX, gridY, gridZ, nextVLengthX, nextVLengthY,
                                      nextIsPrevViaUp, nextTLength, currDist,
                                      nextPathCost, total_cost, history);
    if (packed_mode == 2) {
      const FlexWavefrontGrid shadow(gridX, gridY, gridZ, nextVLengthX, nextVLengthY,
                                    nextIsPrevViaUp, nextTLength, currDist,
                                    nextPathCost, total_cost,
                                    std::bitset<WAVEFRONTBITSIZE>(history));
      if (!(child == CompactWavefrontState(shadow))) {
        std::fputs("Compact child encoding differs from the legacy child\n", stderr);
        std::abort();
      }
      thread_local bool checked = false;
      if (!checked) {
        std::fputs("HW2_DRT_COMPACT_CHILD active=1 verified=1\n", stderr);
        checked = true;
      }
    }
    // With a full history, the parent checked the same tail earlier in this
    // expansion. Its first eligible child still commits before memo filtering.
    if (oldest_dir != frDirEnum::UNKNOWN && !parent_trace->committed) {
      const auto& tail = parent_trace->tail;
      setPrevAstarNodeDir(tail.x(), tail.y(), tail.z(), oldest_dir);
      parent_trace->committed = true;
    }
    if (total_cost <= frontier_limit_ && !active_compact_memo->alreadyQueuedPacked(child)) {
      active_compact_wavefront->pushPacked(child);
    }
    return;
  }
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
      total_cost,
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
      if (nextWavefrontGrid.getCost() <= frontier_limit_
        && unseenWavefront(nextWavefrontGrid)) {
        queueWavefrontState(wavefront_, nextWavefrontGrid);
      }
    }
  } else {
    // add to wavefront
    if (debug_) {
      nextWavefrontGrid.setId(curr_id_++);
      nextWavefrontGrid.setParentId(currGrid.getId());
      printExpansion(nextWavefrontGrid, "Pushing");
    }
    if (nextWavefrontGrid.getCost() <= frontier_limit_
        && unseenWavefront(nextWavefrontGrid)) {
      queueWavefrontState(wavefront_, nextWavefrontGrid);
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
    const TargetDistances distances{
        distanceToTargetAxis(x, target->lower.x, target->upper.x),
        distanceToTargetAxis(y, target->lower.y, target->upper.y),
        distanceToTargetAxis(z, target->lower.z, target->upper.z)};
    target_estimate = targetGeometricEstimate(distances, dir);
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
                || getTech()->isVia2ViaForbiddenLen(
                    gridZ - 1, false, false, false, gap, ndr_))
            && (layerNum + 2 > getTech()->getTopLayerNum()
                || getTech()->isVia2ViaForbiddenLen(
                    gridZ + 1, true, true, false, gap, ndr_))) {
          isForbidden = true;
        }
      } else if (!isH && dstMazeIdx1.x() == dstMazeIdx2.x()) {
        auto gap = abs(nextPoint.x() - dstPoint1.x());
        if (gap
            && (layerNum - 2 < router_cfg_->BOTTOM_ROUTING_LAYER
                || getTech()->isVia2ViaForbiddenLen(
                    gridZ - 1, false, false, true, gap, ndr_))
            && (layerNum + 2 > getTech()->getTopLayerNum()
                || getTech()->isVia2ViaForbiddenLen(
                    gridZ + 1, true, true, true, gap, ndr_))) {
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
  auto* layer = (!kWatermark && edge_view && active_edge_cost_table)
                    ? nullptr : getTech()->getLayer(getLayerNum(currGrid.z()));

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
          = getTech()->isVia2ViaForbiddenLen(gridZ,
                                             !(currGrid.isPrevViaUp()),
                                             !isCurrViaUp,
                                             false,
                                             currVLengthY,
                                             ndr_);
      // check only x
    } else if (currVLengthX > 0 && currVLengthY == 0) {
      isForbiddenVia2Via
          = getTech()->isVia2ViaForbiddenLen(gridZ,
                                             !(currGrid.isPrevViaUp()),
                                             !isCurrViaUp,
                                             true,
                                             currVLengthX,
                                             ndr_);
      // check both x and y
    } else {
      if (getTech()->isVia2ViaPRL(gridZ,
                                  !(currGrid.isPrevViaUp()),
                                  !isCurrViaUp,
                                  false,
                                  currVLengthY)
          || getTech()->isVia2ViaPRL(gridZ,
                                     !(currGrid.isPrevViaUp()),
                                     !isCurrViaUp,
                                     true,
                                     currVLengthX)) {
        isForbiddenVia2Via
            = getTech()->isVia2ViaForbiddenLen(gridZ,
                                               !(currGrid.isPrevViaUp()),
                                               !isCurrViaUp,
                                               false,
                                               currVLengthY,
                                               ndr_)
              || getTech()->isVia2ViaForbiddenLen(gridZ,
                                                  !(currGrid.isPrevViaUp()),
                                                  !isCurrViaUp,
                                                  true,
                                                  currVLengthX,
                                                  ndr_);
      } else {
        isForbiddenVia2Via
            = getTech()->isVia2ViaForbiddenLen(gridZ,
                                               !(currGrid.isPrevViaUp()),
                                               !isCurrViaUp,
                                               false,
                                               currVLengthY,
                                               ndr_)
              && getTech()->isVia2ViaForbiddenLen(gridZ,
                                                  !(currGrid.isPrevViaUp()),
                                                  !isCurrViaUp,
                                                  true,
                                                  currVLengthX,
                                                  ndr_);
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
        if (getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, true, tLength, ndr_)) {
          isForbiddenTLen = true;
        }
      } else if (currDir == frDirEnum::S || currDir == frDirEnum::N) {
        tLength = currGrid.getTLength();
        if (getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, false, tLength, ndr_)) {
          isForbiddenTLen = true;
        }
      }
      // curr is a planar turn
    } else {
      isTLengthViaUp = currGrid.isPrevViaUp();
      if (currDir == frDirEnum::W || currDir == frDirEnum::E) {
        currGrid.getVLength(tLength, tLengthDummy);
        if (getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, true, tLength, ndr_)) {
          isForbiddenTLen = true;
        }
      } else if (currDir == frDirEnum::S || currDir == frDirEnum::N) {
        currGrid.getVLength(tLengthDummy, tLength);
        if (getTech()->isViaForbiddenTurnLen(
                gridZ, !isTLengthViaUp, false, tLength, ndr_)) {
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
    const frCost block_penalty = blockCost
                                    ? router_cfg_->BLOCKCOST
                                          * (layer ? layer : getTech()->getLayer(
                                                               getLayerNum(gridZ)))->getMinWidth()
                                          * 20
                                    : 0;
    frCost table_value = 0;
    const bool use_table = edge_view && active_edge_cost_table;
    if (use_table) {
      table_value = active_edge_cost_table->cost(edgeLength, gridCost || apCost,
                                                 drcCost, markerCost, shapeCost,
                                                 guideCost, block_penalty);
      if (edgeCostTableMode() == 1) {
        return table_value;
      }
    }
    const frCost reference = edgeLength
           + (gridCost || apCost ? router_cfg_->GRIDCOST * edgeLength : 0)
           + (drcCost ? ggDRCCost_ * edgeLength : 0)
           + (markerCost ? ggMarkerCost_ * edgeLength : 0)
           + (shapeCost ? ggFixedShapeCost_ * edgeLength : 0)
           + block_penalty
           + (!guideCost ? (router_cfg_->GUIDECOST * jumper_cost) * edgeLength : 0);
    if (use_table) {
      if (table_value != reference) {
        std::fprintf(stderr, "Edge cost table mismatch: %u != %u\n", table_value, reference);
        std::abort();
      }
      thread_local bool reported = false;
      if (!reported) {
        std::fputs("HW2_DRT_EDGE_COST_TABLE active=1 verified=1\n", stderr);
        reported = true;
      }
    }
    return reference;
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
  const auto attempt = [&](unsigned slack, frCost dominance_limit) {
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
    const auto edge_cost_mode = !ndr_ && !debug_ && !graphics_
                                  && drWorker_->getDRIter() < debugMazeIter
                                  && wrong_way_watermark_multiplier_ == 1.0f
                              ? edgeCostTableMode()
                              : 0;
    const ScopedEdgeCostTable edge_cost_scope(
        edge_cost_mode,
        {router_cfg_->GRIDCOST, ggDRCCost_, ggMarkerCost_, ggFixedShapeCost_,
         router_cfg_->GUIDECOST * (route_with_jumpers ? 10u : 1u)});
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
    const ScopedEdgeMemo edge_memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace);
    expanded = 0;
    wavefront_.cleanup();
    static thread_local unsigned probe_call=0;
    unsigned call=++probe_call;
    static const unsigned selected=[] {
      const char* value=std::getenv("HW2_DRT_POTENTIAL_CALL");
      return value ? static_cast<unsigned>(std::stoul(value)) : 0u;
    }();
    SearchPotential field;
    struct ProbeScope {
      SearchPotential* saved;
      ~ProbeScope(){diagnostic_potential=saved;}
    } scope{diagnostic_potential};
    diagnostic_potential=nullptr;
    const bool selected_call=call==selected && !ndr_ && !slack && !dominance_limit
                             && wrong_way_watermark_multiplier_==1.0f;
    if (selected_call && std::getenv("HW2_DRT_USE_POTENTIAL")) {
      auto start=std::chrono::steady_clock::now();
      field.nx=xDim; field.ny=yDim;
      const int plane=xDim*yDim;
      field.distance.assign(static_cast<size_t>(plane)*zDim,UINT64_MAX);
      using Entry=std::pair<uint64_t,int>;
      std::priority_queue<Entry,std::vector<Entry>,std::greater<Entry>> queue;
      for(int z=0;z<zDim;++z)
        for(int y=0;y<yDim;++y)
          for(int x=0;x<xDim;++x)
            if (isDst(x,y,z)) {
              int i=z*plane+y*xDim+x;
              field.distance[i]=0;
              queue.emplace(0,i);
            }
      while(!queue.empty()) {
        const auto [cost,i]=queue.top();
        queue.pop();
        if (cost!=field.distance[i]) continue;
        const frMIdx x=i%xDim,y=i/xDim%yDim,z=i/plane;
        for (const auto dir : frDirEnumAll) {
          auto nx=x,ny=y,nz=z;
          getPrevGrid(nx,ny,nz,dir);
          if (!isValid(nx,ny,nz) || !hasEdge(nx,ny,nz,dir)) continue;
          const auto edge=getCosts(nx,ny,nz,dir,getTech()->getLayer(getLayerNum(nz)),
                                   false,route_with_jumpers);
          // Preserve the complete width of the static field.
          const uint64_t relaxed=cost+edge;
          const int j=nz*plane+ny*xDim+nx;
          if (relaxed<field.distance[j]) {
            field.distance[j]=relaxed;
            queue.emplace(relaxed,j);
          }
        }
      }
      uint64_t best=UINT64_MAX;
      for(const auto& seed:connComps)
        best=std::min(best,field.distance[(seed.z()*yDim+seed.y())*xDim+seed.x()]);
      std::fprintf(stderr,"HW2_GUIDANCE_FIELD call=%u nodes=%zu best=%llu setup_ms=%.3f\n",
                   call,field.distance.size(),static_cast<unsigned long long>(best),
                   std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count());
      diagnostic_potential=&field;
    }
    const auto routing_start=selected_call ? std::chrono::steady_clock::now()
                                           : std::chrono::steady_clock::time_point{};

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
      auto seed_estimate=getEstCost(idx,dstMazeIdx1,dstMazeIdx2,frDirEnum::UNKNOWN);
      if (diagnostic_potential)
        seed_estimate=field.estimate(idx.x(),idx.y(),idx.z(),0,seed_estimate);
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
          seed_estimate);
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
        if(selected_call) std::fprintf(stderr,
            "HW2_GUIDANCE_SEARCH call=%u guided=%d expanded=%llu path_cost=%u maze_ms=%.3f\n",
            call,diagnostic_potential!=nullptr,expanded,currGrid.getPathCost(),
            std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-routing_start).count());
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
      if (attempt(0, limit)) {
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
    const bool found = attempt(slack, 0);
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
  return attempt(0, 0);
}

}  // namespace drt
