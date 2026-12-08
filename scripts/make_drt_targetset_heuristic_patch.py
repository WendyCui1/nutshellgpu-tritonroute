#!/usr/bin/env python3
"""Generate an opt-in point-set target heuristic experiment patch."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

TARGET_FLAG = r'''bool useTargetSetHeuristic()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_SET_HEURISTIC");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

'''

POINT_ESTIMATE = r'''    if (useTargetSetHeuristic() && !target->points.empty()) {
      frCost best = std::numeric_limits<frCost>::max();
      for (const auto& point : target->points) {
        const TargetDistances point_distance{std::abs(x - point.x),
                                             std::abs(y - point.y),
                                             std::abs(z - point.z)};
        const auto estimate = static_cast<frCost>(
            targetGeometricEstimate(point_distance, dir));
        best = std::min(best, estimate);
      }
      target_estimate = best;
    } else {
      const TargetDistances distances{
          distanceToTargetAxis(x, target->lower.x, target->upper.x),
          distanceToTargetAxis(y, target->lower.y, target->upper.y),
          distanceToTargetAxis(z, target->lower.z, target->upper.z)};
      target_estimate = targetGeometricEstimate(distances, dir);
    }
'''


def update_source(source):
    source = replace_once(source,
                          'unsigned targetGeometryMode()',
                          TARGET_FLAG + 'unsigned targetGeometryMode()')
    source = replace_once(source,
                          '  std::vector<int8_t> forbidden;\n',
                          '  std::vector<int8_t> forbidden;\n'
                          '  std::vector<TargetDistances> points;\n')
    source = replace_once(source,
                          '''    const TargetDistances distances{
        distanceToTargetAxis(x, target->lower.x, target->upper.x),
        distanceToTargetAxis(y, target->lower.y, target->upper.y),
        distanceToTargetAxis(z, target->lower.z, target->upper.z)};
    target_estimate = targetGeometricEstimate(distances, dir);
''', POINT_ESTIMATE)
    source = replace_once(source,
                          '''      target.verify = verifyTargetGeometry();
      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {
''',
                          '''      target.verify = verifyTargetGeometry();
      if (useTargetSetHeuristic()) {
        target.points.reserve(nextPin->getAccessPatterns().size());
        for (const auto& ap : nextPin->getAccessPatterns()) {
          const auto mi = ap->getMazeIdx();
          if (isValid(mi.x(), mi.y(), mi.z())) {
            target.points.push_back({xCoords_[mi.x()], yCoords_[mi.y()],
                                     getZHeight(mi.z())});
          }
        }
      }
      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {
''')
    return source


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
