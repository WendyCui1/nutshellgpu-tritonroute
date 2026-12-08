#!/usr/bin/env python3
"""Add opt-in counts for popped maze states on straight degree-2 corridors."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once

RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

PROFILE = r'''struct Degree2Profile
{
  unsigned long long popped = 0;
  unsigned long long degree2 = 0;
  unsigned long long straight_degree2 = 0;
};

thread_local Degree2Profile* active_degree2_profile = nullptr;

class ScopedDegree2Profile
{
 public:
  explicit ScopedDegree2Profile(bool trace) : previous_(active_degree2_profile)
  {
    static const bool enabled = [] {
      const char* value = std::getenv("HW2_DRT_PROFILE_DEGREE2");
      return value && value[0] == '1' && value[1] == '\0';
    }();
    active_degree2_profile = nullptr;
    if (enabled) {
      stats_ = Degree2Profile{};
      active_degree2_profile = &stats_;
      trace_ = trace;
    }
  }
  ~ScopedDegree2Profile()
  {
    if (active_degree2_profile && trace_) {
      std::fprintf(stderr,
                   "HW2_DRT_DEGREE2 popped=%llu degree2=%llu straight=%llu\\n",
                   stats_.popped, stats_.degree2, stats_.straight_degree2);
    }
    active_degree2_profile = previous_;
  }

 private:
  Degree2Profile stats_{};
  Degree2Profile* previous_;
  bool trace_ = false;
};

'''

INCREMENT = r'''  if (active_degree2_profile) {
    auto& profile = *active_degree2_profile;
    ++profile.popped;
    unsigned degree = 0;
    for (const auto dir : frDirEnumAll) {
      degree += hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), dir);
    }
    if (degree == 2) {
      ++profile.degree2;
      const auto last = currGrid.getLastDir();
      if (last != frDirEnum::UNKNOWN) {
        const auto reverse_dir = static_cast<frDirEnum>(
            OPPOSITEDIR - static_cast<int>(last));
        if (hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), last)
            && hasEdge(currGrid.x(), currGrid.y(), currGrid.z(), reverse_dir)) {
          ++profile.straight_degree2;
        }
      }
    }
  }
'''

def update_source(source):
    source = replace_once(source, 'struct EdgeMemoEntry\n{', PROFILE + 'struct EdgeMemoEntry\n{')
    source = replace_once(source, '    const ScopedRuleMemo rule_memo(trace);\n',
                          '    const ScopedDegree2Profile degree2_profile(trace);\n'
                          '    const ScopedRuleMemo rule_memo(trace);\n')
    source = replace_once(source,
                          '                                    bool route_with_jumpers)\n{\n  static const bool indexed_neighbors',
                          '                                    bool route_with_jumpers)\n{\n' + INCREMENT
                          + '  static const bool indexed_neighbors')
    return source

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))

