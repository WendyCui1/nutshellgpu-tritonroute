// SPDX-License-Identifier: BSD-3-Clause
//
// FastGR Section III-D, isolated two-pin L-pattern scoring (zero child cost).
// CUDA: nvcc -O3 -std=c++17 -arch=sm_90 -Xcompiler=-pthread src/bench_lpattern.cu -o bench_lpattern
// Host checks: c++ -O3 -std=c++17 -pthread -DLPATTERN_CPU_ONLY -x c++ src/bench_lpattern.cu -o bench_lpattern_host
// Run either executable with --self-test.

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#ifndef LPATTERN_CPU_ONLY
#include <cuda_runtime.h>
#define LPATTERN_HD __host__ __device__
#else
#define LPATTERN_HD
#endif

namespace {
constexpr int max_layers = 16;
constexpr int via_step_cost = 5;
constexpr int max_dimension = 8192;
constexpr std::uint32_t unreachable = UINT32_MAX;
using Score = std::uint32_t;
using Clock = std::chrono::steady_clock;

struct Net
{
  int x1, y1, x2, y2;
};

struct GridView
{
  const int* wire;
  int width, height, layers;
  unsigned horizontal;
};

// Lower cost wins. For equal costs, prefer H-first, then the lower source layer.
LPATTERN_HD constexpr Score pack_score(int cost, int bend, int source)
{
  return (static_cast<Score>(cost) << 5) | (bend << 4) | source;
}

LPATTERN_HD bool is_horizontal(GridView grid, int layer)
{
  return ((grid.horizontal >> layer) & 1u) != 0;
}

std::vector<int> build_wire_prefixes(const std::vector<int>& raw, GridView grid)
{
  std::vector<int> wire(raw.size());
  const int plane = grid.width * grid.height;
  for (int layer = 0; layer < grid.layers; ++layer) {
    const bool h = is_horizontal(grid, layer);
    const int line_count = h ? grid.height : grid.width;
    const int line_length = h ? grid.width : grid.height;
    const int base = layer * plane;
    for (int line = 0; line < line_count; ++line) {
      int prefix = 0;
      for (int p = 0; p < line_length; ++p) {
        const int x = h ? p : line;
        const int y = h ? line : p;
        wire[base + line * line_length + p] = prefix;
        prefix += raw[base + y * grid.width + x];
      }
    }
  }
  return wire;
}

LPATTERN_HD int wire_cost(GridView grid, int layer, bool horizontal,
                          int line, int a, int b)
{
  const int length = horizontal ? grid.width : grid.height;
  const int start = layer * grid.width * grid.height + line * length;
  const int delta = grid.wire[start + b] - grid.wire[start + a];
  return delta < 0 ? -delta : delta;
}

LPATTERN_HD int via_cost(int source, int target)
{
  const int delta = source - target;
  return via_step_cost * (delta < 0 ? -delta : delta);
}

void score_cpu(GridView grid, Net n, Score* output)
{
  const bool has_x = n.x1 != n.x2;
  const bool has_y = n.y1 != n.y2;
  if (!has_x && !has_y) {
    for (int target = 0; target < grid.layers; ++target) {
      output[target] = pack_score(0, 0, target);
    }
    return;
  }

  // Cache each of the two first-leg costs per source layer, then enumerate
  // only legal source layers for a bend. The target-leg cost is common
  // across the enumerated source layers.
  int first[2][max_layers];
  int sources[2][max_layers];
  int count[2]{};
  int second[2][max_layers];
  for (int layer = 0; layer < grid.layers; ++layer) {
    const bool h = is_horizontal(grid, layer);
    if (h || !has_x) {
      sources[0][count[0]] = layer;
      first[0][count[0]++] = has_x
          ? wire_cost(grid, layer, true, n.y1, n.x1, n.x2) : 0;
    }
    if (!h || !has_y) {
      sources[1][count[1]] = layer;
      first[1][count[1]++] = has_y
          ? wire_cost(grid, layer, false, n.x1, n.y1, n.y2) : 0;
    }
    second[0][layer] = !has_y ? 0
        : (h ? -1 : wire_cost(grid, layer, false, n.x2, n.y1, n.y2));
    second[1][layer] = !has_x ? 0
        : (h ? wire_cost(grid, layer, true, n.y2, n.x1, n.x2) : -1);
  }
  for (int target = 0; target < grid.layers; ++target) {
    Score best = unreachable;
    for (int bend = 0; bend < 2; ++bend) {
      if (second[bend][target] < 0) {
        continue;
      }
      for (int i = 0; i < count[bend]; ++i) {
        const int source = sources[bend][i];
        const int cost = first[bend][i] + via_cost(source, target)
                         + second[bend][target];
        best = std::min(best, pack_score(cost, bend, source));
      }
    }
    output[target] = best;
  }
}

struct Grid
{
  int width, height, layers;
  unsigned horizontal;
  std::vector<int> wire;

  GridView view() const { return {wire.data(), width, height, layers, horizontal}; }
};

bool valid_coord(int x)
{
  return x >= 0 && x < max_dimension;
}

std::vector<Net> load_nets(const std::string& path, std::size_t limit)
{
  std::ifstream file(path);
  if (!file) {
    throw std::runtime_error("cannot read endpoints: " + path);
  }
  std::vector<Net> nets;
  std::string line;
  while (nets.size() < limit && std::getline(file, line)) {
    std::istringstream row(line);
    Net net;
    std::string extra;
    if (!(row >> net.x1 >> net.y1 >> net.x2 >> net.y2) || (row >> extra)
        || !valid_coord(net.x1) || !valid_coord(net.y1)
        || !valid_coord(net.x2) || !valid_coord(net.y2)) {
      throw std::runtime_error("invalid endpoint row " + std::to_string(nets.size() + 1));
    }
    nets.push_back(net);
  }
  if (nets.empty()) {
    throw std::runtime_error("no endpoint pairs");
  }
  return nets;
}

int measured_edge_cost(double capacity, double usage)
{
  // A positive wirelength term, utilization pressure and overflow pressure.
  // A zero-capacity edge is expensive but remains a finite fallback.
  const auto penalty = [](double x) { return static_cast<int>(std::min(255.0, x) + 0.5); };
  if (capacity == 0.0) {
    return 512 + penalty(16.0 * usage);
  }
  return 1 + penalty(8.0 * usage / capacity)
         + penalty(16.0 * std::max(0.0, usage - capacity));
}

Grid load_measured_grid(const std::string& path)
{
  struct Edge
  {
    int x, y, layer, cost;
  };
  std::ifstream file(path);
  if (!file) {
    throw std::runtime_error("cannot read routing grid: " + path);
  }
  Grid grid{};
  unsigned seen_layers = 0;
  std::vector<Edge> edges;
  std::string line;
  while (std::getline(file, line)) {
    std::istringstream row(line);
    Edge edge{};
    char axis;
    double capacity, usage;
    std::string extra;
    if (!(row >> edge.layer >> axis >> edge.x >> edge.y >> capacity >> usage)
        || (row >> extra) || edge.layer < 0 || edge.layer >= max_layers
        || !valid_coord(edge.x) || !valid_coord(edge.y) || (axis != 'H' && axis != 'V')
        || !std::isfinite(capacity) || !std::isfinite(usage)
        || capacity < 0.0 || usage < 0.0) {
      throw std::runtime_error("invalid grid row " + std::to_string(edges.size() + 1));
    }
    const auto bit = 1u << edge.layer;
    if ((seen_layers & bit) && static_cast<bool>(grid.horizontal & bit) != (axis == 'H')) {
      throw std::runtime_error("inconsistent preferred direction for a grid layer");
    }
    seen_layers |= bit;
    if (axis == 'H') {
      grid.horizontal |= bit;
    }
    grid.width = std::max(grid.width, edge.x + 1);
    grid.height = std::max(grid.height, edge.y + 1);
    grid.layers = std::max(grid.layers, edge.layer + 1);
    edge.cost = measured_edge_cost(capacity, usage);
    edges.push_back(edge);
  }
  const auto cells = static_cast<std::size_t>(grid.width) * grid.height * grid.layers;
  if (cells == 0 || edges.size() != cells) {
    throw std::runtime_error("grid must include every cell on contiguous zero-based layers");
  }
  std::vector<int> raw(cells);
  const int plane = grid.width * grid.height;
  for (Edge edge : edges) {
    auto& cost = raw[edge.layer * plane + edge.y * grid.width + edge.x];
    if (cost != 0) {
      throw std::runtime_error("duplicate grid cell");
    }
    cost = edge.cost;
  }
  grid.wire = build_wire_prefixes(raw, grid.view());
  return grid;
}

Grid make_synthetic_grid(const std::vector<Net>& nets, int layers)
{
  Grid grid{0, 0, layers, 0x5555u & ((1u << layers) - 1), {}};
  for (Net net : nets) {
    grid.width = std::max({grid.width, net.x1 + 1, net.x2 + 1});
    grid.height = std::max({grid.height, net.y1 + 1, net.y2 + 1});
  }
  std::vector<int> raw(static_cast<std::size_t>(grid.width) * grid.height * grid.layers);
  for (std::uint32_t i = 0; i < raw.size(); ++i) {
    std::uint32_t hash = i * 2654435761u;
    raw[i] = 1 + ((hash ^ (hash >> 13)) & 31u);
  }
  grid.wire = build_wire_prefixes(raw, grid.view());
  return grid;
}

// The thread team persists for all repeats. Timing includes work dispatch,
// completion and writing CPU results, but excludes creating the team.
class CpuTeam
{
 public:
  CpuTeam(GridView grid, const std::vector<Net>& nets, std::vector<Score>& output,
          int workers)
      : grid_(grid), nets_(nets), output_(output), count_(workers)
  {
    try {
      for (int worker = 1; worker < count_; ++worker) {
        threads_.emplace_back([this, worker] { work(worker); });
      }
    } catch (...) {
      stop();
      throw;
    }
  }

  ~CpuTeam() { stop(); }

  void run()
  {
    if (count_ > 1) {
      {
        std::lock_guard lock(mutex_);
        pending_ = count_ - 1;
        ++generation_;
      }
      ready_.notify_all();
    }
    run_chunk(0);
    if (count_ > 1) {
      std::unique_lock lock(mutex_);
      finished_.wait(lock, [this] { return pending_ == 0; });
    }
  }

 private:
  void run_chunk(int worker)
  {
    const std::size_t begin = nets_.size() * worker / count_;
    const std::size_t end = nets_.size() * (worker + 1) / count_;
    for (std::size_t i = begin; i < end; ++i) {
      score_cpu(grid_, nets_[i], output_.data() + i * grid_.layers);
    }
  }

  void work(int worker)
  {
    std::unique_lock lock(mutex_);
    int seen = 0;
    while (true) {
      ready_.wait(lock, [&] { return stopping_ || seen != generation_; });
      if (stopping_) {
        return;
      }
      seen = generation_;
      lock.unlock();
      run_chunk(worker);
      lock.lock();
      if (--pending_ == 0) {
        finished_.notify_one();
      }
    }
  }

  void stop()
  {
    {
      std::lock_guard lock(mutex_);
      stopping_ = true;
    }
    ready_.notify_all();
    for (auto& thread : threads_) {
      thread.join();
    }
  }

  GridView grid_;
  const std::vector<Net>& nets_;
  std::vector<Score>& output_;
  int count_;
  std::mutex mutex_;
  std::condition_variable ready_, finished_;
  bool stopping_ = false;
  int generation_ = 0, pending_ = 0;
  std::vector<std::thread> threads_;
};

#ifndef LPATTERN_CPU_ONLY
template <int Group>
__global__ void lpattern_kernel(GridView grid, const Net* nets, int outputs, Score* result)
{
  const int thread = blockIdx.x * blockDim.x + threadIdx.x;
  const int index = thread / Group;
  if (index >= outputs) {
    return;
  }
  const int lane = threadIdx.x % Group;
  const int target = index % grid.layers;
  const Net n = nets[index / grid.layers];
  const bool has_x = n.x1 != n.x2;
  const bool has_y = n.y1 != n.y2;
  if (!has_x && !has_y) {
    if (lane == 0) {
      result[index] = pack_score(0, 0, target);
    }
    return;
  }

  const int source = lane % (Group / 2);
  const int bend = lane / (Group / 2);
  const bool first_h = bend == 0;
  const bool first_nonempty = first_h ? has_x : has_y;
  const bool second_nonempty = first_h ? has_y : has_x;
  Score best = unreachable;
  if (source < grid.layers
      && (!first_nonempty || is_horizontal(grid, source) == first_h)
      && (!second_nonempty || is_horizontal(grid, target) != first_h)) {
    const int first = !first_nonempty ? 0 : (first_h
        ? wire_cost(grid, source, true, n.y1, n.x1, n.x2)
        : wire_cost(grid, source, false, n.x1, n.y1, n.y2));
    const int second = !second_nonempty ? 0 : (first_h
        ? wire_cost(grid, target, false, n.x2, n.y1, n.y2)
        : wire_cost(grid, target, true, n.y2, n.x1, n.x2));
    best = pack_score(first + via_cost(source, target) + second, bend, source);
  }
  constexpr unsigned group_mask = 0xffffffffu >> (32 - Group);
  const unsigned mask = group_mask << ((threadIdx.x % 32) / Group * Group);
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 800
  if constexpr (Group == 32) {
    best = __reduce_min_sync(mask, best);
  } else
#endif
  {
    for (int offset = Group / 2; offset > 0; offset /= 2) {
      const Score other = __shfl_down_sync(mask, best, offset, Group);
      best = other < best ? other : best;
    }
  }
  if (lane == 0) {
    result[index] = best;
  }
}

void cuda_check(cudaError_t status)
{
  if (status != cudaSuccess) {
    throw std::runtime_error(cudaGetErrorString(status));
  }
}

template <typename T>
struct DeviceBuffer
{
  T* data = nullptr;
  explicit DeviceBuffer(std::size_t count) { cuda_check(cudaMalloc(&data, count * sizeof(T))); }
  ~DeviceBuffer() { cudaFree(data); }
  DeviceBuffer(const DeviceBuffer&) = delete;
};

struct CudaEvent
{
  cudaEvent_t event = nullptr;
  CudaEvent() { cuda_check(cudaEventCreate(&event)); }
  ~CudaEvent() { cudaEventDestroy(event); }
  CudaEvent(const CudaEvent&) = delete;
};

enum class Transfer { device_only, input_resident, round_trip };

class GpuTrial
{
 public:
  GpuTrial(GridView grid, std::size_t wire_count, const std::vector<Net>& nets)
      : grid_(grid), wire_count_(wire_count), nets_(nets),
        wire_(wire_count), net_in_(nets.size()), result_(nets.size() * grid.layers)
  {
    upload();
  }

  double run(Transfer transfer, std::vector<Score>& output)
  {
    const auto start = Clock::now();
    if (transfer == Transfer::round_trip) {
      upload();
    }
    if (transfer == Transfer::device_only) {
      cuda_check(cudaEventRecord(begin_.event));
    }
    GridView device = grid_;
    device.wire = wire_.data;
    const int count = static_cast<int>(output.size());
    constexpr int threads = 128;
    if (device.layers <= 8) {
      lpattern_kernel<16><<<(count + 7) / 8, threads>>>(
          device, net_in_.data, count, result_.data);
    } else {
      lpattern_kernel<32><<<(count + 3) / 4, threads>>>(
          device, net_in_.data, count, result_.data);
    }
    cuda_check(cudaGetLastError());
    if (transfer == Transfer::device_only) {
      cuda_check(cudaEventRecord(end_.event));
      cuda_check(cudaEventSynchronize(end_.event));
      float elapsed = 0;
      cuda_check(cudaEventElapsedTime(&elapsed, begin_.event, end_.event));
      download(output);  // Outside the kernel-only timer.
      return elapsed;
    }
    download(output);
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
  }

 private:
  void upload()
  {
    cuda_check(cudaMemcpy(wire_.data, grid_.wire, wire_count_ * sizeof(int),
                          cudaMemcpyHostToDevice));
    cuda_check(cudaMemcpy(net_in_.data, nets_.data(), nets_.size() * sizeof(Net),
                          cudaMemcpyHostToDevice));
  }

  void download(std::vector<Score>& output)
  {
    cuda_check(cudaMemcpy(output.data(), result_.data, output.size() * sizeof(Score),
                          cudaMemcpyDeviceToHost));
  }

  GridView grid_;
  std::size_t wire_count_;
  const std::vector<Net>& nets_;
  DeviceBuffer<int> wire_;
  DeviceBuffer<Net> net_in_;
  DeviceBuffer<Score> result_;
  CudaEvent begin_, end_;
};
#endif

// Deliberately walk each unit edge and via instead of consulting prefixes.
// The exhaustive tests exercise every coordinate pair of a small grid.
std::vector<Score> brute_force(const std::vector<int>& raw, GridView grid, Net n)
{
  const auto wire_cost = [&](int x, int y, int to_x, int to_y, int layer) {
    if ((x != to_x && !is_horizontal(grid, layer))
        || (y != to_y && is_horizontal(grid, layer))) {
      return -1;
    }
    const int layer_start = layer * grid.width * grid.height;
    int cost = 0;
    for (int left = std::min(x, to_x); left < std::max(x, to_x); ++left) {
      cost += raw[layer_start + y * grid.width + left];
    }
    for (int bottom = std::min(y, to_y); bottom < std::max(y, to_y); ++bottom) {
      cost += raw[layer_start + bottom * grid.width + x];
    }
    return cost;
  };

  std::vector<Score> best(grid.layers, unreachable);
  for (int target = 0; target < grid.layers; ++target) {
    for (int bend = 0; bend < 2; ++bend) {
      const int bx = bend == 0 ? n.x2 : n.x1;
      const int by = bend == 0 ? n.y1 : n.y2;
      for (int source = 0; source < grid.layers; ++source) {
        const int first = wire_cost(n.x1, n.y1, bx, by, source);
        const int second = wire_cost(bx, by, n.x2, n.y2, target);
        if (first >= 0 && second >= 0) {
          int cost = first + second;
          for (int layer = std::min(source, target);
               layer < std::max(source, target); ++layer) {
            cost += via_step_cost;
          }
          best[target] = std::min(best[target], pack_score(cost, bend, source));
        }
      }
    }
  }
  return best;
}

void verify(const std::vector<Score>& expected, const std::vector<Score>& actual,
            int layers)
{
  const auto mismatch = std::mismatch(expected.begin(), expected.end(),
                                      actual.begin(), actual.end());
  if (mismatch.first != expected.end() || mismatch.second != actual.end()) {
    const auto index = mismatch.first - expected.begin();
    throw std::runtime_error("score mismatch at connection "
                             + std::to_string(index / layers) + ", target layer "
                             + std::to_string(index % layers));
  }
}

void self_test()
{
  constexpr int width = 4, height = 3, plane = width * height;
  GridView grid{nullptr, width, height, 4, 0b0101u};
  std::vector<int> raw(grid.layers * plane);
  for (int layer = 0; layer < grid.layers; ++layer) {
    std::fill_n(raw.begin() + layer * plane, plane,
                is_horizontal(grid, layer) ? 2 : 3);
  }
  auto prefix = build_wire_prefixes(raw, grid);
  grid.wire = prefix.data();
  std::vector<Score> actual(grid.layers);
  score_cpu(grid, {0, 0, 3, 2}, actual.data());
  verify({561, 544, 561, 546}, actual, grid.layers);
  score_cpu(grid, {3, 2, 3, 2}, actual.data());
  verify({0, 1, 2, 3}, actual, grid.layers);

  constexpr int test_layers[] = {4, 4, 4, 4, 5, max_layers};
  constexpr unsigned test_masks[] = {0b0101u, 0b1100u, 0b1111u, 0b0000u, 0b10101u, 0xa9a9u};
  for (int test = 0; test < 6; ++test) {
    grid.layers = test_layers[test];
    grid.horizontal = test_masks[test];
    raw.resize(grid.layers * plane);
    for (int i = 0; i < static_cast<int>(raw.size()); ++i) {
      raw[i] = 1 + (i * i + 5 * i) % 29;
    }
    prefix = build_wire_prefixes(raw, grid);
    grid.wire = prefix.data();
    std::vector<Net> nets;
    std::vector<Score> expected;
    for (int a = 0; a < plane; ++a) {
      for (int b = 0; b < plane; ++b) {
        const Net n{a % width, a / width, b % width, b / width};
        nets.push_back(n);
        const auto oracle = brute_force(raw, grid, n);
        expected.insert(expected.end(), oracle.begin(), oracle.end());
      }
    }
    // Exercise a partial launch block. The unmatched groups take no part
    // in the shuffle even when only one of the two subgroups is active.
    nets.push_back({3, 2, 0, 0});
    const auto oracle = brute_force(raw, grid, nets.back());
    expected.insert(expected.end(), oracle.begin(), oracle.end());
    actual.resize(expected.size());
    CpuTeam cpu(grid, nets, actual, 3);
    cpu.run();
    verify(expected, actual, grid.layers);
#ifndef LPATTERN_CPU_ONLY
    GpuTrial gpu(grid, prefix.size(), nets);
    for (Transfer scope : {Transfer::device_only, Transfer::input_resident,
                           Transfer::round_trip}) {
      std::fill(actual.begin(), actual.end(), unreachable);
      gpu.run(scope, actual);
      verify(expected, actual, grid.layers);
    }
#endif
  }
  verify({1, 9, 39, 512, 544},
         {static_cast<Score>(measured_edge_cost(8, 0)),
          static_cast<Score>(measured_edge_cost(1, 1)),
          static_cast<Score>(measured_edge_cost(1, 2.25)),
          static_cast<Score>(measured_edge_cost(0, 0)),
          static_cast<Score>(measured_edge_cost(0, 2))}, 1);
#ifdef LPATTERN_CPU_ONLY
  std::cout << "PASS CPU prefix scorer vs direct edge walk\n";
#else
  std::cout << "PASS CPU and CUDA prefix scorers vs direct edge walk\n";
#endif
}

double median(std::vector<double> values)
{
  std::sort(values.begin(), values.end());
  const auto middle = values.size() / 2;
  return values.size() % 2 ? values[middle]
                           : (values[middle - 1] + values[middle]) / 2;
}

void print_samples(const char* label, const std::vector<double>& samples,
                   const std::vector<double>& cpu = {})
{
  std::cout << label << " samples_ms=";
  for (std::size_t i = 0; i < samples.size(); ++i) {
    if (i != 0) {
      std::cout << ',';
    }
    std::cout << samples[i];
  }
  std::cout << " median_ms=" << median(samples)
            << " max_ms=" << *std::max_element(samples.begin(), samples.end());
  if (!cpu.empty()) {
    std::vector<double> ratios(samples.size());
    for (std::size_t i = 0; i < samples.size(); ++i) {
      ratios[i] = cpu[i] / samples[i];
    }
    std::cout << " paired_speedup_median=" << median(ratios)
              << " paired_speedup_min=" << *std::min_element(ratios.begin(), ratios.end());
  }
  std::cout << '\n';
}

std::size_t parse_count(const std::string& arg, const char* name, std::size_t maximum)
{
  std::size_t end = 0;
  unsigned long long value = 0;
  if (!arg.empty() && std::all_of(arg.begin(), arg.end(), [](char c) {
        return c >= '0' && c <= '9';
      })) {
    value = std::stoull(arg, &end);
  }
  if (value == 0 || end != arg.size() || value > maximum) {
    throw std::invalid_argument(std::string("invalid ") + name + ": " + arg);
  }
  return static_cast<std::size_t>(value);
}

void run_benchmark(const std::vector<Net>& nets, const Grid& grid, int threads,
                   int repeats, double prepare_ms, bool measured)
{
  const auto output_count = nets.size() * grid.layers;
  if (output_count > std::numeric_limits<int>::max() / 32) {
    throw std::runtime_error("too many endpoint pairs for one launch");
  }
  auto view = grid.view();
  std::vector<Score> expected(output_count), actual(output_count);
  std::size_t same_gcell = 0, two_leg = 0;
  for (std::size_t i = 0; i < nets.size(); ++i) {
    const Net n = nets[i];
    if (n.x1 == n.x2 && n.y1 == n.y2) {
      ++same_gcell;
    }
    if (n.x1 != n.x2 && n.y1 != n.y2) {
      ++two_leg;
    }
    score_cpu(view, n, expected.data() + i * grid.layers);
  }
  CpuTeam cpu(view, nets, actual, threads);
#ifndef LPATTERN_CPU_ONLY
  const auto gpu_begin = Clock::now();
  GpuTrial gpu(view, grid.wire.size(), nets);
  const double gpu_setup = std::chrono::duration<double, std::milli>(
      Clock::now() - gpu_begin).count();
  constexpr int modes = 4;
  constexpr Transfer scopes[] = {Transfer::device_only, Transfer::input_resident,
                                  Transfer::round_trip};
#else
  constexpr int modes = 1;
#endif
  constexpr int warmups = 3;
  std::vector<double> times[modes];
  for (int rep = -warmups; rep < repeats; ++rep) {
    for (int offset = 0; offset < modes; ++offset) {
      const int mode = (rep + warmups + offset) % modes;
      double elapsed;
      std::fill(actual.begin(), actual.end(), unreachable);
      if (mode == 0) {
        const auto start = Clock::now();
        cpu.run();
        elapsed = std::chrono::duration<double, std::milli>(Clock::now() - start).count();
      }
#ifndef LPATTERN_CPU_ONLY
      else {
        elapsed = gpu.run(scopes[mode - 1], actual);
      }
#endif
      verify(expected, actual, grid.layers);
      if (rep >= 0) {
        times[mode].push_back(elapsed);
      }
    }
  }
  std::uint64_t fingerprint = 14695981039346656037ull;
  for (Score word : expected) {
    fingerprint = (fingerprint ^ word) * 1099511628211ull;
  }
  std::cout << std::fixed << std::setprecision(6)
            << "connections=" << nets.size() << " two_leg=" << two_leg
            << " same_gcell=" << same_gcell << " target_scores=" << output_count
            << " width=" << grid.width << " height=" << grid.height
            << " layers=" << grid.layers << " horizontal_mask=" << grid.horizontal
            << " grid=" << (measured ? "capacity_usage" : "synthetic")
            << " cpu_threads=" << threads << " warmups=" << warmups << " repeats=" << repeats
            << " exact=true score_fingerprint=" << fingerprint
            << " common_prepare_ms=" << prepare_ms;
#ifndef LPATTERN_CPU_ONLY
  std::cout << " cuda_allocation_upload_ms=" << gpu_setup;
#endif
  std::cout << '\n';
  print_samples("cpu_threads", times[0]);
#ifndef LPATTERN_CPU_ONLY
  print_samples("cuda_warp_device", times[1], times[0]);
  print_samples("cuda_warp_input_resident", times[2], times[0]);
  print_samples("cuda_warp_with_copies", times[3], times[0]);
#endif
}
}  // namespace

int main(int argc, char** argv)
{
  try {
    if (argc == 2 && std::string(argv[1]) == "--self-test") {
      self_test();
      return 0;
    }
    if (argc < 2 || argc > 7) {
      throw std::invalid_argument(
          "usage: bench_lpattern FILE [CPU_THREADS] [REPEATS] [GRID|-] [LIMIT|all] [LAYERS]");
    }
    const auto start = Clock::now();
    const int requested_threads = argc >= 3 ? parse_count(argv[2], "CPU_THREADS", 256) : 2;
    const int repeats = argc >= 4 ? parse_count(argv[3], "REPEATS", 1000) : 9;
    const bool measured = argc >= 5 && std::string(argv[4]) != "-";
    const std::size_t limit = argc >= 6 && std::string(argv[5]) != "all"
        ? parse_count(argv[5], "LIMIT", std::numeric_limits<std::size_t>::max())
        : std::numeric_limits<std::size_t>::max();
    if (argc >= 7 && measured) {
      throw std::invalid_argument("LAYERS applies only to the synthetic grid");
    }
    const int layers = argc >= 7 ? parse_count(argv[6], "LAYERS", max_layers) : 10;
    const auto nets = load_nets(argv[1], limit);
    const auto grid = measured ? load_measured_grid(argv[4])
                               : make_synthetic_grid(nets, layers);
    for (const auto net : nets) {
      if (std::max(net.x1, net.x2) >= grid.width || std::max(net.y1, net.y2) >= grid.height) {
        throw std::runtime_error("endpoint outside the supplied routing grid");
      }
    }
    const double prepare_ms = std::chrono::duration<double, std::milli>(
        Clock::now() - start).count();
    const int threads = std::min<std::size_t>(requested_threads, nets.size());
    run_benchmark(nets, grid, threads, repeats, prepare_ms, measured);
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
