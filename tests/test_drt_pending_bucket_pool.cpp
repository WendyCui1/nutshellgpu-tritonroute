#include <cassert>
#include <cstdint>
#include <map>
#include <vector>

#include "../tools/drt_pending_bucket_pool.h"

struct State
{
  uint32_t priority;
  uint32_t serial;

  friend bool operator==(const State&, const State&) = default;
};

static std::vector<State> drainBaseline(
    const std::vector<std::pair<uint32_t, State>>& input)
{
  std::map<uint32_t, std::vector<State>> buckets;
  for (const auto& [key, state] : input) {
    buckets[key].push_back(state);
  }
  std::vector<State> result;
  while (!buckets.empty()) {
    auto it = buckets.begin();
    result.insert(result.end(), it->second.begin(), it->second.end());
    buckets.erase(it);
  }
  return result;
}

static std::vector<State> drainPooled(
    drt::RecycledVectorBuckets<uint32_t, State>& buckets,
    const std::vector<std::pair<uint32_t, State>>& input)
{
  buckets.clear();
  for (const auto& [key, state] : input) {
    buckets.get(key).push_back(state);
  }
  std::vector<State> result;
  while (!buckets.empty()) {
    auto it = buckets.begin();
    result.insert(result.end(), it->second.begin(), it->second.end());
    buckets.recycle(it);
  }
  return result;
}

int main()
{
  drt::RecycledVectorBuckets<uint32_t, State> pooled(true);
  const std::vector<std::pair<uint32_t, State>> first{
      {9, {90, 0}}, {2, {20, 1}}, {9, {91, 2}}, {4, {40, 3}},
      {2, {21, 4}}, {17, {170, 5}}, {4, {41, 6}}, {1, {10, 7}}};
  const auto expected = drainBaseline(first);
  assert(drainPooled(pooled, first) == expected);
  assert(pooled.pooledNodes() > 0);

  // Reusing the same object across searches must clear old values and preserve
  // ordering for repeated keys while recycling map nodes.
  const std::vector<std::pair<uint32_t, State>> second{
      {3, {30, 0}}, {3, {31, 1}}, {12, {120, 2}}, {1, {10, 3}},
      {12, {121, 4}}, {1, {11, 5}}};
  assert(drainPooled(pooled, second) == drainBaseline(second));
  assert(pooled.pooledNodes() > 0);
  pooled.get(99).push_back({990, 0});
  pooled.get(100).push_back({1000, 1});
  pooled.clear();
  assert(pooled.empty());
  assert(pooled.pooledNodes() >= 2);

  // The opt-out path retains ordinary std::map erase/clear behavior.
  drt::RecycledVectorBuckets<uint32_t, State> ordinary(false);
  assert(drainPooled(ordinary, first) == expected);
}
