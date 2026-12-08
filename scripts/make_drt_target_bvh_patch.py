#!/usr/bin/env python3
"""Generate exact branch-and-bound evaluation for target access-point sets."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once

RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

MODE = r'''unsigned targetSetHeuristicMode()
{
  static const unsigned mode = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_SET_HEURISTIC");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return mode;
}

bool useTargetSetHeuristic()
{
  return targetSetHeuristicMode() != 0;
}

'''

TREE = r'''  struct TreeNode
  {
    TargetDistances lower{}, upper{};
    unsigned begin = 0, end = 0;
    int left = -1, right = -1;
  };
  std::vector<TreeNode> tree;

  void buildTargetTree()
  {
    tree.clear();
    std::sort(points.begin(), points.end(), [](const auto& a, const auto& b) {
      if (a.x != b.x) return a.x < b.x;
      if (a.y != b.y) return a.y < b.y;
      return a.z < b.z;
    });
    if (points.empty()) return;
    auto build = [&](auto&& self, unsigned begin, unsigned end) -> int {
      TreeNode node;
      node.begin = begin;
      node.end = end;
      node.lower = {std::numeric_limits<frCoord>::max(),
                    std::numeric_limits<frCoord>::max(),
                    std::numeric_limits<frCoord>::max()};
      node.upper = {std::numeric_limits<frCoord>::lowest(),
                    std::numeric_limits<frCoord>::lowest(),
                    std::numeric_limits<frCoord>::lowest()};
      for (unsigned i = begin; i < end; ++i) {
        const auto& p = points[i];
        node.lower = {std::min(node.lower.x, p.x),
                      std::min(node.lower.y, p.y),
                      std::min(node.lower.z, p.z)};
        node.upper = {std::max(node.upper.x, p.x),
                      std::max(node.upper.y, p.y),
                      std::max(node.upper.z, p.z)};
      }
      const int index = static_cast<int>(tree.size());
      tree.push_back(node);
      if (end - begin <= 4) return index;
      const unsigned middle = begin + (end - begin) / 2;
      const int left = self(self, begin, middle);
      const int right = self(self, middle, end);
      tree[index].left = left;
      tree[index].right = right;
      return index;
    };
    build(build, 0, points.size());
  }

  frCoord targetSetEstimate(frCoord x, frCoord y, frCoord z, frDirEnum dir) const
  {
    if (tree.empty()) return std::numeric_limits<frCoord>::max();
    frCoord best = std::numeric_limits<frCoord>::max();
    const auto bound = [&](const TreeNode& node) {
      return targetGeometricEstimate(
          {distanceToTargetAxis(x, node.lower.x, node.upper.x),
           distanceToTargetAxis(y, node.lower.y, node.upper.y),
           distanceToTargetAxis(z, node.lower.z, node.upper.z)}, dir);
    };
    auto query = [&](auto&& self, int index) -> void {
      const auto& node = tree[index];
      if (bound(node) >= best) return;
      if (node.left < 0) {
        for (unsigned i = node.begin; i < node.end; ++i) {
          const auto& p = points[i];
          best = std::min(best, targetGeometricEstimate(
              {std::abs(x - p.x), std::abs(y - p.y), std::abs(z - p.z)}, dir));
        }
        return;
      }
      const auto left_bound = bound(tree[node.left]);
      const auto right_bound = bound(tree[node.right]);
      if (left_bound <= right_bound) {
        self(self, node.left);
        self(self, node.right);
      } else {
        self(self, node.right);
        self(self, node.left);
      }
    };
    query(query, 0);
    return best;
  }

'''


def update_source(source):
    old_mode = r'''bool useTargetSetHeuristic()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_TARGET_SET_HEURISTIC");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

'''
    source = replace_once(source, old_mode, MODE)
    source = replace_once(source, '  std::vector<TargetDistances> points;\n',
                          '  std::vector<TargetDistances> points;\n' + TREE)
    source = replace_once(source,
                          '    if (useTargetSetHeuristic() && !target->points.empty()) {\n',
                          '    if (targetSetHeuristicMode() == 2 && !target->tree.empty()) {\n'
                          '      target_estimate = target->targetSetEstimate(x, y, z, dir);\n'
                          '    } else if (useTargetSetHeuristic() && !target->points.empty()) {\n')
    old_build = ('            target.points.push_back({xCoords_[mi.x()], yCoords_[mi.y()],\n'
                 '                                     getZHeight(mi.z())});\n'
                 '          }\n'
                 '        }\n'
                 '      }\n'
                 '      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {\n')
    new_build = ('            target.points.push_back({xCoords_[mi.x()], yCoords_[mi.y()],\n'
                 '                                     getZHeight(mi.z())});\n'
                 '          }\n'
                 '        }\n'
                 '        if (targetSetHeuristicMode() == 2) {\n'
                 '          target.buildTargetTree();\n'
                 '        }\n'
                 '      }\n'
                 '      if (dstMazeIdx1.z() == dstMazeIdx2.z()) {\n')
    source = replace_once(source, old_build, new_build)
    return source


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))

