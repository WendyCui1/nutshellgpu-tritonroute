#!/usr/bin/env python3
"""Reuse immutable per-edge cost terms within one maze search."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
CACHE = r'''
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
'''


def update_source(src):
    location = 'void FlexGridGraph::printExpansion('
    src = replace_once(src, location, CACHE + '\n' + location)
    estimate = '''  nextEstCost
      = getEstCost(FlexMazeIdx(currGrid.x(), currGrid.y(), currGrid.z()),
                   dstMazeIdx1,
                   dstMazeIdx2,
                   dir);
  nextPathCost = getNextPathCost(currGrid, dir, route_with_jumpers);'''
    src = replace_once(src, estimate, '''  EdgeMemoEntry* terms = active_edge_memo
                           ? &active_edge_memo->lookup(
                               getIdx(currGrid.x(), currGrid.y(), currGrid.z()), dir)
                           : nullptr;
  if (terms && terms->ready) {
    nextEstCost = terms->estimate;
  } else {
    nextEstCost = getEstCost({currGrid.x(), currGrid.y(), currGrid.z()},
                             dstMazeIdx1, dstMazeIdx2, dir);
    if (terms) {
      terms->estimate = nextEstCost;
    }
  }
  // The history-dependent penalties remain in getNextPathCost. Only the
  // static costs for this edge and the current target are shared.
  if (terms) {
    active_edge_terms = terms;
  }
  nextPathCost = getNextPathCost(currGrid, dir, route_with_jumpers);
  if (terms) {
    active_edge_terms = nullptr;
  }''')
    cost = '''  nextPathCost += getCostsImpl<kWatermark>(gridX,
                                           gridY,
                                           gridZ,
                                           dir,
                                           layer,
                                           useNDRCosts(currGrid),
                                           route_with_jumpers);'''
    src = replace_once(src, cost, '''  if (active_edge_terms && active_edge_terms->ready) {
    nextPathCost += active_edge_terms->base_cost;
  } else {
    const auto base = getCostsImpl<kWatermark>(gridX, gridY, gridZ, dir, layer,
                                               useNDRCosts(currGrid), route_with_jumpers);
    if (active_edge_terms) {
      active_edge_terms->base_cost = base;
      active_edge_terms->ready = true;
    }
    nextPathCost += base;
  }''')
    return replace_once(src, '''    expanded = 0;
    wavefront_.cleanup();''', '''    const ScopedEdgeMemo edge_memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace);
    expanded = 0;
    wavefront_.cleanup();''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with the preceding maze experiments')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
