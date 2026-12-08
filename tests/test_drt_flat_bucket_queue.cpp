#include <algorithm>
#include <cassert>
#include <cstdint>
#include <map>
#include <random>
#include <utility>
#include <vector>

#include "../tools/drt_flat_bucket_queue.h"

struct State
{
  uint32_t key;
  uint32_t serial;

  friend bool operator==(const State&, const State&) = default;
};

using Input = std::vector<std::pair<uint32_t, State>>;

static std::vector<State> drainMap(const Input& input)
{
  std::map<uint32_t, std::vector<State>> buckets;
  for (const auto& [key, state] : input) {
    buckets[key].push_back(state);
  }
  std::vector<State> result;
  while (!buckets.empty()) {
    auto first = buckets.begin();
    result.insert(result.end(), first->second.begin(), first->second.end());
    buckets.erase(first);
  }
  return result;
}

static std::vector<State> drainFlat(
    drt::FlatVectorBuckets<uint32_t, State>& buckets, const Input& input)
{
  buckets.clear();
  for (const auto& [key, state] : input) {
    buckets[key].push_back(state);
  }
  std::vector<State> result;
  while (!buckets.empty()) {
    auto first = buckets.begin();
    result.insert(result.end(), first->second.begin(), first->second.end());
    buckets.erase(first);
  }
  return result;
}

static std::vector<State> drainToggle(const Input& input, bool flat)
{
  drt::TogglePendingBuckets<uint32_t, State> buckets(flat);
  for (const auto& [key, state] : input) {
    buckets.push(key, state);
  }
  std::vector<State> result;
  std::vector<State> batch;
  while (!buckets.empty()) {
    const auto previous_size = result.size();
    buckets.takeFirstInto(batch);
    result.insert(result.end(), batch.begin(), batch.end());
    assert(result.size() >= previous_size);
  }
  return result;
}

int main()
{
  drt::FlatVectorBuckets<uint32_t, State> buckets;
  const Input tie_cases{{9, {9, 0}}, {2, {2, 1}}, {9, {9, 2}}, {4, {4, 3}},
                        {2, {2, 4}}, {17, {17, 5}}, {4, {4, 6}}, {1, {1, 7}}};
  assert(drainFlat(buckets, tie_cases) == drainMap(tie_cases));
  assert(drainToggle(tie_cases, false) == drainMap(tie_cases));
  assert(drainToggle(tie_cases, true) == drainMap(tie_cases));

  std::mt19937 rng(0x5eed);
  for (uint32_t pass = 0; pass < 200; ++pass) {
    Input input;
    const uint32_t key_count = pass % 18;
    const uint32_t item_count = (pass * 7919) % 12000;
    input.reserve(item_count);
    for (uint32_t serial = 0; serial < item_count; ++serial) {
      const uint32_t key = key_count ? rng() % key_count : rng() % 4;
      input.emplace_back(key, State{key, serial});
    }
    assert(drainFlat(buckets, input) == drainMap(input));
    assert(drainToggle(input, false) == drainMap(input));
    assert(drainToggle(input, true) == drainMap(input));
  }

  // Clearing a live queue and reusing it must not leak prior values or alter
  // key order. A key can appear repeatedly within each fresh search.
  buckets[100].push_back({100, 1});
  buckets[3].push_back({3, 2});
  buckets[100].push_back({100, 3});
  buckets.clear();
  assert(buckets.empty());
  const Input after_clear{{8, {8, 0}}, {1, {1, 1}}, {8, {8, 2}}};
  assert(drainFlat(buckets, after_clear) == drainMap(after_clear));
}
