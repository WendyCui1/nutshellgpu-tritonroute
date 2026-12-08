#!/usr/bin/env python3
"""Generate an opt-in exact-history fast-forward through straight degree-2 planar corridors."""
import argparse
import re
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once

RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

FAST_FORWARD = r'''  static const bool long_edge_fast_forward = [] {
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
'''

def update_source(source):
    source = replace_once(
        source,
        '  // update wavefront buffer\n',
        FAST_FORWARD + '  // update wavefront buffer\n')
    pattern = (r'if \(nextWavefrontGrid\.getCost\(\) <= frontier_limit_\s*'
               r'&& unseenWavefront\(nextWavefrontGrid\)\) \{\s*'
               r'queueWavefrontState\(wavefront_, nextWavefrontGrid\);\s*\}')
    replacement = ('''if (nextWavefrontGrid.getCost() <= frontier_limit_) {
        if (!fast_forward_corridor(nextWavefrontGrid)
            && unseenWavefront(nextWavefrontGrid)) {
          queueWavefrontState(wavefront_, nextWavefrontGrid);
        }
      }''')
    source, count = re.subn(pattern, replacement, source)
    if count != 2:
        raise ValueError(f'expected two queue insertion sites, found {count}')
    return source


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))

