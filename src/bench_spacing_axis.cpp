// SPDX-License-Identifier: BSD-3-Clause
#include "route_spacing.h"

#include <array>
#include <chrono>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>

namespace {
using Clock = std::chrono::steady_clock;
using hw2::Rect;
using Pair = std::array<std::array<int, 4>, 2>;

std::vector<Pair> canonical_pairs(const hw2::SpacingProblem& p,
                                  const std::vector<unsigned char>& mask,
                                  bool y_axis)
{
  auto coords = [y_axis](const Rect& r) -> std::array<int, 4> {
    if (y_axis) {
      return {r.y0, r.x0, r.y1, r.x1};
    }
    return {r.x0, r.y0, r.x1, r.y1};
  };
  std::vector<Pair> pairs;
  for (size_t i = 0; i < p.rectangles.size(); ++i) {
    int first = p.offsets[i];
    for (int k = first; k < p.offsets[i + 1]; ++k) {
      if (mask[k]) {
        Pair pair{coords(p.rectangles[i]), coords(p.rectangles[i + 1 + k - first])};
        if (pair[1] < pair[0]) {
          std::swap(pair[0], pair[1]);
        }
        pairs.push_back(pair);
      }
    }
  }
  std::sort(pairs.begin(), pairs.end());
  return pairs;
}

void measure(const std::vector<Rect>& input, int gap)
{
  std::vector<Pair> reference;
  std::vector<double> samples[2];
  for (int rep = 0; rep < 14; ++rep) {
    for (int offset = 0; offset < 2; ++offset) {
      const bool adaptive = (rep + offset) % 2 != 0;
      const auto start = Clock::now();
      auto rects = input;
      const bool y_axis = adaptive && hw2::prefer_y_sweep(rects, gap);
      if (y_axis) {
        for (auto& r : rects) {
          std::swap(r.x0, r.y0);
          std::swap(r.x1, r.y1);
        }
      }
      const auto p = hw2::make_spacing_problem(std::move(rects), gap);
      std::vector<unsigned char> mask(p.offsets.back());
      hw2::spacing_cpu(p, mask.data());
      const double ms = std::chrono::duration<double, std::milli>(
                            Clock::now() - start).count();
      auto actual = canonical_pairs(p, mask, y_axis);
      if (rep == 0 && offset == 0) {
        reference = actual;
      }
      if (actual != reference) {
        throw std::runtime_error("changing the sweep axis changed the rectangle pairs");
      }
      if (rep == 0) {
        std::cout << (adaptive ? "adaptive" : "fixed_x")
                  << " selected_axis=" << (y_axis ? 'y' : 'x')
                  << " rectangles=" << input.size() << " candidates=" << mask.size()
                  << " close_pairs=" << actual.size() << '\n';
      }
      if (rep >= 3) {
        samples[adaptive].push_back(ms);
      }
    }
  }
  std::cout << std::fixed << std::setprecision(6);
  for (int mode = 0; mode < 2; ++mode) {
    auto& times = samples[mode];
    std::cout << (mode ? "adaptive_prepare_and_mask" : "fixed_x_prepare_and_mask")
              << " samples_ms=";
    for (double ms : times) {
      std::cout << ms << ',';
    }
    std::sort(times.begin(), times.end());
    std::cout << " median_ms=" << times[times.size() / 2]
              << " max_ms=" << times.back() << '\n';
  }
  std::cout << "PASS exact pair multiset in every sample\n";
}
}  // namespace

int main(int argc, char** argv)
{
  try {
    if (argc != 4) {
      throw std::invalid_argument("usage: bench_spacing_axis FILE GAP LIMIT");
    }
    std::ifstream file(argv[1]);
    if (!file) {
      throw std::runtime_error("cannot read rectangle file");
    }
    const int gap = std::stoi(argv[2]);
    const size_t limit = std::stoul(argv[3]);
    std::vector<Rect> rects;
    std::string line;
    while (rects.size() < limit && std::getline(file, line)) {
      if (line.empty() || line.front() == '#') {
        continue;
      }
      Rect r;
      std::istringstream row(line);
      if (!(row >> r.x0 >> r.y0 >> r.x1 >> r.y1)) {
        throw std::runtime_error("invalid rectangle row");
      }
      rects.push_back(r);
    }
    if (rects.empty()) {
      throw std::runtime_error("no rectangles");
    }
    measure(rects, gap);
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
