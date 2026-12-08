#!/usr/bin/env python3
"""Exercise the integrated heap, held child and stale state filters together."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('maze_source', type=Path)
    args = parser.parse_args()
    text = args.maze_source.read_text()
    start = text.index('bool useExactCostPage()')
    end = text.index('thread_local BufferedWavefront<FlexWavefrontGrid>*', start)
    base = r'''
#include <algorithm>
#include <array>
#include <bit>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <queue>
#include <random>
#include <type_traits>
#include <vector>
using frCost = uint32_t;
struct CompactWavefrontState
{
  uint32_t score, id, tie;
  uint32_t getCost() const { return score; }
  bool operator==(const CompactWavefrontState&) const = default;
  bool operator<(const CompactWavefrontState& other) const
  {
    if (score != other.score) return score > other.score;
    if (tie != other.tie) return tie < other.tie;
    return id > other.id;
  }
};
using FlexWavefrontGrid = CompactWavefrontState;
struct FrontierCapture
{
  void append(int, const CompactWavefrontState&) {}
  void reset() {}
  void finish() {}
};
FrontierCapture* captureFrontier(bool) { return nullptr; }
bool direct = false;
bool useDirectFrontier() { return direct; }
'''
    cases = r'''
int main()
{
  using State = CompactWavefrontState;
  setenv("HW2_DRT_BUCKET_STALE", "1", 1);
  setenv("HW2_DRT_EXACT_COST_PAGE", "1", 1);
  for (const bool direct_enabled : {false, true}) {
    direct = direct_enabled;
    BufferedWavefront<State> candidate(12);
    std::mt19937 random(954981);
    for (unsigned attempt = 0; attempt < 1000; ++attempt) {
      std::array<bool, 1024> closed{};
      std::priority_queue<State> reference;
      candidate.reset(false);
      const auto stale = [&](const State& state) { return closed[state.id]; };
      const auto compare_next = [&] {
        while (!reference.empty() && stale(reference.top())) {
          reference.pop();
        }
        while (candidate.prepareTop(stale)) {
          const auto current = candidate.top();
          candidate.pop();
          if (stale(current)) continue;
          assert(!reference.empty() && current == reference.top());
          reference.pop();
          return true;
        }
        assert(reference.empty());
        return false;
      };
      for (unsigned operation = 0; operation < 1200; ++operation) {
        if (operation % 7 == 0) {
          closed[random() % closed.size()] = true;
        }
        if (random() % 3 != 0) {
          const uint32_t offset = random() % 8192;
          const uint32_t score = random() % 3 == 0
                                     ? std::numeric_limits<uint32_t>::max() - offset
                                     : offset;
          const State state{score, random() % 1024u, random() % 16u};
          reference.push(state);
          candidate.pushPacked(state);
        } else {
          compare_next();
        }
      }
      if (attempt % 2 == 0) {
        while (compare_next()) {}
      }
      candidate.finish();
    }
  }
}
'''
    with tempfile.TemporaryDirectory() as temp:
        unit = Path(temp) / 'buffered_page.cpp'
        unit.write_text(base + text[start:end] + cases)
        binary = unit.with_suffix('')
        subprocess.run(['clang++', '-std=c++20', '-O2', '-fsanitize=address,undefined',
                        '-fno-sanitize-recover=all', str(unit), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    main()
