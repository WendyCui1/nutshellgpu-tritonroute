#include <cassert>
#include <cstdint>
#include <limits>
#include <queue>
#include <random>

#include "drt_cost_page.h"

struct TestState
{
  uint32_t score;
  uint32_t rank;

  uint32_t getCost() const { return score; }
  bool operator==(const TestState&) const = default;

  bool operator<(const TestState& other) const
  {
    if (score != other.score) {
      return score > other.score;
    }
    return rank < other.rank;
  }
};

template <unsigned Shift>
void checkNonmonotoneFrontier()
{
  drt_experiment::CostFrontier<TestState, Shift, true> candidate;
  drt_experiment::CostFrontier<TestState, Shift, false> coarse;
  std::mt19937 random(12347);
  std::uniform_int_distribution<uint32_t> score_offset(0, 4095);
  constexpr uint32_t high = std::numeric_limits<uint32_t>::max();
  for (unsigned attempt = 0; attempt < 1000; ++attempt) {
    candidate.clear();
    coarse.clear();
    std::priority_queue<TestState> reference;
    auto push = [&](TestState state) {
      reference.push(state);
      candidate.push(state);
      coarse.push(state);
    };
    push({high, 1});
    assert(candidate.prepareTop() && coarse.prepareTop());
    push({0, 1});
    push({0, 2});
    for (unsigned operation = 0; operation < 1200; ++operation) {
      if (reference.empty() || random() % 3 != 0) {
        const uint32_t offset = score_offset(random);
        const uint32_t score = random() % 3 == 0 ? high - offset : offset;
        push({score, random() % 64u});
        continue;
      }
      assert(candidate.prepareTop() && coarse.prepareTop());
      assert(candidate.top() == reference.top());
      assert(coarse.top() == reference.top());
      candidate.pop();
      coarse.pop();
      reference.pop();
    }
    // Leave unfinished searches in half the trials and test reset on reuse.
    if (attempt % 2 == 0) {
      while (!reference.empty()) {
        assert(candidate.prepareTop() && coarse.prepareTop());
        assert(candidate.top() == reference.top() && coarse.top() == reference.top());
        candidate.pop();
        coarse.pop();
        reference.pop();
      }
      assert(!candidate.prepareTop() && !coarse.prepareTop());
    }
  }
}

int main()
{
  checkNonmonotoneFrontier<8>();
  checkNonmonotoneFrontier<10>();
  checkNonmonotoneFrontier<12>();
}
