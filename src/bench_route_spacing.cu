// SPDX-License-Identifier: BSD-3-Clause
#include "route_spacing.h"

#include <cuda_runtime.h>

#include <algorithm>
#include <chrono>
#include <climits>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <random>
#include <sstream>
#include <string>

namespace {
using hw2::Rect;
using hw2::SpacingProblem;
using Clock = std::chrono::steady_clock;

void check(cudaError_t result)
{
  if (result != cudaSuccess) {
    throw std::runtime_error(cudaGetErrorString(result));
  }
}

template <typename T>
struct Buffer
{
  explicit Buffer(size_t n)
  {
    check(cudaMalloc(&data, sizeof(T) * std::max(n, size_t{1})));
  }
  ~Buffer() { cudaFree(data); }
  Buffer(const Buffer&) = delete;
  T* data = nullptr;
};

template <int Width>
__global__ void spacing_kernel(const Rect* rects,
                               const int* offsets,
                               int n,
                               int gap,
                               unsigned char* mask)
{
  const int id = blockIdx.x * blockDim.x + threadIdx.x;
  const int i = id / Width;
  if (i >= n) {
    return;
  }
  const int begin = offsets[i];
  const int end = offsets[i + 1];
  const Rect a = rects[i];
  for (int k = begin + id % Width; k < end; k += Width) {
    mask[k] = hw2::y_within_gap(a, rects[i + 1 + (k - begin)], gap);
  }
}

enum class Transfer
{
  device_only,
  input_resident,
  round_trip
};

class Trial
{
 public:
  explicit Trial(const SpacingProblem& problem)
      : p_(problem), rects_(p_.rectangles.size()), offsets_(p_.offsets.size()),
        result_(p_.offsets.back())
  {
    upload();
    check(cudaEventCreate(&start_));
    check(cudaEventCreate(&end_));
  }
  ~Trial()
  {
    cudaEventDestroy(start_);
    cudaEventDestroy(end_);
  }

  double run(int width, Transfer transfer, std::vector<unsigned char>& mask)
  {
    const auto start = Clock::now();
    if (transfer == Transfer::round_trip) {
      upload();
    }
    if (transfer == Transfer::device_only) {
      check(cudaEventRecord(start_));
    }
    const int n = static_cast<int>(p_.rectangles.size());
    if (n) {
      if (width == 1) {
        spacing_kernel<1><<<(n + 127) / 128, 128>>>(
            rects_.data, offsets_.data, n, p_.gap, result_.data);
      } else {
        spacing_kernel<32><<<(n + 3) / 4, 128>>>(
            rects_.data, offsets_.data, n, p_.gap, result_.data);
      }
      check(cudaGetLastError());
    }
    if (transfer != Transfer::device_only) {
      download(mask);
      return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    }
    check(cudaEventRecord(end_));
    check(cudaEventSynchronize(end_));
    float ms = 0;
    check(cudaEventElapsedTime(&ms, start_, end_));
    download(mask);  // Correctness readback outside the resident device timing.
    return ms;
  }

 private:
  void upload()
  {
    check(cudaMemcpy(rects_.data, p_.rectangles.data(),
                     p_.rectangles.size() * sizeof(Rect), cudaMemcpyHostToDevice));
    check(cudaMemcpy(offsets_.data, p_.offsets.data(),
                     p_.offsets.size() * sizeof(int), cudaMemcpyHostToDevice));
  }
  void download(std::vector<unsigned char>& mask)
  {
    if (!mask.empty()) {
      check(cudaMemcpy(mask.data(), result_.data, mask.size(), cudaMemcpyDeviceToHost));
    } else {
      check(cudaDeviceSynchronize());
    }
  }
  const SpacingProblem& p_;
  Buffer<Rect> rects_;
  Buffer<int> offsets_;
  Buffer<unsigned char> result_;
  cudaEvent_t start_ = nullptr, end_ = nullptr;
};

void verify(const std::vector<unsigned char>& a, const std::vector<unsigned char>& b)
{
  if (a != b) {
    throw std::runtime_error("candidate masks do not match");
  }
}

void self_test()
{
  std::vector<Rect> data{{-100, 0, 110, 20}, {100, 21, 120, 26},
                         {100, 23, 120, 25}, {110, 0, 120, 20},
                         {113, 0, 120, 20}, {-90, -30, -80, -20},
                         {INT_MIN, INT_MIN, INT_MIN + 4, INT_MIN + 9},
                         {INT_MAX - 4, INT_MAX - 9, INT_MAX, INT_MAX}};
  std::mt19937 rng(821);
  for (int i = 0; i < 100; ++i) {
    const int x = static_cast<int>(rng() % 300) - 150;
    const int y = static_cast<int>(rng() % 300) - 150;
    data.push_back({x, y, x + 1 + static_cast<int>(rng() % 90),
                    y + 1 + static_cast<int>(rng() % 90)});
  }
  const auto p = hw2::make_spacing_problem(data, 3);
  std::vector<unsigned char> expected(p.offsets.back());
  for (size_t i = 0; i < p.rectangles.size(); ++i) {
    const Rect& a = p.rectangles[i];
    for (size_t j = i + 1; j < p.rectangles.size(); ++j) {
      const Rect& b = p.rectangles[j];
      const bool close = std::int64_t(b.x0) - a.x1 < p.gap
                         && std::int64_t(a.x0) - b.x1 < p.gap
                         && std::int64_t(b.y0) - a.y1 < p.gap
                         && std::int64_t(a.y0) - b.y1 < p.gap;
      const size_t offset = p.offsets[i] + (j - i - 1);
      if (offset < static_cast<size_t>(p.offsets[i + 1])) {
        expected[offset] = close;
      } else if (close) {
        throw std::runtime_error("x-filter discarded a close pair");
      }
    }
  }
  std::vector<unsigned char> actual(expected.size());
  hw2::spacing_cpu(p, actual.data());
  verify(expected, actual);
  Trial trial(p);
  for (int width : {1, 32}) {
    for (auto transfer : {Transfer::device_only, Transfer::input_resident,
                          Transfer::round_trip}) {
      trial.run(width, transfer, actual);
      verify(expected, actual);
    }
  }
}

void print_samples(const std::string& name, std::vector<double> times)
{
  std::cout << name << " samples_ms=";
  for (auto t : times) {
    std::cout << t << ',';
  }
  std::sort(times.begin(), times.end());
  std::cout << " median_ms=" << times[times.size()/2]
            << " max_ms=" << times.back() << '\n';
}
}  // namespace

int main(int argc, char** argv)
{
  try {
    self_test();
    std::cout << "PASS long rectangles, strict gap boundary, extreme coordinates, random brute force\n";
    if (argc == 2 && std::string(argv[1]) == "--self-test") {
      return 0;
    }
    if (argc < 3 || argc > 5) {
      throw std::invalid_argument("usage: bench_route_spacing FILE GAP [LIMIT|all] [x|y]");
    }
    std::ifstream file(argv[1]);
    if (!file) {
      throw std::runtime_error("cannot read rectangle file");
    }
    const std::string limit_arg = argc >= 4 ? argv[3] : "all";
    const size_t limit = limit_arg == "all" ? SIZE_MAX : std::stoul(limit_arg);
    const std::string axis = argc == 5 ? argv[4] : "x";
    if (axis != "x" && axis != "y") {
      throw std::invalid_argument("sweep axis must be x or y");
    }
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
      if (axis == "y") {
        std::swap(r.x0, r.y0);
        std::swap(r.x1, r.y1);
      }
      rects.push_back(r);
    }
    if (rects.empty()) {
      throw std::runtime_error("no rectangles");
    }
    const auto pack_begin = Clock::now();
    const auto p = hw2::make_spacing_problem(std::move(rects), std::stoi(argv[2]));
    const double prepare = std::chrono::duration<double, std::milli>(
                               Clock::now() - pack_begin).count();
    std::vector<unsigned char> expected(p.offsets.back()), mask(expected.size());
    hw2::spacing_cpu(p, expected.data());
    const auto setup_begin = Clock::now();
    Trial trial(p);
    const double setup = std::chrono::duration<double, std::milli>(
                             Clock::now() - setup_begin).count();
    std::cout << std::fixed << std::setprecision(6)
              << "rectangles=" << p.rectangles.size() << " sweep_axis=" << axis
              << " candidates=" << mask.size()
              << " close_pairs=" << std::accumulate(expected.begin(), expected.end(), 0LL)
              << " threshold_dbu=" << p.gap << " common_prepare_ms=" << prepare
              << " warm_cuda_allocation_upload_ms=" << setup << '\n';
    constexpr int mode_count = 7;
    const Transfer transfers[] = {
        Transfer::device_only, Transfer::input_resident, Transfer::round_trip
    };
    std::vector<double> timings[mode_count];
    for (int rep = -3; rep < 11; ++rep) {
      for (int offset = 0; offset < mode_count; ++offset) {
        const int mode = (rep + 3 + offset) % mode_count;
        double dt;
        if (mode == 0) {
          const auto start = Clock::now();
          hw2::spacing_cpu(p, mask.data());
          dt = std::chrono::duration<double, std::milli>(Clock::now() - start).count();
        } else {
          dt = trial.run(mode <= 3 ? 1 : 32, transfers[(mode - 1) % 3], mask);
        }
        verify(expected, mask);
        if (rep >= 0) {
          timings[mode].push_back(dt);
        }
      }
    }
    print_samples("cpu_mask", timings[0]);
    print_samples("cuda_thread_device", timings[1]);
    print_samples("cuda_thread_input_resident", timings[2]);
    print_samples("cuda_thread_with_copies", timings[3]);
    print_samples("cuda_warp_device", timings[4]);
    print_samples("cuda_warp_input_resident", timings[5]);
    print_samples("cuda_warp_with_copies", timings[6]);
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
