#!/usr/bin/env python3
"""Generate a guide-corridor-first maze-search experiment with full fallback."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once

RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

GUIDE_SCOPE = r"""bool useGuideCorridorFirst()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_GUIDE_CORRIDOR_FIRST");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

thread_local bool active_guide_corridor = false;

class ScopedGuideCorridor
{
 public:
  explicit ScopedGuideCorridor(bool active) : previous_(active_guide_corridor)
  {
    active_guide_corridor = active;
  }
  ~ScopedGuideCorridor() { active_guide_corridor = previous_; }

 private:
  bool previous_;
};

"""


def update_source(source):
    source = replace_once(source, 'unsigned heuristicWeightNumerator()',
                          GUIDE_SCOPE + 'unsigned heuristicWeightNumerator()')
    source = replace_once(
        source,
        "                           const EdgeView* edge_view)\n{\n  frCost nextEstCost, nextPathCost;\n",
        "                           const EdgeView* edge_view)\n{\n"
        "  if (active_guide_corridor\n"
        "      && !hasGuide(currGrid.x(), currGrid.y(), currGrid.z(), dir)) {\n"
        "    return;\n"
        "  }\n"
        "  frCost nextEstCost, nextPathCost;\n")
    source = replace_once(
        source,
        '  const auto attempt = [&](unsigned slack, frCost dominance_limit) {\n',
        '  const auto attempt = [&](unsigned slack, frCost dominance_limit,\n'
        '                           bool guide_only) {\n'
        '    const ScopedGuideCorridor guide_scope(guide_only);\n')
    source = replace_once(
        source,
        '  // An attempt only pops priorities below a profitable and overflow-safe\n',
        '  const bool try_guide_first = useGuideCorridorFirst() && !ndr_ && !debug_\n'
        '      && !graphics_ && wrong_way_watermark_multiplier_ == 1.0f\n'
        '      && heuristicWeightNumerator() == 2\n'
        '      && drWorker_->getDRIter() < debugMazeIter;\n'
        '  if (try_guide_first) {\n'
        '    const bool found = attempt(0, 0, true);\n'
        '    if (trace) {\n'
        '      std::fprintf(stderr, "HW2_DRT_GUIDE_CORRIDOR found=%d expanded=%llu\\n",\n'
        '                   found, expanded);\n'
        '    }\n'
        '    if (found) {\n'
        '      return true;\n'
        '    }\n'
        '    resetPrevNodeDir();\n'
        '  }\n'
        '  // An attempt only pops priorities below a profitable and overflow-safe\n')
    source = replace_once(source, 'if (attempt(0, limit)) {',
                          'if (attempt(0, limit, false)) {')
    source = replace_once(source, 'const bool found = attempt(slack, 0);',
                          'const bool found = attempt(slack, 0, false);')
    return replace_once(source, 'return attempt(0, 0);',
                        'return attempt(0, 0, false);')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
