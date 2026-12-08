// Replay real TritonRoute compact priority queues on the CPU and H20.
#include <cuda_runtime.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <fstream>
#include <stdexcept>
#include <thread>
#include <vector>

#include "drt_frontier_trace.h"

template <unsigned Fanout, bool Spread>
__global__ void replay_cuda(const Event* events,
                            const Search* searches,
                            std::size_t search_count,
                            State* heap,
                            uint32_t* mismatches)
{
  const auto index = Spread ? threadIdx.x * gridDim.x + blockIdx.x
                            : blockIdx.x * blockDim.x + threadIdx.x;
  if (index < search_count) {
    const Search s = searches[index];
    mismatches[index] = replay<Fanout>(events + s.event_start, s.event_count,
                                      heap + s.heap_start);
  }
}

void check(cudaError_t status)
{
  if (status != cudaSuccess) {
    throw std::runtime_error(cudaGetErrorString(status));
  }
}

template <typename T>
class DeviceBuffer
{
 public:
  explicit DeviceBuffer(std::size_t count) { check(cudaMalloc(&data, count * sizeof(T))); }
  ~DeviceBuffer() { cudaFree(data); }
  DeviceBuffer(const DeviceBuffer&) = delete;
  DeviceBuffer& operator=(const DeviceBuffer&) = delete;
  T* data = nullptr;
};

int main(int argc, char** argv)
{
  std::setvbuf(stdout, nullptr, _IOLBF, 0);
  try {
    if (argc < 2) {
      throw std::runtime_error("pass one or more frontier capture files");
    }
    using Clock = std::chrono::steady_clock;
    using Milliseconds = std::chrono::duration<double, std::milli>;
    const auto read_start = Clock::now();
    Input input;
    for (int i = 1; i < argc; ++i) {
      input.read(argv[i]);
    }
    if (input.searches.empty()) {
      throw std::runtime_error("capture has no searches");
    }
    std::stable_sort(input.searches.begin(), input.searches.end(),
                     [](const Search& a, const Search& b) { return a.event_count > b.event_count; });
    const double load_ms = Milliseconds(Clock::now() - read_start).count();
    const auto search_count = input.searches.size();
    std::vector<uint32_t> errors(search_count);
    std::vector<State> host_heap(input.heap_capacity);
    auto cpu_replay = [&] {
      std::atomic<std::size_t> next{0};
      auto work = [&] {
        for (;;) {
          const auto index = next.fetch_add(1, std::memory_order_relaxed);
          if (index >= search_count) {
            break;
          }
          const Search& s = input.searches[index];
          errors[index] = replay<4>(input.events.data() + s.event_start, s.event_count,
                                    host_heap.data() + s.heap_start);
        }
      };
      std::thread second(work);
      work();
      second.join();
    };
    cpu_replay();
    require_match(errors);
    std::vector<double> cpu_times;
    for (int repeat = 0; repeat < 5; ++repeat) {
      const auto start = Clock::now();
      cpu_replay();
      cpu_times.push_back(Milliseconds(Clock::now() - start).count());
      require_match(errors);
    }

    check(cudaSetDeviceFlags(cudaDeviceScheduleBlockingSync));
    DeviceBuffer<Event> dev_events(input.events.size());
    DeviceBuffer<Search> dev_searches(search_count);
    DeviceBuffer<State> dev_heap(input.heap_capacity);
    DeviceBuffer<uint32_t> dev_errors(search_count);
    cudaEvent_t begin, end;
    check(cudaEventCreate(&begin));
    check(cudaEventCreate(&end));
    auto copy_in = [&] {
      check(cudaMemcpy(dev_searches.data, input.searches.data(), search_count * sizeof(Search),
                       cudaMemcpyHostToDevice));
      check(cudaMemcpy(dev_events.data, input.events.data(), input.events.size() * sizeof(Event),
                       cudaMemcpyHostToDevice));
    };
    auto copy_out = [&] {
      check(cudaMemcpy(errors.data(), dev_errors.data, search_count * sizeof(uint32_t),
                       cudaMemcpyDeviceToHost));
    };
    const double cpu_ms = median(cpu_times);
    std::printf("searches=%zu events=%zu heap_states=%llu read_ms=%.3f cpu_two_threads_ms=%.3f\n",
                search_count, input.events.size(), static_cast<unsigned long long>(input.heap_capacity),
                load_ms, cpu_ms);
    for (const unsigned threads : {32u, 64u, 128u}) {
      for (const bool spread : {false, true}) {
        auto launch = [&] {
          const auto blocks = (search_count + threads - 1) / threads;
          if (spread) {
            replay_cuda<4, true><<<blocks, threads>>>(dev_events.data, dev_searches.data, search_count,
                                                     dev_heap.data, dev_errors.data);
          } else {
            replay_cuda<4, false><<<blocks, threads>>>(dev_events.data, dev_searches.data, search_count,
                                                      dev_heap.data, dev_errors.data);
          }
          check(cudaGetLastError());
        };
        std::vector<double> kernel_times, complete_times;
        for (int repeat = 0; repeat < 3; ++repeat) {
          const auto start = Clock::now();
          copy_in();
          check(cudaEventRecord(begin));
          launch();
          check(cudaEventRecord(end));
          copy_out();
          complete_times.push_back(Milliseconds(Clock::now() - start).count());
          float kernel_ms = 0;
          check(cudaEventElapsedTime(&kernel_ms, begin, end));
          kernel_times.push_back(kernel_ms);
          require_match(errors);
          // A first run already four times slower than the CPU establishes
          // the direction of this comparison without more long GPU trials.
          if (repeat == 0 && kernel_ms > 4.0 * cpu_ms) {
            break;
          }
        }
        std::printf("threads_per_block=%u spread=%d repeats=%zu kernel_ms=%.3f transfer_and_kernel_ms=%.3f\n",
                    threads, spread, kernel_times.size(), median(kernel_times), median(complete_times));
      }
    }
    check(cudaEventDestroy(begin));
    check(cudaEventDestroy(end));
  } catch (const std::exception& error) {
    std::fprintf(stderr, "%s\n", error.what());
    return 1;
  }
}
