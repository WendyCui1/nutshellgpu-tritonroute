#!/usr/bin/env python3
"""Generate a shared grid index for maze neighbor eligibility checks."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
INDEXED = r'''  static const bool indexed_neighbors = [] {
    const char* mode = std::getenv("HW2_DRT_INDEXED_NEIGHBORS");
    return mode && mode[0] == '1' && mode[1] == '\0';
  }();
  if (indexed_neighbors && !ndr_ && !debug_ && !graphics_) {
    const auto x = currGrid.x(), y = currGrid.y(), z = currGrid.z();
    const auto source = getIdx(x, y, z);
    const auto immediate_reversal = static_cast<frDirEnum>(
        OPPOSITEDIR - static_cast<int>(currGrid.getLastDir()));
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
        expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);
      }
    }
    return;
  }
'''


def update_source(src):
    return replace_once(src, '  for (const auto dir : frDirEnumAll) {\n'
                            '    if (isExpandable(currGrid, dir)) {',
                         INDEXED + '  for (const auto dir : frDirEnumAll) {\n'
                                   '    if (isExpandable(currGrid, dir)) {')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with byte predecessor storage available')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
