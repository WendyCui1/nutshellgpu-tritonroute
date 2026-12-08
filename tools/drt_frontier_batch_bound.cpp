// Upper bound for ordered batches whose parents must be available at launch.
// A pop of an identical state consumes the oldest outstanding insertion.
#include "drt_frontier_trace.h"

#include <array>
#include <cstdlib>
#include <limits>
#include <map>
#include <unordered_map>

struct Hash {
  size_t operator()(const State& s) const {
    uint64_t h = s.priority ^ (s.coordinates * 0x9e3779b97f4a7c15ULL);
    h ^= uint64_t(s.path_cost) << 32 | uint32_t(s.turn_length);
    h *= 0xbf58476d1ce4e5b9ULL;
    h ^= uint64_t(uint32_t(s.via_x)) << 32 | uint32_t(s.via_y);
    return size_t(h ^ (h >> 31));
  }
};
struct Equal {
  bool operator()(const State& a, const State& b) const { return a.same(b); }
};
struct Chain { uint32_t head, tail; };

struct Groups {
  explicit Groups(uint32_t cap) : capacity(cap) {}
  uint32_t capacity, first_pop=0, size=0;
  uint64_t pops=0, groups=0;
  std::map<uint32_t,uint64_t> histogram;

  void end() {
    if (size) { ++histogram[size]; ++groups; }
    size=0;
  }
  void pop(uint32_t at, uint32_t birth) {
    if (size==capacity || (size && birth >= first_pop)) end();
    if (!size) first_pop=at;
    ++size;
    ++pops;
  }
  uint64_t batched_at_least(uint32_t min_size) const {
    uint64_t result=0;
    for (auto [length,count]:histogram) if (length>=min_size) result+=count*length;
    return result;
  }
};

struct Count {
  uint64_t duplicate_pushes=0, pops=0;
  std::array<Groups,4> by_cap{Groups(8),Groups(32),Groups(128),Groups(UINT32_MAX)};
};
void consume(const Event* events, uint32_t count, Count& result) {
  // Indexed links avoid allocating a FIFO for every distinct key.
  std::vector<uint32_t> next(count);
  std::unordered_map<State,Chain,Hash,Equal> pending;
  for (uint32_t i=0;i<count;++i) {
    const Event& e=events[i];
    if(e.operation==0) {
      auto [it,added]=pending.try_emplace(e.state,Chain{i,i});
      if(!added) {
        ++result.duplicate_pushes;
        next[it->second.tail]=i;
        it->second.tail=i;
      }
    } else {
      auto found=pending.find(e.state);
      if(e.operation!=1 || found==pending.end()) throw std::runtime_error("unmatched pop");
      auto& chain=found->second;
      const uint32_t birth=chain.head;
      if(chain.head==chain.tail) pending.erase(found);
      else chain.head=next[birth];
      for(auto& g:result.by_cap) g.pop(i,birth);
      ++result.pops;
    }
  }
  // Searches can stop with unused states in the queue. Never merge two searches.
  for(auto& g:result.by_cap) g.end();
}

int main(int argc,char** argv) {
  try {
    if(argc==2 && std::string(argv[1])=="--self-test") {
      State a{}, b{}, c{}; b.priority=1; c.priority=2;
      const Event e[]={{0,0,a},{0,0,b},{1,0,a},{0,0,c},{1,0,b},{1,0,c},
                       {0,0,a},{0,0,a},{1,0,a},{1,0,a}};
      Count r; consume(e,10,r);
      // At event 5, c was produced after the previous group started.
      if(r.pops!=5 || r.duplicate_pushes!=1 || r.by_cap[3].groups!=3 ||
         r.by_cap[3].histogram[2]!=2 || r.by_cap[3].histogram[1]!=1)
        throw std::runtime_error("incorrect group accounting");
      try { consume(e+2,1,r); } catch(const std::runtime_error&) { return 0; }
      throw std::runtime_error("unmatched pop accepted");
    }
    if(argc!=2) return 2;
    Input input; input.read(argv[1]); Count r;
    for(const Search& s:input.searches)
      consume(input.events.data()+s.event_start,s.event_count,r);
    std::printf("searches=%zu pops=%llu duplicate_pushes=%llu\n",input.searches.size(),
                (unsigned long long)r.pops,(unsigned long long)r.duplicate_pushes);
    for(const auto& g:r.by_cap) {
      if (!g.groups || g.pops!=r.pops) throw std::runtime_error("incomplete accounting");
      std::printf("cap=%u groups=%llu mean=%.4f pops_ge8=%.3f%% pops_ge32=%.3f%% pops_ge128=%.3f%% max=%u\n",
          g.capacity,(unsigned long long)g.groups,double(g.pops)/g.groups,
          100.0*g.batched_at_least(8)/g.pops,100.0*g.batched_at_least(32)/g.pops,
          100.0*g.batched_at_least(128)/g.pops,g.histogram.rbegin()->first);
    }
    return 0;
  } catch(const std::exception& e) { std::fprintf(stderr,"%s\n",e.what());return 1; }
}
