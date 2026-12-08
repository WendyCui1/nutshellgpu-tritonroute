#!/usr/bin/env python3
"""Export lossless priority-queue operations from one worker replay."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once


RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'
CAPTURE = r'''
// This file format is shared with tools/drt_frontier_replay.cu. The capture
// stores every actual insertion and pop with the complete comparison key.
class FrontierCapture
{
 public:
  explicit FrontierCapture(const char* path) : file_(std::fopen(path, "wb"))
  {
    if (file_) {
      constexpr uint32_t header[] = {0x51545244u, 2u, sizeof(Event)};
      failed_ = std::fwrite(header, sizeof(header), 1, file_) != 1;
    }
  }

  ~FrontierCapture()
  {
    if (file_) {
      const uint32_t footer[] = {0, searches_, written_, empty_, outside_limit_};
      if (!failed_) {
        failed_ = std::fwrite(footer, sizeof(footer), 1, file_) != 1;
      }
      if (std::fclose(file_) != 0 || failed_) {
        std::fputs("HW2_DRT_FRONTIER_CAPTURE write_failed=1\n", stderr);
      }
    }
  }

  void reset()
  {
    events_.clear();
    skipped_ = false;
  }

  void append(uint32_t op, const CompactWavefrontState& state)
  {
    if (!file_ || failed_ || skipped_) {
      return;
    }
    const auto remaining = limit_ > used_ + sizeof(uint32_t) ? limit_ - used_ - sizeof(uint32_t) : 0;
    if (events_.size() >= remaining / sizeof(Event)) {
      skipped_ = true;
      events_.clear();
      return;
    }
    events_.push_back({op, 0u, state});
  }

  void finish()
  {
    ++searches_;
    if (skipped_) {
      ++outside_limit_;
    } else if (events_.empty()) {
      ++empty_;
    } else {
      const auto size = static_cast<uint32_t>(events_.size());
      failed_ = std::fwrite(&size, sizeof(size), 1, file_) != 1
                || std::fwrite(events_.data(), sizeof(Event), size, file_) != size;
      used_ += sizeof(size) + size * sizeof(Event);
      ++written_;
    }
  }

 private:
  struct Event
  {
    uint32_t op;
    uint32_t reserved;
    CompactWavefrontState state;
  };
  static_assert(sizeof(Event) == 40);
  static_assert(std::is_trivially_copyable_v<Event>);
  static constexpr std::size_t limit_ = 512u * 1024 * 1024;
  std::vector<Event> events_;
  std::size_t used_ = 0;
  uint32_t searches_ = 0;
  uint32_t written_ = 0;
  uint32_t empty_ = 0;
  uint32_t outside_limit_ = 0;
  std::FILE* file_;
  bool skipped_ = false;
  bool failed_ = false;
};

FrontierCapture* captureFrontier(bool direct_frontier)
{
  static const char* path = std::getenv("HW2_DRT_FRONTIER_CAPTURE");
  if (!path || path[0] == '\0' || direct_frontier) {
    return nullptr;
  }
  const char* stale = std::getenv("HW2_DRT_BUCKET_STALE");
  if (stale && stale[0] == '1' && stale[1] == '\0') {
    return nullptr;
  }
  static std::atomic_flag capture_owner = ATOMIC_FLAG_INIT;
  thread_local const bool owner = !capture_owner.test_and_set();
  if (!owner) {
    return nullptr;
  }
  static FrontierCapture capture(path);
  return &capture;
}

'''


def update_source(src):
    src = replace_once(src, '#include <algorithm>', '#include <algorithm>\n#include <atomic>')
    src = replace_once(src, 'bool useDirectFrontier()', CAPTURE + 'bool useDirectFrontier()')
    src = replace_once(src, '''    direct_is_top_ = false;
  }

  void push(const FlexWavefrontGrid& state)
  {
    if (!direct_frontier_) {
      pushBuffered(State(state));''', '''    direct_is_top_ = false;
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      capture_ = captureFrontier(direct_frontier_);
      if (capture_) {
        capture_->reset();
      }
    }
  }

  void push(const FlexWavefrontGrid& state)
  {
    if (!direct_frontier_) {
      const State entry(state);
      if constexpr (std::is_same_v<State, CompactWavefrontState>) {
        if (capture_) {
          capture_->append(0, entry);
        }
      }
      pushBuffered(entry);''')
    src = replace_once(src, '''  void pop()
  {
    if (direct_is_top_) {''', '''  void pop()
  {
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (capture_) {
        capture_->append(1, top());
      }
    }
    if (direct_is_top_) {''')
    src = replace_once(src, '''  void finish()
  {
    if (trace_) {''', '''  void finish()
  {
    if constexpr (std::is_same_v<State, CompactWavefrontState>) {
      if (capture_) {
        capture_->finish();
      }
    }
    if (trace_) {''')
    return replace_once(src, '''  const bool direct_frontier_;
  std::optional<State> direct_;''', '''  const bool direct_frontier_;
  FrontierCapture* capture_ = nullptr;
  std::optional<State> direct_;''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='OpenROAD after the planar-stride patch')
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
