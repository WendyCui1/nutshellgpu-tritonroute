#!/usr/bin/env python3
"""Generate a diagnostic-only patch with per-worker search and GC timing."""
import argparse
import difflib
from pathlib import Path


REL = Path("src/drt/src/dr/FlexDR_maze.cpp")
TIMERS = r'''
namespace {
using ProfileClock = std::chrono::steady_clock;

struct WorkerTimes
{
  std::chrono::nanoseconds maze{};
  std::chrono::nanoseconds gc{};
  unsigned long long maze_calls = 0;
  unsigned long long gc_calls = 0;
};
thread_local WorkerTimes* worker_times = nullptr;

bool profileDrcWorker()
{
  static const bool enabled = [] {
    const char* value = std::getenv("HW2_DRT_PROFILE");
    return value && value[0] == '1' && value[1] == '\0';
  }();
  return enabled;
}

class WorkerProfile
{
 public:
  explicit WorkerProfile(int iteration) : iteration_(iteration)
  {
    if (profileDrcWorker()) {
      start_ = ProfileClock::now();
      worker_times = &times_;
    }
  }

  ~WorkerProfile()
  {
    if (!profileDrcWorker()) {
      return;
    }
    const auto total = std::chrono::duration_cast<std::chrono::nanoseconds>(
        ProfileClock::now() - start_);
    worker_times = nullptr;
    std::fprintf(stderr,
                 "HW2_DRT_WORKER iter=%d total_ns=%lld maze_ns=%lld "
                 "gc_ns=%lld maze_calls=%llu gc_calls=%llu\n",
                 iteration_,
                 static_cast<long long>(total.count()),
                 static_cast<long long>(times_.maze.count()),
                 static_cast<long long>(times_.gc.count()),
                 times_.maze_calls,
                 times_.gc_calls);
  }

 private:
  int iteration_;
  ProfileClock::time_point start_;
  WorkerTimes times_;
};

template <typename Function>
auto recordWorkerTime(std::chrono::nanoseconds WorkerTimes::*elapsed,
                      unsigned long long WorkerTimes::*calls,
                      Function function)
{
  if (!worker_times) {
    return function();
  }
  const auto start = ProfileClock::now();
  auto result = function();
  worker_times->*elapsed += std::chrono::duration_cast<std::chrono::nanoseconds>(
      ProfileClock::now() - start);
  ++(worker_times->*calls);
  return result;
}
}  // namespace
'''


def replace_exact(text, old, new, count=1):
    if text.count(old) != count:
        raise ValueError(f"expected {count} occurrences of {old!r}")
    return text.replace(old, new)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_root", type=Path)
    args = parser.parse_args()
    before = (args.source_root / REL).read_text()
    after = replace_exact(before, "#include <cassert>\n", "#include <cassert>\n#include <chrono>\n")
    after = replace_exact(after, "#include <cstdint>\n",
                          "#include <cstdint>\n#include <cstdio>\n#include <cstdlib>\n")
    after = replace_exact(after, "namespace drt {\n", "namespace drt {\n" + TIMERS)
    after = replace_exact(after, "void FlexDRWorker::route_queue()\n{",
                          "void FlexDRWorker::route_queue()\n{\n  WorkerProfile profile(getDRIter());")
    after = replace_exact(after, "gcWorker_->main();", """recordWorkerTime(
        &WorkerTimes::gc, &WorkerTimes::gc_calls, [&] { return gcWorker_->main(); });""", count=6)
    after = replace_exact(after, "if (gridGraph_.search(connComps,", """if (recordWorkerTime(&WorkerTimes::maze, &WorkerTimes::maze_calls, [&] {
          return gridGraph_.search(connComps,""")
    after = replace_exact(after, "                          route_with_jumpers)) {",
                          "                          route_with_jumpers);\n        })) {")
    print("".join(difflib.unified_diff(before.splitlines(keepends=True),
                                       after.splitlines(keepends=True),
                                       f"a/{REL}", f"b/{REL}")), end="")


if __name__ == "__main__":
    main()
