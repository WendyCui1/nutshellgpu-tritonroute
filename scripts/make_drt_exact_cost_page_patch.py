#!/usr/bin/env python3
"""Use the replay-tested integer priority page in the compact router queue."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

MODE = r'''bool useExactCostPage()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_EXACT_COST_PAGE");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

'''


def update_source(source, page):
    source = replace_once(source, '#include <map>\n', '#include <map>\n#include <memory>\n')
    anchor = 'template <typename State>\nclass BufferedWavefront'
    source = replace_once(source, anchor, MODE + page + anchor)
    source = replace_once(source, '''      : shift_(shift), direct_frontier_(useDirectFrontier())
  {
  }''', '''      : shift_(shift), direct_frontier_(useDirectFrontier())
  {
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (shift_ == 12 && useExactCostPage()) {
        exact_page_ = std::make_unique<ExactCostPage<State, 12>>();
      }
    }
  }''')
    source = replace_once(source, '''    active_bucket_ = 0;
    heap_.clear();''', '''    active_bucket_ = 0;
    if (exact_page_) {
      exact_page_->clear();
    }
    heap_.clear();''')
    source = replace_once(source, '''    } else {
      heap_.emplace_back(state);
      std::push_heap(heap_.begin(), heap_.end());
    }
  }

 public:''', '''    } else if (exact_page_ && bucket == active_bucket_) {
      exact_page_->push(state);
    } else {
      // A late state below the active page outranks all of its bins.
      heap_.emplace_back(state);
      std::push_heap(heap_.begin(), heap_.end());
    }
  }

  bool emptyActive() const
  {
    return heap_.empty() && (!exact_page_ || exact_page_->empty());
  }

  const State& activeTop() const
  {
    return heap_.empty() ? exact_page_->top() : heap_.front();
  }

 public:''')
    source = replace_once(source, '    while (heap_.empty() && !pending_.empty()) {',
                          '    while (emptyActive() && !pending_.empty()) {')
    source = replace_once(source, '''      std::make_heap(heap_.begin(), heap_.end());
      if (trace_)''', '''      if (exact_page_) {
        exact_page_->load(heap_);
        heap_.clear();
      } else {
        std::make_heap(heap_.begin(), heap_.end());
      }
      if (trace_)''')
    source = replace_once(source,
                          '    direct_is_top_ = direct_ && (heap_.empty() || !(*direct_ < heap_.front()));',
                          '    direct_is_top_ = direct_ && (emptyActive() || !(*direct_ < activeTop()));')
    source = replace_once(source, '    return direct_is_top_ || !heap_.empty();',
                          '    return direct_is_top_ || !emptyActive();')
    source = replace_once(source,
                          '  const State& top() const { return direct_is_top_ ? *direct_ : heap_.front(); }',
                          '  const State& top() const { return direct_is_top_ ? *direct_ : activeTop(); }')
    source = replace_once(source, '''    std::pop_heap(heap_.begin(), heap_.end());
    heap_.pop_back();
  }

  void finish()''', '''    if (heap_.empty()) {
      exact_page_->pop();
    } else {
      std::pop_heap(heap_.begin(), heap_.end());
      heap_.pop_back();
    }
  }

  void finish()''')
    source = replace_once(source, '''      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\\n", stale_);''',
                          r'''      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\n", stale_);
      if (exact_page_) {
        std::fputs("HW2_DRT_EXACT_COST_PAGE width=4096\n", stderr);
      }''')
    return replace_once(source, '  std::vector<State> heap_;',
                        '  std::unique_ptr<ExactCostPage<State, 12>> exact_page_;\n'
                        '  std::vector<State> heap_;')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    header = (Path(__file__).resolve().parents[1] / 'tools/drt_cost_page.h').read_text()
    start = header.index('template <typename State, unsigned Shift>')
    end = header.index('// Reproduce OpenROAD', start)
    args.patch.write_text(diff(args.source, RELATIVE,
                               lambda source: update_source(source, header[start:end])))
