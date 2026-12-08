#!/usr/bin/env python3
"""Generate opt-in shared address calculations for TritonRoute edge costs."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
LOAD_COSTS = '''  bool gridCost, apCost, drcCost, markerCost, shapeCost, blockCost, guideCost;
  static const bool group_edge_loads = [] {
    const char* value = std::getenv("HW2_DRT_GROUP_EDGE_LOADS");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  if (group_edge_loads && !debug_ && !graphics_ && dir != frDirEnum::UNKNOWN) {
    // E/N/U store edge flags at the source. W/S/D use the opposite edge
    // stored at the destination. A guide lookup always uses the destination.
    frMIdx next_x = gridX, next_y = gridY, next_z = gridZ;
    getNextGrid(next_x, next_y, next_z, dir);
    const auto next_idx = getIdx(next_x, next_y, next_z);
    const Node& dst = nodes_[next_idx];
    const bool positive
        = dir == frDirEnum::E || dir == frDirEnum::N || dir == frDirEnum::U;
    const Node& edge = positive ? nodes_[getIdx(gridX, gridY, gridZ)] : dst;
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
'''


def update_source(original):
    if '#include <cstdlib>' not in original:
        original = replace_once(original, '#include <cstdint>\n',
                                '#include <cstdint>\n#include <cstdlib>\n')
    separate_loads = '''  bool gridCost = hasGridCost(gridX, gridY, gridZ, dir);
  bool apCost = hasApCost(gridX, gridY, gridZ, dir);
  bool drcCost = hasRouteShapeCostAdj(gridX, gridY, gridZ, dir, considerNDR);
  bool markerCost = hasMarkerCostAdj(gridX, gridY, gridZ, dir);
  bool shapeCost = hasFixedShapeCostAdj(gridX, gridY, gridZ, dir, considerNDR);
  bool blockCost = isBlocked(gridX, gridY, gridZ, dir);
  bool guideCost = hasGuide(gridX, gridY, gridZ, dir);
'''
    return replace_once(original, separate_loads, LOAD_COSTS)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
