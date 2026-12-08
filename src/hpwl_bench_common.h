#pragma once
// SPDX-License-Identifier: BSD-3-Clause
#include <dlfcn.h>
#include <omp.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <climits>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

using Clock = std::chrono::steady_clock;
using Box = std::array<int, 4>;
struct Data
{
  std::vector<int> off{0}, xy;
};
double millis(Clock::time_point a)
{
  return std::chrono::duration<double, std::milli>(Clock::now() - a).count();
}
Data read_data(const char* file)
{
  std::ifstream in(file);
  std::string magic;
  long long nets;
  if (!(in >> magic >> nets) || magic != "HW2_HPWL_V1" || nets < 0
      || nets > 1000000) {
    throw std::runtime_error("invalid HPWL file header");
  }
  Data d;
  for (long long net = 0; net < nets; ++net) {
    long long degree;
    if (!(in >> degree) || degree < 0 || d.off.back() + degree > 20000000) {
      throw std::runtime_error("invalid HPWL file degree");
    }
    for (long long j = 0; j < 2 * degree; ++j) {
      long long v;
      if (!(in >> v) || v < INT_MIN || v > INT_MAX) {
        throw std::runtime_error("invalid coordinate");
      }
      d.xy.push_back(static_cast<int>(v));
    }
    d.off.push_back(d.off.back() + static_cast<int>(degree));
  }
  std::string extra;
  if (in >> extra) {
    throw std::runtime_error("trailing HPWL data");
  }
  return d;
}
long long reference(const Data& d, std::vector<Box>& boxes)
{
  long long total = 0;
  const int n = static_cast<int>(boxes.size());
#pragma omp parallel for num_threads(2) reduction(+ : total)
  for (int i = 0; i < n; ++i) {
    Box b{INT_MAX, INT_MAX, INT_MIN, INT_MIN};
    for (int p = d.off[i]; p < d.off[i + 1]; ++p) {
      b[0] = std::min(b[0], d.xy[2 * p]);
      b[1] = std::min(b[1], d.xy[2 * p + 1]);
      b[2] = std::max(b[2], d.xy[2 * p]);
      b[3] = std::max(b[3], d.xy[2 * p + 1]);
    }
    boxes[i] = b;
    if (b[2] >= b[0]) {
      total += (static_cast<long long>(b[2]) - b[0])
               + (static_cast<long long>(b[3]) - b[1]);
    }
  }
  return total;
}
template <class T>
T symbol(void* lib, const char* name)
{
  void* p = dlsym(lib, name);
  if (!p) {
    throw std::runtime_error(name);
  }
  return reinterpret_cast<T>(p);
}
void statistics(const std::vector<double>& a)
{
  auto sorted = a;
  std::sort(sorted.begin(), sorted.end());
  const auto n = sorted.size();
  const double median
      = n % 2 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2;
  std::cout << "{\"min_ms\":" << sorted.front() << ",\"median_ms\":" << median
            << ",\"mean_ms\":" << std::accumulate(a.begin(), a.end(), 0.0) / n
            << ",\"samples_ms\":[";
  for (size_t i = 0; i < n; ++i) {
    std::cout << (i ? "," : "") << a[i];
  }
  std::cout << "]}";
}
