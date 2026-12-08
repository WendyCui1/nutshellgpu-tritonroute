// The binary trace format shared by the CPU and CUDA frontier replayers.
#pragma once

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <stdexcept>
#include <vector>

#ifdef __CUDACC__
#define DRT_TRACE_HOST_DEVICE __host__ __device__
#else
#define DRT_TRACE_HOST_DEVICE
#endif

struct State
{
  uint64_t priority;
  uint64_t coordinates;
  uint32_t path_cost;
  int32_t turn_length;
  int32_t via_x;
  int32_t via_y;

  uint32_t getCost() const { return ~static_cast<uint32_t>(priority >> 32); }

  bool operator<(const State& other) const { return other.outranks(*this); }

  DRT_TRACE_HOST_DEVICE bool outranks(const State& other) const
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

  DRT_TRACE_HOST_DEVICE bool same(const State& other) const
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
DRT_TRACE_HOST_DEVICE uint32_t replay(const Event* events, uint32_t count, State* heap)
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

inline double median(std::vector<double> values)
{
  std::sort(values.begin(), values.end());
  return values[values.size() / 2];
}

inline void require_match(const std::vector<uint32_t>& errors)
{
  for (std::size_t i = 0; i < errors.size(); ++i) {
    if (errors[i] != 0) {
      std::fprintf(stderr, "Mismatched pop in search %zu at event %u\n", i, errors[i]);
      throw std::runtime_error("queue correctness check failed");
    }
  }
}

#undef DRT_TRACE_HOST_DEVICE
