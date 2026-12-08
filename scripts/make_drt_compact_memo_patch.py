#!/usr/bin/env python3
"""Store memo comparison keys in the same lossless form as queue entries."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


def update_source(src):
    start = src.index('bool useCompactWavefront()')
    end = src.index('bool useDirectFrontier()', start)
    compact = src[start:end]
    src = src[:start] + src[end:]
    compact = replace_once(compact, '  bool operator<(const CompactWavefrontState& other) const',
                           '''  bool operator==(const CompactWavefrontState&) const = default;

  bool operator<(const CompactWavefrontState& other) const''')
    compact += '''bool useCompactMemo()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_COMPACT_MEMO");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return DIRBITSIZE == 3 && WAVEFRONTBUFFERSIZE == 2 && enabled;
}

'''
    src = replace_once(src, 'class WavefrontMemo\n{',
                       compact + 'template <typename State>\nclass WavefrontMemo\n{')
    src = replace_once(src, '''    if (slot.generation == generation_ && !(*slot.state < state)
        && !(state < *slot.state)) {''', '''    const State key_state(state);
    const bool equal = slot.generation == generation_ && [&] {
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        return *slot.state == key_state;
      } else {
        return !(*slot.state < state) && !(state < *slot.state);
      }
    }();
    if (equal) {''')
    src = replace_once(src, '''    slot.state = state;
    slot.generation = generation_;''', '''    slot.state = key_state;
    slot.generation = generation_;''')
    src = replace_once(src, '    std::optional<FlexWavefrontGrid> state;',
                       '    std::optional<State> state;')
    src = replace_once(src, 'thread_local WavefrontMemo* active_wavefront_memo = nullptr;',
                       '''thread_local WavefrontMemo<FlexWavefrontGrid>* active_wavefront_memo = nullptr;
thread_local WavefrontMemo<CompactWavefrontState>* active_compact_memo = nullptr;''')
    src = replace_once(src, '''  explicit ScopedWavefrontMemo(bool eligible, bool trace)
      : previous_(active_wavefront_memo), trace_(trace)
  {
    active_wavefront_memo = nullptr;
    const unsigned bits = memoSlotBits();
    if (eligible && bits) {
      thread_local WavefrontMemo storage(bits);
      storage.beginSearch(trace);
      active_wavefront_memo = &storage;
    }''', '''  explicit ScopedWavefrontMemo(bool eligible, bool trace, bool compact)
      : previous_(active_wavefront_memo), previous_compact_(active_compact_memo), trace_(trace)
  {
    active_wavefront_memo = nullptr;
    active_compact_memo = nullptr;
    const unsigned bits = memoSlotBits();
    if (eligible && bits) {
      if (compact) {
        thread_local WavefrontMemo<CompactWavefrontState> storage(bits);
        storage.beginSearch(trace);
        active_compact_memo = &storage;
      } else {
        thread_local WavefrontMemo<FlexWavefrontGrid> storage(bits);
        storage.beginSearch(trace);
        active_wavefront_memo = &storage;
      }
    }''')
    src = replace_once(src, '''    active_wavefront_memo = previous_;
  }

 private:
  WavefrontMemo* previous_;''', '''    if (trace_ && active_compact_memo) {
      std::fprintf(stderr, "HW2_DRT_WAVEFRONT_MEMO hits=%llu\\n", active_compact_memo->hits());
      std::fprintf(stderr, "HW2_DRT_COMPACT_MEMO entry_bytes=%zu\\n", sizeof(CompactWavefrontState));
    }
    active_wavefront_memo = previous_;
    active_compact_memo = previous_compact_;
  }

 private:
  WavefrontMemo<FlexWavefrontGrid>* previous_;
  WavefrontMemo<CompactWavefrontState>* previous_compact_;''')
    src = replace_once(src, '  return !active_wavefront_memo || !active_wavefront_memo->alreadyQueued(state);',
                        '''  if (active_compact_memo) {
    return !active_compact_memo->alreadyQueued(state);
  }
  return !active_wavefront_memo || !active_wavefront_memo->alreadyQueued(state);''')
    src = replace_once(src, '''    const ScopedWavefrontMemo memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace);''', '''    const bool compact_queue = useCompactWavefront();
    const bool compact_memo = useCompactMemo();
    const bool can_pack = (compact_queue || compact_memo)
        && xDim <= 65536 && yDim <= 65536 && zDim <= 256
        && std::ranges::all_of(connComps, [&](const FlexMazeIdx& seed) {
             return isValid(seed.x(), seed.y(), seed.z());
           });
    const ScopedWavefrontMemo memo(
        !ndr_ && !debug_ && !graphics_ && drWorker_->getDRIter() < debugMazeIter,
        trace, compact_memo && can_pack);''')
    return replace_once(src, '''        useCompactWavefront() && xDim <= 65536 && yDim <= 65536 && zDim <= 256
            && std::ranges::all_of(connComps, [&](const FlexMazeIdx& seed) {
                 return isValid(seed.x(), seed.y(), seed.z());
               }));''', '''        compact_queue && can_pack);''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the fused expansion patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
