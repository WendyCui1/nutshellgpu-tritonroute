// SPDX-License-Identifier: BSD-3-Clause
#include <cuda_runtime.h>

#include "hpwl_bench_common.h"
#include "hpwl_device.h"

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
    check(cudaMalloc(&p, std::max(size_t(1), n) * sizeof(T)));
  }
  ~Buffer() { cudaFree(p); }
  Buffer(const Buffer&) = delete;
};
int main(int argc, char** argv)
{
  try {
    if (argc != 2) {
      throw std::runtime_error("usage: bench_hpwl_device data.txt");
    }
    const Data data = read_data(argv[1]);
    const int n = data.off.size() - 1, pins = data.off.back();
    std::vector<Box> expected(n), output(n);
    const long long truth = reference(data, expected);
    const auto setup_start = Clock::now();
    cudaDeviceProp prop;
    check(cudaGetDeviceProperties(&prop, 0));
    Buffer<int> off(n + 1), ids(pins), x(pins), y(pins), lx(n), ly(n), ux(n),
        uy(n);
    Buffer<unsigned long long> total(1);
    cudaStream_t stream;
    check(cudaStreamCreateWithFlags(&stream, cudaStreamNonBlocking));
    std::vector<int> host_ids(pins), host_x(pins), host_y(pins), values(n);
    for (int i = 0; i < pins; ++i) {
      host_ids[i] = i;
      host_x[i] = data.xy[2 * i];
      host_y[i] = data.xy[2 * i + 1];
    }
    check(cudaMemcpyAsync(off.p,
                          data.off.data(),
                          (n + 1) * sizeof(int),
                          cudaMemcpyHostToDevice,
                          stream));
    if (pins) {
      check(cudaMemcpyAsync(ids.p,
                            host_ids.data(),
                            pins * sizeof(int),
                            cudaMemcpyHostToDevice,
                            stream));
      check(cudaMemcpyAsync(x.p,
                            host_x.data(),
                            pins * sizeof(int),
                            cudaMemcpyHostToDevice,
                            stream));
      check(cudaMemcpyAsync(y.p,
                            host_y.data(),
                            pins * sizeof(int),
                            cudaMemcpyHostToDevice,
                            stream));
    }
    check(cudaStreamSynchronize(stream));
    const double setup_ms = millis(setup_start);
    constexpr int warmups = 5;
    constexpr int repetitions = 51;
    constexpr std::array<int, 4> widths{4, 8, 16, 32};
    constexpr int modes = 1 + 2 * widths.size();
    std::vector<double> cpu;
    std::array<std::vector<double>, modes - 1> gpu;
    for (int rep = -warmups; rep < repetitions; ++rep) {
      for (int j = 0; j < modes; ++j) {
        const int mode = (rep + warmups + j) % modes;
        if (mode == 0) {
          const auto start = Clock::now();
          const auto result = reference(data, output);
          const auto elapsed = millis(start);
          if (result != truth || output != expected) {
            throw std::runtime_error("CPU mismatch");
          }
          if (rep >= 0) {
            cpu.push_back(elapsed);
          }
          continue;
        }
        const int trial = mode - 1;
        const int width = widths[trial / 2];
        const auto run = trial % 2 ? hw2_hpwl_device_split : hw2_hpwl_device;
        long long hpwl = -1;
        const auto start = Clock::now();
        const int rc = run(n,
                           off.p,
                           ids.p,
                           x.p,
                           y.p,
                           lx.p,
                           ly.p,
                           ux.p,
                           uy.p,
                           total.p,
                           &hpwl,
                           width,
                           stream);
        const auto elapsed = millis(start);
        if (rc || hpwl != truth) {
          throw std::runtime_error("resident HPWL failed");
        }
        if (rep >= 0) {
          gpu[trial].push_back(elapsed);
        }
        // Debug-only lazy mirror, outside steady API timing. Retained input
        // and output residency is explicit; this is not full-flow wall time.
        int* buffers[] = {lx.p, ly.p, ux.p, uy.p};
        for (int k = 0; k < 4; ++k) {
          if (n) {
            check(cudaMemcpy(values.data(),
                             buffers[k],
                             n * sizeof(int),
                             cudaMemcpyDeviceToHost));
          }
          for (int i = 0; i < n; ++i) {
            if (values[i] != expected[i][k]) {
              throw std::runtime_error("resident bbox mismatch");
            }
          }
        }
      }
    }
    check(cudaStreamDestroy(stream));
    std::cout
        << std::fixed << std::setprecision(6)
        << "{\"scope\":\"isolated_resident_OpenDB_HPWL\",\"gpu_compute_major\":"
        << prop.major << ",\"gpu_compute_minor\":" << prop.minor
        << ",\"nets\":" << n << ",\"pins\":" << pins
        << ",\"total_hpwl_dbu\":" << truth
        << ",\"setup_including_packing_H2D_ms\":" << setup_ms
        << ",\"exact_boxes_and_hpwl\":true,\"warmups\":" << warmups
        << ",\"repetitions\":" << repetitions << ",\"cpu_csr_2_threads\":";
    statistics(cpu);
    for (size_t i = 0; i < widths.size(); ++i) {
      std::cout << ",\"subgroup_" << widths[i] << "_host_wall_ms\":";
      statistics(gpu[2 * i]);
      std::cout << ",\"split_subgroup_" << widths[i] << "_host_wall_ms\":";
      statistics(gpu[2 * i + 1]);
    }
    std::cout << "}\n";
  } catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
  }
}
