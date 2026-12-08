// Reverse relaxation on rectangular tiles. One CTA solves one tile per visit.
// A decrease crossing a tile boundary always schedules the receiving tile
// for another round, including when it is also executing in the current round.
namespace tiled_field {
#ifndef HW2_TILE_X
#define HW2_TILE_X 8
#endif
#ifndef HW2_TILE_Y
#define HW2_TILE_Y 8
#endif
constexpr int width = HW2_TILE_X, height = HW2_TILE_Y, depth = 4;
constexpr int plane = width * height;
constexpr int threads = plane * depth;
static_assert(width > 0 && height > 0 && threads <= 1024, "unsupported tile shape");
__host__ __device__ int tile_id(int x, int y, int z, Grid tiles) {
  return ((z / depth) * tiles.y + y / height) * tiles.x + x / width;
}

__device__ void relax_tile(Grid g, Grid tiles, const Node* nodes, int tile,
                          Distance* field, int* stamp, int round, int* next,
                          int* count, Distance* local) {
  int t = threadIdx.x;
  int lx = t % width, ly = (t / width) % height, lz = t / plane;
  int x = tile % tiles.x * width + lx, y = tile / tiles.x % tiles.y * height + ly;
  int z = tile / (tiles.x * tiles.y) * depth + lz;
  bool valid = x < g.x && y < g.y && z < g.z;
  int u = (z * g.y + y) * g.x + x;
  const bool inside[6] = {lx+1<width,lx>0,ly+1<height,ly>0,lz+1<depth,lz>0};
  constexpr int offset[6] = {1,-1,width,-width,plane,-plane};
  Word cost[6];
  for (int d=0; d<6; ++d) cost[d] = valid && inside[d] ? nodes[u].cost[d] : absent;
  Distance distance = valid ? atomicAdd(field+u,0ULL) : infinity;
  local[t] = distance;
  __syncthreads();
  for (;;) {
    Distance best = distance;
    for (int d=0; d<6; ++d) {
      if (cost[d] == absent) continue;
      Distance neighbor = local[t + offset[d]];
      if (neighbor != infinity && neighbor + cost[d] < best) best = neighbor + cost[d];
    }
    int changed = __syncthreads_or(best < distance);
    if (!changed) break;
    distance = best;
    local[t] = best;
    __syncthreads();
  }
  if (!valid || distance == infinity) return;
  atomicMin(field+u,distance);
  for (int d=0; d<6; ++d) {
    if (inside[d]) continue;
    int v=g.neighbor(u,d);
    if (v<0) continue;
    Word edge=nodes[v].cost[d^1];
    if (edge==absent) continue;
    Distance candidate=distance+edge;
    if (atomicMin(field+v,candidate)<=candidate) continue;
    int other=tile_id(v%g.x,v/g.x%g.y,v/(g.x*g.y),tiles);
    if (atomicExch(stamp+other,round)!=round) next[atomicAdd(count,1)]=other;
  }
}

__global__ void step(Grid g, Grid tiles, const Node* nodes, const int* work,
                     Distance* field, int* stamp, int round, int* next, int* count) {
  __shared__ Distance local[threads];
  relax_tile(g,tiles,nodes,work[blockIdx.x],field,stamp,round,next,count,local);
}

struct WaveStats {
  int active;
  int rounds;
  unsigned long long visits;
};

__global__ void solve(Grid g, Grid tiles, const Node* nodes, int* current,
                      Distance* field, int* stamp, int* next, int* count,
                      int size, WaveStats* stats) {
  auto grid = cooperative_groups::this_grid();
  __shared__ Distance local[threads];
  const int capacity = tiles.x * tiles.y * tiles.z;
  unsigned long long visits = 0;
  int round = 0;
  while (size > 0 && size <= capacity) {
    visits += size;
    ++round;
    for (int i = blockIdx.x; i < size; i += gridDim.x) {
      relax_tile(g,tiles,nodes,current[i],field,stamp,round,next,count,local);
      __syncthreads();
    }
    grid.sync();
    if (grid.thread_rank() == 0) {
      *stats = {*count, round, visits};
      *count = 0;
    }
    grid.sync();
    size = stats->active;
    int* swap = current;
    current = next;
    next = swap;
  }
}

__global__ void initialize_from_goals(const Node* nodes, Distance* field, int n) {
  const int i = blockIdx.x * blockDim.x + threadIdx.x;
  if (i < n) field[i] = nodes[i].goal ? 0 : infinity;
}

int evaluate(Grid g, const void* nodes, size_t n, const int* goals, int goal_count,
             Distance* answer, const std::vector<Distance>* oracle,
             bool cooperative, bool device_init) {
  Grid tiles{(g.x+width-1)/width,(g.y+height-1)/height,(g.z+depth-1)/depth};
  int m=tiles.x*tiles.y*tiles.z;
  Buffer<Node> grid(n);
  Buffer<Distance> field(n);
  Buffer<int> a(m),b(m),stamp(m),count(1);
  Buffer<WaveStats> stats(1);
  int launch_blocks = 0;
  if (cooperative) {
    int device, supported, sms, per_sm;
    check(cudaGetDevice(&device));
    check(cudaDeviceGetAttribute(&supported,cudaDevAttrCooperativeLaunch,device));
    if (!supported) throw std::runtime_error("cooperative grid launch unavailable");
    check(cudaDeviceGetAttribute(&sms,cudaDevAttrMultiProcessorCount,device));
    check(cudaOccupancyMaxActiveBlocksPerMultiprocessor(&per_sm,solve,threads,0));
    launch_blocks = std::min(sms * per_sm,m);
    if (!launch_blocks) throw std::runtime_error("no blocks can reside for the cooperative grid");
  }
  if (!device_init) std::fill_n(answer,n,infinity);
  std::vector<int> todo;
  for (int j=0; j<goal_count; ++j) {
    const int u=goals[j];
    if (u<0 || static_cast<size_t>(u)>=n) throw std::runtime_error("invalid goal index");
    if (!device_init) answer[u]=0;
    todo.push_back(tile_id(u%g.x,u/g.x%g.y,u/(g.x*g.y),tiles));
  }
  std::sort(todo.begin(),todo.end());
  todo.erase(std::unique(todo.begin(),todo.end()),todo.end());
  auto start=Clock::now();
  check(cudaMemcpy(grid.p,nodes,n*sizeof(Node),cudaMemcpyHostToDevice));
  if (device_init) {
    initialize_from_goals<<<(n+255)/256,256>>>(grid.p,field.p,n);
    check(cudaGetLastError());
  } else {
    check(cudaMemcpy(field.p,answer,n*sizeof(Distance),cudaMemcpyHostToDevice));
  }
  check(cudaMemset(stamp.p,0,m*sizeof(int)));
  int size=todo.size(),round=0;
  check(cudaMemcpy(a.p,todo.data(),size*sizeof(int),cudaMemcpyHostToDevice));
  auto uploaded=Clock::now();
  int *curr=a.p,*next=b.p;
  unsigned long long visits=0;
  if (cooperative) {
    check(cudaMemset(count.p,0,sizeof(int)));
    void* args[] = {&g,&tiles,&grid.p,&curr,&field.p,&stamp.p,&next,&count.p,&size,&stats.p};
    check(cudaLaunchCooperativeKernel(reinterpret_cast<const void*>(solve),
                                      launch_blocks,threads,args));
    WaveStats final;
    check(cudaMemcpy(&final,stats.p,sizeof(final),cudaMemcpyDeviceToHost));
    if (final.active != 0) throw std::runtime_error("cooperative tile frontier overflow");
    round = final.rounds;
    visits = final.visits;
  } else while (size) {
    visits+=size;
    ++round;
    check(cudaMemset(count.p,0,sizeof(int)));
    step<<<size,threads>>>(g,tiles,grid.p,curr,field.p,stamp.p,round,next,count.p);
    check(cudaGetLastError());
    check(cudaMemcpy(&size,count.p,sizeof(int),cudaMemcpyDeviceToHost));
    if (size<0 || size>m) throw std::runtime_error("tile frontier overflow");
    std::swap(curr,next);
  }
  auto computed=Clock::now();
  check(cudaMemcpy(answer,field.p,n*sizeof(Distance),cudaMemcpyDeviceToHost));
  auto finished=Clock::now();
  double total=std::chrono::duration<double,std::milli>(finished-start).count();
  if (!oracle) return 0;
  if (oracle->size()!=n || !std::equal(oracle->begin(),oracle->end(),answer))
    throw std::runtime_error("tiled field differs from reverse Dijkstra");
  const size_t h2d_bytes = n*sizeof(Node) + todo.size()*sizeof(int)
                           + (device_init ? 0 : n*sizeof(Distance));
  std::printf("tile_grid=%dx%dx%d waves=%d tile_visits=%llu h2d_bytes=%zu field_with_copies_ms=%.3f "
              "upload_ms=%.3f solve_ms=%.3f download_ms=%.3f equal_nodes=%zu\n",
              tiles.x,tiles.y,tiles.z,round,visits,h2d_bytes,total,
              std::chrono::duration<double,std::milli>(uploaded-start).count(),
              std::chrono::duration<double,std::milli>(computed-uploaded).count(),
              std::chrono::duration<double,std::milli>(finished-computed).count(),n);
  return 0;
}
int run(Grid g, const std::vector<Node>& nodes, const std::vector<int>& goals,
        const std::vector<Distance>& oracle, bool cooperative, bool device_init) {
  std::vector<Distance> answer(nodes.size());
  return evaluate(g,nodes.data(),nodes.size(),goals.data(),static_cast<int>(goals.size()),
                  answer.data(),&oracle,cooperative,device_init);
}
}  // namespace tiled_field
