#!/usr/bin/env python3
"""Filter expanded-equivalent maze states with worse accumulated cost."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
DOMINANCE = r'''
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
'''

SAFE_LIMIT = r'''  // An attempt only pops priorities below a profitable and overflow-safe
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
'''


def update_source(src):
    location = 'void FlexGridGraph::printExpansion('
    src = replace_once(src, location, DOMINANCE + '\n' + location)
    src = replace_once(src, '  const auto attempt = [&](unsigned slack) {\n',
                       '  const auto attempt = [&](unsigned slack, frCost dominance_limit) {\n'
                       '    const OptionalDominance dominance(dominance_limit, trace);\n')
    src = replace_once(src, '''      if (getPrevAstarNodeDir({currGrid.x(), currGrid.y(), currGrid.z()})
''', '''      if (dominance_limit && currGrid.getCost() > dominance_limit) {
        dominance.memo->abandoned = true;
        return false;
      }
      if (getPrevAstarNodeDir({currGrid.x(), currGrid.y(), currGrid.z()})
''')
    src = replace_once(src, '''      if (trace) {
        ++expanded;
      }''', '''      if (dominance.memo && dominance.memo->dominated(currGrid, trace)) {
        continue;
      }
      if (trace) {
        ++expanded;
      }''')
    src = replace_once(src, '    if (trace && !slack) {\n',
                       '    if (trace && !slack && !dominance_limit) {\n')
    src = replace_once(src, '  const unsigned slack = frontierSlackQuarters();\n',
                       SAFE_LIMIT + '  const unsigned slack = frontierSlackQuarters();\n')
    src = replace_once(src, '    const bool found = attempt(slack);',
                       '    const bool found = attempt(slack, 0);')
    return replace_once(src, '  return attempt(0);', '  return attempt(0, 0);')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with the preceding maze experiments')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
