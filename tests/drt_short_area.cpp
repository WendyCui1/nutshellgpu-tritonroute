// Compile with the hasRoutedArea helper extracted from the patched router.
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <fstream>
#include <stdexcept>
#include <limits>
#include <random>
#include <vector>
#include <boost/polygon/polygon.hpp>

namespace gtl = boost::polygon;
using frCoord = int;
using Rect = gtl::rectangle_data<int>;
using Polys = gtl::polygon_90_set_data<int>;
using namespace boost::polygon::operators;
#include "short_area_from_router.inc"

static bool reference(const Polys& p, const Rect& q)
{
  return !gtl::empty(p & q);
}

static std::size_t checks;
static void compare(const Polys& p, const Rect& q)
{
  const bool expected = reference(p, q);
  if (expected != hasRoutedArea(p, q)) {
    std::cerr << "Mismatch at " << gtl::xl(q) << "," << gtl::yl(q) << " to "
              << gtl::xh(q) << "," << gtl::yh(q) << "\n";
    std::exit(1);
  }
  ++checks;
}

// Isolate the predicate on identical inputs in A-B-B-A order. Shape sizes
// here are synthetic; routing performance is separately measured on workers.
static void benchmark(int rectangles)
{
  std::mt19937 rng(79);
  Polys net;
  for (int i = 0; i < rectangles; ++i) {
    const int x = int(rng()%512), y = int(rng()%512);
    net += Rect(x,y,x+int(rng()%80)+1,y+int(rng()%80)+1);
  }
  std::vector<Rect> markers;
  for (int i = 0; i < 4096; ++i) {
    const int x = int(rng()%530), y = int(rng()%530);
    markers.emplace_back(x,y,x+7,y+11);
    compare(net,markers.back());
  }
  auto measure = [&](auto check) {
    auto start = std::chrono::steady_clock::now();
    int hits = 0;
    for (const auto& marker : markers) hits += check(net, marker);
    auto end = std::chrono::steady_clock::now();
    std::cout << hits << "@" << std::chrono::duration<double,std::milli>(end-start).count() << "ms ";
  };
  std::cout << "rectangles=" << rectangles << " hits@elapsed A B B A ";
  measure(reference);
  measure(hasRoutedArea);
  measure(hasRoutedArea);
  measure(reference);
  std::cout << "\n";
}

static void replay(const char* filename)
{
  std::ifstream input(filename);
  input.exceptions(std::ios::failbit | std::ios::badbit);
  std::size_t groups, count;
  input >> groups >> count;
  auto read_box = [&]() {
    int x0, y0, x1, y1;
    input >> x0 >> y0 >> x1 >> y1;
    return Rect(x0, y0, x1, y1);
  };
  std::vector<Polys> nets(groups);
  for (auto& net : nets) {
    std::size_t boxes;
    input >> boxes;
    for (std::size_t i = 0; i < boxes; ++i) net += read_box();
    net.clean();
  }
  struct Query { std::size_t a, b; Rect box; };
  std::vector<Query> queries(count);
  for (Query& q : queries) {
    input >> q.a >> q.b;
    q.box = read_box();
    for (auto axis : {gtl::HORIZONTAL, gtl::VERTICAL})
      if (gtl::delta(q.box, axis) == 0) gtl::bloat(q.box, axis, 1);
    compare(nets.at(q.a), q.box);
    compare(nets.at(q.b), q.box);
  }
  auto measure = [&](auto overlaps, bool skipDuplicate) {
    const auto start = std::chrono::steady_clock::now();
    std::size_t hits = 0;
    for (const Query& q : queries) {
      if (overlaps(nets[q.a], q.box)
          || ((!skipDuplicate || q.a != q.b) && overlaps(nets[q.b], q.box)))
        ++hits;
    }
    const auto end = std::chrono::steady_clock::now();
    std::cout << hits << "@" << std::chrono::duration<double,std::milli>(end-start).count() << "ms ";
  };
  std::cout << "queries=" << count << " independent_checks=" << checks
            << " hits@elapsed A B B A ";
  measure(reference, false);
  measure(hasRoutedArea, true);
  measure(hasRoutedArea, true);
  measure(reference, false);
  std::cout << "\n";
}

int main(int argc, char** argv)
{
  if (argc == 2) {
    replay(argv[1]);
    return 0;
  }
  if (argc != 1) return 2;
  std::mt19937 rng(53);
  for (auto axis : {gtl::HORIZONTAL, gtl::VERTICAL}) {
    Polys p(axis);
    compare(p, Rect(-2,-2,8,8));
    p += Rect(-10,-7,11,8);
    p -= Rect(-3,-4,5,2);
    p += Rect(5,2,12,7);
    p += Rect(6,2,12,7);
    for (int x = -12; x <= 14; ++x) {
      for (int y = -10; y <= 10; ++y) {
        for (int w : {0,1,3,9})
          for (int h : {0,1,2,6}) compare(p,Rect(x,y,x+w,y+h));
      }
    }
    p.clear();
    for (int i=0; i<320; ++i) {
      const int x=int(rng()%160)-80, y=int(rng()%120)-60;
      const Rect shape(x,y,x+int(rng()%20),y+int(rng()%24));
      if (i%5==0) p -= shape; else p += shape;
      for (int j=0; j<50; ++j) {
        const int qx=int(rng()%180)-90, qy=int(rng()%140)-70;
        compare(p,Rect(qx,qy,qx+int(rng()%15),qy+int(rng()%12)));
      }
    }
    const int low=std::numeric_limits<int>::min(), high=std::numeric_limits<int>::max();
    p.clear();
    p += Rect(low,low,high,high);
    compare(p,Rect(low,low,high,high));
    p -= Rect(low+1,low+1,high-1,high-1);
    compare(p,Rect(low,low,high,high));
    compare(p,Rect(low+1,low+1,high-1,high-1));
  }
  for (int count : {1,16,128}) benchmark(count);
  std::cout << "differential_checks=" << checks << "\n";
}
