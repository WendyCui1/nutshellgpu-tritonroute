// SPDX-License-Identifier: BSD-3-Clause
#include <cuda_runtime.h>

#include <climits>

#include "hpwl_device.h"

namespace {
constexpr int kBlockThreads = 128;

__device__ unsigned long long box_hpwl(int lx, int ly, int ux, int uy)
{
  if (ux < lx) {
    return 0;
  }
  return (static_cast<long long>(ux) - lx) + (static_cast<long long>(uy) - ly);
}

template <int Groups>
__device__ void add_block_sum(const unsigned long long (&sums)[Groups],
                              unsigned long long* total)
{
  __syncthreads();
  if (threadIdx.x == 0) {
    unsigned long long sum = 0;
#pragma unroll
    for (int i = 0; i < Groups; ++i) {
      sum += sums[i];
    }
    atomicAdd(total, sum);
  }
}

template <int Width, bool Fused>
__global__ void indexed_boxes(int nets,
                              const int* offsets,
                              const int* ids,
                              const int* x,
                              const int* y,
                              int* lx,
                              int* ly,
                              int* ux,
                              int* uy,
                              unsigned long long* total)
{
  constexpr int Groups = kBlockThreads / Width;
  const int group = threadIdx.x / Width;
  const int lane = threadIdx.x % Width;
  const int net = blockIdx.x * Groups + group;
  int a = INT_MAX, b = INT_MAX, c = INT_MIN, d = INT_MIN;
  if (net < nets) {
    for (int p = offsets[net] + lane; p < offsets[net + 1]; p += Width) {
      const int k = ids[p];
      const int xx = x[k], yy = y[k];
      a = min(a, xx);
      b = min(b, yy);
      c = max(c, xx);
      d = max(d, yy);
    }
  }
#pragma unroll
  for (int shift = Width / 2; shift; shift /= 2) {
    a = min(a, __shfl_down_sync(0xffffffffu, a, shift, Width));
    b = min(b, __shfl_down_sync(0xffffffffu, b, shift, Width));
    c = max(c, __shfl_down_sync(0xffffffffu, c, shift, Width));
    d = max(d, __shfl_down_sync(0xffffffffu, d, shift, Width));
  }
  if (net < nets && lane == 0) {
    lx[net] = a;
    ly[net] = b;
    ux[net] = c;
    uy[net] = d;
  }
  if constexpr (Fused) {
    __shared__ unsigned long long sums[Groups];
    if (lane == 0) {
      sums[group] = box_hpwl(a, b, c, d);
    }
    add_block_sum(sums, total);
  }
}

// The split baseline sums contiguous bboxes with one lane per net and one
// atomic per block. It does not repeat the bbox work or copy boxes to the host.
__global__ void sum_boxes(int nets,
                          const int* lx,
                          const int* ly,
                          const int* ux,
                          const int* uy,
                          unsigned long long* total)
{
  constexpr int kWarpWidth = 32;
  const int net = blockIdx.x * kBlockThreads + threadIdx.x;
  auto sum = net < nets ? box_hpwl(lx[net], ly[net], ux[net], uy[net]) : 0ULL;
#pragma unroll
  for (int shift = kWarpWidth / 2; shift; shift /= 2) {
    sum += __shfl_down_sync(0xffffffffu, sum, shift);
  }
  __shared__ unsigned long long sums[kBlockThreads / kWarpWidth];
  if (threadIdx.x % kWarpWidth == 0) {
    sums[threadIdx.x / kWarpWidth] = sum;
  }
  add_block_sum(sums, total);
}

template <bool Fused>
int run_device_hpwl(int nets,
                    const int* offsets,
                    const int* pin_ids,
                    const int* x,
                    const int* y,
                    int* lx,
                    int* ly,
                    int* ux,
                    int* uy,
                    unsigned long long* device_total,
                    long long* host_total,
                    int width,
                    void* raw_stream)
{
  if (nets < 0 || !device_total || !host_total
      || (width != 4 && width != 8 && width != 16 && width != 32)
      || (nets && (!offsets || !lx || !ly || !ux || !uy))) {
    return static_cast<int>(cudaErrorInvalidValue);
  }
  const auto stream = static_cast<cudaStream_t>(raw_stream);
  cudaError_t rc = cudaSuccess;
  // Zero-length Kokkos views may have null data pointers. Validated CSR with
  // a zero final offset contains no pins, so the kernel must not dereference
  // these arrays. Only this degenerate/error path needs an extra scalar copy.
  if (nets && (!pin_ids || !x || !y)) {
    int pins = -1;
    rc = cudaMemcpyAsync(
        &pins, offsets + nets, sizeof(pins), cudaMemcpyDeviceToHost, stream);
    if (rc != cudaSuccess) {
      return static_cast<int>(rc);
    }
    rc = cudaStreamSynchronize(stream);
    if (rc != cudaSuccess) {
      return static_cast<int>(rc);
    }
    if (pins != 0) {
      return static_cast<int>(cudaErrorInvalidValue);
    }
  }
  rc = cudaMemsetAsync(device_total, 0, sizeof(*device_total), stream);
  if (rc != cudaSuccess) {
    return static_cast<int>(rc);
  }
  if (nets) {
#define LAUNCH(W)                                                        \
  indexed_boxes<W, Fused>                                                \
      <<<(nets - 1) / (kBlockThreads / W) + 1, kBlockThreads, 0, stream>>>( \
          nets, offsets, pin_ids, x, y, lx, ly, ux, uy, device_total)
    switch (width) {
      case 4:
        LAUNCH(4);
        break;
      case 8:
        LAUNCH(8);
        break;
      case 16:
        LAUNCH(16);
        break;
      case 32:
        LAUNCH(32);
        break;
    }
#undef LAUNCH
    rc = cudaGetLastError();
    if (rc != cudaSuccess) {
      return static_cast<int>(rc);
    }
    if constexpr (!Fused) {
      sum_boxes<<<(nets - 1) / kBlockThreads + 1, kBlockThreads, 0, stream>>>(
          nets, lx, ly, ux, uy, device_total);
      rc = cudaGetLastError();
      if (rc != cudaSuccess) {
        return static_cast<int>(rc);
      }
    }
  }
  rc = cudaMemcpyAsync(host_total,
                       device_total,
                       sizeof(*host_total),
                       cudaMemcpyDeviceToHost,
                       stream);
  if (rc != cudaSuccess) {
    return static_cast<int>(rc);
  }
  return static_cast<int>(cudaStreamSynchronize(stream));
}
}  // namespace

extern "C" int hw2_hpwl_device(int nets,
                               const int* offsets,
                               const int* pin_ids,
                               const int* x,
                               const int* y,
                               int* lx,
                               int* ly,
                               int* ux,
                               int* uy,
                               unsigned long long* device_total,
                               long long* host_total,
                               int width,
                               void* stream)
{
  return run_device_hpwl<true>(nets,
                               offsets,
                               pin_ids,
                               x,
                               y,
                               lx,
                               ly,
                               ux,
                               uy,
                               device_total,
                               host_total,
                               width,
                               stream);
}

int hw2_hpwl_device_split(int nets,
                          const int* offsets,
                          const int* pin_ids,
                          const int* x,
                          const int* y,
                          int* lx,
                          int* ly,
                          int* ux,
                          int* uy,
                          unsigned long long* device_total,
                          long long* host_total,
                          int width,
                          void* stream)
{
  return run_device_hpwl<false>(nets,
                                offsets,
                                pin_ids,
                                x,
                                y,
                                lx,
                                ly,
                                ux,
                                uy,
                                device_total,
                                host_total,
                                width,
                                stream);
}
