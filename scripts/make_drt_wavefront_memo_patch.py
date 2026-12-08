#!/usr/bin/env python3
"""Generate an opt-in filter for exactly equal, previously queued states."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
MEMO = r'''
namespace {
unsigned memoSlotBits()
{
  static const unsigned bits = [] {
    const char* mode = std::getenv("HW2_DRT_WAVEFRONT_MEMO");
    if (mode && mode[0] >= '1' && mode[0] <= '3' && mode[1] == '\0') {
      return 12u + 2u * static_cast<unsigned>(mode[0] - '1');
    }
    return 0u;
  }();
  return bits;
}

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
    if (slot.generation == generation_ && !(*slot.state < state)
        && !(state < *slot.state)) {
      if (trace_) {
        ++hits_;
      }
      return true;
    }
    slot.state = state;
    slot.generation = generation_;
    return false;
  }

  unsigned long long hits() const { return hits_; }

 private:
  struct Slot
  {
    std::optional<FlexWavefrontGrid> state;
    uint32_t generation = 0;
  };
  std::vector<Slot> slots_;
  unsigned shift_;
  uint32_t generation_ = 0;
  unsigned long long hits_ = 0;
  bool trace_ = false;
};

thread_local WavefrontMemo* active_wavefront_memo = nullptr;

class ScopedWavefrontMemo
{
 public:
  explicit ScopedWavefrontMemo(bool eligible, bool trace)
      : previous_(active_wavefront_memo), trace_(trace)
  {
    active_wavefront_memo = nullptr;
    const unsigned bits = memoSlotBits();
    if (eligible && bits) {
      thread_local WavefrontMemo storage(bits);
      storage.beginSearch(trace);
      active_wavefront_memo = &storage;
    }
  }

  ~ScopedWavefrontMemo()
  {
    if (trace_ && active_wavefront_memo) {
      std::fprintf(stderr, "HW2_DRT_WAVEFRONT_MEMO hits=%llu\n",
                   active_wavefront_memo->hits());
    }
    active_wavefront_memo = previous_;
  }

 private:
  WavefrontMemo* previous_;
  bool trace_;
};

bool unseenWavefront(const FlexWavefrontGrid& state)
{
  return !active_wavefront_memo || !active_wavefront_memo->alreadyQueued(state);
}
}  // namespace
'''


def update_source(src):
    src = replace_once(src, '#include <map>\n', '#include <map>\n#include <optional>\n')
    location = 'void FlexGridGraph::printExpansion('
    src = replace_once(src, location, MEMO + '\n' + location)
    old = 'if (nextWavefrontGrid.getCost() <= frontier_limit_) {'
    if src.count(old) != 2:
        raise ValueError('apply after the frontier limit patch')
    src = src.replace(old, 'if (nextWavefrontGrid.getCost() <= frontier_limit_\n'
                           '        && unseenWavefront(nextWavefrontGrid)) {')
    return replace_once(src, '  const auto attempt = [&](unsigned slack) {\n', '''  const auto attempt = [&](unsigned slack) {
    // Without NDR or graphics the queue comparison fully identifies an
    // expansion. Predecessor writes remain in their original location before
    // the insertion filter and the memo begins fresh for every retry.
    const ScopedWavefrontMemo memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace);
''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with the frontier limit applied')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
