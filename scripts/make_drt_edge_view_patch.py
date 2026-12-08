#!/usr/bin/env python3
"""Reuse the validated neighbor's coordinates, index and length in A*."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


def update_header(src):
    src = replace_once(src, 'class FlexGridGraph\n{', '''class FlexGridGraph
{
  struct EdgeView
  {
    FlexMazeIdx destination;
    frMIdx source_index;
    frMIdx dest_index;
    frCoord length;
  };
''')
    for method in ('getNextPathCostImpl', 'getCostsImpl', 'getNextPathCost', 'getEstCost', 'expand'):
        start = src.index(f' {method}(')
        end = src.index(';', start)
        original = src[start:end]
        last_arg = original.rindex(')')
        last_line = original.rsplit('\n', 1)[-1]
        indent = last_line[:len(last_line) - len(last_line.lstrip())]
        updated = (original[:last_arg] + ',\n' + indent
                   + 'const EdgeView* edge_view = nullptr' + original[last_arg:])
        src = src[:start] + updated + src[end:]
    return src


def update_source(src):
    for method in ('getNextPathCostImpl', 'getCostsImpl', 'getNextPathCost', 'getEstCost', 'expand'):
        start = src.index(f'FlexGridGraph::{method}(')
        end = src.index(')', start)
        last_line = src[start:end].rsplit('\n', 1)[-1]
        indent = last_line[:len(last_line) - len(last_line.lstrip())]
        src = src[:end] + ',\n' + indent + 'const EdgeView* edge_view' + src[end:]
    src = replace_once(src, '''  getNextGrid(gridX, gridY, gridZ, dir);

  FlexMazeIdx nextIdx(gridX, gridY, gridZ);''', '''  if (edge_view) {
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
  FlexMazeIdx nextIdx(gridX, gridY, gridZ);''')
    start = src.index('  // vlength calculation')
    end = src.index('  const bool integer_traceback', start)
    region = src[start:end]
    needle = 'getEdgeLength(currGrid.x(), currGrid.y(), currGrid.z(), dir)'
    if region.count(needle) != 4:
        raise ValueError('unexpected number of legacy history length lookups')
    src = src[:start] + region.replace(needle, 'step_length()') + src[end:]
    src = replace_once(src, 'dstMazeIdx1, dstMazeIdx2, dir);\n    if (terms)',
                       'dstMazeIdx1, dstMazeIdx2, dir, edge_view);\n    if (terms)')
    src = replace_once(src, '  nextPathCost = getNextPathCost(currGrid, dir, route_with_jumpers);',
                       '  nextPathCost = getNextPathCost(currGrid, dir, route_with_jumpers, edge_view);')
    src = replace_once(src, '''    const auto source = getIdx(x, y, z);
    const auto immediate_reversal''', '''    static const bool reuse_edge = [] {
      const char* mode = std::getenv("HW2_DRT_REUSE_EDGE_VIEW");
      return mode && mode[0] == '1' && mode[1] == '\\0';
    }();
    const auto source = getIdx(x, y, z);
    const auto immediate_reversal''')
    src = replace_once(src, '''      if (!has_predecessor) {
        expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
               route_with_jumpers, shared);
      }''', '''      if (!has_predecessor) {
        if (reuse_edge) {
          const EdgeView view{{next_x, next_y, next_z}, source, dest,
                              getEdgeLength(x, y, z, dir)};
          expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
                 route_with_jumpers, shared, &view);
        } else {
          expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
                 route_with_jumpers, shared);
        }
      }''')
    src = replace_once(src, '''  auto edgeLength = getEdgeLength(gridX, gridY, gridZ, dir);
  getNextGrid(gridX, gridY, gridZ, dir);
  // bend cost''', '''  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);
  if (edge_view) {
    gridX = edge_view->destination.x();
    gridY = edge_view->destination.y();
    gridZ = edge_view->destination.z();
  } else {
    getNextGrid(gridX, gridY, gridZ, dir);
  }
  // bend cost''')
    for kind in ('true', 'false'):
        src = replace_once(src, f'getNextPathCostImpl<{kind}>(currGrid, dir, route_with_jumpers)',
                           f'getNextPathCostImpl<{kind}>(currGrid, dir, route_with_jumpers, edge_view)')
    src = replace_once(src, '  frCoord edgeLength = getEdgeLength(gridX, gridY, gridZ, dir);\n  // bending cost',
                       '''  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);
  // bending cost''')
    src = replace_once(src, 'useNDRCosts(currGrid), route_with_jumpers);\n    if (active_edge_terms)',
                       'useNDRCosts(currGrid), route_with_jumpers, edge_view);\n    if (active_edge_terms)')
    src = replace_once(src, '''    getNextGrid(next_x, next_y, next_z, dir);
    const auto next_idx = getIdx(next_x, next_y, next_z);''', '''    if (!edge_view) {
      getNextGrid(next_x, next_y, next_z, dir);
    }
    const auto next_idx = edge_view ? edge_view->dest_index : getIdx(next_x, next_y, next_z);''')
    src = replace_once(src, '    const Node& edge = positive ? nodes_[getIdx(gridX, gridY, gridZ)] : dst;',
                       '''    const Node& edge = positive
        ? nodes_[edge_view ? edge_view->source_index : getIdx(gridX, gridY, gridZ)]
        : dst;''')
    src = replace_once(src, '''  frCoord edgeLength = getEdgeLength(gridX, gridY, gridZ, dir);

  // increase cost''', '''  const auto edgeLength = edge_view ? edge_view->length
                                    : getEdgeLength(gridX, gridY, gridZ, dir);

  // increase cost''')
    return replace_once(src, '''    return getEdgeLength(gridX, gridY, gridZ, dir)
           + (gridCost''', '''    return (edge_view ? edge_view->length : getEdgeLength(gridX, gridY, gridZ, dir))
           + (gridCost''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the shared parent commit patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, 'src/drt/src/dr/FlexGridGraph.h', update_header)
                          + diff(args.source, RELATIVE, update_source))
