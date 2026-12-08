#!/usr/bin/env python3
"""Retire already closed states before heapifying a deferred bucket."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


def update_source(src):
    src = replace_once(src, "if (mode && mode[0] >= '1' && mode[0] <= '3' && mode[1] == '\\0') {\n"
                            "      return 12u + 2u * static_cast<unsigned>(mode[0] - '1');\n    }",
                            "if (mode && mode[0] != '\\0' && mode[1] == '\\0') {\n"
                            "      if (mode[0] >= '1' && mode[0] <= '3') {\n"
                            "        return 12u + 2u * static_cast<unsigned>(mode[0] - '1');\n"
                            "      }\n"
                            "      if (mode[0] == '4' || mode[0] == '5') {\n"
                            "        return mode[0] == '4' ? 8u : 10u;\n"
                            "      }\n    }")
    src = replace_once(src, '    buffered_ = 0;\n', '    buffered_ = 0;\n    stale_ = 0;\n')
    src = replace_once(src, '''  bool prepareTop()
  {
    if (heap_.empty() && !pending_.empty()) {''', '''  template <typename IsClosed>
  bool prepareTop(IsClosed is_closed)
  {
    static const bool filter_closed = [] {
      const char* value = std::getenv("HW2_DRT_BUCKET_STALE");
      return value && value[0] == '1' && value[1] == '\\0';
    }();
    while (heap_.empty() && !pending_.empty()) {''')
    src = replace_once(src, '''      pending_.erase(batch);
      std::make_heap''', '''      pending_.erase(batch);
      if (filter_closed) {
        // A committed predecessor is never made unknown within an attempt.
        // Search would discard these states after the pop anyway.
        const auto removed = std::erase_if(heap_, is_closed);
        if (trace_) {
          stale_ += removed;
        }
      }
      std::make_heap''')
    src = replace_once(src, '''                   buffered_, batches_);
    }''', '''                   buffered_, batches_);
      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\\n", stale_);
    }''')
    src = replace_once(src, '  unsigned long long buffered_ = 0;\n',
                            '  unsigned long long buffered_ = 0;\n  unsigned long long stale_ = 0;\n')
    return replace_once(src, '''    while (active_buffered_wavefront ? active_buffered_wavefront->prepareTop()
                                     : (!wavefront_.empty()
                                        && wavefront_.top().getCost() <= frontier_limit_)) {''', '''    const auto has_committed_predecessor = [&](const FlexWavefrontGrid& state) {
      return getPrevAstarNodeDir({state.x(), state.y(), state.z()}) != frDirEnum::UNKNOWN;
    };
    while (active_buffered_wavefront
               ? active_buffered_wavefront->prepareTop(has_committed_predecessor)
               : (!wavefront_.empty() && wavefront_.top().getCost() <= frontier_limit_)) {''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with buffered priority queues')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
