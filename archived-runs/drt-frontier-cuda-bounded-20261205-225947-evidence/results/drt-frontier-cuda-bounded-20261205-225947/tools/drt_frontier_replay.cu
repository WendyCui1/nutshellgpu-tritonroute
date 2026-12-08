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

struct State
{
  uint64_t priority;
  uint64_t coordinates;
  uint32_t path_cost;
  int32_t turn_length;
  int32_t via_x;
  int32_t via_y;

  __host__ __device__ bool outranks(const State& other) const
  {
    if (priority != other.priority) {
      return priority > other.priority;
    }
    const auto z = (coordinates >> 8) & 255;
    const auto other_z = (other.coordinates >> 8) & 255;
    if (z != other_z) {
      return z > other_z;
    }
    if (path_cost != other.path_cost) {
      return path_cost > other.path_cost;
    }
    if ((coordinates >> 16) != (other.coordinates >> 16)) {
      return (coordinates >> 16) < (other.coordinates >> 16);
    }
    if ((coordinates & 7) != (other.coordinates & 7)) {
      return (coordinates & 7) < (other.coordinates & 7);
    }
    if ((coordinates & 64) != (other.coordinates & 64)) {
      return (coordinates & 64) < (other.coordinates & 64);
    }
    if (turn_length != other.turn_length) {
      return turn_length < other.turn_length;
    }
    if (via_x != other.via_x) {
      return via_x < other.via_x;
    }
    if (via_y != other.via_y) {
      return via_y < other.via_y;
    }
    return (coordinates & 63) < (other.coordinates & 63);
  }

  __host__ __device__ bool same(const State& other) const
  {
    return priority == other.priority && coordinates == other.coordinates
           && path_cost == other.path_cost && turn_length == other.turn_length
           && via_x == other.via_x && via_y == other.via_y;
  }
};

struct Event
{
  uint32_t operation;
  uint32_t reserved;
  State state;
};

struct Search
{
  uint64_t event_start;
  uint64_t heap_start;
  uint32_t event_count;
};

static_assert(sizeof(Event) == 40);
static_assert(sizeof(State) == 32);

// Same physical key order for the host and the device. The trace has already
// selected the query inputs, so replay times priority queues in isolation.
template <unsigned Fanout>
__host__ __device__ uint32_t replay(const Event* events, uint32_t count, State* heap)
{
  uint32_t live = 0;
  for (uint32_t i = 0; i < count; ++i) {
    const Event& event = events[i];
    if (event.operation == 0) {
      const State state = event.state;
      uint32_t slot = live++;
      while (slot > 0) {
        const uint32_t parent = (slot - 1) / Fanout;
        if (!state.outranks(heap[parent])) {
          break;
        }
        heap[slot] = heap[parent];
        slot = parent;
      }
      heap[slot] = state;
    } else {
      if (live == 0 || !heap[0].same(event.state)) {
        return i + 1;
      }
      const State tail = heap[--live];
      if (live == 0) {
        continue;
      }
      uint32_t slot = 0;
      while (slot * Fanout + 1 < live) {
        const uint32_t first = slot * Fanout + 1;
        uint32_t best = first;
        for (uint32_t child = first + 1; child < first + Fanout && child < live; ++child) {
          if (heap[child].outranks(heap[best])) {
            best = child;
          }
        }
        if (!heap[best].outranks(tail)) {
          break;
        }
        heap[slot] = heap[best];
        slot = best;
      }
      heap[slot] = tail;
    }
  }
  return 0;
}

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

struct Input
{
  std::vector<Event> events;
  std::vector<Search> searches;
  uint64_t heap_capacity = 0;

  void read(const char* path)
  {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in) {
      throw std::runtime_error("cannot open a frontier capture");
    }
    const auto length = static_cast<std::streamoff>(in.tellg());
    if (length < 12 || length > 513LL * 1024 * 1024) {
      throw std::runtime_error("invalid capture size");
    }
    in.seekg(0);
    uint32_t header[3];
    in.read(reinterpret_cast<char*>(header), sizeof(header));
    if (!in || header[0] != 0x51545244u || header[1] != 2 || header[2] != sizeof(Event)) {
      throw std::runtime_error("invalid capture header");
    }
    events.reserve(events.size() + (length - sizeof(header)) / sizeof(Event));
    const auto first_query = searches.size();
    const auto first_event = events.size();
    std::streamoff remaining = length - sizeof(header);
    while (remaining > 0) {
      uint32_t count = 0;
      in.read(reinterpret_cast<char*>(&count), sizeof(count));
      remaining -= sizeof(count);
      if (!in) {
        throw std::runtime_error("missing capture footer");
      }
      if (count == 0) {
        uint32_t footer[4];
        in.read(reinterpret_cast<char*>(footer), sizeof(footer));
        const auto added = searches.size() - first_query;
        if (!in || remaining != sizeof(footer) || added == 0 || added != footer[1]
            || uint64_t{footer[1]} + footer[2] + footer[3] != footer[0]) {
          throw std::runtime_error("invalid capture footer or empty input workload");
        }
        std::printf("capture=%s recorded=%u empty=%u capacity_dropped=%u events=%zu\n",
                    path, footer[1], footer[2], footer[3], events.size() - first_event);
        return;
      }
      if (remaining < static_cast<std::streamoff>(count) * static_cast<std::streamoff>(sizeof(Event))) {
        throw std::runtime_error("invalid search record");
      }
      const auto start = events.size();
      events.resize(start + count);
      in.read(reinterpret_cast<char*>(events.data() + start), count * sizeof(Event));
      if (!in) {
        throw std::runtime_error("truncated search record");
      }
      remaining -= static_cast<std::streamoff>(count) * sizeof(Event);
      uint32_t live = 0;
      uint32_t peak = 0;
      for (std::size_t i = start; i < start + count; ++i) {
        if (events[i].operation == 0) {
          peak = std::max(peak, ++live);
        } else if (events[i].operation == 1 && live != 0) {
          --live;
        } else {
          throw std::runtime_error("invalid operation in the capture");
        }
      }
      searches.push_back({start, heap_capacity, count});
      heap_capacity += peak;
    }
    throw std::runtime_error("missing capture footer");
  }
};

double median(std::vector<double> values)
{
  std::sort(values.begin(), values.end());
  return values[values.size() / 2];
}

void require_match(const std::vector<uint32_t>& errors)
{
  for (std::size_t i = 0; i < errors.size(); ++i) {
    if (errors[i] != 0) {
      std::fprintf(stderr, "Mismatched pop in search %zu at event %u\n", i, errors[i]);
      throw std::runtime_error("queue correctness check failed");
    }
  }
}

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
