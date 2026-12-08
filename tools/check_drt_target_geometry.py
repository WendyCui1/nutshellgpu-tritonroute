#!/usr/bin/env python3
"""Check the candidate heuristic against the original arithmetic under UBSan."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('maze_source', type=Path)
    args = parser.parse_args()
    source = args.maze_source.read_text()
    start = source.index('struct TargetDistances\n')
    end = source.index('unsigned targetGeometryMode()', start)
    program = r'''
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <random>
using frCoord = int;
enum class frDirEnum { UNKNOWN, D, S, W, E, N, U };
''' + source[start:end] + r'''
int main() {
  std::mt19937 rng(54217);
  std::uniform_int_distribution<int> point(-1000000, 1000000);
  for (int test = 0; test < 100000; ++test) {
    const int x = point(rng), y = point(rng), z = point(rng);
    int lx = point(rng), hx = point(rng), ly = point(rng), hy = point(rng);
    int lz = point(rng), hz = point(rng);
    if (test % 2 == 0) {
      if (lx > hx) std::swap(lx, hx);
      if (ly > hy) std::swap(ly, hy);
      if (lz > hz) std::swap(lz, hz);
    }
    const int dx = std::max({lx - x, x - hx, 0});
    const int dy = std::max({ly - y, y - hy, 0});
    const int dz = std::max({lz - z, z - hz, 0});
    const TargetDistances got{distanceToTargetAxis(x, lx, hx),
                              distanceToTargetAxis(y, ly, hy),
                              distanceToTargetAxis(z, lz, hz)};
    assert(got.x == dx && got.y == dy && got.z == dz);
    for (int i = 0; i <= 6; ++i) {
      const auto dir = static_cast<frDirEnum>(i);
      int bends = 0;
      if (dir != frDirEnum::UNKNOWN) {
        bends += dx && dir != frDirEnum::E && dir != frDirEnum::W;
        bends += dy && dir != frDirEnum::S && dir != frDirEnum::N;
        bends += dz && dir != frDirEnum::U && dir != frDirEnum::D;
      }
      assert(targetGeometricEstimate(got, dir) == dx + dy + dz + bends);
    }
  }
}
'''
    with tempfile.TemporaryDirectory() as work:
        unit = Path(work) / 'target_geometry.cpp'
        unit.write_text(program)
        binary = unit.with_suffix('')
        subprocess.run(['clang++', '-O2', '-std=c++20', '-fsanitize=undefined',
                        '-fno-sanitize-recover=all', str(unit), '-o', str(binary)],
                       check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    main()
