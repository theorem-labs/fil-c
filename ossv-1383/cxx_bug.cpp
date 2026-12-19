// OSSV-1383 R2: memory-safety errors in C++ code, as a fuzz target for the OSS Verify driver (cli.c, adapter.c).
// First payload byte: '1' write past the end of new int[4]; '2' read after delete; '3' std::vector operator[] one past
// the end (no hardening: only Fil-C checks it); '4' virtual call on a deleted object; '0' no error, prints "ok".
// The second payload byte, if any, adds to the index of '1' and '3'. The pointers escape through `keep`, so that the
// compiler cannot drop the allocations.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <vector>

struct Obj {
  virtual ~Obj() {}
  virtual int v() { return 5; }
};

void *volatile keep;

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *d, size_t n) {
  if (n < 1) return 0;
  size_t extra = n > 1 ? static_cast<size_t>(d[1] - '0') : 0;
  volatile int sink = 0;
  switch (d[0]) {
    case '1': {
      int *p = new int[4];
      keep = p;
      p[4 + extra] = 1;
      sink = p[0];
      delete[] p;
      break;
    }
    case '2': {
      int *p = new int(3);
      keep = p;
      delete p;
      sink = *static_cast<int *volatile>(keep);
      break;
    }
    case '3': {
      std::vector<int> v(4);
      keep = v.data();
      v[4 + extra] = 1;
      sink = v[0];
      break;
    }
    case '4': {
      Obj *o = new Obj;
      keep = o;
      delete o;
      sink = static_cast<Obj *>(keep)->v();
      break;
    }
    case '0':
      std::printf("ok\n");
      break;
  }
  (void)sink;
  return 0;
}
