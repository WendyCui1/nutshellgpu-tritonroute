#!/usr/bin/env python3
"""Exercise the real compact constructor and ordering against legacy states."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('maze_source', type=Path)
    parser.add_argument('wavefront_header', type=Path)
    args = parser.parse_args()
    maze = args.maze_source.read_text()
    wavefront = args.wavefront_header.read_text()
    wavefront = wavefront[wavefront.index('class FlexWavefrontGrid'):
                          wavefront.index('class myPriorityQueue')].replace(
                              'std::bitset<WAVEFRONTBITSIZE> mask = WAVEFRONTBUFFERHIGHMASK;',
                              'std::bitset<WAVEFRONTBITSIZE> mask = 0b111000;')
    compact = maze[maze.index('class CompactWavefrontState'):
                   maze.index('bool useCompactMemo()')]
    preamble = r'''
#include <bit>
#include <bitset>
#include <cassert>
#include <cstdint>
#include <limits>
#include <random>
using frCoord = int;
using frMIdx = int;
using frCost = uint32_t;
using frUInt4 = uint32_t;
constexpr int DIRBITSIZE = 3;
constexpr int WAVEFRONTBITSIZE = 6;
enum class frDirEnum { UNKNOWN, D, S, W, E, N, U };
struct frBox3D {};
'''
    cases = r'''
int main() {
  std::mt19937 rng(43651);
  std::uniform_int_distribution<int> width(0, 65535), layer(0, 255);
  std::uniform_int_distribution<int> coord(std::numeric_limits<int>::min(),
                                           std::numeric_limits<int>::max());
  std::uniform_int_distribution<int> hist(0, 63);
  auto test = [&] {
    const int x = width(rng), y = width(rng), z = layer(rng);
    const int vx = coord(rng), vy = coord(rng), t = coord(rng), d = coord(rng);
    const auto history = static_cast<unsigned>(hist(rng));
    const auto f = static_cast<frCost>(rng()), g = static_cast<frCost>(rng());
    const bool up = (rng() & 1) != 0;
    const FlexWavefrontGrid whole(x, y, z, vx, vy, up, t, d, g, f,
                                  std::bitset<WAVEFRONTBITSIZE>(history));
    const CompactWavefrontState direct(x, y, z, vx, vy, up, t, d, g, f, history);
    assert(CompactWavefrontState(whole) == direct);
    const auto back = direct.unpack();
    assert(!(whole < back) && !(back < whole));
    assert(direct.history() == history);
    return whole;
  };
  for (int i = 0; i < 200000; ++i) {
    const auto a = test(), b = test();
    assert((a < b) == (CompactWavefrontState(a) < CompactWavefrontState(b)));
  }
}
'''
    with tempfile.TemporaryDirectory() as temp:
        unit = Path(temp) / 'compact_child.cpp'
        binary = unit.with_suffix('')
        unit.write_text(preamble + wavefront + compact + cases)
        subprocess.run(['clang++', '-O2', '-std=c++20',
                        '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
                        str(unit), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    main()
