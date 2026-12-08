#!/usr/bin/env python3
"""Generate an opt-in wavefront heap with buffered high-priority ranges."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
QUEUE = r'''
namespace {
unsigned wavefrontBucketShift()
{
  static const unsigned value = [] {
    const char* mode = std::getenv("HW2_DRT_BUCKET_QUEUE");
    if (mode && mode[0] >= '1' && mode[0] <= '3' && mode[1] == '\0') {
      return 10u + 2u * static_cast<unsigned>(mode[0] - '1');
    }
    return 0u;
  }();
  return value;
}

class BufferedWavefront
{
 public:
  explicit BufferedWavefront(unsigned shift) : shift_(shift) {}

  void reset(bool trace)
  {
    active_bucket_ = 0;
    heap_.clear();
    pending_.clear();
    trace_ = trace;
    batches_ = 0;
    buffered_ = 0;
  }

  void push(const FlexWavefrontGrid& state)
  {
    const auto bucket = state.getCost() >> shift_;
    if (bucket > active_bucket_) {
      pending_[bucket].push_back(state);
      if (trace_) {
        ++buffered_;
      }
    } else {
      heap_.push_back(state);
      std::push_heap(heap_.begin(), heap_.end());
    }
  }

  bool prepareTop()
  {
    if (heap_.empty() && !pending_.empty()) {
      auto batch = pending_.begin();
      active_bucket_ = batch->first;
      heap_.swap(batch->second);
      pending_.erase(batch);
      std::make_heap(heap_.begin(), heap_.end());
      if (trace_) {
        ++batches_;
      }
    }
    return !heap_.empty();
  }

  const FlexWavefrontGrid& top() const { return heap_.front(); }

  void pop()
  {
    std::pop_heap(heap_.begin(), heap_.end());
    heap_.pop_back();
  }

  void finish()
  {
    if (trace_) {
      std::fprintf(stderr, "HW2_DRT_BUCKET_QUEUE buffered=%llu batches=%llu\n",
                   buffered_, batches_);
    }
    pending_.clear();
    heap_.clear();
  }

 private:
  const unsigned shift_;
  frCost active_bucket_ = 0;
  std::vector<FlexWavefrontGrid> heap_;
  std::map<frCost, std::vector<FlexWavefrontGrid>> pending_;
  unsigned long long batches_ = 0;
  unsigned long long buffered_ = 0;
  bool trace_ = false;
};

thread_local BufferedWavefront* active_buffered_wavefront = nullptr;

class ScopedBufferedWavefront
{
 public:
  explicit ScopedBufferedWavefront(bool eligible, bool trace)
      : previous_(active_buffered_wavefront)
  {
    active_buffered_wavefront = nullptr;
    const unsigned shift = wavefrontBucketShift();
    if (eligible && shift) {
      thread_local BufferedWavefront storage(shift);
      storage.reset(trace);
      active_buffered_wavefront = &storage;
    }
  }

  ~ScopedBufferedWavefront()
  {
    if (active_buffered_wavefront) {
      active_buffered_wavefront->finish();
    }
    active_buffered_wavefront = previous_;
  }

 private:
  BufferedWavefront* previous_;
};

void queueWavefrontState(FlexWavefront& original, const FlexWavefrontGrid& state)
{
  if (active_buffered_wavefront) {
    active_buffered_wavefront->push(state);
  } else {
    original.push(state);
  }
}
}  // namespace
'''


def update_source(src):
    location = 'void FlexGridGraph::printExpansion('
    src = replace_once(src, location, QUEUE + '\n' + location)
    pushes = 'wavefront_.push(nextWavefrontGrid);'
    if src.count(pushes) != 2:
        raise ValueError('unexpected number of expansion insertion sites')
    src = src.replace(pushes, 'queueWavefrontState(wavefront_, nextWavefrontGrid);')
    src = replace_once(src, '''    expanded = 0;
    wavefront_.cleanup();''', '''    const ScopedBufferedWavefront buffered(
        !slack && !ndr_ && !debug_ && !graphics_
        && drWorker_->getDRIter() < debugMazeIter, trace);
    expanded = 0;
    wavefront_.cleanup();''')
    src = replace_once(src, '      wavefront_.push(currGrid);',
                          '      queueWavefrontState(wavefront_, currGrid);')
    return replace_once(src, '''    while (!wavefront_.empty() && wavefront_.top().getCost() <= frontier_limit_) {
      auto currGrid = wavefront_.top();
      if (debug_) {
        printExpansion(currGrid, "Popping");
      }
      wavefront_.pop();''', '''    while (active_buffered_wavefront ? active_buffered_wavefront->prepareTop()
                                     : (!wavefront_.empty()
                                        && wavefront_.top().getCost() <= frontier_limit_)) {
      auto currGrid = active_buffered_wavefront ? active_buffered_wavefront->top()
                                               : wavefront_.top();
      if (debug_) {
        printExpansion(currGrid, "Popping");
      }
      if (active_buffered_wavefront) {
        active_buffered_wavefront->pop();
      } else {
        wavefront_.pop();
      }''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD with the frontier and memo patches')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
