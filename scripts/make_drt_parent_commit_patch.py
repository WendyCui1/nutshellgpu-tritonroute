#!/usr/bin/env python3
"""Validate the one shared traceback tail before expanding sibling edges."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


def update_header(src):
    src = replace_once(src, '  void expand(FlexWavefrontGrid& currGrid,', '''  struct ParentTraceback
  {
    FlexMazeIdx tail;
    bool committed = false;
  };
  void expand(FlexWavefrontGrid& currGrid,''')
    return replace_once(src, '''              bool route_with_jumpers);
  bool hasAlignedUpDefTrack(''', '''              bool route_with_jumpers,
              ParentTraceback* parent_trace = nullptr);
  bool hasAlignedUpDefTrack(''')


def update_source(src):
    src = replace_once(src, '''                           bool route_with_jumpers)
{
  frCost nextEstCost, nextPathCost;''', '''                           bool route_with_jumpers,
                           ParentTraceback* parent_trace)
{
  frCost nextEstCost, nextPathCost;''')
    src = replace_once(src, '''  if (tailDir != frDirEnum::UNKNOWN) {
    if (integer_traceback) {''', '''  if (tailDir != frDirEnum::UNKNOWN) {
    if (parent_trace) {
      tailIdx = parent_trace->tail;
    } else if (integer_traceback) {''')
    src = replace_once(src, '''    if (getPrevAstarNodeDir(tailIdx) == frDirEnum::UNKNOWN
        || getPrevAstarNodeDir(tailIdx) == tailDir) {
      setPrevAstarNodeDir(tailIdx.x(), tailIdx.y(), tailIdx.z(), tailDir);''', '''    if (parent_trace || getPrevAstarNodeDir(tailIdx) == frDirEnum::UNKNOWN
        || getPrevAstarNodeDir(tailIdx) == tailDir) {
      if (!parent_trace || !parent_trace->committed) {
        setPrevAstarNodeDir(tailIdx.x(), tailIdx.y(), tailIdx.z(), tailDir);
        if (parent_trace) {
          parent_trace->committed = true;
        }
      }''')
    src = replace_once(src, '''    const auto x = currGrid.x(), y = currGrid.y(), z = currGrid.z();
    const auto source = getIdx(x, y, z);''', '''    const auto x = currGrid.x(), y = currGrid.y(), z = currGrid.z();
    static const bool shared_parent_commit = [] {
      const char* mode = std::getenv("HW2_DRT_SHARED_PARENT_COMMIT");
      return mode && mode[0] == '1' && mode[1] == '\\0';
    }();
    ParentTraceback parent_trace;
    ParentTraceback* shared = nullptr;
    if (shared_parent_commit && useIntegerTraceback()
        && drWorker_->getDRIter() < debugMazeIter) {
      const auto direction = static_cast<frDirEnum>(
          currGrid.getBackTraceBuffer().to_ulong() >> DIRBITSIZE);
      if (direction != frDirEnum::UNKNOWN) {
        auto tx = x, ty = y, tz = z;
        getPrevGrid(tx, ty, tz, currGrid.getLastDir());
        parent_trace.tail.set(tx, ty, tz);
        const auto previous = getPrevAstarNodeDir(parent_trace.tail);
        if (previous != frDirEnum::UNKNOWN && previous != direction) {
          return;
        }
        parent_trace.committed = previous == direction;
        // An unknown tail is still written inside the first eligible child.
        // Later children cannot commit a different direction for this tail.
        shared = &parent_trace;
      }
    }
    const auto source = getIdx(x, y, z);''')
    return replace_once(src, '''        expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt, route_with_jumpers);''',
                        '''        expand(currGrid, dir, dstMazeIdx1, dstMazeIdx2, centerPt,
               route_with_jumpers, shared);''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the compact wavefront patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, 'src/drt/src/dr/FlexGridGraph.h', update_header)
                          + diff(args.source, RELATIVE, update_source))
