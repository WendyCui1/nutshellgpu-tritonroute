// SPDX-License-Identifier: BSD-3-Clause
#pragma once

#include <algorithm>
#include <cstdint>
#include <stdexcept>
#include <tuple>
#include <vector>

namespace hw2 {

struct Rect
{
  int x0, y0, x1, y1;
};

struct SpacingProblem
{
  std::vector<Rect> rectangles;
  std::vector<int> offsets;
  int gap;
};

// Project onto the routing axes and prefer the lower normalized interval
// occupancy. This is a linear-cost proxy for the number of candidate pairs.
inline bool prefer_y_sweep(const std::vector<Rect>& rects, int gap)
{
  if (rects.empty()) {
    return false;
  }
  Rect bounds = rects.front();
  double widths = 0;
  double heights = 0;
  for (const Rect& r : rects) {
    bounds.x0 = std::min(bounds.x0, r.x0);
    bounds.y0 = std::min(bounds.y0, r.y0);
    bounds.x1 = std::max(bounds.x1, r.x1);
    bounds.y1 = std::max(bounds.y1, r.y1);
    widths += std::int64_t(r.x1) - r.x0 + gap;
    heights += std::int64_t(r.y1) - r.y0 + gap;
  }
  auto extent_x = std::int64_t(bounds.x1) - bounds.x0 + gap;
  auto extent_y = std::int64_t(bounds.y1) - bounds.y0 + gap;
  return heights * extent_x < widths * extent_y;
}

// For row i, the x-filter retains pairs (i,j) with consecutive j > i.
// The upper bound depends on x1, so a long rectangle cannot be missed merely
// because its left endpoint is far from another rectangle's left endpoint.
inline SpacingProblem make_spacing_problem(std::vector<Rect> rects, int gap)
{
  if (gap <= 0) {
    throw std::invalid_argument("gap must be positive");
  }
  for (const Rect& r : rects) {
    if (r.x1 <= r.x0 || r.y1 <= r.y0) {
      throw std::invalid_argument("rectangle must have positive area");
    }
  }
  std::sort(rects.begin(), rects.end(), [](const Rect& a, const Rect& b) {
    return std::tie(a.x0, a.y0, a.x1, a.y1)
           < std::tie(b.x0, b.y0, b.x1, b.y1);
  });
  std::vector<int> offsets{0};
  offsets.reserve(rects.size() + 1);
  // Bound the mask allocation and preserve GPU integer index arithmetic.
  constexpr int max_pairs = 128 * 1024 * 1024;
  for (size_t i = 0; i < rects.size(); ++i) {
    const auto start = rects.begin() + i + 1;
    const auto end = std::lower_bound(
        start, rects.end(), std::int64_t(rects[i].x1) + gap,
        [](const Rect& r, std::int64_t limit) { return r.x0 < limit; });
    const auto count = end - start;
    if (count > max_pairs - offsets.back()) {
      throw std::length_error("too many candidate pairs; choose a smaller batch");
    }
    offsets.push_back(offsets.back() + static_cast<int>(count));
  }
  return {std::move(rects), std::move(offsets), gap};
}

#if defined(__CUDACC__)
#define HW2_SPACING_HD __host__ __device__
#else
#define HW2_SPACING_HD
#endif

HW2_SPACING_HD inline bool y_within_gap(const Rect& a, const Rect& b, int gap)
{
  return std::int64_t(a.y0) - b.y1 < gap && std::int64_t(b.y0) - a.y1 < gap;
}
#undef HW2_SPACING_HD

inline void spacing_cpu(const SpacingProblem& p, unsigned char* mask)
{
#pragma omp parallel for schedule(static)
  for (int i = 0; i < static_cast<int>(p.rectangles.size()); ++i) {
    const int start = p.offsets[i];
    const Rect& a = p.rectangles[i];
    for (int k = start; k < p.offsets[i + 1]; ++k) {
      mask[k] = y_within_gap(a, p.rectangles[i + 1 + (k - start)], p.gap);
    }
  }
}

}  // namespace hw2
