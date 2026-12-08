#!/usr/bin/env python3
"""Generate independently gated TritonRoute maze experiments."""
import argparse
import difflib
from pathlib import Path


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

EARLY_REJECTION = '''  if constexpr (WAVEFRONTBUFFERSIZE == 2) {
    static const bool early_tail_rejection = [] {
      const char* enabled = std::getenv("HW2_DRT_EARLY_TAIL_REJECTION");
      return enabled && enabled[0] == '1' && enabled[1] == '\\0';
    }();
    if (early_tail_rejection && !debug_
        && drWorker_->getDRIter() < debugMazeIter) {
      const auto oldest_dir = static_cast<frDirEnum>(
          currGrid.getBackTraceBuffer().to_ulong() >> DIRBITSIZE);
      if (oldest_dir != frDirEnum::UNKNOWN) {
        // Reversing the new step returns to the current node. Reversing
        // its last step reaches the same tail as getTailIdx on the child.
        frMIdx tail_x = gridX, tail_y = gridY, tail_z = gridZ;
        getPrevGrid(tail_x, tail_y, tail_z, currGrid.getLastDir());
        const auto committed = getPrevAstarNodeDir({tail_x, tail_y, tail_z});
        if (committed != frDirEnum::UNKNOWN && committed != oldest_dir) {
          return;
        }
      }
    }
  }

'''

WEIGHT = '''
namespace {
unsigned heuristicWeightNumerator()
{
  static const unsigned numerator = [] {
    const char* value = std::getenv("HW2_DRT_HEURISTIC_NUMERATOR");
    if (value && value[0] >= '3' && value[0] <= '8' && value[1] == '\\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 2u;
  }();
  return numerator;
}

bool traceMazeSearch()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_TRACE_PATHS");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return enabled;
}

void emitMazePath(const std::vector<FlexMazeIdx>& path, bool found,
                  unsigned long long expanded)
{
  uint64_t digest = 14695981039346656037ULL;
  for (const auto& point : path) {
    for (int coordinate : {point.x(), point.y(), point.z()}) {
      digest = (digest ^ static_cast<uint32_t>(coordinate)) * 1099511628211ULL;
    }
  }
  std::fprintf(stderr, "HW2_MAZE_TRACE found=%d expanded=%llu points=%zu path=%016llx\\n",
               found, expanded, path.size(), static_cast<unsigned long long>(digest));
}
}  // namespace
'''


def replace_once(contents, old, new):
    if contents.count(old) != 1:
        raise ValueError(f'expected one unmodified site for {old!r}')
    return contents.replace(old, new, 1)


def generate(source, weighted=False):
    original = (source / RELATIVE).read_text()
    position = '  getNextGrid(gridX, gridY, gridZ, dir);\n\n  FlexMazeIdx nextIdx(gridX, gridY, gridZ);'
    if 'HW2_DRT_EARLY_TAIL_REJECTION' in original:
        raise ValueError('the expected unmodified expansion site is required')
    if 'if (getPrevAstarNodeDir(tailIdx) == frDirEnum::UNKNOWN' not in original:
        raise ValueError('the baseline tail-conflict check was not found')
    updated = replace_once(original, '#include <cstdint>\n', '#include <cstdint>\n#include <cstdlib>\n')
    updated = replace_once(updated, position, EARLY_REJECTION + position)
    if weighted:
        updated = replace_once(updated, '#include <cstdlib>\n', '#include <cstdio>\n#include <cstdlib>\n')
        debug = 'const int debugMazeIter = std::numeric_limits<int>::max();\n'
        updated = replace_once(updated, debug, debug + WEIGHT)
        score = 'wrong_way_watermark_multiplier_ != 1.0f\n          ? addWatermarkCosts(nextPathCost, nextEstCost)'
        updated = replace_once(updated, score, '''(wrong_way_watermark_multiplier_ != 1.0f
       || (heuristicWeightNumerator() > 2 && !debug_ && !graphics_
           && drWorker_->getDRIter() < debugMazeIter))
          ? addWatermarkCosts(nextPathCost, nextEstCost)''')
        estimate = '  return (minCostX + minCostY + minCostZ + bendCnt + forbiddenPenalty);'
        updated = replace_once(updated, estimate, '''  const unsigned numerator = heuristicWeightNumerator();
  if (numerator > 2 && !debug_ && !graphics_
      && drWorker_->getDRIter() < debugMazeIter) {
    // Use weights between 1.5 and 4 for an opt-in search-order experiment.
    // Scale only the distance estimate; preserve the via penalty itself.
    const uint64_t distance = static_cast<uint64_t>(minCostX) + minCostY + minCostZ;
    return saturateWatermarkCost(distance * numerator / 2 + bendCnt
                                 + std::max(forbiddenPenalty, 0));
  }
''' + estimate)
        seed = '  wavefront_.cleanup();\n  // init wavefront'
        updated = replace_once(updated, seed, '''  const bool trace = traceMazeSearch();
  unsigned long long expanded = 0;
  wavefront_.cleanup();
  // init wavefront''')
        coincident = '      path.emplace_back(idx.x(), idx.y(), idx.z());\n      return true;'
        updated = replace_once(updated, coincident, '''      path.emplace_back(idx.x(), idx.y(), idx.z());
      if (trace) {
        emitMazePath(path, true, expanded);
      }
      return true;''')
        traceback = '      traceBackPath(currGrid, path, connComps, ccMazeIdx1, ccMazeIdx2);\n      return true;'
        updated = replace_once(updated, traceback, '''      traceBackPath(currGrid, path, connComps, ccMazeIdx1, ccMazeIdx2);
      if (trace) {
        emitMazePath(path, true, expanded);
      }
      return true;''')
        final_search = '''    // expand and update wavefront
    expandWavefront(
        currGrid, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);
  }
  return false;'''
        updated = replace_once(updated, final_search, '''    if (trace) {
      ++expanded;
    }
    // expand and update wavefront
    expandWavefront(
        currGrid, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);
  }
  if (trace) {
    emitMazePath(path, false, expanded);
  }
  return false;''')
    return ''.join(difflib.unified_diff(original.splitlines(keepends=True),
                                        updated.splitlines(keepends=True),
                                        f'a/{RELATIVE}', f'b/{RELATIVE}'))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    parser.add_argument('--weighted', action='store_true')
    args = parser.parse_args()
    args.patch.write_text(generate(args.source, args.weighted))
