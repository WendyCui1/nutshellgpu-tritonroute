#!/usr/bin/env python3
"""Verify the five edge penalty bits, including unsigned cost wraparound."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('maze_source', type=Path)
    args = parser.parse_args()
    text = args.maze_source.read_text()
    start = text.index('struct EdgeCostMultipliers\n')
    end = text.index('unsigned edgeCostTableMode()', start)
    program = '''
#include <array>
#include <cassert>
#include <cstdint>
#include <random>
using frCost = uint32_t;
''' + text[start:end] + r'''
int main()
{
  std::mt19937 random(578923);
  EdgeCostMultipliers table;
  for (unsigned trial = 0; trial < 20000; ++trial) {
    const frCost grid = random(), drc = random(), marker = random();
    const frCost shape = random(), guide = random();
    const frCost length = random(), width = random(), blockage = random();
    table.update({grid, drc, marker, shape, guide});
    for (unsigned mask = 0; mask < 32; ++mask) {
      const bool grid_cost = (mask & 1) != 0;
      const bool drc_cost = (mask & 2) != 0;
      const bool marker_cost = (mask & 4) != 0;
      const bool shape_cost = (mask & 8) != 0;
      const bool guide_cost = (mask & 16) == 0;
      for (const bool block : {false, true}) {
        const frCost reference
            = length + (grid_cost ? grid * length : 0)
              + (drc_cost ? drc * length : 0)
              + (marker_cost ? marker * length : 0)
              + (shape_cost ? shape * length : 0)
              + (block ? blockage * width * 20 : 0)
              + (guide_cost ? 0 : guide * length);
        const auto actual = table.cost(length, grid_cost, drc_cost, marker_cost,
                                       shape_cost, guide_cost,
                                       block ? blockage * width * 20 : 0);
        assert(reference == actual);
      }
    }
  }
}
'''
    with tempfile.TemporaryDirectory() as temp:
        unit = Path(temp) / 'edge_cost_table.cpp'
        unit.write_text(program)
        binary = unit.with_suffix('')
        subprocess.run(['clang++', '-std=c++20', '-O2',
                        '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
                        str(unit), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    main()
