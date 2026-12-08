#!/usr/bin/env python3
"""Build five-flag edge penalty multipliers once per matching cost policy."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

TABLE = r'''struct EdgeCostMultipliers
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

'''

SETUP = '''    const auto edge_cost_mode = !ndr_ && !debug_ && !graphics_
                                  && drWorker_->getDRIter() < debugMazeIter
                                  && wrong_way_watermark_multiplier_ == 1.0f
                              ? edgeCostTableMode()
                              : 0;
    const ScopedEdgeCostTable edge_cost_scope(
        edge_cost_mode,
        {router_cfg_->GRIDCOST, ggDRCCost_, ggMarkerCost_, ggFixedShapeCost_,
         router_cfg_->GUIDECOST * (route_with_jumpers ? 10u : 1u)});
'''

EXACT_COST = r'''    const frCost block_penalty = blockCost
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
'''


def update_source(source):
    source = replace_once(source, '#include <algorithm>\n', '#include <algorithm>\n#include <array>\n')
    source = replace_once(source, 'struct TargetDistances\n', TABLE + 'struct TargetDistances\n')
    source = replace_once(source,
                          '    const ScopedTargetGeometry target_scope(enable_target ? &target : nullptr);\n',
                          '    const ScopedTargetGeometry target_scope(enable_target ? &target : nullptr);\n'
                          + SETUP)
    source = replace_once(source, '''  auto lNum = getLayerNum(currGrid.z());
  auto layer = getTech()->getLayer(lNum);''', '''  auto* layer = (!kWatermark && edge_view && active_edge_cost_table)
                    ? nullptr : getTech()->getLayer(getLayerNum(currGrid.z()));''')
    start = source.index('    // temporarily disable guideCost\n')
    end = source.index('  } else {\n    // Routing watermark:', start)
    return source[:start] + EXACT_COST + source[end:]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
