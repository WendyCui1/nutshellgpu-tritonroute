// Offline reverse shortest-path potential on one captured TritonRoute worker graph.
// H20 uses 64-bit distances to avoid wraparound in repeated relaxations.
#include <cuda_runtime.h>
#include <cooperative_groups.h>
#include <algorithm>
#include <utility>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <limits>
#include <queue>
#include <stdexcept>
#include <string>
#include <vector>
#include <functional>

using Word = uint32_t;
using Distance = unsigned long long;
constexpr Word absent = UINT32_MAX;
constexpr Distance infinity = ~Distance{0};
struct Node { Word goal; Word cost[6]; };
static_assert(sizeof(Node)==28, "capture format");
struct Grid {
  int x,y,z;
  __host__ __device__ int neighbor(int i, int d) const {
    // Capture guarantees an absent cost at each boundary. For reverse
    // lookups the boundary must be tested before reading the predecessor.
    const int xy=x*y;
    switch(d) {
      case 0: return i%x+1<x ? i+1 : -1;
      case 1: return i%x ? i-1 : -1;
      case 2: return i/x%y+1<y ? i+x : -1;
      case 3: return i/x%y ? i-x : -1;
      case 4: return i/xy+1<z ? i+xy : -1;
      default:return i/xy ? i-xy : -1;
    }
  }
};
void check(cudaError_t e) { if(e!=cudaSuccess) throw std::runtime_error(cudaGetErrorString(e)); }
template<class T> struct Buffer {
  T* p=nullptr;
  explicit Buffer(size_t n){check(cudaMalloc(&p,n*sizeof(T)));}
  ~Buffer(){cudaFree(p);}
  Buffer(const Buffer&)=delete;
};
__global__ void relax(Grid g,const Node* nodes,const int* frontier,int size,
                      Distance* dist,int* stamp,int round,int* next,int* count){
  int t=blockIdx.x*blockDim.x+threadIdx.x;
  if(t>=size) return;
  int u=frontier[t];
  Distance du=atomicAdd(dist+u,0ULL);
  for(int d=0;d<6;++d){
    int v=g.neighbor(u,d);
    if(v<0) continue;
    Word cost=nodes[v].cost[d^1];
    if(cost==absent) continue;
    Distance cand=du+cost;
    if(atomicMin(dist+v,cand)>cand && atomicExch(stamp+v,round)!=round)
      next[atomicAdd(count,1)]=v;
  }
}
using Clock=std::chrono::steady_clock;
double ms(Clock::time_point start){return std::chrono::duration<double,std::milli>(Clock::now()-start).count();}
// Each coarse vertex merges a square on one routing layer. Internal movement
// costs zero; a directed arc takes the cheapest boundary crossing.
__host__ __device__ int coarse_id(int i, Grid fine, Grid coarse, int tile) {
  const int x = i % fine.x;
  const int y = (i / fine.x) % fine.y;
  const int z = i / (fine.x * fine.y);
  return (z * coarse.y + y / tile) * coarse.x + x / tile;
}

__global__ void contract(Grid fine, Grid coarse, int tile, const Node* nodes,
                         Node* reduced) {
  __shared__ Node local;
  int t = threadIdx.x;
  if (t < 6) local.cost[t] = absent;
  if (t == 0) local.goal = 0;
  __syncthreads();
  const int id = blockIdx.x;
  const int base_x = id % coarse.x * tile;
  const int base_y = id / coarse.x % coarse.y * tile;
  const int z = id / (coarse.x * coarse.y);
  for (int k = t; k < tile * tile; k += blockDim.x) {
    int x = base_x + k % tile, y = base_y + k / tile;
    if (x >= fine.x || y >= fine.y) continue;
    int i = (z * fine.y + y) * fine.x + x;
    if (nodes[i].goal) atomicOr(&local.goal, 1u);
    for (int d = 0; d < 6; ++d) {
      // East/west and north/south arcs occur only at tile boundaries.
      if ((d == 0 && k % tile != tile-1) || (d == 1 && k % tile != 0)
          || (d == 2 && k / tile != tile-1) || (d == 3 && k / tile != 0)) continue;
      if (nodes[i].cost[d] != absent && fine.neighbor(i, d) >= 0)
        atomicMin(&local.cost[d], nodes[i].cost[d]);
    }
  }
  __syncthreads();
  if (t == 0) reduced[id] = local;
}

std::vector<Distance> reverse_field(Grid g, const std::vector<Node>& nodes) {
  std::vector<Distance> result(nodes.size(), infinity);
  using Entry = std::pair<Distance, int>;
  std::priority_queue<Entry, std::vector<Entry>, std::greater<Entry>> queue;
  for (size_t i=0; i<nodes.size(); ++i) {
    if (nodes[i].goal) { result[i]=0; queue.emplace(0, int(i)); }
  }
  while (!queue.empty()) {
    auto [du,u] = queue.top();
    queue.pop();
    if (du != result[u]) continue;
    for (int d=0; d<6; ++d) {
      int v = g.neighbor(u,d);
      if (v < 0) continue;
      Word cost = nodes[v].cost[d^1];
      if (cost == absent || du+cost >= result[v]) continue;
      result[v] = du+cost;
      queue.emplace(result[v],v);
    }
  }
  return result;
}

int coarse_trial(Grid g, const std::vector<Node>& nodes, const std::vector<Word>& sources,
                 const std::vector<Distance>& oracle, int tile) {
  Grid coarse{(g.x+tile-1)/tile, (g.y+tile-1)/tile, g.z};
  int m = coarse.x * coarse.y * coarse.z;
  Buffer<Node> fine_gpu(nodes.size()), coarse_gpu(m);
  std::vector<Node> reduced(m);
  auto start = Clock::now();
  check(cudaMemcpy(fine_gpu.p,nodes.data(),nodes.size()*sizeof(Node),cudaMemcpyHostToDevice));
  contract<<<m,128>>>(g,coarse,tile,fine_gpu.p,coarse_gpu.p);
  check(cudaGetLastError());
  check(cudaMemcpy(reduced.data(),coarse_gpu.p,m*sizeof(Node),cudaMemcpyDeviceToHost));
  auto field = reverse_field(coarse,reduced);
  Distance bound=infinity;
  for (auto i:sources) bound=std::min(bound,field[coarse_id(i,g,coarse,tile)]);
  double elapsed=ms(start);
  Distance exact=infinity;
  for (auto i:sources) exact=std::min(exact,oracle[i]);
  // Reconstruct the contraction independently, visiting all fine edges.
  std::vector<Node> expected(m);
  for (auto& node:expected) std::fill(node.cost,node.cost+6,absent);
  for (size_t i=0; i<nodes.size(); ++i) {
    int c=coarse_id(int(i),g,coarse,tile);
    expected[c].goal |= nodes[i].goal;
    if (field[c] > oracle[i]) throw std::runtime_error("invalid static lower bound");
    for (int d=0;d<6;++d) {
      int j=g.neighbor(int(i),d);
      if (j >= 0 && c != coarse_id(j,g,coarse,tile))
        expected[c].cost[d]=std::min(expected[c].cost[d],nodes[i].cost[d]);
    }
  }
  for (int c=0;c<m;++c) {
    if(expected[c].goal!=reduced[c].goal
        || !std::equal(expected[c].cost, expected[c].cost+6,reduced[c].cost))
      throw std::runtime_error("contracted GPU graph differs from CPU");
  }
  std::printf("tile=%d vertices=%d contraction_and_field_ms=%.3f coarse_bound=%llu exact_static=%llu\n",
              tile,m,elapsed,bound,exact);
  return 0;
}

#include "drt_tile_field.cuh"

#ifdef HW2_DRT_FIELD_LIBRARY
// The host and the CUDA library can use different C++ runtimes. Only
// fixed-width arrays and scalar values cross this interface.
extern "C" int hw2_drt_field_v1(int nx,int ny,int nz,const void* nodes,
                                const int* goals,int goal_count,void* output) {
  try {
    if (nx<=0 || ny<=0 || nz<=0 || nx>65536 || ny>65536 || nz>256)
      throw std::runtime_error("unsupported grid dimensions");
    const size_t n=size_t(nx)*ny*nz;
    if (n>20000000 || !nodes || !goals || !output || goal_count<=0 || size_t(goal_count)>n)
      throw std::runtime_error("invalid live field input");
    return tiled_field::evaluate({nx,ny,nz},nodes,n,goals,goal_count,
                                 static_cast<Distance*>(output),nullptr,true,true);
  } catch (const std::exception& e) {
    std::fprintf(stderr,"CUDA reverse field: %s\n",e.what());
    return 1;
  }
}
#else
int run(const char* path,int tile,const char* bound_path=nullptr){
  std::ifstream f(path,std::ios::binary);
  f.exceptions(std::ios::badbit|std::ios::failbit);
  auto word=[&](){Word v;f.read(reinterpret_cast<char*>(&v),4);return v;};
  if(word()!=0x47525431)throw std::runtime_error("wrong graph signature");
  Word x=word(),y=word(),z=word();
  if(!x||!y||!z||x>65536||y>65536||z>256||uint64_t(x)*y*z>20000000)
    throw std::runtime_error("invalid grid dimensions");
  Grid g{int(x),int(y),int(z)};
  int n=g.x*g.y*g.z;
  Word seeds=word();
  if(!seeds||seeds>Word(n))throw std::runtime_error("invalid seed count");
  std::vector<Word> sources(seeds);
  for(auto& s:sources){s=word();if(s>=Word(n))throw std::runtime_error("seed out of range");}
  Word route_cost=word();
  std::vector<Node> nodes(n);
  f.read(reinterpret_cast<char*>(nodes.data()),n*sizeof(Node));
  std::vector<int> goals;
  for(int i=0;i<n;++i){if(nodes[i].goal>1)throw std::runtime_error("invalid goal");if(nodes[i].goal)goals.push_back(i);}
  if(goals.empty())throw std::runtime_error("no goals");
  auto start=Clock::now();
  auto oracle=reverse_field(g,nodes);
  double cpu_ms=ms(start);
  if(bound_path) {
    std::ifstream bounds(bound_path,std::ios::binary|std::ios::ate);
    if(!bounds || bounds.tellg()!=static_cast<std::streamoff>(oracle.size()*sizeof(Distance)))
      throw std::runtime_error("bound file length mismatch");
    bounds.seekg(0);
    std::vector<Distance> block(8192);
    size_t exact=0,reachable=0;
    for(size_t offset=0;offset<oracle.size();offset+=block.size()) {
      const size_t count=std::min(block.size(),oracle.size()-offset);
      if(!bounds.read(reinterpret_cast<char*>(block.data()),count*sizeof(Distance)))
        throw std::runtime_error("truncated lower-bound field");
      for(size_t j=0;j<count;++j) {
        if(block[j]>oracle[offset+j]) throw std::runtime_error("lower bound exceeds fine distance");
        if(oracle[offset+j]!=infinity) {
          ++reachable;
          exact+=oracle[offset+j]==block[j];
        }
      }
    }
    std::printf("checked_nodes=%zu reachable=%zu exact_reachable=%zu\n",oracle.size(),reachable,exact);
    return 0;
  }
  check(cudaFree(nullptr));
  if(tile<0) return tiled_field::run(g,nodes,goals,oracle,tile!=-1,tile==-3);
  if(tile) return coarse_trial(g,nodes,sources,oracle,tile);
  Buffer<Node> grid(n);Buffer<Distance> dist(n);
  Buffer<int> a(n),b(n),stamp(n),count(1);
  std::vector<Distance> answer(n,infinity);for(int i:goals)answer[i]=0;
  start=Clock::now();
  check(cudaMemcpy(grid.p,nodes.data(),n*sizeof(Node),cudaMemcpyHostToDevice));
  check(cudaMemcpy(dist.p,answer.data(),n*sizeof(Distance),cudaMemcpyHostToDevice));
  check(cudaMemset(stamp.p,0,n*sizeof(int)));
  int size=goals.size(),round=0;
  check(cudaMemcpy(a.p,goals.data(),size*sizeof(int),cudaMemcpyHostToDevice));
  int *curr=a.p,*next=b.p;
  while(size){
    ++round;
    check(cudaMemset(count.p,0,sizeof(int)));
    relax<<<(size+127)/128,128>>>(g,grid.p,curr,size,dist.p,stamp.p,round,next,count.p);
    check(cudaGetLastError());
    check(cudaMemcpy(&size,count.p,sizeof(int),cudaMemcpyDeviceToHost));
    std::swap(curr,next);
  }
  check(cudaMemcpy(answer.data(),dist.p,n*sizeof(Distance),cudaMemcpyDeviceToHost));
  double gpu_ms=ms(start);
  if(oracle!=answer)throw std::runtime_error("CPU and GPU fields differ");
  Distance best=infinity;for(auto s:sources)best=std::min(best,oracle[s]);
  std::printf("nodes=%d sources=%u goals=%zu waves=%d cpu_field_ms=%.3f gpu_field_with_copies_ms=%.3f min_static_cost=%llu route_cost=%u\n",n,seeds,goals.size(),round,cpu_ms,gpu_ms,best,route_cost);
  return 0;
}
int main(int argc,char** argv){
  if(argc!=2 && argc!=3 && argc!=4)return 2;
  try{
    if(argc==4) {
      if(std::string(argv[2])!="--verify-bound") return 2;
      return run(argv[1],0,argv[3]);
    }
    int tile=0;
    if(argc==3) {
      std::string arg(argv[2]);
      if(arg=="block") return run(argv[1],-1);
      if(arg=="cooperative") return run(argv[1],-2);
      if(arg=="device-init") return run(argv[1],-3);
      if(arg!="1" && arg!="2" && arg!="4" && arg!="8" && arg!="16")return 2;
      tile=std::stoi(arg);
    }
    return run(argv[1],tile);
  }catch(const std::exception& e){std::fprintf(stderr,"%s\n",e.what());return 1;}
}
#endif
