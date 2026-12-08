#!/usr/bin/env python3
"""Generate opt-in byte storage and sparse clearing for maze predecessor state."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


def update_header(src):
    src = replace_once(src, '    guides_.shrink_to_fit();\n', '''    guides_.shrink_to_fit();
    std::vector<uint8_t>{}.swap(prev_dir_bytes_);
    std::vector<frMIdx>{}.swap(touched_prev_dirs_);
''')
    src = replace_once(src, '  std::vector<bool> prevDirs_;', '''  std::vector<bool> prevDirs_;
  std::vector<uint8_t> prev_dir_bytes_;
  std::vector<frMIdx> touched_prev_dirs_;
  bool keep_touched_prev_dirs_ = false;''')
    setter = '''    auto baseIdx = static_cast<std::size_t>(getIdx(x, y, z)) * 3;'''
    src = replace_once(src, setter, '''    const auto idx = getIdx(x, y, z);
    if (!prev_dir_bytes_.empty()) {
      auto& previous = prev_dir_bytes_[idx];
      if (keep_touched_prev_dirs_ && previous == 0) {
        // All callers commit a known direction. Switch to a contiguous
        // clear once the set of written nodes is no longer sparse.
        if (touched_prev_dirs_.size() < prev_dir_bytes_.size() / 32) {
          touched_prev_dirs_.push_back(idx);
        } else {
          keep_touched_prev_dirs_ = false;
        }
      }
      previous = static_cast<uint8_t>(dir);
      return;
    }
    auto baseIdx = static_cast<std::size_t>(idx) * 3;''')
    getter = '''    auto baseIdx
        = static_cast<std::size_t>(getIdx(idx.x(), idx.y(), idx.z())) * 3;'''
    return replace_once(src, getter, '''    const auto index = getIdx(idx.x(), idx.y(), idx.z());
    if (!prev_dir_bytes_.empty()) {
      return static_cast<frDirEnum>(prev_dir_bytes_[index]);
    }
    auto baseIdx = static_cast<std::size_t>(index) * 3;''')


def update_source(src):
    src = replace_once(src, '#include <algorithm>\n', '#include <algorithm>\n#include <cstdlib>\n')
    src = replace_once(src, 'namespace drt {\n', '''namespace drt {
namespace {
int previousDirectionStorage()
{
  static const int mode = [] {
    const char* value = std::getenv("HW2_DRT_PREDECESSOR_STORAGE");
    return value && (value[0] == '1' || value[0] == '2') && value[1] == '\\0'
               ? value[0] - '0'
               : 0;
  }();
  return mode;
}
}  // namespace
''')
    src = replace_once(src, '''  prevDirs_.resize(static_cast<std::size_t>(capacity) * 3, false);''', '''  prev_dir_bytes_.clear();
  touched_prev_dirs_.clear();
  keep_touched_prev_dirs_ = previousDirectionStorage() == 2;
  if (previousDirectionStorage() != 0) {
    prev_dir_bytes_.resize(capacity, 0);
  } else {
    prevDirs_.resize(static_cast<std::size_t>(capacity) * 3, false);
  }''')
    return replace_once(src, '  prevDirs_.assign(prevDirs_.size(), false);', '''  if (prev_dir_bytes_.empty()) {
    prevDirs_.assign(prevDirs_.size(), false);
  } else if (keep_touched_prev_dirs_) {
    for (const auto idx : touched_prev_dirs_) {
      prev_dir_bytes_[idx] = 0;
    }
    touched_prev_dirs_.clear();
  } else {
    std::fill(prev_dir_bytes_.begin(), prev_dir_bytes_.end(), 0);
    touched_prev_dirs_.clear();
    keep_touched_prev_dirs_ = previousDirectionStorage() == 2;
  }''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    prefix = 'src/drt/src/dr/FlexGridGraph'
    args.patch.write_text(diff(args.source, prefix + '.h', update_header)
                          + diff(args.source, prefix + '.cpp', update_source))
