#!/usr/bin/env python3
"""Consume a best newly generated state without a heap round trip."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'


def update_source(src):
    src = replace_once(src, 'template <typename State>\nclass BufferedWavefront', '''bool useDirectFrontier()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_DIRECT_FRONTIER");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  return enabled;
}

template <typename State>
class BufferedWavefront''')
    src = replace_once(src, '  explicit BufferedWavefront(unsigned shift) : shift_(shift) {}',
                       '''  explicit BufferedWavefront(unsigned shift)
      : shift_(shift), direct_frontier_(useDirectFrontier())
  {
  }''')
    src = replace_once(src, '''    stale_ = 0;
  }

  void push(const FlexWavefrontGrid& state)
  {
    const auto bucket = state.getCost() >> shift_;''', '''    stale_ = 0;
    direct_count_ = 0;
    direct_.reset();
    direct_is_top_ = false;
  }

  void push(const FlexWavefrontGrid& state)
  {
    if (!direct_frontier_) {
      pushBuffered(State(state));
      return;
    }
    State next(state);
    if (!direct_) {
      direct_ = std::move(next);
    } else if (*direct_ < next) {
      pushBuffered(*direct_);
      *direct_ = std::move(next);
    } else {
      pushBuffered(next);
    }
  }

 private:
  void pushBuffered(const State& state)
  {
    const auto bucket = state.getCost() >> shift_;''')
    src = replace_once(src, '''  template <typename IsClosed>
  bool prepareTop(IsClosed is_closed)''', ''' public:
  template <typename IsClosed>
  bool prepareTop(IsClosed is_closed)''')
    src = replace_once(src, '''    while (heap_.empty() && !pending_.empty()) {
      auto batch = pending_.begin();''', '''    if (direct_ && is_closed(*direct_)) {
      direct_.reset();
    }
    while (heap_.empty() && !pending_.empty()) {
      auto batch = pending_.begin();
      // Each buffered bucket has strictly greater cost than all lower buckets.
      if (direct_ && (direct_->getCost() >> shift_) < batch->first) {
        break;
      }''')
    src = replace_once(src, '''    return !heap_.empty();
  }

  const State& top() const { return heap_.front(); }

  void pop()
  {
    std::pop_heap''', '''    // The same comparison decides between the active heap and the surviving
    // child. Fully tied states expand identically on this eligible queue.
    direct_is_top_ = direct_ && (heap_.empty() || !(*direct_ < heap_.front()));
    if (!direct_is_top_ && direct_) {
      pushBuffered(*direct_);
      direct_.reset();
    }
    return direct_is_top_ || !heap_.empty();
  }

  const State& top() const { return direct_is_top_ ? *direct_ : heap_.front(); }

  void pop()
  {
    if (direct_is_top_) {
      direct_.reset();
      direct_is_top_ = false;
      if (trace_) {
        ++direct_count_;
      }
      return;
    }
    std::pop_heap''')
    src = replace_once(src, '''      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\\n", stale_);
    }
    pending_.clear();''', '''      std::fprintf(stderr, "HW2_DRT_BUCKET_STALE removed=%llu\\n", stale_);
      if (direct_frontier_) {
        std::fprintf(stderr, "HW2_DRT_DIRECT_FRONTIER popped=%llu\\n", direct_count_);
      }
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        std::fprintf(stderr, "HW2_DRT_COMPACT_WAVEFRONT entry_bytes=%zu\\n", sizeof(State));
      }
    }
    direct_.reset();
    pending_.clear();''')
    return replace_once(src, '''  const unsigned shift_;
  frCost active_bucket_ = 0;''', '''  const unsigned shift_;
  const bool direct_frontier_;
  std::optional<State> direct_;
  bool direct_is_top_ = false;
  unsigned long long direct_count_ = 0;
  frCost active_bucket_ = 0;''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the compact wavefront patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
