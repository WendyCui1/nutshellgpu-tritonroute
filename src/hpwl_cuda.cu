// SPDX-License-Identifier: BSD-3-Clause
// CUDA HPWL kernels for course experiments. No change to integer GNet
// semantics.
#include <cuda_runtime.h>

#include <algorithm>
#include <climits>
#include <cstdint>
#include <cstring>
#include <exception>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
thread_local std::string error;
void check(cudaError_t rc)
{
  if (rc != cudaSuccess) {
    throw std::runtime_error(cudaGetErrorString(rc));
  }
}
struct Context
{
  int nets = 0, pins = 0, heavy_count = 0;
  int *offsets = nullptr, *heavy = nullptr;
  int2* xy = nullptr;
  int4* boxes = nullptr;
  int2* pinned_xy = nullptr;
  int4* pinned_boxes = nullptr;
  unsigned long long* total = nullptr;
  cudaStream_t stream = nullptr;
  cudaEvent_t start = nullptr, stop = nullptr;
  float kernel_ms = 0;
  ~Context()
  {
    if (stream) {
      cudaStreamSynchronize(stream);
    }
    cudaFree(offsets);
    cudaFree(heavy);
    cudaFree(xy);
    cudaFree(boxes);
    cudaFree(total);
    cudaFreeHost(pinned_xy);
    cudaFreeHost(pinned_boxes);
    if (start) {
      cudaEventDestroy(start);
    }
    if (stop) {
      cudaEventDestroy(stop);
    }
    if (stream) {
      cudaStreamDestroy(stream);
    }
  }
};
__device__ unsigned long long length(int4 b)
{
  return b.z < b.x ? 0
                   : (static_cast<long long>(b.z) - b.x)
                         + (static_cast<long long>(b.w) - b.y);
}
__device__ int4 extend(int4 b, int2 p)
{
  return make_int4(min(b.x, p.x), min(b.y, p.y), max(b.z, p.x), max(b.w, p.y));
}
// One thread per low-fanout net, block reduction to one integer atomic add.
__global__ void thread_nets(int n,
                            const int* off,
                            const int2* xy,
                            int4* boxes,
                            unsigned long long* total,
                            bool hybrid)
{
  const int tid = threadIdx.x;
  const int net = blockIdx.x * blockDim.x + tid;
  unsigned long long value = 0;
  if (net < n && (!hybrid || off[net + 1] - off[net] <= 256)) {
    int4 box = make_int4(INT_MAX, INT_MAX, INT_MIN, INT_MIN);
    for (int p = off[net]; p < off[net + 1]; ++p) {
      box = extend(box, xy[p]);
    }
    boxes[net] = box;
    value = length(box);
  }
  __shared__ unsigned long long sums[128];
  sums[tid] = value;
  __syncthreads();
  for (int stride = 64; stride; stride /= 2) {
    if (tid < stride) {
      sums[tid] += sums[tid + stride];
    }
    __syncthreads();
  }
  if (tid == 0) {
    atomicAdd(total, sums[0]);
  }
}
// Four warps handle four independent nets; high fanout pins are read
// cooperatively.
__global__ void warp_nets(int n,
                          const int* ids,
                          const int* off,
                          const int2* xy,
                          int4* boxes,
                          unsigned long long* total)
{
  const int lane = threadIdx.x % 32;
  const int warp = threadIdx.x / 32;
  const int item = blockIdx.x * 4 + warp;
  int4 box = make_int4(INT_MAX, INT_MAX, INT_MIN, INT_MIN);
  int net = -1;
  if (item < n) {
    net = ids ? ids[item] : item;
    for (int p = off[net] + lane; p < off[net + 1]; p += 32) {
      box = extend(box, xy[p]);
    }
  }
  for (int distance = 16; distance; distance /= 2) {
    box.x = min(box.x, __shfl_down_sync(0xffffffffu, box.x, distance));
    box.y = min(box.y, __shfl_down_sync(0xffffffffu, box.y, distance));
    box.z = max(box.z, __shfl_down_sync(0xffffffffu, box.z, distance));
    box.w = max(box.w, __shfl_down_sync(0xffffffffu, box.w, distance));
  }
  __shared__ unsigned long long sums[4];
  if (lane == 0) {
    sums[warp] = net < 0 ? 0 : length(box);
    if (net >= 0) {
      boxes[net] = box;
    }
  }
  __syncthreads();
  if (threadIdx.x == 0) {
    atomicAdd(total, sums[0] + sums[1] + sums[2] + sums[3]);
  }
}
}  // namespace

extern "C" const char* hw2_hpwl_error()
{
  return error.c_str();
}
extern "C" void* hw2_hpwl_create(int nets, int pins, const int* offsets)
{
  try {
    error.clear();
    if (nets < 0 || pins < 0 || !offsets || offsets[0] != 0
        || offsets[nets] != pins) {
      throw std::runtime_error("invalid CSR shape");
    }
    std::vector<int> heavy;
    for (int i = 0; i < nets; ++i) {
      if (offsets[i] < 0 || offsets[i + 1] < offsets[i]
          || offsets[i + 1] > pins) {
        throw std::runtime_error("invalid CSR offsets");
      }
      if (offsets[i + 1] - offsets[i] > 256) {
        heavy.push_back(i);
      }
    }
    auto c = std::make_unique<Context>();
    c->nets = nets;
    c->pins = pins;
    c->heavy_count = heavy.size();
    check(cudaStreamCreateWithFlags(&c->stream, cudaStreamNonBlocking));
    check(cudaEventCreate(&c->start));
    check(cudaEventCreate(&c->stop));
    check(
        cudaMalloc(&c->offsets, (static_cast<size_t>(nets) + 1) * sizeof(int)));
    check(cudaMalloc(&c->xy, std::max(size_t(1), size_t(pins)) * sizeof(int2)));
    check(cudaMalloc(&c->boxes,
                     std::max(size_t(1), size_t(nets)) * sizeof(int4)));
    check(cudaMalloc(&c->total, sizeof(unsigned long long)));
    check(cudaMallocHost(&c->pinned_xy,
                         std::max(size_t(1), size_t(pins)) * sizeof(int2)));
    check(cudaMallocHost(&c->pinned_boxes,
                         std::max(size_t(1), size_t(nets)) * sizeof(int4)));
    check(cudaMemcpyAsync(c->offsets,
                          offsets,
                          (size_t(nets) + 1) * sizeof(int),
                          cudaMemcpyHostToDevice,
                          c->stream));
    if (!heavy.empty()) {
      check(cudaMalloc(&c->heavy, heavy.size() * sizeof(int)));
      check(cudaMemcpyAsync(c->heavy,
                            heavy.data(),
                            heavy.size() * sizeof(int),
                            cudaMemcpyHostToDevice,
                            c->stream));
    }
    check(cudaStreamSynchronize(c->stream));
    return c.release();
  } catch (const std::exception& e) {
    error = e.what();
    return nullptr;
  }
}
extern "C" void hw2_hpwl_destroy(void* context)
{
  delete static_cast<Context*>(context);
}
extern "C" float hw2_hpwl_kernel_ms(void* context)
{
  return context ? static_cast<Context*>(context)->kernel_ms : -1.0f;
}
extern "C" int hw2_hpwl_run(void* context,
                            const int* xy,
                            int* boxes,
                            long long* total,
                            int mode)
{
  try {
    error.clear();
    if (!context || !total || mode < 0 || mode > 5) {
      throw std::runtime_error("invalid arguments");
    }
    auto& c = *static_cast<Context*>(context);
    if ((c.pins && !xy) || (c.nets && !boxes)) {
      throw std::runtime_error("null arrays");
    }
    const bool pinned = mode >= 3;
    mode %= 3;
    const void* input = xy;
    void* output = boxes;
    if (pinned) {
      if (c.pins) {
        std::memcpy(c.pinned_xy, xy, size_t(c.pins) * sizeof(int2));
      }
      input = c.pinned_xy;
      output = c.pinned_boxes;
    }
    if (c.pins) {
      check(cudaMemcpyAsync(c.xy,
                            input,
                            size_t(c.pins) * sizeof(int2),
                            cudaMemcpyHostToDevice,
                            c.stream));
    }
    check(cudaEventRecord(c.start, c.stream));
    check(cudaMemsetAsync(c.total, 0, sizeof(unsigned long long), c.stream));
    if (c.nets) {
      if (mode == 1) {
        warp_nets<<<(c.nets + 3) / 4, 128, 0, c.stream>>>(
            c.nets, nullptr, c.offsets, c.xy, c.boxes, c.total);
      } else {
        thread_nets<<<(c.nets + 127) / 128, 128, 0, c.stream>>>(
            c.nets, c.offsets, c.xy, c.boxes, c.total, mode == 2);
        if (mode == 2 && c.heavy_count) {
          warp_nets<<<(c.heavy_count + 3) / 4, 128, 0, c.stream>>>(
              c.heavy_count, c.heavy, c.offsets, c.xy, c.boxes, c.total);
        }
      }
      check(cudaGetLastError());
    }
    check(cudaEventRecord(c.stop, c.stream));
    if (c.nets) {
      check(cudaMemcpyAsync(output,
                            c.boxes,
                            size_t(c.nets) * sizeof(int4),
                            cudaMemcpyDeviceToHost,
                            c.stream));
    }
    check(cudaMemcpyAsync(
        total, c.total, sizeof(long long), cudaMemcpyDeviceToHost, c.stream));
    check(cudaStreamSynchronize(c.stream));
    if (pinned && c.nets) {
      std::memcpy(boxes, c.pinned_boxes, size_t(c.nets) * sizeof(int4));
    }
    check(cudaEventElapsedTime(&c.kernel_ms, c.start, c.stop));
    return 0;
  } catch (const std::exception& e) {
    error = e.what();
    return -1;
  }
}
