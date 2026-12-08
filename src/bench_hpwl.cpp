// SPDX-License-Identifier: BSD-3-Clause
#include "hpwl_bench_common.h"

int main(int argc, char** argv)
{
  try {
    if (argc != 3) {
      throw std::runtime_error("usage: bench_hpwl data.txt libhw2_hpwl.so");
    }
    const Data d = read_data(argv[1]);
    const int n = d.off.size() - 1;
    std::vector<Box> expected(n), output(n);
    const auto truth = reference(d, expected);
    const auto cold = Clock::now();
    void* lib = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
      throw std::runtime_error(dlerror());
    }
    auto create
        = symbol<void* (*) (int, int, const int*)>(lib, "hw2_hpwl_create");
    auto destroy = symbol<void (*)(void*)>(lib, "hw2_hpwl_destroy");
    auto run = symbol<int (*)(void*, const int*, int*, long long*, int)>(
        lib, "hw2_hpwl_run");
    auto error = symbol<const char* (*) ()>(lib, "hw2_hpwl_error");
    auto kernel_ms = symbol<float (*)(void*)>(lib, "hw2_hpwl_kernel_ms");
    void* ctx = create(n, d.off.back(), d.off.data());
    if (!ctx) {
      throw std::runtime_error(error());
    }
    const double setup_ms = millis(cold);
    std::vector<double> cpu, wall[6], kernel[6];
    for (int rep = -5; rep < 51; ++rep) {
      auto start = Clock::now();
      auto c = reference(d, output);
      const double cpu_ms = millis(start);
      if (c != truth || output != expected) {
        throw std::runtime_error("CPU reference changed");
      }
      if (rep >= 0) {
        cpu.push_back(cpu_ms);
      }
      for (int j = 0; j < 6; ++j) {
        const int mode = ((rep + 6) + j) % 6;
        long long total = -1;
        start = Clock::now();
        const int rc = run(ctx,
                           d.xy.data(),
                           reinterpret_cast<int*>(output.data()),
                           &total,
                           mode);
        const double ms = millis(start);
        if (rc) {
          throw std::runtime_error(error());
        }
        if (total != truth || output != expected) {
          throw std::runtime_error("GPU bbox or HPWL mismatch");
        }
        if (rep >= 0) {
          wall[mode].push_back(ms);
          kernel[mode].push_back(kernel_ms(ctx));
        }
      }
    }
    destroy(ctx);
    dlclose(lib);
    std::cout
        << std::fixed << std::setprecision(6)
        << "{\"scope\":\"isolated_OpenDB_HPWL\",\"nets\":" << n
        << ",\"pins\":" << d.off.back() << ",\"total_hpwl_dbu\":" << truth
        << ",\"exact_boxes_and_hpwl\":true,\"warmups\":5,\"repetitions\":51"
        << ",\"gpu_setup_ms\":" << setup_ms << ",\"cpu_csr_2_threads\":";
    statistics(cpu);
    for (int mode = 0; mode < 6; ++mode) {
      std::cout << ",\"mode_" << mode << "\":{\"host_wall_including_H2D_D2H\":";
      statistics(wall[mode]);
      std::cout << ",\"device_kernels\":";
      statistics(kernel[mode]);
      std::cout << "}";
    }
    std::cout << "}\n";
    return 0;
  } catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
  }
}
