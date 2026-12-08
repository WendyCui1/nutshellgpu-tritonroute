// SPDX-License-Identifier: BSD-3-Clause
#include <cuda_runtime.h>

#include <algorithm>
#include <array>
#include <climits>
#include <iostream>
#include <numeric>
#include <random>
#include <stdexcept>
#include <vector>

#include "../src/hpwl_device.h"

void check(cudaError_t rc)
{
  if (rc != cudaSuccess) {
    throw std::runtime_error(cudaGetErrorString(rc));
  }
}
template <class T>
struct Buffer
{
  T* p = nullptr;
  explicit Buffer(size_t n)
  {
    if (n) {
      check(cudaMalloc(&p, n * sizeof(T)));
    }
  }
  ~Buffer() { cudaFree(p); }
  Buffer(const Buffer&) = delete;
};
void verify(const std::vector<int>& degrees)
{
  std::vector<int> off{0};
  for (int n : degrees) {
    off.push_back(off.back() + n);
  }
  const int n = degrees.size(), pins = off.back();
  std::vector<int> ids(pins), x(pins), y(pins);
  std::iota(ids.begin(), ids.end(), 0);
  std::mt19937 rng(42);
  std::shuffle(ids.begin(), ids.end(), rng);
  for (int i = 0; i < pins; ++i) {
    x[i] = int(rng() % 200001) - 100000;
    y[i] = int(rng() % 200001) - 100000;
  }
  if (pins > 1) {
    x[0] = INT_MIN;
    y[0] = INT_MAX;
    x[1] = INT_MAX;
    y[1] = INT_MIN;
  }
  Buffer<int> doff(off.size()), dids(pins), dx(pins), dy(pins);
  Buffer<int> dlx(n), dly(n), dux(n), duy(n);
  Buffer<unsigned long long> dtotal(1);
  cudaStream_t stream;
  check(cudaStreamCreateWithFlags(&stream, cudaStreamNonBlocking));
  check(cudaMemcpyAsync(doff.p,
                        off.data(),
                        off.size() * sizeof(int),
                        cudaMemcpyHostToDevice,
                        stream));
  if (pins) {
    check(cudaMemcpyAsync(dids.p,
                          ids.data(),
                          pins * sizeof(int),
                          cudaMemcpyHostToDevice,
                          stream));
  }
  for (int update = 0; update < 2; ++update) {
    if (update && pins) {
      x[0] = 123;
      y[0] = -456;
    }
    if (pins) {
      check(cudaMemcpyAsync(
          dx.p, x.data(), pins * sizeof(int), cudaMemcpyHostToDevice, stream));
      check(cudaMemcpyAsync(
          dy.p, y.data(), pins * sizeof(int), cudaMemcpyHostToDevice, stream));
    }
    std::vector<std::array<int, 4>> expected(n);
    long long truth = 0;
    for (int i = 0; i < n; ++i) {
      auto& b = expected[i];
      b = {INT_MAX, INT_MAX, INT_MIN, INT_MIN};
      for (int p = off[i]; p < off[i + 1]; ++p) {
        int k = ids[p];
        b[0] = std::min(b[0], x[k]);
        b[1] = std::min(b[1], y[k]);
        b[2] = std::max(b[2], x[k]);
        b[3] = std::max(b[3], y[k]);
      }
      if (b[2] >= b[0]) {
        truth += (static_cast<long long>(b[2]) - b[0])
                 + (static_cast<long long>(b[3]) - b[1]);
      }
    }
    for (int width : {4, 8, 16, 32}) {
      long long total = -1;
      if (hw2_hpwl_device(n,
                          doff.p,
                          dids.p,
                          dx.p,
                          dy.p,
                          dlx.p,
                          dly.p,
                          dux.p,
                          duy.p,
                          dtotal.p,
                          &total,
                          width,
                          stream)) {
        throw std::runtime_error("resident call failed");
      }
      if (total != truth) {
        throw std::runtime_error("total mismatch");
      }
      std::array<int*, 4> device{dlx.p, dly.p, dux.p, duy.p};
      std::vector<int> values(n);
      for (int j = 0; j < 4; ++j) {
        if (n) {
          check(cudaMemcpy(values.data(),
                           device[j],
                           n * sizeof(int),
                           cudaMemcpyDeviceToHost));
        }
        for (int i = 0; i < n; ++i) {
          if (values[i] != expected[i][j]) {
            throw std::runtime_error("bbox mismatch");
          }
        }
      }
    }
  }
  long long total;
  if (hw2_hpwl_device(n,
                      doff.p,
                      dids.p,
                      dx.p,
                      dy.p,
                      dlx.p,
                      dly.p,
                      dux.p,
                      duy.p,
                      dtotal.p,
                      &total,
                      3,
                      stream)
      == 0) {
    throw std::runtime_error("invalid subgroup accepted");
  }
  check(cudaStreamDestroy(stream));
}
int main()
{
  try {
    verify({});
    verify({0, 0, 0});
    verify({0, 1, 2, 3, 4, 7, 8, 15, 16, 31, 32, 33, 256, 1025, 15000});
    verify(std::vector<int>(257, 3));
    std::cout << "PASS resident HPWL: exact boxes/total, shuffled CSR, "
                 "updates, tails, extremes, 4 widths\n";
  } catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
  }
}
