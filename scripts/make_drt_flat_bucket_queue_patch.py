#!/usr/bin/env python3
"""Generate an opt-in ordered flat-vector A* bucket table patch."""
import argparse
import difflib
from pathlib import Path


SOURCE = Path('src/drt/src/dr/FlexGridGraph_maze.cpp')
BUILD = Path('src/drt/BUILD')
HEADER = Path('src/drt/src/dr/FlatVectorBuckets.h')
LOCAL_HEADER = Path(__file__).resolve().parents[1] / 'tools/drt_flat_bucket_queue.h'


def replace_once(text: str, before: str, after: str) -> str:
    count = text.count(before)
    if count != 1:
        raise ValueError(f'expected one match for {before!r}, found {count}')
    return text.replace(before, after, 1)


def update_source(text: str) -> str:
    if 'HW2_DRT_FLAT_BUCKETS' in text:
        raise ValueError('flat bucket patch is already applied')
    text = replace_once(text, '#include "dr/FlexWavefront.h"\n',
                        '#include "dr/FlexWavefront.h"\n'
                        '#include "dr/FlatVectorBuckets.h"\n')
    text = replace_once(
        text,
        '''bool useDirectFrontier()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_DIRECT_FRONTIER");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return enabled;
}
''',
        '''bool useDirectFrontier()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_DIRECT_FRONTIER");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return enabled;
}

bool useFlatPendingBuckets()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_FLAT_BUCKETS");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return enabled;
}
''')
    text = replace_once(text,
                        ': shift_(shift), direct_frontier_(useDirectFrontier())',
                        ': shift_(shift), direct_frontier_(useDirectFrontier()),\n'
                        '        pending_(useFlatPendingBuckets())')
    text = replace_once(text, 'pending_[bucket].emplace_back(state);',
                        'pending_.push(bucket, state);')
    text = replace_once(
        text,
        '''      auto batch = pending_.begin();
      // Each buffered bucket has strictly greater cost than all lower buckets.
      if (direct_ && (direct_->getCost() >> shift_) < batch->first) {
        break;
      }
      active_bucket_ = batch->first;
      heap_.swap(batch->second);
      pending_.erase(batch);
''',
        '''      // Each buffered bucket has strictly greater cost than all lower buckets.
      const auto next_bucket = pending_.firstKey();
      if (direct_ && (direct_->getCost() >> shift_) < next_bucket) {
        break;
      }
      active_bucket_ = next_bucket;
      pending_.takeFirstInto(heap_);
''')
    text = replace_once(text, 'std::map<frCost, std::vector<State>> pending_;',
                        'drt::TogglePendingBuckets<frCost, State> pending_;')
    return text


def update_build(text: str) -> str:
    if 'src/dr/FlatVectorBuckets.h' in text:
        return text
    return replace_once(text, '        "src/dr/FlexWavefront.h",\n',
                        '        "src/dr/FlexWavefront.h",\n'
                        '        "src/dr/FlatVectorBuckets.h",\n')


def generate(source_root: Path) -> str:
    before = (source_root / SOURCE).read_text()
    after = update_source(before)
    result = ''.join(difflib.unified_diff(
        before.splitlines(keepends=True), after.splitlines(keepends=True),
        fromfile=f'a/{SOURCE.as_posix()}', tofile=f'b/{SOURCE.as_posix()}'))
    before_build = (source_root / BUILD).read_text()
    after_build = update_build(before_build)
    result += ''.join(difflib.unified_diff(
        before_build.splitlines(keepends=True), after_build.splitlines(keepends=True),
        fromfile=f'a/{BUILD.as_posix()}', tofile=f'b/{BUILD.as_posix()}'))
    header = LOCAL_HEADER.read_text()
    result += ''.join(difflib.unified_diff(
        [], header.splitlines(keepends=True), fromfile='/dev/null',
        tofile=f'b/{HEADER.as_posix()}'))
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source_root', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(generate(args.source_root))
