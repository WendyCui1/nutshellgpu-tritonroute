#!/usr/bin/env python3
"""Hoist exact target bounds and same-layer via predicates out of A* edges."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

GEOMETRY = r'''struct TargetDistances
{
  frCoord x, y, z;
};

frCoord distanceToTargetAxis(frCoord coordinate, frCoord lower, frCoord upper)
{
  return std::max({lower - coordinate, coordinate - upper, 0});
}

frCoord targetGeometricEstimate(TargetDistances distance, frDirEnum dir)
{
  int bends = 0;
  if (dir != frDirEnum::UNKNOWN) {
    bends = (distance.x != 0) + (distance.y != 0) + (distance.z != 0);
    if (dir == frDirEnum::E || dir == frDirEnum::W) {
      bends -= distance.x != 0;
    } else if (dir == frDirEnum::N || dir == frDirEnum::S) {
      bends -= distance.y != 0;
    } else if (dir == frDirEnum::U || dir == frDirEnum::D) {
      bends -= distance.z != 0;
    }
  }
  return distance.x + distance.y + distance.z + bends;
}

unsigned targetGeometryMode()
{
  static const unsigned enabled = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_GEOMETRY");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return enabled;
}

bool verifyTargetGeometry()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_VERIFY_TARGET_GEOMETRY");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

struct TargetGeometry
{
  TargetDistances lower{}, upper{};
  frTechObject* tech = nullptr;
  frMIdx rule_layer = -1;
  bool along_x = false;
  bool lower_unavailable = false;
  bool upper_unavailable = false;
  bool verify = false;
  unsigned checks = 0;
  // These entries cannot outlive one attempt. A pin change may change both
  // the gap and the layer used by the predicate.
  std::vector<int8_t> forbidden;

  bool isForbidden(frMIdx x, frMIdx y, frMIdx z,
                   frCoord physical_x, frCoord physical_y)
  {
    if (z != rule_layer) {
      return false;
    }
    const auto index = along_x ? x : y;
    auto* entry = forbidden.empty() ? nullptr : &forbidden[index];
    if (entry && *entry >= 0) {
      return *entry != 0;
    }
    const auto gap = along_x ? std::abs(physical_x - lower.x)
                             : std::abs(physical_y - lower.y);
    const bool blocked = gap
        && (lower_unavailable || tech->isVia2ViaForbiddenLen(
                rule_layer - 1, false, false, along_x, gap))
        && (upper_unavailable || tech->isVia2ViaForbiddenLen(
                rule_layer + 1, true, true, along_x, gap));
    if (entry) {
      *entry = blocked;
    }
    return blocked;
  }
};

thread_local TargetGeometry* active_target_geometry = nullptr;

class ScopedTargetGeometry
{
 public:
  explicit ScopedTargetGeometry(TargetGeometry* geometry)
      : previous_(active_target_geometry)
  {
    active_target_geometry = geometry;
  }

  ~ScopedTargetGeometry()
  {
    if (active_target_geometry && active_target_geometry->verify) {
      std::fprintf(stderr, "HW2_DRT_TARGET_GEOMETRY checked=%u\n",
                   active_target_geometry->checks);
    }
    active_target_geometry = previous_;
  }

 private:
  TargetGeometry* previous_;
};

'''

FAST_ESTIMATE = r'''  frCost target_estimate = 0;
  if (auto* target = active_target_geometry) {
    const auto x = xCoords_[gridX], y = yCoords_[gridY];
    const auto z = getZHeight(gridZ);
    const TargetDistances distances{
        distanceToTargetAxis(x, target->lower.x, target->upper.x),
        distanceToTargetAxis(y, target->lower.y, target->upper.y),
        distanceToTargetAxis(z, target->lower.z, target->upper.z)};
    target_estimate = targetGeometricEstimate(distances, dir);
    if (target->isForbidden(gridX, gridY, gridZ, x, y)) {
      const frCoord penalty = drWorker_->getDRIter() >= 3
                                  ? 2 * ggMarkerCost_ * edgeLength
                                  : 2 * ggDRCCost_ * edgeLength;
      target_estimate += penalty;
    }
    if (!target->verify) {
      return target_estimate;
    }
  }
'''

TARGET_SETUP = r'''    TargetGeometry target;
    const auto target_mode = targetGeometryMode();
    const bool enable_target = target_mode && !ndr_ && !debug_ && !graphics_
        && heuristicWeightNumerator() == 2
        && drWorker_->getDRIter() < debugMazeIter
        && isValid(dstMazeIdx1.x(), dstMazeIdx1.y(), dstMazeIdx1.z())
        && isValid(dstMazeIdx2.x(), dstMazeIdx2.y(), dstMazeIdx2.z());
    if (enable_target) {
      target.lower = {xCoords_[dstMazeIdx1.x()], yCoords_[dstMazeIdx1.y()],
                      getZHeight(dstMazeIdx1.z())};
      target.upper = {xCoords_[dstMazeIdx2.x()], yCoords_[dstMazeIdx2.y()],
                      getZHeight(dstMazeIdx2.z())};
      target.verify = verifyTargetGeometry();
      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {
        const auto z = dstMazeIdx1.z();
        const auto layer_num = (z + 1) * 2;
        auto* tech = getTech();
        const auto* layer = tech->getLayer(layer_num);
        const bool along_x = !layer->isHorizontal();
        const bool one_track = along_x ? dstMazeIdx1.x() == dstMazeIdx2.x()
                                       : dstMazeIdx1.y() == dstMazeIdx2.y();
        if (one_track
            && (!router_cfg_->USENONPREFTRACKS || layer->isUnidirectional())) {
          target.tech = tech;
          target.rule_layer = z;
          target.along_x = along_x;
          target.lower_unavailable = layer_num - 2 < router_cfg_->BOTTOM_ROUTING_LAYER;
          target.upper_unavailable = layer_num + 2 > tech->getTopLayerNum();
          if (target_mode == 2) {
            target.forbidden.assign(along_x ? xDim : yDim, -1);
          }
        }
      }
    }
    const ScopedTargetGeometry target_scope(enable_target ? &target : nullptr);
'''


def update_source(source):
    source = replace_once(source, 'unsigned heuristicWeightNumerator()',
                          GEOMETRY + 'unsigned heuristicWeightNumerator()')
    source = replace_once(source, '  // bend cost\n  int bendCnt = 0;',
                          FAST_ESTIMATE + '  // bend cost\n  int bendCnt = 0;')
    source = replace_once(
        source, '  return (minCostX + minCostY + minCostZ + bendCnt + forbiddenPenalty);',
        r'''  const auto estimate = static_cast<frCost>(
      minCostX + minCostY + minCostZ + bendCnt + forbiddenPenalty);
  if (auto* target = active_target_geometry) {
    ++target->checks;
    if (estimate != target_estimate) {
      std::fprintf(stderr, "Target geometry mismatch (%d,%d,%d): %u != %u\n",
                   gridX, gridY, gridZ, target_estimate, estimate);
      std::abort();
    }
  }
  return estimate;''')
    return replace_once(source,
                        '    const OptionalDominance dominance(dominance_limit, trace);\n',
                        TARGET_SETUP
                        + '    const OptionalDominance dominance(dominance_limit, trace);\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
