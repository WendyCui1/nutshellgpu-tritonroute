#!/usr/bin/env python3
"""Construct each eligible child directly in the compact wavefront format."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

CONSTRUCTOR = '''  CompactWavefrontState(frMIdx x, frMIdx y, frMIdx z,
                        frCoord via_x, frCoord via_y, bool previous_via_up,
                        frCoord turn, frCoord distance, frCost path,
                        frCost score, unsigned history)
      : priority_((uint64_t{~score} << 32)
                  | (static_cast<uint32_t>(distance) ^ 0x7fffffffU)),
        coords_(uint64_t{static_cast<unsigned>(x)} << 32
                | uint64_t{static_cast<unsigned>(y)} << 16
                | uint64_t{static_cast<unsigned>(z)} << 8
                | (static_cast<unsigned>(previous_via_up) << 6)
                | (history & 63u)),
        path_cost_(path),
        turn_(turn),
        via_x_(via_x),
        via_y_(via_y)
  {
  }

  unsigned history() const { return coords_ & 63u; }

'''

MODE = r'''unsigned compactChildMode()
{
  static const unsigned mode = [] {
    const char* value = std::getenv("HW2_DRT_COMPACT_CHILD");
    if (value && (value[0] == '1' || value[0] == '2') && value[1] == '\0') {
      return static_cast<unsigned>(value[0] - '0');
    }
    return 0u;
  }();
  return mode;
}

'''

TOTAL = '''  const frCost total_cost
      = (wrong_way_watermark_multiplier_ != 1.0f
         || (heuristicWeightNumerator() > 2 && !debug_ && !graphics_
             && drWorker_->getDRIter() < debugMazeIter))
            ? addWatermarkCosts(nextPathCost, nextEstCost)
            : nextPathCost + nextEstCost;
'''

DIRECT = r'''  const auto packed_mode = compactChildMode();
  const auto oldest_dir = static_cast<frDirEnum>(previous_bits >> DIRBITSIZE);
  if (packed_mode && active_compact_wavefront && active_compact_memo
      && integer_traceback && edge_view && !currGrid.getSrcTaperBox()
      && (oldest_dir == frDirEnum::UNKNOWN || parent_trace)) {
    const auto history = static_cast<unsigned>((previous_bits << DIRBITSIZE)
                                                | static_cast<unsigned>(dir)) & 63u;
    const CompactWavefrontState child(gridX, gridY, gridZ, nextVLengthX, nextVLengthY,
                                      nextIsPrevViaUp, nextTLength, currDist,
                                      nextPathCost, total_cost, history);
    if (packed_mode == 2) {
      const FlexWavefrontGrid shadow(gridX, gridY, gridZ, nextVLengthX, nextVLengthY,
                                    nextIsPrevViaUp, nextTLength, currDist,
                                    nextPathCost, total_cost,
                                    std::bitset<WAVEFRONTBITSIZE>(history));
      if (!(child == CompactWavefrontState(shadow))) {
        std::fputs("Compact child encoding differs from the legacy child\n", stderr);
        std::abort();
      }
      thread_local bool checked = false;
      if (!checked) {
        std::fputs("HW2_DRT_COMPACT_CHILD active=1 verified=1\n", stderr);
        checked = true;
      }
    }
    // With a full history, the parent checked the same tail earlier in this
    // expansion. Its first eligible child still commits before memo filtering.
    if (oldest_dir != frDirEnum::UNKNOWN && !parent_trace->committed) {
      const auto& tail = parent_trace->tail;
      setPrevAstarNodeDir(tail.x(), tail.y(), tail.z(), oldest_dir);
      parent_trace->committed = true;
    }
    if (total_cost <= frontier_limit_ && !active_compact_memo->alreadyQueuedPacked(child)) {
      active_compact_wavefront->pushPacked(child);
    }
    return;
  }
'''


def update_source(source):
    source = replace_once(source, '  bool operator==(const CompactWavefrontState&)',
                          CONSTRUCTOR + '  bool operator==(const CompactWavefrontState&)')
    source = replace_once(source, 'bool useCompactMemo()', MODE + 'bool useCompactMemo()')
    source = replace_once(source, '''  bool alreadyQueued(const FlexWavefrontGrid& state)
  {
    auto key =''', '''  bool alreadyQueued(const FlexWavefrontGrid& state)
  {
    return alreadyQueuedState(state, State(state), state.getBackTraceBuffer().to_ullong());
  }

  bool alreadyQueuedPacked(const State& state)
    requires std::is_same_v<State, CompactWavefrontState>
  {
    return alreadyQueuedState(state, state, state.history());
  }

 private:
  template <typename Query>
  bool alreadyQueuedState(const Query& state, const State& key_state, uint64_t history)
  {
    auto key =''')
    source = replace_once(source, '    key ^= state.getBackTraceBuffer().to_ullong();',
                          '    key ^= history;')
    source = replace_once(source, '    const State key_state(state);\n', '')
    source = replace_once(source, '  unsigned long long hits() const { return hits_; }',
                          ' public:\n  unsigned long long hits() const { return hits_; }')
    source = replace_once(source, '''  void push(const FlexWavefrontGrid& state)
  {
    if (!direct_frontier_) {
      const State entry(state);''', '''  void push(const FlexWavefrontGrid& state)
  {
    pushPacked(State(state));
  }

  void pushPacked(const State& entry)
  {
    if (!direct_frontier_) {''')
    source = replace_once(source, '''    State next(state);
    if (!direct_) {
      direct_ = std::move(next);
    } else if (*direct_ < next) {
      pushBuffered(*direct_);
      *direct_ = std::move(next);
    } else {
      pushBuffered(next);
    }''', '''    if (!direct_) {
      direct_ = entry;
    } else if (*direct_ < entry) {
      pushBuffered(*direct_);
      *direct_ = entry;
    } else {
      pushBuffered(entry);
    }''')
    source = replace_once(source, '  const auto child_traceback = integer_traceback',
                          TOTAL + DIRECT + '  const auto child_traceback = integer_traceback')
    return replace_once(source, '''      (wrong_way_watermark_multiplier_ != 1.0f
       || (heuristicWeightNumerator() > 2 && !debug_ && !graphics_
           && drWorker_->getDRIter() < debugMazeIter))
          ? addWatermarkCosts(nextPathCost, nextEstCost)
          : nextPathCost + nextEstCost,''', '      total_cost,')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
