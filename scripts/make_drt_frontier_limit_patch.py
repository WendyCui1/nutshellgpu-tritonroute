#!/usr/bin/env python3
"""Generate a bounded-frontier trial with a restart on the original search."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


def update_header(src):
    src = replace_once(src, '#include <iostream>\n', '#include <iostream>\n#include <limits>\n')
    return replace_once(src, '  FlexWavefront wavefront_;', '''  FlexWavefront wavefront_;
  frCost frontier_limit_ = std::numeric_limits<frCost>::max();''')


def update_source(src):
    src = replace_once(src, 'bool traceMazeSearch()\n', '''unsigned frontierSlackQuarters()
{
  static const unsigned slack = [] {
    const char* value = std::getenv("HW2_DRT_FRONTIER_SLACK");
    if (value && value[0] >= '1' && value[0] <= '4' && value[1] == '\\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return slack;
}

bool traceMazeSearch()
''')
    src = replace_once(src, '      wavefront_.push(nextWavefrontGrid);\n    }\n  } else {', '''      // Commit the predecessor even if this candidate has a score above
      // the frontier limit. The unbounded search commits at insertion.
      if (nextWavefrontGrid.getCost() <= frontier_limit_) {
        wavefront_.push(nextWavefrontGrid);
      }
    }
  } else {''')
    src = replace_once(src, '    wavefront_.push(nextWavefrontGrid);\n  }\n  if (drWorker_', '''    if (nextWavefrontGrid.getCost() <= frontier_limit_) {
      wavefront_.push(nextWavefrontGrid);
    }
  }
  if (drWorker_''')
    begin = src.index('  unsigned long long expanded = 0;\n  wavefront_.cleanup();')
    end = src.index('  return false;\n}', src.index('  if (trace) {\n    emitMazePath(path, false, expanded);', begin))
    end += len('  return false;\n')
    search = src[begin:end]
    search = replace_once(search, '  while (!wavefront_.empty()) {', '''  if (slack && !wavefront_.empty()) {
    const uint64_t seed_cost = wavefront_.top().getCost();
    frontier_limit_ = saturateWatermarkCost(seed_cost + seed_cost * slack / 4 + 1000);
  }
  while (!wavefront_.empty() && wavefront_.top().getCost() <= frontier_limit_) {''')
    search = replace_once(search, '  if (trace) {\n    emitMazePath(path, false, expanded);',
                          '  if (trace && !slack) {\n    emitMazePath(path, false, expanded);')
    search = replace_once(search, '  unsigned long long expanded = 0;', '  expanded = 0;')
    wrapped = '  unsigned long long expanded = 0;\n  const auto attempt = [&](unsigned slack) {\n'
    wrapped += ''.join('  ' + line if line.strip() else line for line in search.splitlines(keepends=True))
    wrapped += '''  };
  const unsigned slack = frontierSlackQuarters();
  // The heap comparator omits the taper pointer. With no NDR or graphics,
  // keys tied in every compared field have identical search behavior.
  if (slack && !ndr_ && !debug_ && !graphics_
      && heuristicWeightNumerator() == 2
      && drWorker_->getDRIter() < debugMazeIter) {
    const bool found = attempt(slack);
    frontier_limit_ = std::numeric_limits<frCost>::max();
    if (trace) {
      std::fprintf(stderr, "HW2_DRT_FRONTIER_BOUNDED found=%d expanded=%llu\\n", found, expanded);
    }
    if (found) {
      return true;
    }
    // An unsuccessful search has not touched the path or connected component.
    // Re-run without a limit and with the same clean predecessor state.
    resetPrevNodeDir();
  }
  return attempt(0);
'''
    return src[:begin] + wrapped + src[end:]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with the maze experiment patch applied')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    prefix = 'src/drt/src/dr/FlexGridGraph'
    args.patch.write_text(diff(args.source, prefix + '.h', update_header)
                          + diff(args.source, prefix + '_maze.cpp', update_source))
