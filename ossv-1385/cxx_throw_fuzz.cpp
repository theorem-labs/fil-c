// OSSV-1385: an uncaught C++ exception thrown by a function that the fuzz target calls ends the run as in OSS
// Verify's other builds: libc++abi's terminate handler writes one line and calls abort(), status 134 (SIGABRT).
// First payload byte 'x': no exception, status 0; anything else (or no byte): the exception.
#include <cstddef>
#include <cstdint>
#include <stdexcept>

__attribute__((noinline)) static void parse(const uint8_t *d, size_t n) {
  if (n == 0 || d[0] != 'x')
    throw std::runtime_error("bad input");
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *d, size_t n) {
  parse(d, n);
  return 0;
}
