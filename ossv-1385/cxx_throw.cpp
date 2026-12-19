// OSSV-1385: an uncaught C++ exception ends the run as in OSS Verify's other builds: libc++abi's terminate handler
// writes one line and calls abort(), so the status is 134 (SIGABRT). The Fil-C libc++abi prints the type's mangled
// name (LIBCXXABI_NON_DEMANGLING_TERMINATE); the plain one demangles it.
#include <stdexcept>
int main() { throw std::runtime_error("x"); }
