// Benchmark exact cost buckets on an existing TritonRoute queue trace.
#include <array>
#include <atomic>
#include <chrono>
#include <cstddef>
#include <exception>
#include <thread>

#include "drt_cost_page.h"
#include "drt_frontier_trace.h"

namespace {

template <unsigned Shift, bool Exact>
void replayPages(const Input& input, std::vector<uint32_t>& errors)
{
  std::atomic<std::size_t> next{0};
  auto work = [&] {
    drt_experiment::CostFrontier<State, Shift, Exact> frontier;
    for (;;) {
      const auto index = next.fetch_add(1, std::memory_order_relaxed);
      if (index >= input.searches.size()) {
        return;
      }
      frontier.clear();
      const auto& query = input.searches[index];
      for (uint32_t i = 0; i < query.event_count; ++i) {
        const auto& event = input.events[query.event_start + i];
        if (event.operation == 0) {
          frontier.push(event.state);
        } else {
          if (!frontier.prepareTop() || !frontier.top().same(event.state)) {
            errors[index] = i + 1;
            break;
          }
          frontier.pop();
        }
      }
    }
  };
  std::thread second(work);
  work();
  second.join();
}

void replayHeap(const Input& input,
                std::vector<uint32_t>& errors,
                std::vector<State>& heap)
{
  std::atomic<std::size_t> next{0};
  auto work = [&] {
    for (;;) {
      const auto index = next.fetch_add(1, std::memory_order_relaxed);
      if (index >= input.searches.size()) {
        return;
      }
      const auto& search = input.searches[index];
      errors[index] = replay<4>(input.events.data() + search.event_start,
                                search.event_count,
                                heap.data() + search.heap_start);
    }
  };
  std::thread second(work);
  work();
  second.join();
}

void describe(const Input& input)
{
  uint64_t pushes = 0;
  uint64_t pops = 0;
  uint64_t same_cost = 0;
  uint64_t decreases = 0;
  uint32_t peak = 0;
  for (const auto& search : input.searches) {
    uint32_t live = 0;
    bool first = true;
    uint32_t previous = 0;
    for (uint32_t step = 0; step < search.event_count; ++step) {
      const auto& event = input.events[search.event_start + step];
      if (event.operation == 0) {
        ++pushes;
        peak = std::max(peak, ++live);
      } else {
        ++pops;
        --live;
        const uint32_t score = event.state.getCost();
        same_cost += !first && score == previous;
        decreases += !first && score < previous;
        previous = score;
        first = false;
      }
    }
  }
  std::printf("queries=%zu events=%zu pushes=%llu pops=%llu equal_score_pops=%llu "
              "decreasing_score_pops=%llu peak_live_states=%u\n",
              input.searches.size(), input.events.size(),
              static_cast<unsigned long long>(pushes), static_cast<unsigned long long>(pops),
              static_cast<unsigned long long>(same_cost), static_cast<unsigned long long>(decreases),
              peak);
}

}  // namespace

int main(int argc, char** argv)
{
  std::setvbuf(stdout, nullptr, _IOLBF, 0);
  try {
    if (argc < 2) {
      throw std::runtime_error("pass one or more frontier captures");
    }
    Input input;
    for (int i = 1; i < argc; ++i) {
      input.read(argv[i]);
    }
    std::stable_sort(input.searches.begin(), input.searches.end(),
                     [](const auto& a, const auto& b) { return a.event_count > b.event_count; });
    describe(input);
    std::vector<State> heap(input.heap_capacity);
    std::vector<uint32_t> errors(input.searches.size());
    struct Candidate
    {
      const char* name;
      void (*run)(const Input&, std::vector<uint32_t>&);
      std::vector<double> times;
    };
    std::array<Candidate, 7> candidates{{
        {"heap4", nullptr, {}},
        {"hot4096", replayPages<12, false>, {}},
        {"exact256", replayPages<8, true>, {}},
        {"exact1024", replayPages<10, true>, {}},
        {"exact4096", replayPages<12, true>, {}},
        {"exact8192", replayPages<13, true>, {}},
        {"exact16384", replayPages<14, true>, {}},
    }};
    using Clock = std::chrono::steady_clock;
    for (std::size_t round = 0; round <= candidates.size(); ++round) {
      for (std::size_t i = 0; i < candidates.size(); ++i) {
        auto& candidate = candidates[(round + i) % candidates.size()];
        std::ranges::fill(errors, 0);
        const auto start = Clock::now();
        if (candidate.run) {
          candidate.run(input, errors);
        } else {
          replayHeap(input, errors, heap);
        }
        const std::chrono::duration<double, std::milli> elapsed = Clock::now() - start;
        require_match(errors);
        if (round != 0) {
          candidate.times.push_back(elapsed.count());
          std::printf("trial=%zu variant=%s ms=%.6f exact=1\n",
                      round, candidate.name, elapsed.count());
        }
      }
    }
    for (const auto& candidate : candidates) {
      std::printf("variant=%s runs=%zu median_ms=%.6f\n",
                  candidate.name, candidate.times.size(), median(candidate.times));
    }
  } catch (const std::exception& error) {
    std::fprintf(stderr, "%s\n", error.what());
    return 1;
  }
}
