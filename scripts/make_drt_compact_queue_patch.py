#!/usr/bin/env python3
"""Compress a bucketed maze priority queue without changing its order."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
COMPACT = r'''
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
'''


def update_header(src):
    return replace_once(src, '  frCost getCost() const { return cost_; }',
                        '  frCost getCost() const { return cost_; }\n'
                        '  frCoord getDistance() const { return dist_; }')


def update_source(src):
    src = replace_once(src, '#include <bitset>', '#include <bit>\n#include <bitset>')
    src = replace_once(src, 'class BufferedWavefront\n{',
                       COMPACT + '\ntemplate <typename State>\nclass BufferedWavefront\n{')
    for old, new in (
        ('pending_[bucket].push_back(state);', 'pending_[bucket].emplace_back(state);'),
        ('heap_.push_back(state);', 'heap_.emplace_back(state);'),
        ('const FlexWavefrontGrid& top() const { return heap_.front(); }',
         'const State& top() const { return heap_.front(); }'),
        ('std::vector<FlexWavefrontGrid> heap_;', 'std::vector<State> heap_;'),
        ('std::map<frCost, std::vector<FlexWavefrontGrid>> pending_;',
         'std::map<frCost, std::vector<State>> pending_;'),
    ):
        src = replace_once(src, old, new)
    src = replace_once(src, 'thread_local BufferedWavefront* active_buffered_wavefront = nullptr;',
                       '''thread_local BufferedWavefront<FlexWavefrontGrid>* active_buffered_wavefront = nullptr;
thread_local BufferedWavefront<CompactWavefrontState>* active_compact_wavefront = nullptr;''')
    src = replace_once(src, '''  explicit ScopedBufferedWavefront(bool eligible, bool trace)
      : previous_(active_buffered_wavefront)
  {
    active_buffered_wavefront = nullptr;
    const unsigned shift = wavefrontBucketShift();
    if (eligible && shift) {
      thread_local BufferedWavefront storage(shift);
      storage.reset(trace);
      active_buffered_wavefront = &storage;
    }''', '''  explicit ScopedBufferedWavefront(bool eligible, bool trace, bool compact)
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
    }''')
    src = replace_once(src, '''    active_buffered_wavefront = previous_;
  }

 private:
  BufferedWavefront* previous_;''', '''    active_buffered_wavefront = previous_;
    if (active_compact_wavefront) {
      active_compact_wavefront->finish();
    }
    active_compact_wavefront = previous_compact_;
  }

 private:
  BufferedWavefront<FlexWavefrontGrid>* previous_;
  BufferedWavefront<CompactWavefrontState>* previous_compact_;''')
    src = replace_once(src, '''  if (active_buffered_wavefront) {
    active_buffered_wavefront->push(state);''', '''  if (active_compact_wavefront) {
    active_compact_wavefront->push(state);
  } else if (active_buffered_wavefront) {
    active_buffered_wavefront->push(state);''')
    src = replace_once(src, '''        && drWorker_->getDRIter() < debugMazeIter, trace);''', '''        && drWorker_->getDRIter() < debugMazeIter, trace,
        useCompactWavefront() && xDim <= 65536 && yDim <= 65536 && zDim <= 256
            && std::ranges::all_of(connComps, [&](const FlexMazeIdx& seed) {
                 return isValid(seed.x(), seed.y(), seed.z());
               }));''')
    src = replace_once(src, '[&](const FlexWavefrontGrid& state) {',
                       '[&](const auto& state) {')
    src = replace_once(src, '''    while (active_buffered_wavefront
               ? active_buffered_wavefront->prepareTop(has_committed_predecessor)
               : (!wavefront_.empty() && wavefront_.top().getCost() <= frontier_limit_)) {
      auto currGrid = active_buffered_wavefront ? active_buffered_wavefront->top()
                                               : wavefront_.top();''', '''    const auto has_candidate = [&] {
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
                                                   : wavefront_.top();''')
    return replace_once(src, '''      if (active_buffered_wavefront) {
        active_buffered_wavefront->pop();''', '''      if (active_compact_wavefront) {
        active_compact_wavefront->pop();
      } else if (active_buffered_wavefront) {
        active_buffered_wavefront->pop();''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the integer traceback patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, 'src/drt/src/dr/FlexWavefront.h', update_header)
                          + diff(args.source, RELATIVE, update_source))
