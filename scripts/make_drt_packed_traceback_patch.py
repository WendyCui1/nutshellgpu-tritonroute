#!/usr/bin/env python3
"""Use integer operations for the small wavefront direction buffer."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
UTIL = r'''
namespace {
bool useIntegerTraceback()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_INTEGER_TRACEBACK");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return DIRBITSIZE == 3 && WAVEFRONTBUFFERSIZE == 2 && enabled;
}
}  // namespace
'''


def update_source(src):
    loc = 'void FlexGridGraph::printExpansion('
    src = replace_once(src, loc, UTIL + '\n' + loc)
    src = replace_once(src, '  FlexWavefrontGrid nextWavefrontGrid(\n', '''  const bool integer_traceback = useIntegerTraceback() && !debug_;
  const auto previous_buffer = currGrid.getBackTraceBuffer();
  const auto previous_bits = integer_traceback ? previous_buffer.to_ulong() : 0;
  const auto child_traceback = integer_traceback
      ? std::bitset<WAVEFRONTBITSIZE>((previous_bits << DIRBITSIZE)
                                        | static_cast<unsigned>(dir))
      : previous_buffer;
  FlexWavefrontGrid nextWavefrontGrid(
''')
    src = replace_once(src, '      currGrid.getBackTraceBuffer());', '      child_traceback);')
    src = replace_once(src, '  auto tailDir = nextWavefrontGrid.shiftAddBuffer(dir);', '''  const auto tailDir = integer_traceback
                           ? static_cast<frDirEnum>(previous_bits >> DIRBITSIZE)
                           : nextWavefrontGrid.shiftAddBuffer(dir);''')
    src = replace_once(src, '''  auto tailIdx = getTailIdx(nextIdx, nextWavefrontGrid);
  if (tailDir != frDirEnum::UNKNOWN) {
''', '''  FlexMazeIdx tailIdx;
  if (!integer_traceback) {
    tailIdx = getTailIdx(nextIdx, nextWavefrontGrid);
  }
  if (tailDir != frDirEnum::UNKNOWN) {
    if (integer_traceback) {
      auto tail_x = currGrid.x(), tail_y = currGrid.y(), tail_z = currGrid.z();
      getPrevGrid(tail_x, tail_y, tail_z, currGrid.getLastDir());
      tailIdx.set(tail_x, tail_y, tail_z);
    }
''')
    src = replace_once(src, '''  auto backTraceBuffer = currGrid.getBackTraceBuffer();
  for (int i = 0; i < WAVEFRONTBUFFERSIZE; ++i) {
    // current grid is src''', '''  auto backTraceBuffer = currGrid.getBackTraceBuffer();
  const bool integer_traceback = useIntegerTraceback() && !debug_;
  auto traceback_bits = integer_traceback ? backTraceBuffer.to_ulong() : 0;
  constexpr unsigned direction_mask = (1u << DIRBITSIZE) - 1;
  for (int i = 0; i < WAVEFRONTBUFFERSIZE; ++i) {
    // current grid is src''')
    return replace_once(src, '''    currDir = getLastDir(backTraceBuffer);
    backTraceBuffer >>= DIRBITSIZE;''', '''    if (integer_traceback) {
      currDir = static_cast<frDirEnum>(traceback_bits & direction_mask);
      traceback_bits >>= DIRBITSIZE;
    } else {
      currDir = getLastDir(backTraceBuffer);
      backTraceBuffer >>= DIRBITSIZE;
    }''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the state-dominance patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
