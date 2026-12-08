#include <cstdint>
#include <queue>
#include <random>
#include <stdexcept>
#include <vector>

#include "drt_cost_page.h"

struct State
{
  uint32_t cost;
  uint32_t id;

  uint32_t getCost() const { return cost; }
  bool operator<(const State& other) const
  {
    return cost != other.cost ? cost > other.cost : id > other.id;
  }
  bool same(const State& other) const { return cost == other.cost && id == other.id; }
};

template <unsigned Shift>
void comparePageToHeap()
{
  std::mt19937 rng(0x7712 + Shift);
  std::uniform_int_distribution<uint32_t> costs(0, 200000);
  std::priority_queue<State> reference;
  drt_experiment::CostFrontier<State, Shift, true> page;
  for (uint32_t i = 0; i < 100000; ++i) {
    State state{costs(rng), i};
    reference.push(state);
    page.push(state);
  }
  while (!reference.empty()) {
    if (!page.prepareTop() || !page.top().same(reference.top())) {
      throw std::runtime_error("wide exact page changed priority order");
    }
    page.pop();
    reference.pop();
  }
}

int main()
{
  comparePageToHeap<13>();
  comparePageToHeap<14>();
}
