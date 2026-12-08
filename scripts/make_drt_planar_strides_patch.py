#!/usr/bin/env python3
"""Compute planar neighbor indexes from the parent's layer strides."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


UNROLLED = r'''    static const bool planar_strides = [] {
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
'''


def update_source(src):
    anchor = '''    const auto immediate_reversal = static_cast<frDirEnum>(
        OPPOSITEDIR - static_cast<int>(currGrid.getLastDir()));
'''
    return replace_once(src, anchor, anchor + UNROLLED)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the compact memo patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
